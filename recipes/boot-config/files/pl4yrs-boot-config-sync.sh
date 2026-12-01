#!/bin/bash
# Mirror the canonical config-user.txt (config partition) into the firmware
# boot partitions. Only needed on the tryboot layout, where each boot slot
# holds its own config.txt and is rewritten on every update.
# On U-Boot this resolves to a no-op.
set -uo pipefail

CONFIG_MOUNT="${1:-/run/rugix/mounts/config}"
USER_CFG="config-user.txt"
CANONICAL="${CONFIG_MOUNT}/${USER_CFG}"

log() { echo "boot-config-sync: $*"; }

# if it's missing, this is U-Boot
[ -f "${CONFIG_MOUNT}/autoboot.txt" ] || exit 0

if [ ! -f "${CANONICAL}" ]; then
    log "no ${USER_CFG} on config partition; nothing to mirror"
    exit 0
fi

# Derive the boot slot devices from the mounted config partition.
# Fixed MBR layout: p1=config, p2/p3=boot A/B.
src=$(findmnt -n -o SOURCE "${CONFIG_MOUNT}" 2>/dev/null) || true
if [ -z "${src}" ]; then
    log "cannot determine config partition device; skipping"
    exit 0
fi
disk="${src%[0-9]*}"

tmp=$(mktemp -d) || exit 1
for part in 2 3; do
    dev="${disk}${part}"
    if [ ! -b "${dev}" ]; then
        log "${dev}: no such partition, skipping"
        continue
    fi
    if ! mount "${dev}" "${tmp}" 2>/dev/null; then
        log "${dev}: cannot mount (empty slot?), skipping"
        continue
    fi
    if cmp -s "${CANONICAL}" "${tmp}/${USER_CFG}" 2>/dev/null; then
        log "${dev}: already in sync"
    elif cp -f "${CANONICAL}" "${tmp}/${USER_CFG}" 2>/dev/null; then
        sync
        log "${dev}: mirrored ${USER_CFG}"
    else
        log "${dev}: WARNING: copy failed"
    fi
    umount "${tmp}"
done
rmdir "${tmp}" 2>/dev/null || true
exit 0
