# DP-1 dongle stuck after resume: what was tried and why it needs a physical unplug

## Context

2026-07-09: after the first real (non-dry-run) test of the v3 controller
dock-suspend daemon (see `dock-suspend-investigation.md`), the PC woke from
suspend correctly (confirmed via SSH: uptime intact, no reboot) and
`cec-toolbox-wakeup.service` fired successfully (`IMAGE_VIEW_ON` +
`ACTIVE_SOURCE` sent over CEC) — but the TV showed no picture.

This is the known limitation already documented in the README ("the DP↔HDMI
link... can fail to (re)train and get stuck... physically unplugging the
dongle... is the only known fix"). This doc records two software attempts
made to avoid the physical unplug, and why both failed.

## Key finding: the DRM connector already looked healthy

```
status=connected
mode=3840x2160
```

`card1-DP-1`'s status and negotiated mode were both completely normal at
the GPU/kernel level, despite the TV showing nothing. This means:

- The existing boot-time mitigation (`dp1-link-check.service`, one software
  hotplug retry via `trigger_hotplug` debugfs) would **not** have caught
  this even if it also ran on resume — its own bad-link check (`status !=
  connected` or `mode == 640x480` or empty) sees nothing wrong here. A
  resume-triggered version of that same script was considered but not
  built, since there was nothing for it to detect or fix in this case.
- The actual fault is downstream of the GPU: specifically the dongle's own
  HDMI 2.1 FRL transmitter to the TV, which is invisible to the DP-1
  connector's status/mode from the host side entirely.

## Attempt 1: DPCD SET_POWER_STATE toggle (3s hold)

Idea: some DP-to-HDMI converters power-cycle their internal transmitter in
response to a `SET_POWER_STATE` (DPCD register `0x600`) transition to D3
(power down) and back to D0 (normal), which could substitute for a
physical unplug entirely in software, via the raw AUX channel device node.

```sh
# Confirmed /dev/drm_dp_aux0 == card1-DP-1 via a read-only check first:
# DPCD 0x600 read back 0x01 (D0/normal), the expected value for an active
# connected link - correct device.
printf '\x02' | dd of=/dev/drm_dp_aux0 bs=1 seek=1536 count=1 conv=notrunc  # D3
sleep 3
printf '\x01' | dd of=/dev/drm_dp_aux0 bs=1 seek=1536 count=1 conv=notrunc  # D0
```

Both writes succeeded (exit 0), connector still read `connected` /
`3840x2160` afterward. **TV remained blank.**

## Attempt 2: same toggle, 20s hold

Same as above but held D3 for 20s instead of 3s, in case the dongle needs
longer to actually discharge/power down internally before the D0 write
brings it back. Same result: writes succeeded, connector still healthy,
**TV remained blank.**

## Root cause, confirmed via kernel log

`journalctl -k` contains a very specific message from the amdgpu driver:

```
amdgpu 0000:08:00.0: [drm] read_and_intersect_post_frl_lt_status: PCON TX link training has not finished.
```

**PCON** = Protocol Converter, the chip inside the dongle doing DP→HDMI 2.1
FRL conversion. This message appears **often** during normal operation
(12 times in one day of normal use, loosely correlating with routine
controller USB dock/undock events elsewhere on the same machine) without
any visible TV problem — these are harmless transient blips the driver's
own retry silently resolves. `card1-DP-1`'s `status`/`mode` sysfs fields do
**not** reflect the PCON's actual FRL completion state at all, which is why
checking them (as the existing boot-time `dp1-link-check.sh` does) missed
this failure entirely - see "Key finding" above.

What's different about a stuck occurrence: firing the debugfs
`trigger_hotplug` retry *after* the TV was already confirmed blank produced
a **new, fresh** "PCON TX link training has not finished" log line -
proving the retry mechanism does reach the dongle and does ask it to
retrain - and it **still failed**. So this isn't a host-side link
negotiation problem the driver can be nudged into retrying its way out of;
the dongle's own PCON transmitter state machine is genuinely wedged
internally, and no number of retrigger attempts from the host resolves it.

## Conclusion

Neither DPCD power-state toggle, nor a fresh debugfs hotplug retrigger
performed after the fact, actually resets the dongle's internal PCON state
once it's wedged. **A physical unplug/replug of the dongle (both ends,
~15-30s) remains the only known fix** for this failure mode, consistent
with the README's existing documentation - and now with a confirmed
mechanism (PCON chip state, not host-side link negotiation) rather than
just an inference. Don't re-attempt DPCD power toggling or extra retrigger
attempts blind - both are now ruled-out dead ends, not unknowns.

