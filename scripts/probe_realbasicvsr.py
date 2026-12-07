"""Run an isolated RealBasicVSR CPU probe. No Xcode or app build is involved."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import time
import types
from shutil import copyfileobj
from urllib.request import urlopen

import torch
from torch import nn
from torch.nn import functional as F

REVISION = "c749dcc7172d198ac2a27c3e5a4d2181640f0fd5"
BASE = f"https://raw.githubusercontent.com/open-mmlab/mmagic/{REVISION}/"
CHECKPOINT = ("https://download.openmmlab.com/mmediting/restorers/real_basicvsr/"
              "realbasicvsr_c64b20_1x30x8_lr5e-5_150k_reds_20211104-52f77c2c.pth")
CHECKSUM = "52f77c2c835aaa3fe675b3959b2f85010a6c6f63f77f7e279394646e55a4e376"


def obtain(url, destination):
    if not destination.exists():
        destination.parent.mkdir(parents=True, exist_ok=True)
        temporary = destination.with_suffix(".partial")
        try:
            with urlopen(url, timeout=30) as source, temporary.open("wb") as target:
                copyfileobj(source, target)
            temporary.replace(destination)
        finally:
            temporary.unlink(missing_ok=True)
    return destination


def module(name, **exports):
    package = sys.modules.get(name, types.ModuleType(name))
    if "." in name:
        module(name.rsplit(".", 1)[0])
    package.__path__ = []
    package.__dict__.update(exports)
    sys.modules[name] = package


def upstream(work, name, path):
    module(name.rsplit(".", 1)[0])
    local = obtain(BASE + path, work / REVISION / path)
    spec = importlib.util.spec_from_file_location(name, local)
    code = importlib.util.module_from_spec(spec)
    sys.modules[name] = code
    spec.loader.exec_module(code)
    return code


class ConvWithActivation(nn.Module):
    """Inference-only subset of MMCV ConvModule used by the pinned SPyNet."""
    def __init__(self, in_channels, out_channels, kernel_size, stride, padding, norm_cfg, act_cfg):
        super().__init__()
        if norm_cfg is not None or act_cfg not in (None, {"type": "ReLU"}):
            raise ValueError("Unexpected SPyNet convolution")
        self.conv = nn.Conv2d(in_channels, out_channels, kernel_size, stride, padding)
        self.activation = nn.ReLU(inplace=True) if act_cfg else nn.Identity()

    def forward(self, image):
        return self.activation(self.conv(image))


def unused(*args, **kwargs):
    raise RuntimeError("The inference probe unexpectedly requested training infrastructure")


def load_model(work):
    weights = obtain(CHECKPOINT, work / "official.pth")
    with weights.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != CHECKSUM:
            raise ValueError("RealBasicVSR checkpoint failed SHA-256 verification")
    # Initializers are unnecessary because all tensors are restored with strict=True.
    module("mmengine", MMLogger=None, print_log=lambda *args, **kwargs: None)
    module("mmengine.model", BaseModule=nn.Module)
    module("mmengine.runner", load_checkpoint=unused)
    module("mmcv.cnn", ConvModule=ConvWithActivation)
    module("mmagic.registry", MODELS=types.SimpleNamespace(register_module=lambda: lambda cls: cls))
    warp = upstream(work, "mmagic.models.utils.flow_warp", "mmagic/models/utils/flow_warp.py")
    module("mmagic.models.utils", flow_warp=warp.flow_warp,
           default_init_weights=lambda *args, **kwargs: None,
           make_layer=lambda cls, count, **kw: nn.Sequential(*(cls(**kw) for _ in range(count))))
    residual = upstream(work, "mmagic.models.archs.sr_backbone", "mmagic/models/archs/sr_backbone.py")
    shuffle = upstream(work, "mmagic.models.archs.upsample", "mmagic/models/archs/upsample.py")
    module("mmagic.models.archs", ResidualBlockNoBN=residual.ResidualBlockNoBN, PixelShufflePack=shuffle.PixelShufflePack)
    upstream(work, "mmagic.models.editors.basicvsr.basicvsr_net", "mmagic/models/editors/basicvsr/basicvsr_net.py")
    network = upstream(work, "mmagic.models.editors.real_basicvsr.real_basicvsr_net",
                       "mmagic/models/editors/real_basicvsr/real_basicvsr_net.py")
    model = network.RealBasicVSRNet(dynamic_refine_thres=5, is_sequential_cleaning=True).eval()
    state = torch.load(weights, map_location="cpu", weights_only=True)["state_dict"]
    prefix = "generator_ema."
    tensors = {name.removeprefix(prefix): value for name, value in state.items() if name.startswith(prefix)}
    model.load_state_dict(tensors, strict=True)
    return model, len(tensors)


class FixedWindowRealBasicVSR(nn.Module):
    """Use a fixed odd window and express adaptive cleaning as tensor selection."""
    def __init__(self, original):
        super().__init__()
        self.clean = original.image_cleaning
        self.propagate = original.basicvsr
        self.threshold = original.dynamic_refine_thres

    def forward(self, sequence):
        shape = sequence.shape
        frames = sequence.flatten(0, 1)
        active = torch.ones((), dtype=torch.bool, device=frames.device)
        for _ in range(3):
            residual = self.clean(frames)
            frames = torch.where(active, frames + residual, frames)
            active = active & (residual.abs().mean() >= self.threshold)
        return self.propagate(frames.reshape(shape))


def scene(width, height, count, index):
    y, x = torch.meshgrid(torch.linspace(0, 1, height * 4), torch.linspace(0, 1, width * 4), indexing="ij")
    frames = []
    for frame in range(count):
        u = (x - frame * 0.035) % 1
        edges = ((u > 0.24) & (u < 0.53) & (y > 0.27) & (y < 0.71)).float()
        fine = (torch.sin(u * 150) * torch.sin(y * 161) + 1) / 2
        if index == 0:
            rgb = torch.stack((0.2 + u * 0.35 + edges * 0.26, 0.18 + y * 0.46 + edges * 0.15,
                               0.17 + fine * 0.25 + edges * 0.14))
        else:
            rgb = torch.stack((0.03 + fine * 0.10 + edges * 0.12, 0.02 + y * 0.14 + edges * 0.16,
                               0.09 + u * 0.15))
        frames.append(rgb.clamp(0, 1))
    truth = torch.stack(frames)
    low = F.interpolate(truth, size=(height, width), mode="area")
    if index == 1:
        low = (low * 64).round() / 64
        low = (low + torch.randn_like(low) * 0.012).clamp(0, 1)
    return truth, low


def measurements(result, truth):
    mse = (result - truth).square().mean().clamp_min(1e-12)
    residual = (result[1:] - result[:-1]) - (truth[1:] - truth[:-1])
    return {"psnr_db": round(float(-10 * mse.log10()), 3),
            "temporal_delta_error": round(float(residual.abs().mean()), 6)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=Path("build/realbasicvsr-probe"))
    parser.add_argument("--width", type=int, default=96)
    parser.add_argument("--height", type=int, default=64)
    parser.add_argument("--frames", type=int, default=5)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--check-graph", action="store_true", help="Probe torch.export before attempting Core ML conversion")
    parser.add_argument("--coreml-package", type=Path,
                        help="Optionally convert the verified fixed window on a computer with coremltools")
    args = parser.parse_args()
    if args.coreml_package is not None:
        args.check_graph = True
        if args.coreml_package.suffix != ".mlpackage" or args.coreml_package.exists():
            parser.error("--coreml-package must be a new .mlpackage path")
    if min(args.width, args.height) < 64 or args.frames < 3 or args.threads < 1:
        parser.error("Use a patch of at least 64×64, at least three frames and one or more threads")
    if args.check_graph and args.frames % 2 == 0:
        parser.error("Use an odd frame count for the fixed-window graph")
    args.work.mkdir(parents=True, exist_ok=True)
    torch.set_num_threads(args.threads)
    torch.manual_seed(7)
    model, tensor_count = load_model(args.work)
    print(f"Loaded {tensor_count} official EMA tensors", flush=True)
    report = {"checkpoint_sha256": CHECKSUM, "source_revision": REVISION,
              "pytorch": torch.__version__, "device": "CPU", "threads": args.threads, "scenes": []}
    candidate = FixedWindowRealBasicVSR(model).eval() if args.check_graph else None
    with torch.inference_mode():
        for index, name in enumerate(("motion_and_fine_detail", "dark_noisy_motion")):
            truth, low = scene(args.width, args.height, args.frames, index)
            baseline = F.interpolate(low, scale_factor=4, mode="bicubic", align_corners=False).clamp(0, 1)
            start = time.perf_counter()
            # Each scene is a separate forward pass. No features cross a hard cut.
            output = model(low.unsqueeze(0).clone()).squeeze(0)
            seconds = time.perf_counter() - start
            if output.shape != truth.shape or not torch.isfinite(output).all():
                raise RuntimeError("RealBasicVSR returned invalid frames")
            metrics = {"scene": name, "input": list(low.shape), "output": list(output.shape),
                       "seconds": round(seconds, 3), "bicubic": measurements(baseline, truth),
                       "realbasicvsr": measurements(output.clamp(0, 1), truth)}
            if candidate is not None:
                candidate_output = candidate(low.unsqueeze(0)).squeeze(0)
                error = float((candidate_output - output).abs().max())
                if error > 3e-4:
                    raise RuntimeError(f"Fixed-window graph differs from official inference: {error}")
                metrics["fixed_window_max_abs_error"] = error
            report["scenes"].append(metrics)
            print(json.dumps(metrics), flush=True)
    if args.check_graph:
        sample = low.unsqueeze(0)
        try:
            with torch.no_grad():
                graph = torch.export.export(candidate, (sample,), strict=False)
                difference = float((graph.module()(sample) - candidate(sample)).abs().max())
            if difference > 3e-4:
                raise RuntimeError(f"Exported graph differs from fixed-window inference: {difference}")
            report["graph"] = {"status": "exported", "nodes": len(list(graph.graph.nodes)),
                               "max_abs_error": difference}
        except Exception as error:
            message = next((line for line in str(error).splitlines() if line.strip()), type(error).__name__)
            report["graph"] = {"status": "blocked", "type": type(error).__name__, "detail": message}
        print(json.dumps(report["graph"]), flush=True)
    (args.work / "cpu-report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if args.coreml_package is not None:
        if report["graph"]["status"] != "exported":
            raise RuntimeError("Core ML conversion requires a verified fixed-window graph")
        import coremltools as ct

        with torch.no_grad():
            traced = torch.jit.trace(candidate, sample, check_trace=False, strict=True)
            torch.testing.assert_close(traced(sample), candidate(sample), atol=3e-4, rtol=0)
        package = ct.convert(
            traced,
            source="pytorch",
            inputs=[ct.TensorType(name="frames", shape=tuple(sample.shape))],
            outputs=[ct.TensorType(name="enhanced_frames")],
            minimum_deployment_target=ct.target.iOS17,
            convert_to="mlprogram",
            compute_precision=ct.precision.FLOAT16,
        )
        package.user_defined_metadata["checkpoint_sha256"] = CHECKSUM
        package.user_defined_metadata["source_revision"] = REVISION
        package.user_defined_metadata["window_frames"] = str(args.frames)
        package.save(str(args.coreml_package))
        print(f"Saved experimental package to {args.coreml_package}")



if __name__ == "__main__":
    main()
