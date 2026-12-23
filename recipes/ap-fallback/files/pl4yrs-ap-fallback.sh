#!/bin/bash
# Spawn the provisioning hotspot when the device has no network connectivity.
# Intended to be run periodically by pl4yrs-ap-fallbackd.
#
# Adaptive delay: without any saved Wi-Fi profile the AP fires after
# UNPROVISIONED_DELAY; once a profile exists, PROVISIONED_DELAY applies so a
# transient outage doesn't flap the hotspot. "Offline since" is tracked in
# /run and defaults to boot time, so a fresh device gets the AP quickly.
set -u

NMCLI=/usr/bin/nmcli
SETUP_UNIT=pl4yrs-setup-ap.service
RESET_HELPER=/usr/local/sbin/pl4yrs-wifi-reset.sh
STATE_DIR=/run/pl4yrs-ap-fallback
LAST_ONLINE="$STATE_DIR/last-online"
HOTSPOT_SINCE="$STATE_DIR/hotspot-since"
RECONNECT_UNTIL="$STATE_DIR/reconnect-until"
OFFLINE_ACTIVE="$STATE_DIR/offline-active"
BASELINES_INITIALIZED="$STATE_DIR/baselines-initialized"
BRCMF_BASELINE="$STATE_DIR/brcmf-baseline"
ASSOC_BASELINE="$STATE_DIR/assoc-baseline"
FAULT_CURSOR="$STATE_DIR/fault-cursor"
BRCMF_TOTAL="$STATE_DIR/brcmf-total"
ASSOC_TOTAL="$STATE_DIR/assoc-total"
RECOVERY_ACTIVE="$STATE_DIR/driver-recovery-active"
RECOVERY_UNTIL="$STATE_DIR/driver-recovery-until"
RECOVERY_NEXT="$STATE_DIR/driver-recovery-next"
RECOVERY_EXHAUSTED="$STATE_DIR/driver-recovery-exhausted"
RESET_ATTEMPTS="$STATE_DIR/driver-reset-attempts"
RESET_STATUS="$STATE_DIR/driver-reset-status"
RECOVERY_BRCMF_BASELINE="$STATE_DIR/recovery-brcmf-baseline"
RECOVERY_ASSOC_BASELINE="$STATE_DIR/recovery-assoc-baseline"
REBOOT_GUARD=/etc/pl4yrs/ap-fallback-recovery-reboot-count

DEFAULT_UNPROVISIONED_DELAY=30
DEFAULT_PROVISIONED_DELAY=180
DEFAULT_AP_RETRY_INTERVAL=300
DEFAULT_RECONNECT_WINDOW=60
DEFAULT_BOOT_GRACE=60
DEFAULT_DRIVER_RECOVERY_WINDOW=90
DEFAULT_DRIVER_RESET_COOLDOWN=30
DEFAULT_DRIVER_RESETS_BEFORE_REBOOT=3
DEFAULT_RECOVERY_REBOOT_ENABLED=1
DEFAULT_MAX_CONSECUTIVE_RECOVERY_REBOOTS=2
DEFAULT_ASSOC_DRIVER_FAILURE_THRESHOLD=5

UNPROVISIONED_DELAY=$DEFAULT_UNPROVISIONED_DELAY
PROVISIONED_DELAY=$DEFAULT_PROVISIONED_DELAY
AP_RETRY_INTERVAL=$DEFAULT_AP_RETRY_INTERVAL
RECONNECT_WINDOW=$DEFAULT_RECONNECT_WINDOW
BOOT_GRACE=$DEFAULT_BOOT_GRACE
DRIVER_RECOVERY_WINDOW=$DEFAULT_DRIVER_RECOVERY_WINDOW
DRIVER_RESET_COOLDOWN=$DEFAULT_DRIVER_RESET_COOLDOWN
DRIVER_RESETS_BEFORE_REBOOT=$DEFAULT_DRIVER_RESETS_BEFORE_REBOOT
RECOVERY_REBOOT_ENABLED=$DEFAULT_RECOVERY_REBOOT_ENABLED
MAX_CONSECUTIVE_RECOVERY_REBOOTS=$DEFAULT_MAX_CONSECUTIVE_RECOVERY_REBOOTS
ASSOC_DRIVER_FAILURE_THRESHOLD=$DEFAULT_ASSOC_DRIVER_FAILURE_THRESHOLD

