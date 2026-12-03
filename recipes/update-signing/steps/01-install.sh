#!/bin/bash

set -euo pipefail

install -D -m 0644 "${RECIPE_DIR}/files/root.crt" /etc/rugix/root.crt
install -D -m 0644 "${RECIPE_DIR}/files/ctrl.toml" /etc/rugix/ctrl.toml
