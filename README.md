# pl4yrs-os

Build repository for the pl4yrs Raspberry Pi image: a minimal,
OTA-updatable Linux image shipping based on the awesome Rugix project.

## Layout

- `rugix-bakery.toml`. Defines the systems: `rpi-uboot-arm64` (production, Pi3) and
  `rpi-uboot-arm64-dev` (same layer + `development` mixin).
- `layers/customized.toml`. Uses `core/debian-trixie` (bootstrapped) +
  `core/rpi-debian-setup` (RPi kernel/firmware via the Raspberry Pi apt repo)
  + recipe list + parameters.
- `mixins/development.toml`. Defines dev-only extras: `core/ssh` with embedded keys,
  `dev-tools` (tmux, vim), and `dev-logging` (verbose backend logs).
- `recipes/`. Configures `pl4yrs` (service user + sendspin-cli, pl4yrs-backend and
  pl4yrs-tui debs), `ap-fallback` (hostapd provisioning hotspot, adaptive delay),
  `pl4yrs-web` (placeholder page to test the AP fallback), `dev-tools` (debug
  packages, dev mixin only), `dev-logging` (backend debug logging, dev mixin only).
- `run-bakery`. Stock Rugix Bakery wrapper (`RUGIX_BAKERY_IMAGE=v0.9.6`).

### pl4yrs debs

The `pl4yrs` recipe installs `pl4yrs-backend` and `pl4yrs-tui` `.deb`s built from
the [pl4yrs repo](https://github.com/pl4yrs/pl4yrs). To test local builds,
drop them into `recipes/pl4yrs/files/`.

## Build

As I'm building mostly on MacOS, there is a helpful build script to be used
instead of the standard `./run-bakery`. This one should also work, but it's
currently untested.

```bash
./build.sh                    # bake all systems (production + dev)
./build.sh rpi-uboot-arm64    # bake only the listed system(s)
```

The script wraps the named-volume workflow macOS requires (VirtioFS bind
mounts lack xattr/ACL support): sources are synced into
`pl4yrs-rugix-build`, baked there, artifacts copied back to `build/`, and
`system.img.xz` is produced.
This can probably be optimized, but for now it's good enough.

Systems:
- `rpi-uboot-arm64` (production — sshd but no keys, no debug tools)
and
- `rpi-uboot-arm64-dev` (adds the `development` mixin: SSH keys, tmux,
vim, dotfiles, verbose backend logging).

Artifacts: `build/<system>/` - `system.img` / `system.img.xz` (flash),
`system.rugixb` (OTA bundle, signed when signer material is present), `system.rugixb-hash`, SBOMs.

## Flash / update on device

Once a new image is built, you can either flash it to an SD or scp it
over to your device, and run there in-place upgrade process.

```bash
# When using an official OTA, this one is signed and the bundle is automatically
# verified by rugix-ctrl before installing.
rugix-ctrl update install system.rugixb

# If you're using a pre-0.0.1 image (very unlikely) or you're baking your
# own unsigned image (much more likely), you'll have to tell rugix-ctrl to
# skip signature checking.
rugix-ctrl update install --insecure-skip-bundle-verification system.rugixb

# Once completed it reboots into the new (provisional) system.
# pl4yrs-mark-good.service then polls pl4yrs-backend + sendspin-cli + the
# backend /health endpoint.
# If healthy, it auto-commits
# If unhealthy, reboots into the previously committed slot.
rugix-ctrl system info       # inspect slot state (active vs default boot group)
```

Mark-good only acts on provisional boots and can be vetoed by creating
`pl4yrs/no-mark-good` on the shared FAT config partition 
Details can be tuned in `/etc/pl4yrs/mark-good.conf`.

### Managed updates through the backend/TUI

The images run the Rugix Ctrl daemon (`rugix-ctrl-daemon`), which mediates
privileged operations for unprivileged clients through the `rugix-daemon`
group. The backend and its update worker use it to drive updates from the
TUI/API instead of manual root CLI invocations. See the pl4yrs repository
README for the user-facing details.
The daemon policy is deliberately narrow:

- update installation and `system reboot` are allowed;
- insecure verification overrides, factory reset, system commit and app
  lifecycle are all disabled. A compromised backend cannot install unsigned
  or downgraded-to-insecure content, and the root `pl4yrs-mark-good` service
  alone decides whether a provisional boot is committed.

Equivalently to the manual flow above, the managed flow stages a bundle into
the spare slot *without* touching boot selection (`update install --reboot no`)
and only later selects and reboots into it (`system reboot --spare`), so the
reboot timing can follow the playback-aware policy.

System administration state is split by ownership:

- `/etc/pl4yrs` stays root-owned — `mark-good.conf` is sourced as shell by a
  root service and must never be backend-writable
- `/etc/pl4yrs/backend.d` holds backend-owned runtime preferences (update
  channel/mode) and `/var/lib/pl4yrs-backend` holds update operation state,
  both owned by the unprivileged `pl4yrs` user
- SSH enable/disable goes through fixed root-owned oneshot units
  (`pl4yrs-ssh-enable/disable.service`, authorized for the `pl4yrs` user via
  an exact-unit polkit rule) which manage the existing
  `/etc/pl4yrs/ssh.enabled` gate. No ssh keys are provisioned or removed. Enabling
  the service is refused when no usable root authorized key exists.

## Persistence

The root filesystem is read-only with a **discarded** overlay: every runtime
write outside the persist list vanishes at reboot. This is deliberate

This has some implications:

- Installing packages or editing files on a live device is **dev-only** and
  ephemeral. Those changes will be reverted on a reboot.
- The **curated list** (in `recipes/persistence/files/pl4yrs.toml`)
  survives reboots *and* OTA updates: NetworkManager connections (Wi-Fi
  provisioning), `/etc/sendspin-cli.conf`, `/etc/pl4yrs/` (including the
  backend runtime preferences in `backend.d`), `/var/lib/pl4yrs-backend`
  (update operation state), `/etc/hostname`, `/etc/hosts`,
  `/var/log/journal`. SSH host keys, `/root`, machine-id and the
  fake-hwclock state persist natively.
- Persisted paths are copied from the image **once, at first boot** — runtime
  contents then shadow newer image defaults forever.
- The journal is persistent and capped (`SystemMaxUse`, default 64M — recipe
  param `journal_max_use`), journal logs remain accessible across reboots/OTAs.

### Factory reset

You have two options if you want to do a factory reset of your device.
Both triggers wipe **all** state — the device comes back exactly like a fresh
flash. SSH host keys are regenerated, so expect a `known_hosts` mismatch on your machine):