log() {
    echo "pl4yrs-ap-fallback: $*"
}

warn() {
    echo "pl4yrs-ap-fallback: WARNING: $*" >&2
}

is_uint() {
    [[ $1 =~ ^(0|[1-9][0-9]{0,8})$ ]]
}

validate_tunable() {
    name=$1
    fallback=$2
    value=${!name}
    if ! is_uint "$value" || [ "$value" -eq 0 ]; then
        warn "invalid $name='$value'; using ${fallback}s"
        printf -v "$name" '%s' "$fallback"
    fi
}

validate_bool() {
    name=$1
    fallback=$2
    value=${!name}
    case "$value" in
    0|1) return 0 ;;
    esac
    warn "invalid $name='$value'; using $fallback"
    printf -v "$name" '%s' "$fallback"
}

[ -f /etc/pl4yrs/ap-fallback.conf ] && . /etc/pl4yrs/ap-fallback.conf
validate_tunable UNPROVISIONED_DELAY "$DEFAULT_UNPROVISIONED_DELAY"
validate_tunable PROVISIONED_DELAY "$DEFAULT_PROVISIONED_DELAY"
validate_tunable AP_RETRY_INTERVAL "$DEFAULT_AP_RETRY_INTERVAL"
validate_tunable RECONNECT_WINDOW "$DEFAULT_RECONNECT_WINDOW"
validate_tunable BOOT_GRACE "$DEFAULT_BOOT_GRACE"
validate_tunable DRIVER_RECOVERY_WINDOW "$DEFAULT_DRIVER_RECOVERY_WINDOW"
validate_tunable DRIVER_RESET_COOLDOWN "$DEFAULT_DRIVER_RESET_COOLDOWN"
validate_tunable DRIVER_RESETS_BEFORE_REBOOT "$DEFAULT_DRIVER_RESETS_BEFORE_REBOOT"
validate_bool RECOVERY_REBOOT_ENABLED "$DEFAULT_RECOVERY_REBOOT_ENABLED"
validate_tunable MAX_CONSECUTIVE_RECOVERY_REBOOTS "$DEFAULT_MAX_CONSECUTIVE_RECOVERY_REBOOTS"
validate_tunable ASSOC_DRIVER_FAILURE_THRESHOLD "$DEFAULT_ASSOC_DRIVER_FAILURE_THRESHOLD"

rfkill unblock wifi 2>/dev/null || true
mkdir -p "$STATE_DIR"

monotonic_now() {
    cut -d. -f1 /proc/uptime
}

read_uint_file() {
    path=$1
    [ -f "$path" ] || return 1
    value=$(cat "$path" 2>/dev/null) || return 1
    is_uint "$value" || return 1
    printf '%s\n' "$value"
}

read_count_file() {
    read_uint_file "$1" 2>/dev/null || printf '0\n'
}

# Online if any ethernet or wifi device is connected.
online() {
    $NMCLI -t -f DEVICE,TYPE,STATE device status 2>/dev/null |
        awk -F: '($2 == "ethernet" || $2 == "wifi") && $3 == "connected" { found=1 } END { exit !found }'
}

wifi_provisioned() {
    printf '%s\n' "$profile_types" | grep -qx 802-11-wireless
}

hotspot_active() {
    systemctl is-active --quiet "$SETUP_UNIT"
}

hotspot_ap_enabled() {
    timeout 3 hostapd_cli -p /run/hostapd -i wlan0 status 2>/dev/null | grep -q '^state=ENABLED$'
}

wlan0_managed() {
    [ "$($NMCLI -t -f GENERAL.NM-MANAGED device show wlan0 2>/dev/null)" = "GENERAL.NM-MANAGED:yes" ]
}

start_hotspot() {
    reason=$1
    log "$reason; starting provisioning hotspot"
    if systemctl start "$SETUP_UNIT"; then
        monotonic_now > "$HOTSPOT_SINCE"
        rm -f "$RECONNECT_UNTIL"
        return 0
    fi
    warn "failed to start $SETUP_UNIT"
    return 1
}

stop_hotspot() {
    if systemctl stop "$SETUP_UNIT"; then
        rm -f "$HOTSPOT_SINCE"
        return 0
    fi
    warn "failed to stop $SETUP_UNIT"
    return 1
}

