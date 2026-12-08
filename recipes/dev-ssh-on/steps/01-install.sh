#!/bin/bash

set -euo pipefail

# Dev images ship with sshd enabled out of the box: pre-create the gate
# marker sshd is conditioned on. /etc/pl4yrs is copied into persistent state
# at first boot, so sshd stays on for the lifetime of a dev device.
install -d -m 0755 /etc/pl4yrs
touch /etc/pl4yrs/ssh.enabled
