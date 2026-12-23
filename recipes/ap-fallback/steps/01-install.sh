#!/bin/bash

set -euo pipefail

install -m 0755 "${RECIPE_DIR}/files/pl4yrs-ap-fallback.sh" \
    /usr/local/sbin/pl4yrs-ap-fallback.sh
install -m 0755 "${RECIPE_DIR}/files/pl4yrs-ap-fallbackd.sh" \
    /usr/local/sbin/pl4yrs-ap-fallbackd.sh
install -m 0755 "${RECIPE_DIR}/files/pl4yrs-setup-ap.sh" \
    /usr/local/sbin/pl4yrs-setup-ap.sh
install -m 0755 "${RECIPE_DIR}/files/pl4yrs-wifi-reset.sh" \
    /usr/local/sbin/pl4yrs-wifi-reset.sh
install -m 0644 "${RECIPE_DIR}/files/pl4yrs-ap-fallback.service" \
    /etc/systemd/system/pl4yrs-ap-fallback.service
install -m 0644 "${RECIPE_DIR}/files/pl4yrs-setup-ap.service" \
    /etc/systemd/system/pl4yrs-setup-ap.service

install -d -m 0755 /etc/pl4yrs
sed -e "s/UNPROVISIONED_DELAY_PLACEHOLDER/${RECIPE_PARAM_UNPROVISIONED_DELAY:-30}/" \
    -e "s/PROVISIONED_DELAY_PLACEHOLDER/${RECIPE_PARAM_PROVISIONED_DELAY:-180}/" \
    -e "s/AP_RETRY_INTERVAL_PLACEHOLDER/${RECIPE_PARAM_AP_RETRY_INTERVAL:-300}/" \
    -e "s/RECONNECT_WINDOW_PLACEHOLDER/${RECIPE_PARAM_RECONNECT_WINDOW:-60}/" \
    -e "s/CHECK_INTERVAL_PLACEHOLDER/${RECIPE_PARAM_CHECK_INTERVAL:-10}/" \
    -e "s/DRIVER_RECOVERY_WINDOW_PLACEHOLDER/${RECIPE_PARAM_DRIVER_RECOVERY_WINDOW:-90}/" \
    -e "s/DRIVER_RESET_COOLDOWN_PLACEHOLDER/${RECIPE_PARAM_DRIVER_RESET_COOLDOWN:-30}/" \
    -e "s/DRIVER_RESETS_BEFORE_REBOOT_PLACEHOLDER/${RECIPE_PARAM_DRIVER_RESETS_BEFORE_REBOOT:-3}/" \
    -e "s/RECOVERY_REBOOT_ENABLED_PLACEHOLDER/${RECIPE_PARAM_RECOVERY_REBOOT_ENABLED:-1}/" \
    -e "s/MAX_CONSECUTIVE_RECOVERY_REBOOTS_PLACEHOLDER/${RECIPE_PARAM_MAX_CONSECUTIVE_RECOVERY_REBOOTS:-2}/" \
    -e "s/ASSOC_DRIVER_FAILURE_THRESHOLD_PLACEHOLDER/${RECIPE_PARAM_ASSOC_DRIVER_FAILURE_THRESHOLD:-5}/" \
    "${RECIPE_DIR}/files/ap-fallback.conf" \
    > /etc/pl4yrs/ap-fallback.conf

sed "s/REGDOM_PLACEHOLDER/${RECIPE_PARAM_WIFI_COUNTRY:-IT}/" \
    "${RECIPE_DIR}/files/hostapd-pl4yrs.conf" \
    > /etc/hostapd/pl4yrs.conf

sed "s/REGDOM_PLACEHOLDER/${RECIPE_PARAM_WIFI_COUNTRY:-IT}/" \
    "${RECIPE_DIR}/files/99-pl4yrs-regdom.rules" \
    > /etc/udev/rules.d/99-pl4yrs-regdom.rules
sed "s/REGDOM_PLACEHOLDER/${RECIPE_PARAM_WIFI_COUNTRY:-IT}/" \
    "${RECIPE_DIR}/files/pl4yrs-regdom.service" \
    > /etc/systemd/system/pl4yrs-regdom.service

install -D -m 0644 "${RECIPE_DIR}/files/90-pl4yrs-wlan0-mac.conf" \
    /etc/NetworkManager/conf.d/90-pl4yrs-wlan0-mac.conf

install -D -m 0644 "${RECIPE_DIR}/files/91-pl4yrs-autoconnect-retries.conf" \
    /etc/NetworkManager/conf.d/91-pl4yrs-autoconnect-retries.conf

# hostapd and dnsmasq run under our own unit, not their packaged ones.
systemctl disable hostapd.service 2>/dev/null || true
systemctl disable dnsmasq.service 2>/dev/null || true
systemctl enable NetworkManager.service
systemctl enable pl4yrs-regdom.service
systemctl enable pl4yrs-ap-fallback.service
