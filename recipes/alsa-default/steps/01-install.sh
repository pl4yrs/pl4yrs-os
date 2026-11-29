#!/bin/bash

set -euo pipefail

install -m 0755 "${RECIPE_DIR}/files/pl4yrs-alsa-default" \
    /usr/local/sbin/pl4yrs-alsa-default
install -D -m 0644 "${RECIPE_DIR}/files/99-pl4yrs-alsa-default.rules" \
    -t /usr/lib/udev/rules.d/
install -m 0644 "${RECIPE_DIR}/files/pl4yrs-alsa-default.service" \
    /etc/systemd/system/pl4yrs-alsa-default.service

systemctl enable pl4yrs-alsa-default.service
