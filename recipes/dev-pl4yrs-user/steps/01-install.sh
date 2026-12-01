#!/bin/bash

set -euo pipefail

PL4_HOME="/home/pl4yrs"

install -d -m 0700 -o pl4yrs -g pl4yrs ${PL4_HOME}
usermod --shell /bin/bash pl4yrs
usermod -p '*' pl4yrs
usermod -d ${PL4_HOME} pl4yrs

install -d -m 0700 -o pl4yrs -g pl4yrs ${PL4_HOME}/.ssh
install -m 0600 -o pl4yrs -g pl4yrs /root/.ssh/authorized_keys ${PL4_HOME}/.ssh/

for file in .bashrc .profile .bash_logout; do
    SKEL="/etc/skel/${file}"
    [ -f "${SKEL}" ] && install -D -m 0644 -o pl4yrs -g pl4yrs ${SKEL} ${PL4_HOME}/
done

install -m 0644 "${RECIPE_DIR}/files/bash_aliases" ${PL4_HOME}/.bash_aliases

chown -R pl4yrs:pl4yrs ${PL4_HOME}

install -D -m 0644 "${RECIPE_DIR}/files/dev-pl4yrs-home.toml" -t /etc/rugix/state/
install -m 0640 "${RECIPE_DIR}/files/pl4yrs-sudoers" /etc/sudoers.d/pl4yrs
