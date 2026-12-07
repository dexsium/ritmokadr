#!/bin/bash
set -euo pipefail

if [[ -f Models/NOTICE.txt && -d Models/RealESRGAN_x2plus.mlpackage && -d Models/realesr_general_x4v3.mlpackage && -d Models/PiperSR_2x.mlpackage ]]; then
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
{
    printf '%s\n\n' 'Real-ESRGAN x2plus and general-x4v3. Source and official release weights by the Real-ESRGAN authors. Converted to Core ML for Ritmokadr.'
    curl --fail --location --retry 3 https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE
    printf '\n%s\n' 'PiperSR by Ben Racicot / ModelPiper (https://modelpiper.com). Official weights unchanged and compiled from 8a57d04190768bcf924ae88b59f82558f90b9a1d. No PiperSR source code is bundled.'
    cat "$piper/MODEL_LICENSE"
} > Models/NOTICE.txt