A resume-triggered version of `dp1-link-check.sh` (the "was considered but
not built" idea above) would need to grep `journalctl -k` for this exact
PCON message near the resume timestamp, not check `status`/`mode` - but
since even a same-session retrigger confirmed unable to recover a wedged
PCON, such a service could detect the failure but still couldn't fix it
without the physical power cycle. Not worth building - checked `lsusb` and the dongle has no separate USB
device/power path at all, only the DP connection, so there's no
alternate software-controllable power cycle available for it either.

## Update (2026-07-14): known upstream issue, chip identity, and a possible firmware fix

While investigating a separate spurious-suspend bug in the v3 dock-suspend
daemon, rapid back-to-back suspend/resume cycling (dozens of cycles over
~20 minutes) pushed this resume-link failure from "sometimes" to "every
single time" — consistent with the "repeatedly cycling suspend/resume in
quick succession makes this worse" warning already in the README. This
isn't a new failure mode, just much more frequent under stress-testing.

**Related upstream reports** (same `amdgpu` PCON/FRL code path, different
symptom):
- [ublue-os/bazzite#4532](https://github.com/ublue-os/bazzite/issues/4532) -
  VRR range reports `Min: 0, Max: 0` on a Ugreen DP-to-HDMI adapter (AMD RX
  9070 XT, otherwise-identical setup to this repo's RX 9060 XT). Log line
  `amdgpu: [drm] DP-HDMI FRL PCON supported` confirms the adapter is
  recognized as a PCON device.
- [ublue-os/bazzite#3634](https://github.com/ublue-os/bazzite/issues/3634) -
  identifies the actual chip: Ugreen's DP134(85564)/DP135(85596) adapters
  use a **Chrontel CH7218** PCON chipset. That VRR bug was traced to the
  kernel's VRR PCON whitelist missing the CH7218's chip ID; a patch was
  provided to add it.

Neither issue is about resume/suspend specifically, and neither mentions
needing to replug after waking - but both confirm this exact adapter's
PCON chip is a known-flaky spot in `amdgpu`'s driver support in general,
not something specific to this one unit.

**Possible fix not yet attempted: vendor firmware update.** Chrontel
provides an official Windows tool for the CH7218 on these exact adapter
models (DP134/85564, DP135/85596), addressing "HDR/VRR unavailability."
Key details:
- Tool: `Chrontel Chip FW Update Tool.exe`, distributed by Ugreen support
  as a `.rar` via a third-party (Mediafire) link - not independently
  verified/scanned, comes from an unofficial-looking host despite being
  the vendor's stated distribution channel.
- Flashes over the **DP AUX channel** (channel options: IIC/USB/AUX/SPI,
  select AUX) - the same raw AUX access already used in this repo's DPCD
  toggle attempts above (`/dev/drm_dp_aux0`), just via the vendor's
  Windows tool rather than a raw register write.
- Target firmware: `CH7218A-IMG.G000.07.00.54`.
- Requires: dongle connected to a Windows PC's DP output + a monitor,
  "Only Update" (not "Update and Shut Down") when prompted, ~2-3 minutes
  to flash, then unplug/reconnect.

**Not yet done:** confirming this repo's dongle is actually a DP134/85564
or DP135/85596 (model number not yet checked against the physical unit),
downloading/running the third-party tool, or testing whether a firmware
update changes the resume-retraining behavior specifically (the vendor's
stated fix is for HDR/VRR, not resume) - it's a real fix path since it's a
vendor tool for the confirmed chip, not another guess like the DPCD
attempts above, but distinct from a confirmed fix for *this* symptom.

**Better lead found: an upstream driver fix, not a dongle firmware fix.**
A contributor comment on
[ublue-os/bazzite#4532](https://github.com/ublue-os/bazzite/issues/4532)
(aarron-lee, ~2026-07-10) reports that on the `bazzite-deck:testing`
image, VRR now works correctly with the same Ugreen DP-to-HDMI adapter in
gamescope-session, with CEC and HDR still working, at 120Hz 1440p - fixed
by a kernel/driver update in the testing branch rather than a dongle
firmware flash. (Side note from that comment, not applicable here:
`inputplumber` had to be disabled to fix doubled controller inputs with a
DS5 controller - a DualSense-specific issue, not expected to affect the
8BitDo Ultimate 2 used in this repo.)

This is a meaningfully lower-risk path than the vendor firmware tool: no
third-party unsigned executable, and fully reversible (`rpm-ostree
rollback` / rebase back to the stable image tag). Not yet tested whether
the same driver update also fixes *this* repo's resume-retraining symptom
specifically (the report is about VRR, not resume) - this machine is
currently on the stable image (`bazzite-deck-gnome-43.20260420`, see
README), not `testing`.

## Update: frequency dropped sharply after fixing an unrelated bug

See [`docs/spurious-suspend-investigation.md`](spurious-suspend-investigation.md)
for the full story: Steam's own Deck-emulation idle-suspend timer was
causing frequent extra suspend/resume cycles (roughly, every wake after a
sleep longer than 1h30 immediately triggered another suspend). After
fixing that, this dongle's "needs a physical unplug/replug" symptom
stopped recurring for the user. The PCON training-failure mechanism
documented above is still real (confirmed via kernel log, not
hypothetical), but what looked like an inherent hardware limitation may
have actually been mostly this bug repeatedly stress-cycling the dongle -
consistent with the pre-existing "repeatedly cycling suspend/resume in
quick succession makes this worse" warning already in the README. Not
rigorously re-tested with many deliberate cycles post-fix; going on the
user's real-world usage not recurring.

## See also
[`README.md`](../README.md#known-limitations) — short summary.
