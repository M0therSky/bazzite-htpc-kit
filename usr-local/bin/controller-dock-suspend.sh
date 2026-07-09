#!/bin/bash
# Suspends the PC when the 8BitDo Ultimate 2 controller is placed back on
# its charging dock. Triggered by udev on the USB "add" event specific to
# idProduct=6013 (the controller's docked/off state) - see
# 20-controller-dock-suspend.rules. idProduct=310b is the undocked/active
# state and is not matched by that rule at all.
#
# Two earlier attempts at this (see docs/dock-suspend-investigation.md in
# the repo) were abandoned after finding what looked like continuous
# spurious 6013<->310b cycling unrelated to the dock. A 2026-07-09 re-test
# found that cycling did not reproduce - the PID switch tracked real
# dock/undock events cleanly with zero noise, both idle and during active
# Steam Input gameplay. This script is deliberately simple as a result: no
# absence-duration debouncing (that's what broke v2 even though the
# underlying signal turned out to be fine) - just a boot-coldplay guard and
# a short re-check before acting.
set -euo pipefail

LOG="/tmp/controller-dock-suspend.log"
BOOT_GRACE=120
DEBOUNCE=5
DRY_RUN="${CONTROLLER_DOCK_SUSPEND_DRY_RUN:-0}"

log() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

uptime_s=$(cut -d. -f1 /proc/uptime)
if [ "$uptime_s" -lt "$BOOT_GRACE" ]; then
    log "Ignoring dock event (idProduct=6013) ${uptime_s}s after boot - coldplay replay, not a real dock."
    exit 0
fi

log "Dock event seen (idProduct=6013). Debouncing ${DEBOUNCE}s before acting..."
sleep "$DEBOUNCE"

still_docked=0
for dev in /sys/bus/usb/devices/*/idVendor; do
    dir="$(dirname "$dev")"
    [ "$(cat "$dev" 2>/dev/null)" = "2dc8" ] || continue
    [ "$(cat "$dir/idProduct" 2>/dev/null)" = "6013" ] && still_docked=1
done

if [ "$still_docked" -ne 1 ]; then
    log "Controller no longer shows idProduct=6013 after debounce - aborting, not suspending."
    exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
    log "DRY RUN: would suspend now."
else
    log "Suspending."
    systemctl suspend
fi
