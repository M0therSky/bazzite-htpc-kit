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

## See also
[`README.md`](../README.md#known-limitations) — short summary.