```bash
# 1. On a booted device, over SSH (add --backup to stash state for post-mortem):
rugix-ctrl state reset
```

2. Without booting the device: create an empty file at `.rugix/wipe-data`
    on the FAT config partition (first partition, mountable on any computer),
    then boot.

## First-boot customization (`pl4yrs.txt`)

After flashing, the first partition of the SD card (FAT, mountable on any
computer) can hold a `pl4yrs.txt` file that personalizes the device on first
boot. This follow the same pattern as Raspberry Pi OS customization.
It's applied exactly once.

```
# Example pl4yrs.txt — key=value, '#' comments, values may contain spaces.
hostname=pl4yrs-livingroom
wifi_ssid=MyNetwork
wifi_psk=secret passphrase here
wifi_country=IT
ssh=on
ssh_authorized_key=ssh-ed25519 AAAA... you@host
audio_device=digiampplus
```

Keys:

- `hostname` — written to `/etc/hostname` + `/etc/hosts` (persisted).
- `wifi_ssid` / `wifi_psk` — provisions Wi-Fi directly (no AP fallback needed);
  the profile survives reboots and updates.
- `wifi_country` — Wi-Fi regulatory domain override (persisted).
- `ssh=on` — enables sshd (persisted). Default is **off** in production
  images; dev images ship with sshd enabled.
- `ssh_authorized_key` — appended to root's `authorized_keys`. Also enables
  sshd even without an explicit `ssh=on`.
- `audio_device` — friendly HAT name from `/usr/share/pl4yrs/audio-devices.conf`
  (`digiampplus`, `hifiberry-amp`, `hifiberry-dacplus`, `iqaudio-dacplus`,
  `rpi-dacplus`). Unknown values pass through as raw `dtoverlay=<value>`.
  Overlay lines are written to `config-user.txt` on the config partition,
  included from `config.txt`. Firmware reads them at boot time, so the
  device **reboots once automatically** when they change.

