#!/bin/bash

set -euo pipefail

install -m 0755 "${RECIPE_DIR}/files/pl4yrs-first-boot.sh" \
    /usr/local/sbin/pl4yrs-first-boot.sh
install -m 0644 "${RECIPE_DIR}/files/pl4yrs-first-boot.service" \
    /etc/systemd/system/pl4yrs-first-boot.service
install -D -m 0644 "${RECIPE_DIR}/files/audio-devices.conf" \
    -t /usr/share/pl4yrs/
install -D -m 0644 "${RECIPE_DIR}/files/ssh-pl4yrs-gate.conf" \
    /etc/systemd/system/ssh.service.d/pl4yrs-gate.conf

systemctl enable pl4yrs-first-boot.service
