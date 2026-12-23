#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ ${1:-} != --container ]]; then
    exec docker run --rm --entrypoint /bin/bash -v "$root:/project:ro" -w /project ghcr.io/rugix/rugix-bakery:v0.9.6 /project/scripts/test-ap-setup.sh --container
fi

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox
mkdir -p "$sandbox/bin" "$sandbox/libexec" "$sandbox/state"
cp /bin/sleep "$sandbox/libexec/dnsmasq"

sed -e "s|HOSTAPD_PID=/run/pl4yrs-hostapd.pid|HOSTAPD_PID=$sandbox/state/hostapd.pid|" \
    -e "s|DNSMASQ_PID=/run/pl4yrs-dnsmasq.pid|DNSMASQ_PID=$sandbox/state/dnsmasq.pid|" \
    -e "s|HOSTAPD_CTRL=/run/hostapd|HOSTAPD_CTRL=$sandbox/state/hostapd-ctrl|" \
    -e "s|LOCK=/run/pl4yrs-ap-setup.lock|LOCK=$sandbox/state/lock|" \
    -e "s|HOSTAPD=hostapd|HOSTAPD=$sandbox/bin/hostapd|" \
    -e "s|HOSTAPD_CLI=hostapd_cli|HOSTAPD_CLI=$sandbox/bin/hostapd_cli|" \
    -e "s|DNSMASQ=/usr/sbin/dnsmasq|DNSMASQ=$sandbox/bin/dnsmasq|" \
    "$root/recipes/ap-fallback/files/pl4yrs-setup-ap.sh" > "$sandbox/setup-ap"
chmod +x "$sandbox/setup-ap"

cat > "$sandbox/bin/hostapd" <<'SH'
#!/bin/bash
echo hostapd >> "$sandbox/actions"
if [[ -f "$sandbox/fail-hostapd-launch" ]]; then exit 1; fi
pidfile=
while [[ $# -gt 0 ]]; do
    if [[ $1 = -P ]]; then pidfile=$2; shift 2; else shift; fi
done
[[ -n $pidfile ]] && echo $$ > "$pidfile"
exit 0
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

cat > "$sandbox/bin/dnsmasq" <<'SH'
#!/bin/bash
echo dnsmasq >> "$sandbox/actions"
if [[ -f "$sandbox/fail-dnsmasq-launch" ]]; then exit 1; fi
if [[ -f "$sandbox/dnsmasq-exits" ]]; then exit 0; fi
pidfile=
for arg in "$@"; do
    case "$arg" in --pid-file=*) pidfile=${arg#--pid-file=} ;; esac
done
"$sandbox/libexec/dnsmasq" 1000 &
pid=$!
[[ -n $pidfile ]] && echo "$pid" > "$pidfile"
exit 0
SH

cat > "$sandbox/bin/nmcli" <<'SH'
#!/bin/bash
case "$*" in
'-t -f GENERAL.NM-MANAGED device show wlan0') printf 'GENERAL.NM-MANAGED:no\n' ;;
'-t -f GENERAL.STATE device show wlan0') printf 'GENERAL.STATE:30 (disconnected)\n' ;;
'device disconnect wlan0') echo nm-disconnect >> "$sandbox/actions" ;;
'device set wlan0 managed no') echo nm-unmanaged >> "$sandbox/actions" ;;
'device set wlan0 managed yes') echo nm-managed >> "$sandbox/actions" ;;
*) exit 2 ;;
esac
SH

cat > "$sandbox/bin/ip" <<'SH'
#!/bin/bash
echo "ip-$*" >> "$sandbox/actions"
SH

cat > "$sandbox/bin/ethtool" <<'SH'
#!/bin/bash
printf 'Permanent address: aa:bb:cc:dd:ee:ff\n'
SH

printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/rfkill"
printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/sleep"
chmod +x "$sandbox/bin/"*
export PATH="$sandbox/bin:$PATH"

reset_case() {
    rm -rf "$sandbox/state"
    mkdir -p "$sandbox/state"
    rm -f "$sandbox/fail-hostapd-launch" \
        "$sandbox/fail-dnsmasq-launch" "$sandbox/dnsmasq-exits"
    echo yes > "$sandbox/ap-enabled"
    : > "$sandbox/actions"
}

run_setup() {
    AP_ENABLE_TIMEOUT=1 AP_TEARDOWN_SETTLE=0 bash "$sandbox/setup-ap" "$1" \
        >"$sandbox/out" 2>"$sandbox/err"
}

assert() {
    if ! eval "$1"; then
        echo "ASSERTION FAILED: $1" >&2
        echo "stdout:" >&2; cat "$sandbox/out" >&2 || true
        echo "stderr:" >&2; cat "$sandbox/err" >&2 || true
        echo "actions:" >&2; cat "$sandbox/actions" >&2 || true
        exit 1
    fi
}

# A successful start launches hostapd first, validates AP state, then dnsmasq.
reset_case
run_setup start
assert '[[ $(cat "$sandbox/actions") == *hostapd*dnsmasq* ]]'
assert '[[ -s "$sandbox/state/hostapd.pid" && -s "$sandbox/state/dnsmasq.pid" ]]'
assert '[[ $(cat "$sandbox/out") == *"provisioning hotspot enabled"* ]]'
dnsmasq_pid=$(cat "$sandbox/state/dnsmasq.pid")
assert '[[ ! -e "/proc/$dnsmasq_pid/fd/9" ]]'

# hostapd must reach ENABLED; otherwise startup fails before dnsmasq starts.
reset_case
echo no > "$sandbox/ap-enabled"
if run_setup start; then
    echo 'setup unexpectedly succeeded without AP ENABLED' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"did not reach ENABLED"* ]]'
assert '[[ $(cat "$sandbox/actions") != *dnsmasq* ]]'
assert '[[ ! -e "$sandbox/state/dnsmasq.pid" ]]'

# A hostapd launch failure is a startup failure.
reset_case
touch "$sandbox/fail-hostapd-launch"
if run_setup start; then
    echo 'setup unexpectedly succeeded after hostapd launch failure' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"hostapd failed to launch"* ]]'

# dnsmasq launch failure after a valid AP is also a startup failure.
reset_case
touch "$sandbox/fail-dnsmasq-launch"
if run_setup start; then
    echo 'setup unexpectedly succeeded after dnsmasq launch failure' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"dnsmasq failed to start"* ]]'
assert '[[ ! -e "$sandbox/state/hostapd.pid" ]]'

# dnsmasq exiting immediately after a successful parent return is detected.
reset_case
touch "$sandbox/dnsmasq-exits"
if run_setup start; then
    echo 'setup unexpectedly succeeded when dnsmasq did not remain running' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"dnsmasq did not remain running"* ]]'

# Successful stop removes daemon pid files and restores NetworkManager ownership.
reset_case
run_setup start
run_setup stop
assert '[[ ! -e "$sandbox/state/hostapd.pid" && ! -e "$sandbox/state/dnsmasq.pid" ]]'
assert '[[ $(cat "$sandbox/actions") == *nm-managed* ]]'

printf 'AP setup regression tests passed\n'
