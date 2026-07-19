# Bazzite HTPC config

This repo is a personal config/dotfiles-style backup for a **living-room
gaming PC running [Bazzite](https://bazzite.gg/)** (an immutable,
SteamOS-like Linux distro built on Fedora Atomic). It captures a handful of
system-level tweaks — udev rules and systemd services — that make the
machine behave like a proper HTPC/console: waking from sleep when you press
a button on the controller, suspending automatically when the controller is
docked, and turning the TV on/off and switching its input automatically via
HDMI-CEC when the PC sleeps, wakes, or shuts down.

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
  w/ keyboard+mouse emulation) — this is the signal "What's included" #4
  below acts on.
- OS: Bazzite (`bazzite-deck-gnome` image), ostree-based — **`/usr` is
  read-only**. Everything here installs into `/usr/local` (writable, symlinked
  to `/var/usrlocal`) and `/etc` instead. Image `bazzite-deck-gnome-43.20260420`,
  kernel `6.17.7-ba29.fc43.x86_64`.

## What's included

### 1. Controller wake-from-suspend
`etc/udev/rules.d/10-wakeup.rules` enables `power/wakeup` on the USB bus the
controller is on, so any wake-capable USB activity from the controller
wakes the PC from S3 sleep — a button press, or unplugging it from the
dock (both generate bus activity; it's not specifically listening for a
button press). `delay-suspend.service` waits 20s before actually
suspending, so the controller has time to power down cleanly first (see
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
more than once — repeated retraining makes the dongle's link worse, not
better.

### 4. Controller dock-triggered auto-suspend
`20-controller-dock-suspend.rules` matches the USB `add` event specific to
`idProduct=6013` (the controller's docked/off state — `310b` is the
undocked/active state and isn't matched at all). `controller-dock-suspend.sh`
then suspends the PC, gated by two checks: a 120s post-boot grace period
(so a controller already docked at boot doesn't trigger an immediate
suspend), and a 5s debounce + re-check that it's still in the docked state
before acting. Full background and validation evidence:
[`docs/dock-suspend-investigation.md`](docs/dock-suspend-investigation.md).

## Known limitations (not fixed by this repo)

- **The dongle can need a manual unplug/replug**, though this dropped
  sharply after fixing the Steam idle-suspend bug below (see that entry) —
  a real but apparently secondary cause. On cold boot and after resume,
  the DP↔HDMI link (specifically the dongle's internal HDMI 2.1 FRL
  protocol-converter chip) can fail to (re)train and get stuck — even
  surviving a full OS reboot, since the dongle's own chip state doesn't
  reset until it loses power. `dp1-link-check.service` catches some cases
  automatically; when it doesn't, no software fix is known — physically
  unplugging the dongle (both ends) for ~15-30s and reconnecting is the
  only known fix. Root cause and ruled-out workarounds:
  [`docs/dp1-resume-link-investigation.md`](docs/dp1-resume-link-investigation.md).
- **CEC can independently go stale** (logical address unregistered, message
  timeouts) even when the video link itself is fine — they're separate
  negotiation stages. `cec-toolbox`'s explicit `configure` step is more
  reliable than raw `cec-ctl` calls, but isn't 100% immune. CEC also
  requires the DP dongle specifically — a native HDMI output on this board
  exposes no `/dev/cec0` at all.
- **Controller dock-suspend also fires if the controller powers off away
  from the dock** (dead battery, manual power-off) — `idProduct=6013` means
  "controller off", which docking causes but isn't the only cause of.

## Fixed gotchas worth knowing about

- **Steam's own idle-suspend timer caused spontaneous re-suspends shortly
  after waking**, unrelated to anything in this repo (not a dock event,
  not `hhd`/`inputplumber`). Steam's Big Picture/Deck UI has a "suspend
  after 1h30 idle" power setting whose idle counter appears not to account
  for time spent actually suspended, so any sleep longer than 1h30
  triggered an immediate re-suspend on the next wake. Fixed by setting
  that timer to "Never" in Steam's settings (this repo's own
  `controller-dock-suspend.service` already covers the "I'm done"
  auto-suspend case properly). Full investigation:
  [`docs/spurious-suspend-investigation.md`](docs/spurious-suspend-investigation.md).

## Usage

```sh
sudo ./install.sh
```

Idempotent — safe to re-run. Prints manual follow-up steps (BIOS check, how
to verify controller wakeup, and the limitations above) at the end.
