# Dock-triggered auto-suspend: investigation and why it was abandoned

## Goal

Suspend the PC automatically when the 8BitDo Ultimate 2 controller is
placed back on its charging dock — a natural "I'm done playing" signal,
chaining nicely with the controller-button wake-from-suspend that's already
in this repo. Two detection approaches were built, deployed, and disproven
by real usage; this doc records what was tried and why, so it isn't
re-attempted blind.

## Timeline

### v1 — stateless udev rule
A udev rule matched any USB `add` event for the controller's vendor ID
(`2dc8`) and fired a oneshot systemd service: wait 15s (grace period), then
`systemctl suspend` if the controller was still present.

```
ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="2dc8", TAG+="systemd", ENV{SYSTEMD_WANTS}+="controller-dock-suspend.service"
```

**Broke immediately.** Bazzite replays `add` events for every USB device
already connected at boot (coldplug) — including the controller, which was
already sitting on its dock. That coldplug `add` is indistinguishable from
a real dock event at the udev level, so the PC auto-suspended on every
single boot.

### v1.1 — boot-uptime guard
Added a check at the top of the trigger script: ignore `add` events firing
within 120s of boot.

```sh
uptime_s=$(cut -d. -f1 /proc/uptime)
if [ "$uptime_s" -lt "$BOOT_GRACE" ]; then
    echo "Ignoring add event ${uptime_s}s after boot (coldplug, not a real dock)."
    exit 0
fi
```

Fixed the boot case. The rule stayed live otherwise, still on the v1
stateless-udev-rule architecture.

### Real-world false trigger, mid-game
While actually playing Deep Rock Galactic (well past the boot-grace
window), the PC suspended itself unprompted. `dmesg` at the moment of the
trigger:

```
usb 3-1: reset full-speed USB device number 4 using xhci_hcd
usb 3-1: device firmware changed
usb 3-1: USB disconnect, device number 4
usb 3-1: new full-speed USB device number 5 using xhci_hcd
usb 3-1: New USB device found, idVendor=2dc8, idProduct=310b, bcdDevice= 1.14
usb 3-1: Product: 8BitDo Ultimate 2 Wireless Controller for PC
```

The controller did a genuine USB disconnect+reconnect, switching from
`idProduct 6013` (generic HID) to `310b` ("Wireless Controller for PC" with
extra keyboard/mouse-emulation interfaces) — almost certainly Steam Input
prompting the controller into a different USB mode when the game started
reading it. That's a real remove+add at the driver level, so the udev rule
fired exactly as designed — it just couldn't tell this apart from someone
physically placing the controller back on the dock.

### v2 — stateful daemon with an absence-duration debounce
Replaced the stateless udev rule with a persistent daemon
(`controller-dock-watch.service`) parsing `udevadm monitor --udev
--property` continuously, tracking the timestamp of the last `remove`
event for the controller's USB path. An `add` only counted as a real dock
if the controller had been *absent* for at least 5 seconds beforehand —
the theory being a game-triggered mode-switch remove+add would be
near-instant, while a real "picked up, played for a while, placed back"
cycle would have a human-scale gap.

Deployed, then tested by docking the controller for real three times.
Log output for all three:

```
[17:26:41] controller removed
[17:26:41] Ignoring add event - only absent 0s (USB mode re-enum, not a real dock).
[17:27:18] controller removed
[17:27:18] Ignoring add event - only absent 0s (USB mode re-enum, not a real dock).
[17:27:30] controller removed
[17:27:30] Ignoring add event - only absent 0s (USB mode re-enum, not a real dock).
```

**All three genuine dock placements showed 0 seconds of absence.** Physically
seating the controller in the dock produces a same-instant remove+add pair
itself — likely the dock's charging contacts or the controller's own
firmware causing an internal USB reset on contact — indistinguishable in
timing from the mid-game mode-switch blip it was meant to filter out. The
5s threshold rejected every real dock attempt too. The feature went from
false-triggering to simply never triggering.

### Diagnosis: USB Product ID as an alternative signal
Before building anything new, checked whether the USB Product ID (`6013`
generic-HID vs `310b` Xinput-style) could distinguish a real dock from a
mode-switch instead of timing. `dmesg` for the same three test docks:

```
17:26:41  idProduct=6013
17:27:18  idProduct=310b
17:27:30  idProduct=6013
```

The Product ID flip-flopped across three consecutive genuine dock events
with no reliable correlation to actual dock state. Ruled out before
building a service around it.

### Decision
Presented three options: investigate a genuine charge-state signal
(`power_supply` sysfs), try a longer "wait until the port goes quiet"
settle-window instead of an absence-duration threshold, or drop the
feature. Chose to drop it. `controller-dock-watch.service`, its unit file,
and its script were fully removed (not just disabled) — see git history in
this repo for the exact commits.

## Follow-up investigation: `power_supply` and periodic auto-cycling

After the doc above was first written, its two "not yet tried" leads were
followed up on.

