#!/bin/bash
# update-install/post-update hook: mirror the user boot configuration into
# the freshly written boot slots before the firmware next reads them.
/usr/local/sbin/pl4yrs-boot-config-sync.sh || true
