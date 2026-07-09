# Bazzite HTPC config

This repo is a personal config/dotfiles-style backup for a **living-room
gaming PC running [Bazzite](https://bazzite.gg/)** (an immutable,
SteamOS-like Linux distro built on Fedora Atomic). It captures a handful of
system-level tweaks — udev rules and systemd services — that make the
machine behave like a proper HTPC/console: waking from sleep when you press
a button on the controller, and turning the TV on/off and switching its
input automatically via HDMI-CEC when the PC sleeps, wakes, or shuts down.

Since Bazzite is immutable (`/usr` is read-only and gets reset on a rebase
or reinstall), these customizations don't survive a factory reset on their
own. This repo exists so they can be **reapplied with one command**
(`sudo ./install.sh`) instead of redone from memory.

## Hardware context

- GPU: AMD Radeon RX 9060 XT (Navi 44), PCIe Gen4 x16 (platform limit, GPU
  itself is Gen5-capable) — confirmed healthy, not something this repo
  touches.
- Display: TV connected via a **Ugreen DisplayPort-to-HDMI dongle** (does
  HDMI 2.1 FRL / PCON conversion, and tunnels CEC over the DP AUX channel).
- Controller: **8BitDo Ultimate 2**, connected by USB cable to a charging
  dock/cradle (vendor ID `2dc8`). Enumerates under different USB Product IDs
  depending on mode (`6013` generic HID, `310b` "Wireless Controller for PC"
  w/ keyboard+mouse emulation) — this matters, see the dock-suspend section
  below.
- OS: Bazzite (`bazzite-deck-gnome` image), ostree-based — **`/usr` is
  read-only**. Everything here installs into `/usr/local` (writable, symlinked
  to `/var/usrlocal`) and `/etc` instead. Image `bazzite-deck-gnome-43.20260420`,
  kernel `6.17.7-ba29.fc43.x86_64`.

## What's included

### 1. Controller wake-from-suspend
`etc/udev/rules.d/10-wakeup.rules` enables `power/wakeup` on the USB bus the
controller is on, so pressing a button on the controller wakes the PC from
S3 sleep. `delay-suspend.service` waits 20s before actually suspending, so
the controller has time to power down cleanly first (see
[Long Play Tech's guide](https://longplaytech.com/posts/wake-bazzite-from-sleep-using-a-controller/),
which this is based on).

### 2. TV power/input control via CEC (`cec-toolbox`)
Uses [Lawstorant/cec-toolbox](https://github.com/Lawstorant/cec-toolbox)
(pinned to commit `002446f` in `install.sh`) rather than a hand-rolled
script — it properly claims a CEC logical address (`cec-toolbox configure`)
and dynamically reads the physical address each time, which a naive
`cec-ctl` one-liner does not do reliably.

- `cec-toolbox-suspend.service`: turns the TV off before the PC sleeps.
- `cec-toolbox-wakeup.service`: turns the TV on + switches to this PC's
  input after resume. Uses the `After=suspend.target` systemd trick — that
  ordering only completes once the machine actually wakes, since
  `suspend.target`'s activation spans the whole sleep period.
- `cec-toolbox-poweroff.service`: turns the TV off on a real shutdown (skips
  on reboot, so it doesn't flicker the TV off/on for no reason).
- `cec-toolbox-input.service` (remote-control passthrough) is **not**
  enabled — untested, adds a `python-evdev` dependency, not needed for the
  power/input use case.

### 3. DP-1 cold-boot link-training mitigation
`dp1-link-check.service` waits ~65s after boot (past the driver's own
natural retry), and if the display still isn't linked at full resolution,
fires **one** software hotplug retry via debugfs. Never loops or retries
more than once — repeated retraining is what caused real problems during
setup (see Known limitations).

## Known limitations (not fixed by this repo)

- **The dongle sometimes needs a manual unplug/replug.** Both on cold boot
  and after resume, the DP↔HDMI link (specifically the downstream HDMI 2.1
  FRL negotiation between the dongle and the TV) can fail to (re)train and
  get stuck — even surviving a full OS reboot, since the dongle's own chip
  state doesn't reset until it loses power. `dp1-link-check.service` catches
  some cases automatically; when it doesn't, physically unplugging the
  dongle (both ends) for ~15-30s and reconnecting is the only known fix.
  Repeatedly cycling suspend/resume in quick succession makes this worse —
  avoid stress-testing sleep/wake back-to-back. Two software workarounds
  (DPCD power-state toggle, both a 3s and 20s hold) were tried and ruled
  out on 2026-07-09 — see
  [`docs/dp1-resume-link-investigation.md`](docs/dp1-resume-link-investigation.md).
- **CEC can independently go stale** (logical address unregistered, message
  timeouts) even when the video link itself is fine — they're separate
  negotiation stages. `cec-toolbox`'s explicit `configure` step is more
  reliable than raw `cec-ctl` calls, but isn't 100% immune.
- **Dock-triggered auto-suspend was attempted and abandoned, then reopened.**
  Two USB-event-based detection heuristics were tried and both failed,
  apparently because of continuous background USB re-enumeration
  indistinguishable from real dock events. A later re-test (2026-07-09)
  found zero spurious re-enumeration over 22 minutes idle and 5 minutes of
  active Steam Input gameplay, contradicting that finding — a v3 attempt is
  being considered. Full writeup, evidence, and status:
  [`docs/dock-suspend-investigation.md`](docs/dock-suspend-investigation.md).

## Usage

```sh
sudo ./install.sh
```

Idempotent — safe to re-run. Prints manual follow-up steps (BIOS check, how
to verify controller wakeup, and the limitations above) at the end.
