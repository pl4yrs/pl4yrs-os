#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ ${1:-} != --container ]]; then
    exec docker run --rm --entrypoint /bin/bash -v "$root:/project:ro" -w /project ghcr.io/rugix/rugix-bakery:v0.9.6 /project/scripts/test-ap-fallback.sh --container
fi

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox
mkdir -p "$sandbox/bin" "$sandbox/state"

sed -e "s|NMCLI=/usr/bin/nmcli|NMCLI=$sandbox/bin/nmcli|" \
    -e "s|STATE_DIR=/run/pl4yrs-ap-fallback|STATE_DIR=$sandbox/state|" \
    -e "s|RESET_HELPER=/usr/local/sbin/pl4yrs-wifi-reset.sh|RESET_HELPER=$sandbox/bin/wifi-reset|" \
    -e "s|REBOOT_GUARD=/etc/pl4yrs/ap-fallback-recovery-reboot-count|REBOOT_GUARD=$sandbox/reboot-guard|" \
    -e "s|/etc/pl4yrs/ap-fallback.conf|$sandbox/config|g" \
    -e "s|cut -d. -f1 /proc/uptime|cat $sandbox/now|" \
    "$root/recipes/ap-fallback/files/pl4yrs-ap-fallback.sh" > "$sandbox/controller"

cat > "$sandbox/bin/nmcli" <<'SH'
#!/bin/bash
case "$*" in
'-t -f DEVICE,TYPE,STATE device status') cat "$sandbox/network" ;;
'-t -f TYPE connection show') cat "$sandbox/profiles" ;;
'-t -f GENERAL.NM-MANAGED device show wlan0') cat "$sandbox/managed" ;;
'device set wlan0 managed yes') echo set-managed >> "$sandbox/actions"; exit 0 ;;
*) exit 2 ;;
esac
SH

cat > "$sandbox/bin/systemctl" <<'SH'
#!/bin/bash
case "$1" in
is-active)
    [[ $(cat "$sandbox/active") = yes ]] ;;
start)
    echo start >> "$sandbox/actions"
    if [[ -f "$sandbox/fail-start" ]]; then exit 1; fi
    echo yes > "$sandbox/active" ;;
stop)
    echo stop >> "$sandbox/actions"
    if [[ -f "$sandbox/fail-stop" ]]; then exit 1; fi
    echo no > "$sandbox/active" ;;
reboot)
    echo reboot >> "$sandbox/actions" ;;
*) exit 2 ;;
esac
SH

cat > "$sandbox/bin/hostapd_cli" <<'SH'
#!/bin/bash
if [[ $(cat "$sandbox/ap-enabled") = yes ]]; then
    printf 'state=ENABLED\n'
else
    printf 'state=DISABLED\n'
    exit 1
fi
SH