scan_fault_journal() {
    entries=$(journalctl -q -b --no-pager -o cat --cursor-file="$FAULT_CURSOR" 2>/dev/null || true)

    br_before=$(read_count_file "$BRCMF_TOTAL")
    br_new=$(printf '%s\n' "$entries" | grep brcmf | grep -c -- '-110' 2>/dev/null || true)
    echo $((br_before + br_new)) > "$BRCMF_TOTAL"

    assoc_before=$(read_count_file "$ASSOC_TOTAL")
    assoc_new=$(printf '%s\n' "$entries" | grep -c 'Association request to the driver failed' 2>/dev/null || true)
    echo $((assoc_before + assoc_new)) > "$ASSOC_TOTAL"
}

brcmf_timeout_count() {
    read_count_file "$BRCMF_TOTAL"
}

assoc_failure_count() {
    read_count_file "$ASSOC_TOTAL"
}

store_fault_baselines() {
    scan_fault_journal
    brcmf_timeout_count > "$BRCMF_BASELINE"
    assoc_failure_count > "$ASSOC_BASELINE"
    touch "$BASELINES_INITIALIZED"
}

ensure_fault_baselines() {
    if [ ! -f "$BRCMF_BASELINE" ]; then
        echo 0 > "$BRCMF_BASELINE"
    fi
    if [ ! -f "$ASSOC_BASELINE" ]; then
        echo 0 > "$ASSOC_BASELINE"
    fi
    touch "$BASELINES_INITIALIZED"
}

clear_driver_recovery() {
    rm -f "$RECOVERY_ACTIVE" "$RECOVERY_UNTIL" "$RECOVERY_NEXT" \
        "$RESET_ATTEMPTS" "$RESET_STATUS" "$RECOVERY_BRCMF_BASELINE" \
        "$RECOVERY_ASSOC_BASELINE"
}

clear_connectivity_recovery_state() {
    clear_driver_recovery
    rm -f "$RECOVERY_EXHAUSTED"
    if [ -f "$REBOOT_GUARD" ]; then
        count=$(read_count_file "$REBOOT_GUARD")
        if [ "$count" != 0 ]; then
            rm -f "$REBOOT_GUARD"
        fi
    fi
}

suppress_recovery() {
    reason=$1
    warn "$reason; automatic wireless recovery is suppressed for this boot"
    touch "$RECOVERY_EXHAUSTED"
    clear_driver_recovery
}

trigger_recovery_reboot() {
    attempts=$(read_count_file "$RESET_ATTEMPTS")
    if [ "$RECOVERY_REBOOT_ENABLED" != 1 ]; then
        suppress_recovery "driver recovery failed after $attempts attempts and rebooting is disabled"
        return 1
    fi

    previous=$(read_count_file "$REBOOT_GUARD")
    if [ "$previous" -ge "$MAX_CONSECUTIVE_RECOVERY_REBOOTS" ]; then
        suppress_recovery "driver recovery failed after $attempts attempts and $previous consecutive recovery reboots did not restore connectivity"
        return 1
    fi

    current=$((previous + 1))
    echo "$current" > "$REBOOT_GUARD"
    log "driver recovery exhausted after $attempts attempts; rebooting (recovery reboot $current/$MAX_CONSECUTIVE_RECOVERY_REBOOTS)"
    if ! systemctl reboot; then
        warn "systemctl reboot failed"
    fi
    suppress_recovery "reboot requested"
    return 0
}

perform_driver_reset() {
    reason=$1
    attempts=$(read_count_file "$RESET_ATTEMPTS")
    attempts=$((attempts + 1))
    echo "$attempts" > "$RESET_ATTEMPTS"

    log "local wireless driver fault detected ($reason); driver reset attempt $attempts/$DRIVER_RESETS_BEFORE_REBOOT"
    if hotspot_active; then
        stop_hotspot || true
    fi
    rm -f "$HOTSPOT_SINCE" "$RECONNECT_UNTIL"

    if "$RESET_HELPER"; then
        echo ok > "$RESET_STATUS"
        log "wireless driver reset validation passed; allowing NetworkManager ${DRIVER_RECOVERY_WINDOW}s to reconnect"
    else
        echo failed > "$RESET_STATUS"
        warn "wireless driver reset validation failed; allowing NetworkManager ${DRIVER_RECOVERY_WINDOW}s before escalation"
    fi

    scan_fault_journal
    brcmf_timeout_count > "$RECOVERY_BRCMF_BASELINE"
    assoc_failure_count > "$RECOVERY_ASSOC_BASELINE"
    now=$(monotonic_now)
    echo $((now + DRIVER_RECOVERY_WINDOW)) > "$RECOVERY_UNTIL"
    rm -f "$RECOVERY_NEXT"
    touch "$RECOVERY_ACTIVE"
}