`config-user.txt` is *the* runtime source of truth for boot/overlay config —
safe to edit by hand (remount the partition rw first).
Editing it after first boot has no effect. A factory reset restores
fresh-flash behavior. After a factory reset `pl4yrs.txt` applies again.

## Audio output routing

A udev rule re-runs the `pl4yrs-alsa-default` resolver whenever a sound card
appears or disappears. The resolver
writes an ephemeral `/etc/asound.conf` pointing ALSA's system-wide `default`
at the best available output card, by card name. Resolution order:

1. `/etc/pl4yrs/audio-output` (persisted override): a card id string (as in
   `aplay -l`, e.g. `IQaudIODAC`) pins the default to that card. `onboard`
   opts out and keeps the natural default. A pinned card that is absent
   falls back to auto, so removing a HAT never leaves the device with a broken configuration.
2. auto: the first non-onboard playback card: a configured HAT or USB DAC
   becomes the default with zero state.
3. only onboard audio present: no `asound.conf` is written.

Consequences:

- `sendspin-cli` (and anything else using plain `default`) plays through the
  HAT with zero configuration; onboard audio stays present and is still
  reachable explicitly, e.g. `plughw:CARD=Headphones`.
- Never edit `/etc/asound.conf` by hand — it is regenerated on every boot and
  card change. Edit `/etc/pl4yrs/audio-output` instead, then reboot (or re-run
  `/usr/local/sbin/pl4yrs-alsa-default`).
- Onboard audio is deliberately *not* disabled.

## Fallback AP

Without Ethernet or Wi-Fi connectivity, the system activates a fallback AP.
Provisioned devices wait 180 seconds; devices without saved Wi-Fi profiles wait
30 seconds, subject to a 60-second boot grace period. Provisioned devices pause
the hotspot every 5 minutes for a 60-second NetworkManager reconnect window,
even when clients are connected. If recovery fails, the hotspot returns.
Unprovisioned devices keep the hotspot available continuously.

A single long-running `pl4yrs-ap-fallback.service` supervises the control loop,
so routine checks do not repeatedly emit systemd start/finish messages.
Hotspot startup is health-checked through the hostapd control interface: the
service only becomes active after hostapd reports `ENABLED` and dnsmasq remains
running. AP teardown is serialized through a shared lock before `wlan0` is
returned to NetworkManager.

If local evidence indicates that the Broadcom wireless driver/firmware is
wedged (for example repeated brcmfmac timeout errors, repeated driver-level
association failures, hotspot startup failure, or an active hotspot service
without an enabled AP), the monitor enters expedited recovery. It resets the
driver with `pl4yrs-wifi-reset.sh`, preferring the kernel brcmfmac debugfs bus
reset and falling back to SDIO unbind/rebind. The reset is validated with a
scan probe, after which NetworkManager gets a short recovery window. After
three unsuccessful reset attempts the device reboots as a last resort. A
persistent guard suppresses endless reboot loops, and successful connectivity
clears that guard.

Tune `UNPROVISIONED_DELAY`, `PROVISIONED_DELAY`, `BOOT_GRACE`,
`AP_RETRY_INTERVAL`, `RECONNECT_WINDOW`, `CHECK_INTERVAL`,
`DRIVER_RECOVERY_WINDOW`, `DRIVER_RESET_COOLDOWN`,
`DRIVER_RESETS_BEFORE_REBOOT`, `RECOVERY_REBOOT_ENABLED`,
`MAX_CONSECUTIVE_RECOVERY_REBOOTS`, and `ASSOC_DRIVER_FAILURE_THRESHOLD` in
`/etc/pl4yrs/ap-fallback.conf`. `CHECK_INTERVAL` defaults to 10 seconds and can
be raised (for example to 60) when slower reaction times are acceptable.
Older persisted configurations inherit defaults for missing keys.
Run `bash scripts/test-ap-fallback.sh` for containerized regression tests,
including the hotspot setup and wireless-reset helper test suites.

- ESSID: `pl4yrs-setup`
- Password: `pl4yrs-setup`

The device will setup the local ip `10.42.0.1`. You can then ssh into it to
perform the manual setup. There is also a placeholder http server (nginx)
which will later replaced by a web UI to manage the fist-book configuration.
