#!/bin/bash
# pl4yrs first-boot customization.
#
# Applies pl4yrs.txt from the FAT config partition (/run/rugix/mounts/config)
# exactly once, tracked by a marker in the persisted /etc/pl4yrs.
# Factory reset wipes the marker while pl4yrs.txt stays on the config partition.
#
# Keys (key=value, '#' comments, values may contain spaces):
#   hostname, wifi_ssid, wifi_psk, wifi_country, ssh (on|off),
#   ssh_authorized_key, audio_device
#
# Boot-file changes (config.txt / config-user.txt) only apply at firmware
# time, so the device reboots once if they were modified.
set -u

CONFIG_MOUNT=/run/rugix/mounts/config
TXT="${CONFIG_MOUNT}/pl4yrs.txt"
USER_CFG=config-user.txt
MARKER=/etc/pl4yrs/.first-boot-done
TABLE=/usr/share/pl4yrs/audio-devices.conf

log() { echo "first-boot: $*"; }

[ -e "$MARKER" ] && exit 0

if [ ! -f "$TXT" ]; then
    touch "$MARKER"
    exit 0
fi

log "applying ${TXT}"

# --- Parse ---
hostname=
wifi_ssid=
wifi_psk=
wifi_country=
ssh=
ssh_key=
audio_device=
while IFS= read -r line; do
    line=${line%$'\r'}
    case "$line" in
        ''|'#'*) continue ;;
        hostname=*)           hostname=${line#hostname=} ;;
        wifi_ssid=*)          wifi_ssid=${line#wifi_ssid=} ;;
        wifi_psk=*)           wifi_psk=${line#wifi_psk=} ;;
        wifi_country=*)       wifi_country=${line#wifi_country=} ;;
        ssh=*)                ssh=${line#ssh=} ;;
        ssh_authorized_key=*) ssh_key=${line#ssh_authorized_key=} ;;
        audio_device=*)       audio_device=${line#audio_device=} ;;
        *) log "ignoring unknown key: ${line%%=*}" ;;
    esac
done < "$TXT"

# --- hostname ---
if [ -n "$hostname" ]; then
    log "hostname: ${hostname}"
    echo "$hostname" > /etc/hostname
    if grep -q "pl4yrs" /etc/hosts; then
        sed -i "s/pl4yrs/${hostname}/g" /etc/hosts
    else
        echo "127.0.1.1	${hostname}" >> /etc/hosts
    fi
    hostnamectl set-hostname "$hostname" 2>/dev/null || hostname "$hostname"
fi

# --- Wi-Fi profile ---
if [ -n "$wifi_ssid" ] && [ -n "$wifi_psk" ]; then
    log "wi-fi profile for SSID '${wifi_ssid}'"
    keyfile=/etc/NetworkManager/system-connections/pl4yrs-provisioned.nmconnection
    cat > "$keyfile" <<EOF
[connection]
id=pl4yrs-provisioned
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=${wifi_ssid}

[wifi-security]
key-mgmt=wpa-psk
psk=${wifi_psk}

[ipv4]
method=auto

[ipv6]
method=auto
EOF
    chmod 600 "$keyfile"
    nmcli connection reload 2>/dev/null || true
fi

# --- Wi-Fi country ---
if [ -n "$wifi_country" ]; then
    log "wi-fi country: ${wifi_country}"
    echo "$wifi_country" > /etc/pl4yrs/regdom
    iw reg set "$wifi_country" 2>/dev/null || true
fi

# --- SSH ---
# sshd is gated on /etc/pl4yrs/ssh.enabled (off by default). An authorized
# key implies the user means to use ssh even without an explicit ssh=on.
if [ "$ssh" = "off" ]; then
    log "ssh: disabled"
    rm -f /etc/pl4yrs/ssh.enabled
elif [ "$ssh" = "on" ] || [ -n "$ssh_key" ]; then
    log "ssh: enabled"
    touch /etc/pl4yrs/ssh.enabled
fi
if [ -n "$ssh_key" ]; then
    log "ssh: authorizing key"
    install -d -m 700 /root/.ssh
    echo "$ssh_key" >> /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/authorized_keys
fi

# --- Audio device ---
boot_files_changed=0
if [ -n "$audio_device" ]; then
    entry=$(awk -F'\t' -v dev="$audio_device" '$1 == dev { print; exit }' "$TABLE" 2>/dev/null)
    if [ -n "$entry" ]; then
        lines=$(printf '%s' "$entry" | cut -f2)
    else
        log "audio_device '${audio_device}' not in table, using raw dtoverlay passthrough"
        lines="dtoverlay=${audio_device}"
    fi
    log "audio device '${audio_device}' → ${lines}"
    {
        echo "# pl4yrs user/boot configuration — written by first-boot or the"
        echo "# backend/TUI. Referenced from config.txt via 'include'."
        printf '%s\n' "${lines//;/$'\n'}"
    } > /tmp/${USER_CFG}.new

    mount -o remount,rw "$CONFIG_MOUNT" 2>/dev/null || log "WARNING: cannot remount config rw"

    # config.txt needs the include line exactly once.
    if [ -f "${CONFIG_MOUNT}/config.txt" ] \
        && ! grep -q "^include ${USER_CFG}" "${CONFIG_MOUNT}/config.txt" 2>/dev/null; then
        echo "include ${USER_CFG}" >> "${CONFIG_MOUNT}/config.txt" \
            && boot_files_changed=1 \
            && log "added 'include ${USER_CFG}' to config.txt"
    fi
    if ! cmp -s /tmp/${USER_CFG}.new "${CONFIG_MOUNT}/${USER_CFG}" 2>/dev/null; then
        cp /tmp/${USER_CFG}.new "${CONFIG_MOUNT}/${USER_CFG}"
        boot_files_changed=1
        log "wrote ${USER_CFG}"
    fi
    rm -f /tmp/${USER_CFG}.new
    sync
    mount -o remount,ro "$CONFIG_MOUNT" 2>/dev/null || true

    # Mirror into the firmware boot slots (tryboot only).
    pl4yrs-boot-config-sync.sh || log "WARNING: boot config mirror failed"
fi

touch "$MARKER"
log "done"

if [ "$boot_files_changed" -eq 1 ]; then
    log "boot files changed, rebooting to apply"
    systemctl reboot
fi
exit 0
