#!/bin/bash
# Reset the onboard Broadcom Wi-Fi driver/firmware and validate that the
# resulting station interface is responsive enough for NetworkManager.
set -u

LOCK=${PL4YRS_WIFI_RESET_LOCK:-/run/pl4yrs-ap-setup.lock}
SDIO_DRIVER_DIR=${PL4YRS_SDIO_DRIVER_DIR:-/sys/bus/sdio/drivers/brcmfmac}
DEBUGFS_ROOT=${PL4YRS_DEBUGFS_ROOT:-/sys/kernel/debug/ieee80211}
WLAN0_SYS=${PL4YRS_WLAN0_SYS:-/sys/class/net/wlan0}
RESET_VALIDATE_SETTLE=${PL4YRS_RESET_VALIDATE_SETTLE:-5}
SCAN_TIMEOUT=${PL4YRS_SCAN_TIMEOUT:-12}

log() {
    echo "pl4yrs-wifi-reset: $*"
}

warn() {
    echo "pl4yrs-wifi-reset: WARNING: $*" >&2
}

error() {
    echo "pl4yrs-wifi-reset: ERROR: $*" >&2
}

wlan0_present() {
    [ -d "$WLAN0_SYS" ] && iw wlan0 info 2>/dev/null | grep -q '^[[:space:]]*type managed$'
}

wait_for_wlan0() {
    attempts=$((${1:-10} * 10))
    while [ "$attempts" -gt 0 ]; do
        wlan0_present && return 0
        sleep 0.1
        attempts=$((attempts - 1))
    done
    return 1
}

current_phy() {
    phy=$(iw wlan0 info 2>/dev/null | awk '/^[[:space:]]*wiphy[[:space:]]+/ { print "phy" $2; exit }')
    if [ -z "$phy" ] && [ -e "$WLAN0_SYS/phy80211" ]; then
        phy=$(basename "$(readlink -f "$WLAN0_SYS/phy80211")" 2>/dev/null || true)
    fi
    printf '%s\n' "${phy:-phy0}"
}

discover_sdio_devices() {
    for path in "$SDIO_DRIVER_DIR"/mmc*:*; do
        [ -e "$path" ] || continue
        basename "$path"
    done | sort -V
}

debugfs_reset() {
    phy=$1
    reset_file="$DEBUGFS_ROOT/$phy/reset"
    [ -w "$reset_file" ] || return 1
    log "triggering brcmfmac debugfs bus reset on $phy"
    printf '1\n' > "$reset_file" 2>/dev/null || return 1
    sleep 2
}

sdio_unbind_bind_reset() {
    devices=$1
    [ -n "$devices" ] || return 1

    log "resetting brcmfmac through SDIO unbind/rebind: $(printf '%s' "$devices" | tr '\n' ' ')"
    reverse=$(printf '%s\n' "$devices" | sort -rV)
    for dev in $reverse; do
        [ -e "$SDIO_DRIVER_DIR/$dev" ] || continue
        printf '%s' "$dev" > "$SDIO_DRIVER_DIR/unbind" 2>/dev/null || \
            warn "could not unbind $dev"
    done

    sleep 1

    rebound=0
    for dev in $devices; do
        if printf '%s' "$dev" > "$SDIO_DRIVER_DIR/bind" 2>/dev/null; then
            rebound=1
        else
            warn "could not bind $dev"
        fi
    done
    [ "$rebound" -eq 1 ] || return 1

    sleep 2
}

restore_radio_state() {
    regdom=$(cat /etc/pl4yrs/regdom 2>/dev/null || true)
    if [ -z "$regdom" ]; then
        regdom=$(sed -n 's/^country_code=//p' /etc/hostapd/pl4yrs.conf 2>/dev/null | head -1)
    fi
    [ -n "$regdom" ] && iw reg set "$regdom" 2>/dev/null || true
    rfkill unblock wifi 2>/dev/null || true
}

scan_probe() {
    wlan0_present || return 1
    ip link set wlan0 up 2>/dev/null || true
    for _ in $(seq 3); do
        if timeout "$SCAN_TIMEOUT" iw wlan0 scan >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}

validate_reset() {
    wait_for_wlan0 15 || return 1
    sleep "$RESET_VALIDATE_SETTLE"
    restore_radio_state
    scan_probe
}

# Stop the hotspot before taking the shared setup lock: the unit's stop script
# uses the same lock and systemctl would otherwise deadlock against this script.
systemctl stop pl4yrs-setup-ap.service >/dev/null 2>&1 || true

exec 9>"$LOCK"
if ! flock -w 5 9; then
    error "another wireless setup/reset operation is in progress"
    exit 1
fi

if [ "$DEBUGFS_ROOT" = /sys/kernel/debug/ieee80211 ] && \
   ! mountpoint -q /sys/kernel/debug 2>/dev/null; then
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null || true
fi

phy=$(current_phy)
sdio_devices=$(discover_sdio_devices)

if [ -d "$WLAN0_SYS" ]; then
    nmcli device set wlan0 managed no >/dev/null 2>&1 || true
    ip link set wlan0 down 2>/dev/null || true
fi

reset_ok=0
if debugfs_reset "$phy"; then
    if validate_reset; then
        log "debugfs reset restored a responsive wlan0"
        reset_ok=1
    else
        warn "debugfs reset did not restore a responsive wlan0"
    fi
else
    warn "debugfs reset unavailable or failed"
fi

if [ "$reset_ok" -ne 1 ]; then
    if sdio_unbind_bind_reset "$sdio_devices"; then
        if validate_reset; then
            log "SDIO unbind/rebind restored a responsive wlan0"
            reset_ok=1
        else
            warn "SDIO unbind/rebind did not restore a responsive wlan0"
        fi
    else
        warn "SDIO unbind/rebind unavailable or failed"
    fi
fi

if [ -d "$WLAN0_SYS" ]; then
    if nmcli device set wlan0 managed yes >/dev/null 2>&1; then
        log "restored NetworkManager management of wlan0"
    else
        warn "could not restore NetworkManager management of wlan0"
        reset_ok=0
    fi
fi

if [ "$reset_ok" -eq 1 ]; then
    exit 0
fi

error "wireless driver reset validation failed"
exit 1
