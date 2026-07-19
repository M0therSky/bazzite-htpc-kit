# Spurious suspend shortly after wake: found and fixed

## Symptom

Distinct from the dock-suspend and DP-1 resume-link issues documented
elsewhere in this repo: the PC sometimes suspends itself again shortly
after waking up, with no controller-dock event involved at all (the
controller stays in `idProduct=310b`, the undocked/active state, the whole
time - `controller-dock-suspend.service` never fires). First noticed while
testing the v3 dock-suspend daemon (2026-07-14), reproduced again
independently during normal use (2026-07-15): woke the PC by undocking the
controller, had time to start launching a game, and the PC suspended again
on its own.

## Confirmed: not our own scripts

`journalctl -u systemd-logind` shows the suspend is requested via an
explicit D-Bus method call, `org.freedesktop.login1.Manager.SuspendWithFlags`,
from an ephemeral/short-lived D-Bus client (a different `sender=:1.NNNN`
unique name each time - consistent with a short-lived process, not a
long-running daemon holding a stable connection). This is a genuine
suspend *request*, not `systemd-logind` reacting to a stray keyboard
event (an earlier theory - see below) and not our own
`controller-dock-suspend.service` (which only ever fires on
`idProduct=6013`, never observed near these events).

## Ruled out: keyboard "system button" theory

Initial hypothesis was that the controller's virtual keyboard interface
(exposed in `310b`/X-Input mode for its keyboard/mouse-emulation feature)
sends a stray `KEY_SLEEP`/`KEY_POWER` report that `systemd-logind` picks up
via its generic input-device "system button" watching. Raising
`systemd-logind` to debug (`systemctl service-log-level systemd-logind
debug`) and catching a live occurrence showed the request arrives as a
clean D-Bus method call, not through logind's button/key-handling code
path at all. Ruled out.

## Likely culprit: `hhd` (Handheld Daemon)

Reproduced 2026-07-15 on the stable image (`bazzite-deck-gnome:stable`,
`hhd-4.1.5-1.fc43`). `journalctl -u hhd` for the exact window shows:

```
19:53:44  MAIN  INFO   System woke up from sleep. Wakeup count: 6 from 0.
19:53:44  OVRL  INFO   Setting standby state to 'active'.
19:53:44  OVRL  INFO   Disabling gamescope DPMS.
19:53:45  OVRL  INFO   Setting standby state to 'sleep'.        <- 1s later
19:53:45  OVRL  INFO   Enabling gamescope DPMS.
19:53:46  OVRL  INFO   Found new shortcut devices:
                        - '8BitDo Ultimate 2 Wireless Controller' [2dc8:310b]
19:53:50  OVRL  ERROR  DPMS timeout lapsed, disabling.
```

`hhd` sets its own internal standby state to `'active'` on wake, then flips
it back to `'sleep'` a single second later - **before** it's even finished
enumerating the controller as a shortcut device (that happens a second
after the flip). This 1-second gap lines up exactly with the `logind`
`SuspendWithFlags` timestamps caught earlier, strongly suggesting `hhd`'s
own wake-handling logic is what issues the suspend request, likely a race
condition re-evaluating some suspend/standby condition using stale state
immediately after resume, before its own device/input state has settled.

`hhd-dev/hhd`'s changelog confirms at least one prior fix for handheld
models (Asus Z13/Xbox Ally/Xbox Ally X, gpio-keys-based power buttons)
getting "stuck in a suspend loop" after wake - a different hardware
mechanism than ours (no gpio-keys involved here), but the same category of
bug: standby-state re-evaluation misfiring right after resume. Installed
version (`4.1.5`) is **7 releases behind** upstream latest (`4.1.12`,
2026-07-10) at time of writing.

## Caveat: same symptom seen where `hhd` doesn't exist

The same spontaneous-suspend pattern was also observed on 2026-07-14 while
testing on `bazzite-deck-gnome:testing` (Fedora 44 base) - which **removes
`hhd` entirely**, replacing it with `inputplumber` + `opengamepadui` +
`powerstation`. Either that stack has an analogous bug, or there are two
different root causes producing the same "suspend shortly after wake"
symptom depending on which image/daemon stack is running. Not
disambiguated - would need to reproduce on `testing` again with the same
close log correlation done here for `hhd` on `stable`, this time against
`opengamepadui`/`powerstation`.

## Attempted fix: layering a newer `hhd`

`rpm-ostree install hhd --dry-run` on the stable image resolved to an
empty transaction - the enabled repos (`fedora`, `updates`,
`updates-archive`) don't carry a newer build than what's already
installed. The updated version likely lives in a Bazzite-specific COPR
not enabled as a standalone repo on the deployed image. Not pursued
further.