**`power_supply` sysfs — ruled out.** `/sys/class/power_supply/` is
completely empty on this machine (no entry for anything, including the
controller). The controller is handled entirely by the generic
`hid-generic` driver — unlike PlayStation or Nintendo controllers, which
have dedicated kernel modules (`hid_playstation`, `hid_nintendo`) that
explicitly register battery reporting, no 8BitDo-specific driver is loaded
on this kernel (6.17.7), and `hid-generic` doesn't expose battery/charge
state. There's no charge-state signal available here without a kernel
driver that doesn't currently exist upstream.

**A much bigger finding, found while checking this:** the controller
re-enumerates on its own, continuously, independent of gameplay or anyone
touching the dock. `dmesg` timestamps over a single idle period:

```
3725: idProduct=6013
3953: idProduct=310b   (+228s)
3972: idProduct=6013   (+19s)
3992: idProduct=310b   (+20s)
4014: idProduct=6013   (+22s)
4033: idProduct=310b   (+19s)
```

It's cycling `6013 ⇄ 310b` roughly every 19-22 seconds, on a loop, with
nobody touching the controller at all. This changes the diagnosis: the
mid-game false trigger and the "0s absence on every real dock" result
weren't really about games or docking specifically — they were just this
pre-existing background cycling being sampled at those moments. The
controller/dock combination appears to be in a near-continuous USB
reset loop by itself, most likely a charging/power-negotiation quirk in
the dock's contacts.

## Why this turned out to be hard

The core problem isn't udev, debouncing, or systemd — it's that the
controller's own USB stack re-enumerates continuously and for reasons
unrelated to being placed on or taken off the dock (see above: it does
this on its own, roughly every 20 seconds, at rest). At the raw
kernel/udev event level there is no lull to distinguish "a human placed it
on the dock" from "the background cycling happened to tick over," because
the background cycling never really stops. No amount of clever debouncing
at the USB-event layer can fix this — the signal itself doesn't carry the
information needed, and there usually isn't even a quiet period to wait
for.

## Not yet tried / possible future directions

Both leads from the original version of this doc were followed up and
ruled out (see "Follow-up investigation" above): `power_supply` sysfs
exposes nothing for this controller, and the periodic auto-cycling
discovery undermines the settle-window idea too — if the device cycles
every ~20s at rest regardless of dock state, waiting for the port to "go
quiet" wouldn't reliably distinguish docked from undocked either, since
quiet periods aren't guaranteed to correlate with either state.

No further USB-event-based approach is recommended. Any future attempt at
dock-triggered suspend would need a signal that doesn't route through this
controller's flaky USB re-enumeration at all — e.g. a separate physical
sensor on the dock itself, or accepting that this specific
controller/dock pairing can't support it and using a different trigger
(a hotkey, a Steam/Deck UI shortcut, a fixed idle timeout) instead.

## Update (2026-07-09): re-tested, spurious cycling did not reproduce

Prompted by a side investigation into reverse-engineering the controller's
HID protocol (see
[8bitdo-ultimate2-protocol](https://github.com/M0therSky/8bitdo-ultimate2-protocol)),
the "continuous ~20s background cycling" finding above was re-examined and,
on the same hardware, did not reproduce:

**Windows USB capture (via Wireshark/USBPcap on the same dongle, moved
temporarily to a Windows PC for protocol analysis):**
- A 90-second capture with the controller sitting docked and untouched
  showed only the initial ~6s connection burst, then complete silence for
  the remaining ~84s — no spontaneous `6013⇄310B` flips.
- A follow-up 2-minute capture covering 3 deliberate undock/redock cycles
  showed **exactly one clean enumeration event per physical action**, PID
  correctly reflecting state every time (`6013` docked, `310B` undocked),
  with zero spurious transitions in between or after.

**Historical Bazzite journal analysis:** re-examining `journalctl -k`
history from the original investigation date, the only burst of rapid
(12-27s gap) cycling found in the whole day's log lines up exactly with the
timestamps already recorded above (the manual "docked it three times" v2
test) — i.e. it was the deliberate test itself, not unrelated background
noise. Every other transition that day has a gap of many minutes to hours,
consistent with real dock/undock actions.

**Live re-test on the Bazzite box:** watched `journalctl -k -f` through a
22m36s idle-docked phase and a 5m06s active-gameplay phase (Steam Input,
same class of scenario as the original mid-game false trigger) — **zero**
spurious `6013⇄310B` transitions in either phase, only the expected
undock-to-play and redock-when-done events.

**Interpretation:** the original "independent of gameplay or dock state,
cycles every ~20s at rest" conclusion does not hold up under this retest.
Possible explanations: a kernel/driver change since the original
investigation, or the original finding being an artifact of the `udevadm
monitor` methodology used to observe it at the time. Either way, the
evidence now points at the USB Product ID switch (`6013` ⇄ `310B`) being a
reliable, low-noise dock/undock signal — worth attempting a v3 daemon,
this time gated on the PID value itself rather than absence-duration
debouncing (which is what v2 got wrong even when the underlying signal was
noisy).

## See also
[`README.md`](../README.md#known-limitations) — short summary, links here for detail.
[8bitdo-ultimate2-protocol](https://github.com/M0therSky/8bitdo-ultimate2-protocol) — companion repo with the Windows USB capture data and methodology behind the 2026-07-09 re-test.
