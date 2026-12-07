#!/bin/bash
set -euo pipefail

if [[ ! -d "$SRCROOT/Models" ]]; then
    exit 0
fi

destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$destination"
for model in RealESRGAN_x2plus realesr_general_x4v3; do
    input="$SRCROOT/Models/$model.mlpackage"
    if [[ ! -d "$input" ]]; then
        echo "error: Models must contain both Core ML packages. Missing $input"
        exit 1
    fi
    xcrun coremlcompiler compile "$input" "$destination"
done
if [[ -f "$SRCROOT/Models/NOTICE.txt" ]]; then
    cp "$SRCROOT/Models/NOTICE.txt" "$destination/ModelNotice.txt"
else
    echo "error: Include Models/NOTICE.txt with approved redistribution terms and attributions."
    exit 1
fi