## Update: actual culprit found - it's Steam itself, not hhd

The `hhd` correlation above was circumstantial (same-second log lines) but
wrong about causation - `hhd`'s `WakeHandler` only reacts to
`PrepareForSleep`, it doesn't request suspend (confirmed by reading
`/usr/lib/python3.14/site-packages/hhd/plugins/overlay/systemd.py`).

Caught the actual caller live with two tools: `systemd-logind` debug
logging (`systemctl service-log-level systemd-logind debug`) to get the
exact timestamp of the `Suspend`/`SuspendWithFlags` D-Bus call, then an
`auditd` rule (`auditctl -a always,exit -F arch=b64 -S execve -k
suspend_hunt`, plus the b32 variant) to catch the process - note: on this
system audit records land in the **systemd journal**, not
`/var/log/audit/audit.log`, so `journalctl | grep <key>` works but
`ausearch` does not. Also had to raise `RateLimitIntervalSec`/
`RateLimitBurst` in `journald.conf.d` since a resume generates a huge
burst of exec activity across many unrelated system-sleep hooks
(switcheroo-control, iptsd-check-device, input-remapper, cec-control,
fw-fanctrl-suspend, etc.) that was silently dropping records before the
one we wanted.

The exact command, caught via its `EXECVE` audit record:

```
dbus-send --system --print-reply --dest=org.freedesktop.login1 \
  /org/freedesktop/login1 org.freedesktop.login1.Manager.Suspend boolean:true
```

Parent process: `ppid=3333`, resolved via `ps -p 3333` to:

```
/var/home/dori/.local/share/Steam/ubuntu12_32/steam -srt-logger-opened -gamepadui -steamos3 -steampal -steamdeck
```

**Steam's own client**, running in gamepadui/SteamOS-Deck-emulation mode
(the flags Bazzite launches it with for Deck-like Big Picture behavior).
`grep -rl 'org.freedesktop.login1.Manager.Suspend'` across the Steam
install resolved only to `steamui.so`/`steamclient.so` - this is compiled
into Steam's own SteamOS-compatibility power-management logic, not an
external script we can patch. Steam is independently deciding to suspend
the system shortly (~1s) after every wake, unrelated to `hhd`,
`inputplumber`, or anything in this repo.

## Fixed: Steam's own idle-suspend timer

Steam's Big Picture/Deck UI has a power setting: suspend after 1h30 of
idle. The theory: this timer's "time since last input" tracking doesn't
account for time spent actually suspended - so after any sleep longer
than 1h30 (an overnight sleep, easily), the counter looks like it's
already well past the threshold the instant Steam checks it on resume,
firing an immediate re-suspend. Matches the observed ~1s-after-every-wake
timing exactly, and explains why it wasn't strictly deterministic (only
manifests if the prior sleep happened to exceed 1h30, not on every wake
in isolation).

Disabled the setting (set to "Never" rather than just lengthened it, since
a longer timeout would still hit the same bug eventually, and this repo's
own `controller-dock-suspend.service` already handles the "I'm done"
suspend trigger properly). Confirmed fixed by the user after disabling it
- no further spurious suspends.

## Bonus: this also fixed the DP-1 resume-link flakiness

Unexpected side benefit, confirmed by the user: after fixing this bug,
[`docs/dp1-resume-link-investigation.md`](dp1-resume-link-investigation.md)'s
"dongle needs a physical unplug/replug" symptom stopped happening too.
In hindsight this fits - that doc already noted "repeatedly cycling
suspend/resume in quick succession makes [the dongle] worse", and this
Steam bug was causing exactly that: a real suspend/resume cycle, followed
almost immediately by another one, every time the PC was used after a
long sleep. What looked like an inherent, physically-unfixable dongle/PCON
hardware limitation may have actually been (at least partly) this bug
hammering the dongle with rapid repeat cycles it was never designed to
tolerate. Not proven to be the *entire* explanation (the underlying PCON
training-failure mechanism documented in that file is still real and
confirmed via kernel log), but the frequency dropped enough that it's
worth revisiting whether the dongle firmware update and/or this fix
together resolved it well enough for daily use.

## Status

Fixed. Root cause was Steam's own Deck-emulation idle-suspend timer, not
`hhd`, not `inputplumber`, not anything in this repo.

## See also
[`docs/dock-suspend-investigation.md`](dock-suspend-investigation.md) -
the *other* suspend-related investigation in this repo (about detecting
dock/undock reliably), unrelated to this spontaneous-suspend bug except
that both surfaced from the same v3 testing session.