local_driver_faults() {
    faults=""
    if hotspot_active && ! hotspot_ap_enabled; then
        faults="hotspot-active-but-ap-disabled"
    fi

    # Client-mode journal evidence only accumulates while wlan0 is outside
    # the hotspot. Skip these relatively expensive journal scans during the
    # long healthy-AP phases; AP health above is the authoritative check there.
    if hotspot_active; then
        printf '%s\n' "$faults"
        return 0
    fi

    ensure_fault_baselines
    scan_fault_journal
    br_count=$(brcmf_timeout_count)
    br_base=$(read_count_file "$BRCMF_BASELINE")
    if [ "$br_count" -gt "$br_base" ]; then
        faults="${faults:+$faults,}brcmfmac-timeout"
    fi

    assoc_count=$(assoc_failure_count)
    assoc_base=$(read_count_file "$ASSOC_BASELINE")
    assoc_delta=$((assoc_count - assoc_base))
    if [ "$assoc_delta" -ge "$ASSOC_DRIVER_FAILURE_THRESHOLD" ]; then
        faults="${faults:+$faults,}association-driver-failures:$assoc_delta"
    fi

    printf '%s\n' "$faults"
}

finish_recovery_window() {
    now=$(monotonic_now)
    rm -f "$RECOVERY_UNTIL"

    scan_fault_journal
    attempts=$(read_count_file "$RESET_ATTEMPTS")
    status=$(cat "$RESET_STATUS" 2>/dev/null || echo failed)
    br_count=$(brcmf_timeout_count)
    br_base=$(read_count_file "$RECOVERY_BRCMF_BASELINE")
    fresh_brcmf=$((br_count - br_base))
    assoc_count=$(assoc_failure_count)
    assoc_base=$(read_count_file "$RECOVERY_ASSOC_BASELINE")
    fresh_assoc=$((assoc_count - assoc_base))

    negative=0
    details=""
    if [ "$status" != ok ]; then
        negative=1
        details="reset-validation-failed"
    fi
    if [ "$fresh_brcmf" -gt 0 ]; then
        negative=1
        details="${details:+$details,}brcmfmac-timeouts:$fresh_brcmf"
    fi
    if [ "$fresh_assoc" -ge "$ASSOC_DRIVER_FAILURE_THRESHOLD" ]; then
        negative=1
        details="${details:+$details,}association-driver-failures:$fresh_assoc"
    fi

    if [ "$negative" -eq 0 ]; then
        log "wireless driver appears responsive after reset; connectivity is still offline, resuming normal AP fallback"
        store_fault_baselines
        clear_driver_recovery
        return 0
    fi

    warn "driver reset attempt $attempts/$DRIVER_RESETS_BEFORE_REBOOT did not restore a healthy driver (${details:-unknown})"
    if [ "$attempts" -ge "$DRIVER_RESETS_BEFORE_REBOOT" ]; then
        trigger_recovery_reboot || true
        return 0
    fi

    echo $((now + DRIVER_RESET_COOLDOWN)) > "$RECOVERY_NEXT"
    return 0
}

handle_driver_recovery() {
    now=$(monotonic_now)
    if recovery_until=$(read_uint_file "$RECOVERY_UNTIL"); then
        if [ "$now" -lt "$recovery_until" ]; then
            return 0
        fi
        finish_recovery_window
        return $?
    fi

    if recovery_next=$(read_uint_file "$RECOVERY_NEXT"); then
        if [ "$now" -lt "$recovery_next" ]; then
            return 0
        fi
        rm -f "$RECOVERY_NEXT"
        perform_driver_reset "previous driver reset did not restore wireless health"
        return 0
    fi

    warn "incomplete driver recovery state; restarting recovery"
    perform_driver_reset "incomplete driver recovery state"
    return 0
}

