#!/bin/bash
set -euo pipefail

install -d -m 0755 /var/lib/pl4yrs-backend

for script in pl4yrs-system-setup.sh pl4yrs-ssh-control.sh; do
    install -D -m 0755 "${RECIPE_DIR}/files/${script}" "/usr/local/sbin/${script}"
done
for unit in pl4yrs-system-setup.service pl4yrs-ssh-enable.service pl4yrs-ssh-disable.service; do
    install -D -m 0644 "${RECIPE_DIR}/files/${unit}" "/etc/systemd/system/${unit}"
done
install -D -m 0644 "${RECIPE_DIR}/files/50-pl4yrs-system.rules" /etc/polkit-1/rules.d/50-pl4yrs-system.rules
install -D -m 0644 "${RECIPE_DIR}/files/backend-management.conf" /etc/systemd/system/pl4yrs-backend.service.d/management.conf
install -D -m 0644 "${RECIPE_DIR}/files/worker-management.conf" /etc/systemd/system/pl4yrs-update-worker.service.d/management.conf
systemctl enable pl4yrs-system-setup.service
