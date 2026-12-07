"""Convert approved, locally supplied Real-ESRGAN weights for Ritmokadr."""

import argparse
from pathlib import Path


INPUT_TILE_SIZE = 384


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--x2", type=Path, required=True, help="RealESRGAN_x2plus.pth")
    parser.add_argument("--x4", type=Path, required=True, help="realesr-general-x4v3.pth")
    parser.add_argument("--output", type=Path, default=Path("Models"))
    args = parser.parse_args()

    import coremltools as ct
    import torch
    import sys
    from torchvision.transforms import functional
    # BasicSR 1.4.2 still uses the former torchvision module path.
    sys.modules.setdefault("torchvision.transforms.functional_tensor", functional)
    from basicsr.archs.rrdbnet_arch import RRDBNet
    from realesrgan.archs.srvgg_arch import SRVGGNetCompact

    class ImageOutput(torch.nn.Module):
        def __init__(self, backbone):
            super().__init__()
            self.backbone = backbone

        def forward(self, image):
            return self.backbone(image).clamp(0, 1) * 255

    candidates = [
        ("RealESRGAN_x2plus", args.x2, RRDBNet(num_in_ch=3, num_out_ch=3, num_feat=64,
                                              num_block=23, num_grow_ch=32, scale=2)),
        ("realesr_general_x4v3", args.x4, SRVGGNetCompact(num_in_ch=3, num_out_ch=3, num_feat=64,
                                                        num_conv=32, upscale=4, act_type="prelu")),
    ]
    args.output.mkdir(parents=True, exist_ok=True)
    sample = torch.rand(1, 3, INPUT_TILE_SIZE, INPUT_TILE_SIZE)
    for name, path, backbone in candidates:
        weights = torch.load(path, map_location="cpu", weights_only=True)
        backbone.load_state_dict(weights["params_ema"] if "params_ema" in weights else weights["params"], strict=True)
        with torch.no_grad():
            traced = torch.jit.trace(ImageOutput(backbone).eval(), sample)
        model = ct.convert(
            traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
            inputs=[ct.ImageType(name="input", shape=sample.shape, scale=1 / 255, color_layout=ct.colorlayout.RGB)],
            outputs=[ct.ImageType(name="output", color_layout=ct.colorlayout.RGB)],
            compute_precision=ct.precision.FLOAT16,
        )
        model.save(str(args.output / (name + ".mlpackage")))
    (args.output / "realesrgan-tile-size.txt").write_text(f"{INPUT_TILE_SIZE}\n", encoding="ascii")


if __name__ == "__main__":
    main()
