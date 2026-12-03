#!/usr/bin/env bash
# Sign a rugix update bundle in place with the pl4yrs signer certificate.
#
# Usage:
#   scripts/sign-bundle.sh <bundle> <signing-dir>
#
# <signing-dir> must contain signer.crt and signer.key (PEM). The bundle file
# is replaced by its signed version. Uses rugix-bundler from the bakery image.

set -euo pipefail

IMAGE=${RUGIX_BAKERY_IMAGE:-ghcr.io/rugix/rugix-bakery:v0.9.6}

bundle_dir=$(cd "$(dirname "$1")" && pwd)
bundle_name=$(basename "$1")
signing_dir=$(cd "$2" && pwd)

docker run --rm \
    -v "${bundle_dir}":/work \
    -v "${signing_dir}":/signing:ro \
    --entrypoint sh \
    "${IMAGE}" \
    -c "rugix-bundler signatures sign '/work/${bundle_name}' \
            /signing/signer.crt /signing/signer.key '/work/.bundle.signed' \
        && chmod 0644 /work/.bundle.signed \
        && mv '/work/.bundle.signed' '/work/${bundle_name}'"
