#!/bin/bash
set -euo pipefail

if [[ -f Models/NOTICE.txt && -d Models/RealESRGAN_x2plus.mlpackage && -d Models/realesr_general_x4v3.mlpackage ]]; then
    exit 0
fi

downloads="$(mktemp -d)"
trap 'rm -rf "$downloads"' EXIT
upstream="https://github.com/xinntao/Real-ESRGAN/releases/download"
curl --fail --location --retry 3 "$upstream/v0.2.1/RealESRGAN_x2plus.pth" -o "$downloads/x2.pth"
curl --fail --location --retry 3 "$upstream/v0.2.5.0/realesr-general-x4v3.pth" -o "$downloads/x4.pth"
python -m pip install 'numpy<2' 'torch==2.5.1' 'torchvision==0.20.1' 'coremltools==8.3.0' 'basicsr==1.4.2'
python -m pip install --no-deps 'realesrgan==0.3.0'
python scripts/convert_models.py --x2 "$downloads/x2.pth" --x4 "$downloads/x4.pth"
{
    printf '%s\n\n' 'Real-ESRGAN x2plus and general-x4v3. Source and official release weights by the Real-ESRGAN authors. Converted to Core ML for Ritmokadr.'
    curl --fail --location --retry 3 https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE
} > Models/NOTICE.txt
