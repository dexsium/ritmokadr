#!/bin/bash
set -euo pipefail

if [[ -f Models/NOTICE.txt && -d Models/RealESRGAN_x2plus.mlpackage && -d Models/realesr_general_x4v3.mlpackage && -d Models/PiperSR_2x.mlpackage && -d Models/PiperSR_2x_video_720p.mlpackage ]] &&
   grep -qx '384' Models/realesrgan-tile-size.txt 2>/dev/null; then
    exit 0
fi

downloads="$(mktemp -d)"
trap 'rm -rf "$downloads"' EXIT
upstream="https://github.com/xinntao/Real-ESRGAN/releases/download"
curl --fail --location --retry 3 "$upstream/v0.2.1/RealESRGAN_x2plus.pth" -o "$downloads/x2.pth"
curl --fail --location --retry 3 "$upstream/v0.2.5.0/realesr-general-x4v3.pth" -o "$downloads/x4.pth"
(cd "$downloads" && shasum -a 256 -c <<'HASHES'
49fafd45f8fd7aa8d31ab2a22d14d91b536c34494a5cfe31eb5d89c2fa266abb  x2.pth
8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292  x4.pth
HASHES
)
python -m pip install 'numpy==1.26.4' 'torch==2.5.1' 'torchvision==0.20.1' 'coremltools==8.3.0' 'basicsr==1.4.2'
python -m pip install --no-deps 'realesrgan==0.3.0'
python scripts/convert_models.py --x2 "$downloads/x2.pth" --x4 "$downloads/x4.pth"
piper="$downloads/piper"
git init -q "$piper"
git -C "$piper" fetch -q --depth 1 https://github.com/ModelPiper/PiperSR.git 8a57d04190768bcf924ae88b59f82558f90b9a1d
git -C "$piper" checkout -q --detach FETCH_HEAD
cp -R "$piper/PiperSR_2x.mlpackage" Models/
video_revision="7bc566a63a11ae63f71b90d57f3c4280802ce444"
video_package="PiperSR_2x_video_720p.mlpackage"
for path in Manifest.json Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin; do
    mkdir -p "Models/$video_package/$(dirname "$path")"
    url="https://huggingface.co/ModelPiper/PiperSR-2x/resolve/$video_revision/$video_package/$path"
    curl --fail --silent --show-error --location --retry 3 --output "Models/$video_package/$path" "$url"
done
python - "$video_package" <<'PY'
import sys
import os
import coremltools as ct
import numpy as np
from coremltools.proto.FeatureTypes_pb2 import ArrayFeatureType

package = "Models/" + sys.argv[1]
# Hosted macOS 26 can trap in its native Core ML runtime on this video model.
# The IPA job still compiles and bundles the same pinned model on this runner.
if os.environ.get("RITMOKADR_VERIFY_VIDEO_MODEL") == "metadata":
    spec = ct.models.MLModel(package, skip_model_load=True).get_spec()
    feature = spec.description.input[0]
    assert feature.name == "input" and list(feature.type.multiArrayType.shape) == [1, 3, 720, 1280]
    assert spec.description.output[0].name == "clip_0"
    print("PiperSR video input and output metadata verified")
    sys.exit(0)

model = ct.models.MLModel(package, compute_units=ct.ComputeUnit.CPU_ONLY)
feature = model.get_spec().description.input[0]
dtype = feature.type.multiArrayType.dataType
frame = np.full((1, 3, 720, 1280), 0.4, dtype=np.float16 if dtype == ArrayFeatureType.FLOAT16 else np.float32)
result = model.predict({"input": frame})["clip_0"]
assert result.shape == (1, 3, 1440, 2560), result.shape
assert np.isfinite(result).all() and result.max() > 0.05
print(f"PiperSR video verified: {frame.shape} -> {result.shape}, {frame.dtype}")
PY
{
    printf '%s\n\n' 'Real-ESRGAN x2plus and general-x4v3. Source and official release weights by the Real-ESRGAN authors. Converted to Core ML for Ritmokadr.'
    curl --fail --location --retry 3 https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE
    printf '\n%s\n' 'PiperSR by Ben Racicot / ModelPiper (https://modelpiper.com). Official weights unchanged and compiled from 8a57d04190768bcf924ae88b59f82558f90b9a1d. No PiperSR source code is bundled.'
    printf '%s\n' "PiperSR video weights unchanged, from https://huggingface.co/ModelPiper/PiperSR-2x/tree/$video_revision (CC BY 4.0)."
    cat "$piper/MODEL_LICENSE"
} > Models/NOTICE.txt
