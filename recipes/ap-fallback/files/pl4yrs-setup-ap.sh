#!/bin/bash
# Start/stop the provisioning hotspot (hostapd + dnsmasq on wlan0 @ 10.42.0.1).
set -u

HOSTAPD_PID=/run/pl4yrs-hostapd.pid
DNSMASQ_PID=/run/pl4yrs-dnsmasq.pid
HOSTAPD_CTRL=/run/hostapd
LOCK=/run/pl4yrs-ap-setup.lock
HOSTAPD=hostapd
HOSTAPD_CLI=hostapd_cli
DNSMASQ=/usr/sbin/dnsmasq
AP_ENABLE_TIMEOUT=${AP_ENABLE_TIMEOUT:-10}
AP_TEARDOWN_SETTLE=${AP_TEARDOWN_SETTLE:-1}

log() {
    echo "pl4yrs-setup-ap: $*"
}

warn() {
    echo "pl4yrs-setup-ap: WARNING: $*" >&2
}

error() {
    echo "pl4yrs-setup-ap: ERROR: $*" >&2
}

acquire_lock() {
    exec 9>"$LOCK"
    if ! flock -w 5 9; then
        error "another hotspot setup/teardown operation is in progress"
        exit 1
    fi
}

release_lock() {
    flock -u 9 2>/dev/null || true
}

pid_matches() {
    pid=$1
    comm=$2
    [ -n "$pid" ] && [ -d "/proc/$pid" ] && [ "$(cat "/proc/$pid/comm" 2>/dev/null)" = "$comm" ]
}

terminate_pidfile() {
    pidfile=$1
    comm=$2
    pid=""
    if [ -f "$pidfile" ]; then
        pid=$(cat "$pidfile" 2>/dev/null || true)
    fi

    if pid_matches "$pid" "$comm"; then
        kill "$pid" 2>/dev/null || true
    else
        pkill -x "$comm" 2>/dev/null || true
        pid=""
    fi

    if [ -n "$pid" ]; then
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50; do
            pid_matches "$pid" "$comm" || break
            sleep 0.1
        done
        if pid_matches "$pid" "$comm"; then
            warn "$comm did not exit cleanly; sending SIGKILL"
            kill -9 "$pid" 2>/dev/null || true
        fi
    fi
    rm -f "$pidfile"
}

ap_enabled() {
    timeout 3 "${HOSTAPD_CLI}" -p "$HOSTAPD_CTRL" -i wlan0 status 2>/dev/null | grep -q '^state=ENABLED$'
}

wait_for_ap_enabled() {
    attempts=$((AP_ENABLE_TIMEOUT * 10))
    while [ "$attempts" -gt 0 ]; do
        if ap_enabled; then
            return 0
        fi
        sleep 0.1
        attempts=$((attempts - 1))
    done
    return 1
}

wait_for_nm_quiet() {
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        state=$(nmcli -t -f GENERAL.STATE device show wlan0 2>/dev/null | cut -d: -f2-)
        case "$state" in
        *disconnected*|*unavailable*|*unmanaged*) return 0 ;;
        esac
        sleep 0.1
    done
    return 0
}

cleanup_processes() {
    terminate_pidfile "$DNSMASQ_PID" dnsmasq
    terminate_pidfile "$HOSTAPD_PID" hostapd
    rm -f "$HOSTAPD_CTRL/wlan0" 2>/dev/null || true
}

start() {
    acquire_lock
    trap release_lock EXIT

    rfkill unblock wifi 2>/dev/null || true

    managed=$(nmcli -t -f GENERAL.NM-MANAGED device show wlan0 2>/dev/null | cut -d: -f2-)
    if [ "$managed" = yes ]; then
        nmcli device disconnect wlan0 2>/dev/null || true
        wait_for_nm_quiet
    fi
    if ! nmcli device set wlan0 managed no 2>/dev/null; then
        warn "could not mark wlan0 unmanaged"
    fi

    # NM may leave a scan-randomized MAC behind; restore the permanent one or
    # hostapd advertises a BSSID that doesn't match the driver state.
    ip link set wlan0 down 2>/dev/null || true
    perm=$(ethtool -P wlan0 2>/dev/null | awk '{print $3}')
    [ -n "$perm" ] && ip link set wlan0 address "$perm" 2>/dev/null || true
    ip addr flush dev wlan0 2>/dev/null || true
    if ! ip addr add 10.42.0.1/24 dev wlan0; then
        error "could not configure hotspot address"
        exit 1
    fi
    ip link set wlan0 up || {
        error "could not bring wlan0 up"
        exit 1
    }

    mkdir -p "$HOSTAPD_CTRL"
    chmod 0750 "$HOSTAPD_CTRL" 2>/dev/null || true
    rm -f "$HOSTAPD_PID" "$HOSTAPD_CTRL/wlan0" 2>/dev/null || true

    if ! "$HOSTAPD" -B -P "$HOSTAPD_PID" /etc/hostapd/pl4yrs.conf 9>&-; then
        error "hostapd failed to launch"
        cleanup_processes
        exit 1
    fi

    if ! wait_for_ap_enabled; then
        error "hostapd did not reach ENABLED state within ${AP_ENABLE_TIMEOUT}s"
        cleanup_processes
        ip addr flush dev wlan0 2>/dev/null || true
        exit 1
    fi

    rm -f "$DNSMASQ_PID"
    if ! "$DNSMASQ" --interface=wlan0 --bind-interfaces \
        --dhcp-range=10.42.0.10,10.42.0.254,1h \
        --pid-file="$DNSMASQ_PID" 9>&-; then
        error "dnsmasq failed to start"
        cleanup_processes
        ip addr flush dev wlan0 2>/dev/null || true
        exit 1
    fi

    dnsmasq_running=0
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if [ -s "$DNSMASQ_PID" ] && pid_matches "$(cat "$DNSMASQ_PID" 2>/dev/null)" dnsmasq; then
            dnsmasq_running=1
            break
        fi
        sleep 0.1
    done
    if [ "$dnsmasq_running" -ne 1 ]; then
        error "dnsmasq did not remain running"
        cleanup_processes
        ip addr flush dev wlan0 2>/dev/null || true
        exit 1
    fi

    log "provisioning hotspot enabled"
    exit 0
}

stop() {
    acquire_lock
    trap release_lock EXIT

    cleanup_processes
    ip addr flush dev wlan0 2>/dev/null || true
    ip link set wlan0 down 2>/dev/null || true
    sleep "$AP_TEARDOWN_SETTLE"

    restored=0
    for attempt in 1 2 3 4 5; do
        if nmcli device set wlan0 managed yes 2>/dev/null; then
            restored=1
            break
        fi
        sleep 0.2
    done
    if [ "$restored" -ne 1 ]; then
        error "could not restore NetworkManager management of wlan0"
        exit 1
    fi
    exit 0
}

cleanup() {
    acquire_lock
    trap release_lock EXIT
    cleanup_processes
    ip addr flush dev wlan0 2>/dev/null || true
    exit 0
}

case "${1:-start}" in
start) start ;;
stop) stop ;;
cleanup) cleanup ;;
*) error "usage: $0 [start|stop|cleanup]"; exit 2 ;;
esac