now=$(monotonic_now)
if ! hotspot_active && ! wlan0_managed; then
    if ! $NMCLI device set wlan0 managed yes; then
        warn "could not restore NetworkManager management of wlan0"
        exit 1
    fi
fi

# Online: reset the offline marker, recovery state, and tear the hotspot down.
if online; then
    echo "$now" > "$LAST_ONLINE"
    rm -f "$RECONNECT_UNTIL"
    if [ ! -f "$BASELINES_INITIALIZED" ] || [ -f "$OFFLINE_ACTIVE" ]; then
        store_fault_baselines
    fi
    rm -f "$OFFLINE_ACTIVE"
    clear_connectivity_recovery_state
    if hotspot_active; then
        log "connectivity detected; stopping provisioning hotspot"
        stop_hotspot || true
    else
        rm -f "$HOTSPOT_SINCE"
    fi
    exit 0
fi

touch "$OFFLINE_ACTIVE"
ensure_fault_baselines

# Driver recovery takes precedence over the normal hotspot retry state machine.
if [ ! -f "$RECOVERY_EXHAUSTED" ]; then
    if [ -f "$RECOVERY_ACTIVE" ]; then
        handle_driver_recovery
        exit $?
    fi

    faults=$(local_driver_faults)
    if [ -n "$faults" ]; then
        perform_driver_reset "$faults"
        exit 0
    fi
fi

if ! profile_types=$($NMCLI -t -f TYPE connection show); then
    warn "could not query saved connection types; leaving network state unchanged"
    exit 1
fi

# Hotspot already up.
if hotspot_active; then
    wifi_provisioned || exit 0

    if hotspot_since=$(read_uint_file "$HOTSPOT_SINCE"); then
        if [ "$hotspot_since" -gt "$now" ]; then
            warn "hotspot-since is in the future; resetting it"
            echo "$now" > "$HOTSPOT_SINCE"
            exit 0
        fi
    else
        warn "missing or invalid hotspot-since; starting the retry clock now"
        echo "$now" > "$HOTSPOT_SINCE"
        exit 0
    fi

    active_for=$((now - hotspot_since))
    [ "$active_for" -ge "$AP_RETRY_INTERVAL" ] || exit 0

    log "hotspot active for ${active_for}s; entering NetworkManager reconnect window for ${RECONNECT_WINDOW}s"
    if stop_hotspot; then
        now=$(monotonic_now)
        echo $((now + RECONNECT_WINDOW)) > "$RECONNECT_UNTIL"
    fi
    exit 0
fi

if reconnect_until=$(read_uint_file "$RECONNECT_UNTIL"); then
    if [ "$now" -lt "$reconnect_until" ]; then
        exit 0
    fi
    rm -f "$RECONNECT_UNTIL"
    if ! start_hotspot "reconnect window expired while offline"; then
        if [ ! -f "$RECOVERY_EXHAUSTED" ]; then
            perform_driver_reset "hotspot startup failed"
        fi
        exit 1
    fi
    exit 0
fi

if wifi_provisioned; then
    provisioned=yes
    delay=$PROVISIONED_DELAY
else
    provisioned=no
    delay=$UNPROVISIONED_DELAY
fi

if last_online=$(read_uint_file "$LAST_ONLINE"); then
    if [ "$last_online" -gt "$now" ]; then
        warn "last-online is in the future; resetting the offline clock"
        echo "$now" > "$LAST_ONLINE"
        offline_for=0
    else
        offline_for=$((now - last_online))
    fi
else
    # Never observed connectivity this boot: count from boot, but give the
    # network at least BOOT_GRACE seconds to come up first (slow DHCP).
    offline_for=$now
    [ "$offline_for" -ge "$BOOT_GRACE" ] || exit 0
fi

[ "$offline_for" -ge "$delay" ] || exit 0

if ! start_hotspot "offline for ${offline_for}s (provisioned=$provisioned delay=${delay}s)"; then
    if [ ! -f "$RECOVERY_EXHAUSTED" ]; then
        perform_driver_reset "hotspot startup failed"
    fi
    exit 1
fi
