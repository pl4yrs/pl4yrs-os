#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ ${1:-} != --container ]]; then
    exec docker run --rm --entrypoint /bin/bash -v "$root:/project:ro" -w /project ghcr.io/rugix/rugix-bakery:v0.9.6 /project/scripts/test-wifi-reset.sh --container
fi

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export sandbox
mkdir -p "$sandbox/bin" "$sandbox/sysfs/driver" "$sandbox/debugfs/phy0" "$sandbox/net/wlan0"

cat > "$sandbox/bin/iw" <<'SH'
#!/bin/bash
case "$*" in
'wlan0 info')
    [[ $(cat "$sandbox/interface-present") = yes ]] || exit 1
    printf '\twiphy 0\n\ttype managed\n' ;;
'wlan0 scan')
    [[ $(cat "$sandbox/scan-ok") = yes ]] ;;
'reg set '*)
    exit 0 ;;
*) exit 2 ;;
esac
SH

cat > "$sandbox/bin/nmcli" <<'SH'
#!/bin/bash
if [[ -f "$sandbox/fail-nm" ]]; then exit 1; fi
echo nm-managed >> "$sandbox/actions"
SH

cat > "$sandbox/bin/systemctl" <<'SH'
#!/bin/bash
echo "systemctl-$*" >> "$sandbox/actions"
SH

cat > "$sandbox/bin/ip" <<'SH'
#!/bin/bash
echo "ip-$*" >> "$sandbox/actions"
SH

printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/rfkill"
printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/sleep"
chmod +x "$sandbox/bin/"*
export PATH="$sandbox/bin:$PATH"

reset_case() {
    echo yes > "$sandbox/interface-present"
    echo yes > "$sandbox/scan-ok"
    rm -f "$sandbox/fail-nm"
    : > "$sandbox/actions"
    : > "$sandbox/sysfs/driver/bind"
    : > "$sandbox/sysfs/driver/unbind"
    mkdir -p "$sandbox/sysfs/driver/mmc1:0001:1" "$sandbox/sysfs/driver/mmc1:0001:2"
}

run_reset() {
    env \
        PL4YRS_WIFI_RESET_LOCK="$sandbox/lock" \
        PL4YRS_SDIO_DRIVER_DIR="$sandbox/sysfs/driver" \
        PL4YRS_DEBUGFS_ROOT="$sandbox/debugfs" \
        PL4YRS_WLAN0_SYS="$sandbox/net/wlan0" \
        bash "$root/recipes/ap-fallback/files/pl4yrs-wifi-reset.sh" \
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

# debugfs reset is preferred when it validates successfully.
reset_case
: > "$sandbox/debugfs/phy0/reset"
run_reset
assert '[[ $(cat "$sandbox/debugfs/phy0/reset") = 1 ]]'
assert '[[ ! -s "$sandbox/sysfs/driver/bind" && ! -s "$sandbox/sysfs/driver/unbind" ]]'
assert '[[ $(cat "$sandbox/actions") == *nm-managed* ]]'

# Without debugfs support the SDIO unbind/rebind fallback is used.
reset_case
rm -f "$sandbox/debugfs/phy0/reset"
run_reset
assert '[[ -s "$sandbox/sysfs/driver/bind" && -s "$sandbox/sysfs/driver/unbind" ]]'
assert '[[ $(cat "$sandbox/out") == *"SDIO unbind/rebind restored a responsive wlan0"* ]]'

# A reset that cannot pass the scan probe fails validation.
reset_case
rm -f "$sandbox/debugfs/phy0/reset"
echo no > "$sandbox/scan-ok"
if run_reset; then
    echo 'reset unexpectedly succeeded' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"wireless driver reset validation failed"* ]]'

# NetworkManager must be restored before the reset is considered successful.
reset_case
touch "$sandbox/fail-nm"
if run_reset; then
    echo 'reset unexpectedly succeeded despite NetworkManager failure' >&2
    exit 1
fi
assert '[[ $(cat "$sandbox/err") == *"could not restore NetworkManager management of wlan0"* ]]'

printf 'Wi-Fi reset regression tests passed\n'
