#!/bin/bash

set -euo pipefail

install -d -m 0755 /etc/systemd/system/pl4yrs-backend.service.d
install -m 0644 "${RECIPE_DIR}/files/pl4yrs-backend-dev-logging.conf" \
    /etc/systemd/system/pl4yrs-backend.service.d/10-dev-logging.conf
