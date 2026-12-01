#!/bin/bash

set -euo pipefail

BOOT_TREE="${RUGIX_LAYER_DIR}/roots/boot"
CONFIG_TREE="${RUGIX_LAYER_DIR}/roots/config"

# Must precede any dtoverlay line: the firmware interprets dtparam in the
# context of the most recent dtoverlay.
sed -i '1i dtparam=audio=on' "${BOOT_TREE}/config.txt"

# User boot configuration is referenced via 'include' at the END of
# config.txt.
printf '\ndtoverlay=\ninclude config-user.txt\n' >> "${BOOT_TREE}/config.txt"

# Placeholder so the include target always exists in firmware-visible
# locations (boot slots on tryboot).
for dest in ${BOOT_TREE} ${CONFIG_TREE}; do
    install -D -m 0644 "${RECIPE_DIR}/files/config-user.txt" "${dest}/config-user.txt"
done

install -D -m 0755 "${RECIPE_DIR}/files/pl4yrs-boot-config-sync.sh" \
    /usr/local/sbin/pl4yrs-boot-config-sync.sh
install -D -m 0755 "${RECIPE_DIR}/files/10-pl4yrs-boot-config-sync.sh" \
    "/etc/rugix/hooks/update-install/post-update/10-pl4yrs-boot-config-sync.sh"

install -D -m 0644 "${RECIPE_DIR}/files/pl4yrs-boot-config-sync.service" \
    /etc/systemd/system/pl4yrs-boot-config-sync.service
systemctl enable pl4yrs-boot-config-sync.service