cat > "$sandbox/bin/journalctl" <<'SH'
#!/bin/bash
echo scan >> "$sandbox/journal-actions"
cursor=
for arg in "$@"; do
    case "$arg" in --cursor-file=*) cursor=${arg#--cursor-file=} ;; esac
done
pos=0
if [[ -n $cursor && -f $cursor ]]; then
    pos=$(cat "$cursor" 2>/dev/null || echo 0)
    [[ $pos =~ ^[0-9]+$ ]] || pos=0
fi
lines=0
for logfile in "$sandbox/brcmf-log" "$sandbox/wpa-log"; do
    [[ -f $logfile ]] && lines=$((lines + $(wc -l < "$logfile")))
done
{
    cat "$sandbox/brcmf-log" 2>/dev/null || true
    cat "$sandbox/wpa-log" 2>/dev/null || true
} | tail -n +$((pos + 1))
[[ -n $cursor ]] && echo "$lines" > "$cursor"
exit 0
SH

cat > "$sandbox/bin/wifi-reset" <<'SH'
#!/bin/bash
echo reset >> "$sandbox/actions"
if [[ -f "$sandbox/reset-ok" ]]; then exit 0; fi
exit 1
SH

printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/rfkill"
chmod +x "$sandbox/bin/"*
export PATH="$sandbox/bin:$PATH"

reset_case() {
    rm -f "$sandbox/state/"* "$sandbox/fail-start" "$sandbox/fail-stop" \
        "$sandbox/reboot-guard" "$sandbox/brcmf-log" "$sandbox/wpa-log"
    echo no > "$sandbox/active"
    echo 'wlan0:wifi:disconnected' > "$sandbox/network"
    echo 802-11-wireless > "$sandbox/profiles"
    echo 'GENERAL.NM-MANAGED:yes' > "$sandbox/managed"
    echo yes > "$sandbox/ap-enabled"
    touch "$sandbox/reset-ok"
    : > "$sandbox/actions"
    : > "$sandbox/journal-actions"
    : > "$sandbox/config"
}
run_at() { echo "$1" > "$sandbox/now"; bash "$sandbox/controller"; }
count_actions() { grep -c "^$1$" "$sandbox/actions" 2>/dev/null || true; }
assert() {
    if ! eval "$1"; then
        echo "ASSERTION FAILED: $1" >&2
        echo "actions:" >&2
        cat "$sandbox/actions" >&2 || true
        echo "state:" >&2
        ls -la "$sandbox/state" >&2 || true
        exit 1
    fi
}

# Normal provisioned hotspot cycle: 180s delay, 300s AP interval, 60s reconnect.
reset_case
run_at 179
assert '[[ ! -s "$sandbox/actions" ]]'
run_at 180
assert '[[ $(cat "$sandbox/active") = yes ]]'
journal_scans_at_ap_start=$(wc -l < "$sandbox/journal-actions")
run_at 190
run_at 479
assert '[[ $(cat "$sandbox/active") = yes ]]'
assert '[[ $(wc -l < "$sandbox/journal-actions") -eq $journal_scans_at_ap_start ]]'
assert '[[ $(count_actions reset) -eq 0 ]]'
run_at 480
assert '[[ $(cat "$sandbox/active") = no ]]'
run_at 539
assert '[[ $(cat "$sandbox/active") = no ]]'
run_at 540
assert '[[ $(cat "$sandbox/active") = yes ]]'
echo 'eth0:ethernet:connected' > "$sandbox/network"
run_at 550
assert '[[ $(cat "$sandbox/active") = no && ! -f "$sandbox/state/reconnect-until" ]]'

# Unprovisioned devices keep a healthy hotspot continuously available.
reset_case
: > "$sandbox/profiles"
echo BOOT_GRACE=1 > "$sandbox/config"
run_at 29
assert '[[ $(cat "$sandbox/active") = no ]]'
run_at 30
assert '[[ $(cat "$sandbox/active") = yes ]]'
run_at 1000
assert '[[ $(cat "$sandbox/active") = yes ]]'
assert '[[ $(count_actions reset) -eq 0 ]]'

# Invalid and future state is repaired deterministically.
reset_case
echo 'PROVISIONED_DELAY=180' > "$sandbox/config"
echo invalid > "$sandbox/state/last-online"
run_at 180
assert '[[ $(cat "$sandbox/active") = yes ]]'
echo invalid > "$sandbox/state/hotspot-since"
run_at 200
assert '[[ $(cat "$sandbox/state/hotspot-since") = 200 ]]'
reset_case
run_at 10
assert '[[ $(cat "$sandbox/active") = no ]]'
echo 999999 > "$sandbox/state/last-online"
run_at 200
assert '[[ $(cat "$sandbox/state/last-online") = 200 ]]'
run_at 379
assert '[[ $(cat "$sandbox/active") = no ]]'
run_at 380
assert '[[ $(cat "$sandbox/active") = yes ]]'
run_at 680
echo 'wlan0:wifi:connected' > "$sandbox/network"
run_at 690
assert '[[ ! -f "$sandbox/state/reconnect-until" ]]'

# Hotspot start failure propagates and immediately arms driver recovery.
reset_case
touch "$sandbox/fail-start"
if run_at 180; then exit 1; fi
assert '[[ ! -f "$sandbox/state/hotspot-since" ]]'
assert '[[ -f "$sandbox/state/driver-recovery-active" ]]'
assert '[[ $(cat "$sandbox/state/driver-reset-attempts") = 1 ]]'
assert '[[ $(count_actions reset) -eq 1 ]]'

# A stop failure does not open a reconnect window; a later successful stop does.
reset_case
run_at 180
touch "$sandbox/fail-stop"
run_at 480
assert '[[ $(cat "$sandbox/active") = yes && ! -f "$sandbox/state/reconnect-until" ]]'
rm "$sandbox/fail-stop"
run_at 490
assert '[[ $(cat "$sandbox/active") = no ]]'

# Defensive managed-state restoration is conditional.
reset_case
echo 'GENERAL.NM-MANAGED:no' > "$sandbox/managed"
run_at 10
assert '[[ $(cat "$sandbox/actions") = set-managed ]]'

# An unhealthy AP triggers one expedited reset; successful validation without
# fresh negative evidence resolves the driver episode without rebooting.
reset_case
run_at 180
echo no > "$sandbox/ap-enabled"
run_at 190
assert '[[ $(count_actions reset) -eq 1 ]]'
assert '[[ -f "$sandbox/state/driver-recovery-active" ]]'
assert '[[ $(cat "$sandbox/state/driver-recovery-until") = 280 ]]'
run_at 200
assert '[[ $(count_actions reset) -eq 1 ]]'
run_at 280
assert '[[ ! -f "$sandbox/state/driver-recovery-active" ]]'
assert '[[ ! -f "$sandbox/state/driver-reset-attempts" ]]'
assert '[[ $(count_actions reboot) -eq 0 ]]'

# New brcmfmac timeout evidence arms recovery even before the hotspot exists.
reset_case
printf 'ieee80211 phy0: brcmf_cfg80211_stop_ap: BRCMF_C_UP error -110\n' > "$sandbox/brcmf-log"
run_at 10
assert '[[ $(count_actions reset) -eq 1 ]]'

# Association-command failures must cross the configured threshold.
reset_case
for _ in $(seq 4); do
    printf 'wlan0: Association request to the driver failed\n' >> "$sandbox/wpa-log"
done
run_at 10
assert '[[ $(count_actions reset) -eq 0 ]]'
run_at 15
assert '[[ $(count_actions reset) -eq 0 ]]'
printf 'wlan0: Association request to the driver failed\n' >> "$sandbox/wpa-log"
run_at 20
assert '[[ $(count_actions reset) -eq 1 ]]'

# Three failed reset attempts trigger exactly one reboot decision and write the guard.
reset_case
touch "$sandbox/fail-start"
rm "$sandbox/reset-ok"
cat > "$sandbox/config" <<'EOF'
DRIVER_RECOVERY_WINDOW=10
DRIVER_RESET_COOLDOWN=5
DRIVER_RESETS_BEFORE_REBOOT=3
EOF
if run_at 180; then exit 1; fi
assert '[[ $(count_actions reset) -eq 1 ]]'
run_at 190
assert '[[ $(count_actions reset) -eq 1 ]]'
run_at 195
assert '[[ $(count_actions reset) -eq 2 ]]'
run_at 205
assert '[[ $(count_actions reset) -eq 2 ]]'
run_at 210
assert '[[ $(count_actions reset) -eq 3 ]]'
run_at 219
assert '[[ $(count_actions reboot) -eq 0 ]]'
run_at 220
assert '[[ $(count_actions reboot) -eq 1 ]]'
assert '[[ $(cat "$sandbox/reboot-guard") = 1 ]]'

# Connectivity clears per-boot recovery state and the persistent reboot guard.
echo 'wlan0:wifi:connected' > "$sandbox/network"
run_at 230
assert '[[ ! -e "$sandbox/reboot-guard" ]]'
assert '[[ ! -f "$sandbox/state/driver-recovery-exhausted" ]]'

# Reboot can be explicitly disabled; recovery is then suppressed for the episode.
reset_case
touch "$sandbox/fail-start"
rm "$sandbox/reset-ok"
cat > "$sandbox/config" <<'EOF'
DRIVER_RECOVERY_WINDOW=10
DRIVER_RESET_COOLDOWN=5
DRIVER_RESETS_BEFORE_REBOOT=3
RECOVERY_REBOOT_ENABLED=0
EOF
if run_at 180; then exit 1; fi
run_at 190
run_at 195
run_at 205
run_at 210
run_at 220
assert '[[ $(count_actions reboot) -eq 0 ]]'
assert '[[ -f "$sandbox/state/driver-recovery-exhausted" ]]'

# Two prior consecutive recovery reboots suppress a third automatic reboot.
reset_case
touch "$sandbox/fail-start"
rm "$sandbox/reset-ok"
echo 2 > "$sandbox/reboot-guard"
cat > "$sandbox/config" <<'EOF'
DRIVER_RECOVERY_WINDOW=10
DRIVER_RESET_COOLDOWN=5
DRIVER_RESETS_BEFORE_REBOOT=3
EOF
if run_at 180; then exit 1; fi
run_at 190
run_at 195
run_at 205
run_at 210
run_at 220
assert '[[ $(count_actions reboot) -eq 0 ]]'
assert '[[ -f "$sandbox/state/driver-recovery-exhausted" ]]'
assert '[[ $(cat "$sandbox/reboot-guard") = 2 ]]'

# The daemon rereads CHECK_INTERVAL and falls back safely for invalid values.
printf '#!/bin/sh\nexit 0\n' > "$sandbox/check"
chmod 0755 "$sandbox/check"
cat > "$sandbox/bin/sleep" <<'SH'
#!/bin/bash
echo "$1" >> "$sandbox/sleeps"
/bin/sleep 2
SH
chmod 0755 "$sandbox/bin/sleep"
sed -e "s|/etc/pl4yrs/ap-fallback.conf|$sandbox/config|g" \
    -e "s|/usr/local/sbin/pl4yrs-ap-fallback.sh|$sandbox/check|g" \
    "$root/recipes/ap-fallback/files/pl4yrs-ap-fallbackd.sh" > "$sandbox/daemon"
echo CHECK_INTERVAL=42 > "$sandbox/config"
if timeout 1 bash "$sandbox/daemon" >/dev/null 2>&1; then exit 1; else rc=$?; fi
[[ $rc -eq 124 && $(cat "$sandbox/sleeps") = 42 ]]
echo 'CHECK_INTERVAL=invalid' > "$sandbox/config"
: > "$sandbox/sleeps"
if timeout 1 bash "$sandbox/daemon" >/dev/null 2>&1; then exit 1; else rc=$?; fi
[[ $rc -eq 124 && $(cat "$sandbox/sleeps") = 10 ]]

for script in "$root"/recipes/ap-fallback/files/*.sh; do bash -n "$script"; done
install -m 0755 "$root"/recipes/ap-fallback/files/*.sh /usr/local/sbin/
systemd-analyze verify "$root/recipes/ap-fallback/files/pl4yrs-ap-fallback.service" "$root/recipes/ap-fallback/files/pl4yrs-setup-ap.service"
[[ $(cat "$root/recipes/ap-fallback/files/91-pl4yrs-autoconnect-retries.conf") = $'[main]\nautoconnect-retries-default=0' ]]
bash "$root/scripts/test-ap-setup.sh" --container
bash "$root/scripts/test-wifi-reset.sh" --container
printf 'AP fallback regression tests passed\n'
