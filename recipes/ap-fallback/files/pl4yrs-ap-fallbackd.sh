#!/bin/bash
set -u

CONFIG=/etc/pl4yrs/ap-fallback.conf
DEFAULT_CHECK_INTERVAL=60

is_uint() {
    [[ $1 =~ ^(0|[1-9][0-9]{0,8})$ ]]
}

read_check_interval() {
    (
        CHECK_INTERVAL=$DEFAULT_CHECK_INTERVAL
        [ -f "$CONFIG" ] && . "$CONFIG"
        if is_uint "$CHECK_INTERVAL" && [ "$CHECK_INTERVAL" -ne 0 ]; then
            printf '%s\n' "$CHECK_INTERVAL"
        else
            printf '%s\n' "$DEFAULT_CHECK_INTERVAL"
        fi
    )
}

while :; do
    if ! /usr/local/sbin/pl4yrs-ap-fallback.sh; then
        echo "pl4yrs-ap-fallbackd: WARNING: fallback check failed" >&2
    fi

    interval=$(read_check_interval 2>/dev/null || true)
    if ! is_uint "$interval" || [ "$interval" -eq 0 ]; then
        interval=$DEFAULT_CHECK_INTERVAL
    fi
    sleep "$interval"
done
