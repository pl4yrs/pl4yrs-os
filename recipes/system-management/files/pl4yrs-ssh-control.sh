#!/bin/bash
set -euo pipefail

case "${1:-}" in
    enable|disable) action=$1 ;;
    *) exit 2 ;;
esac

exec 9>/run/pl4yrs-system/ssh.lock
flock -x 9
result=operation_failed
record_result() {
    local tmp
    tmp=$(mktemp /run/pl4yrs-system/.ssh-result.XXXXXX)
    printf '{"action":"%s","result":"%s"}\n' "$action" "$result" > "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" /run/pl4yrs-system/ssh-result.json
}
trap record_result EXIT

if [[ "$action" = disable ]]; then
    rm -f /etc/pl4yrs/ssh.enabled
    systemctl stop ssh.service
    if systemctl is-active --quiet ssh.service; then
        exit 1
    fi
else
    result=provisioning_required
    config=$(/usr/sbin/sshd -T -C user=root,host=localhost,addr=127.0.0.1)
    pubkey=$(awk '$1 == "pubkeyauthentication" {print $2}' <<< "$config")
    rootlogin=$(awk '$1 == "permitrootlogin" {print $2}' <<< "$config")
    keyfiles=$(awk '$1 == "authorizedkeysfile" {$1=""; print}' <<< "$config")
    [[ "$pubkey" = yes && "$rootlogin" != no ]]
    case " $keyfiles " in
        *" .ssh/authorized_keys "*|*" /root/.ssh/authorized_keys "*) ;;
        *) exit 1 ;;
    esac
    [[ -f /root/.ssh/authorized_keys ]]
    ssh-keygen -l -f /root/.ssh/authorized_keys >/dev/null 2>&1
    /usr/sbin/sshd -t
    result=operation_failed
    existed=false
    [[ ! -e /etc/pl4yrs/ssh.enabled ]] || existed=true
    touch /etc/pl4yrs/ssh.enabled
    if ! systemctl start ssh.service || ! systemctl is-active --quiet ssh.service; then
        if [[ "$existed" = false ]]; then
            rm -f /etc/pl4yrs/ssh.enabled
            systemctl stop ssh.service || true
        fi
        exit 1
    fi
fi
result=ok
