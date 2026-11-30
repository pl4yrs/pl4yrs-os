#!/bin/bash

set -euo pipefail

# Must precede any dtoverlay line: the firmware interprets dtparam in the
# context of the most recent dtoverlay.
# If we append at the end of the file, it would resolve 'audio'
# against vc4-kms-v3d instead of the base device tree.
sed -i '1i dtparam=audio=on' "${RUGIX_LAYER_DIR}/roots/boot/config.txt"
