#!/bin/bash
set -euo pipefail

for path in /etc/pl4yrs /var/lib /run/pl4yrs-system; do
    if [[ -L "$path" || ! -d "$path" ]] || [[ $(stat -c %u "$path") != 0 ]]; then
        echo "system setup: unsafe parent directory: $path" >&2
        exit 1
    fi
    mode=$(stat -c %a "$path")
    if (( (8#$mode & 0022) != 0 )); then
        echo "system setup: writable parent directory: $path" >&2
        exit 1
    fi
done

for path in /etc/pl4yrs/backend.d /var/lib/pl4yrs-backend; do
    if [[ -L "$path" || ( -e "$path" && ! -d "$path" ) ]]; then
        echo "system setup: unsafe state directory: $path" >&2
        exit 1
    fi
    install -d -m 0750 -o pl4yrs -g pl4yrs "$path"
done
