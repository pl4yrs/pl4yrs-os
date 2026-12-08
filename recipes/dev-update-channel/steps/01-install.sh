#!/bin/bash

set -euo pipefail

# Dev images track the prerelease channel. Runs after the pl4yrs recipe
# (mixins apply after the layer) and overwrites the base stable default.
install -d -m 0755 /etc/pl4yrs
printf '[update]\nchannel = "prerelease"\n' > /etc/pl4yrs/backend.toml
chmod 0644 /etc/pl4yrs/backend.toml
