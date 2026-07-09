#!/bin/bash
# One-shot boot check: if the DP-1->HDMI dongle failed cold-boot FRL link
# training (known quirk, fails silently at ~6s into boot on this hardware),
# retry with a single software hotplug. Never loops/retries more than once,
# to avoid repeatedly stressing the dongle link chip.
LOG="/tmp/dp1-link-check.log"
{
    echo "[$(date)] Boot link check starting, waiting for driver own retry..."
    sleep 65
    CONNECTOR=$(ls -d /sys/class/drm/card*-DP-1 2>/dev/null | head -1)
    TRIGGER_DIR=$(find /sys/kernel/debug/dri -maxdepth 2 -iname "DP-1" 2>/dev/null | head -1)
    status=$(cat "$CONNECTOR/status" 2>/dev/null)
    mode=$(head -1 "$CONNECTOR/modes" 2>/dev/null)
    echo "[$(date)] connector=$CONNECTOR status=$status mode=$mode"
    if [ "$status" != "connected" ] || [ "$mode" = "640x480" ] || [ -z "$mode" ]; then
        echo "[$(date)] Link looks bad, triggering ONE software hotplug retry..."
        echo 1 > "$TRIGGER_DIR/trigger_hotplug" 2>>"$LOG"
        sleep 10
        status=$(cat "$CONNECTOR/status" 2>/dev/null)
        mode=$(head -1 "$CONNECTOR/modes" 2>/dev/null)
        echo "[$(date)] after retry: status=$status mode=$mode"
        if [ "$status" != "connected" ] || [ "$mode" = "640x480" ] || [ -z "$mode" ]; then
            echo "[$(date)] Still not linked after one retry. Not retrying further - manual replug likely needed."
        else
            echo "[$(date)] Link recovered after software hotplug retry."
        fi
    else
        echo "[$(date)] Link is fine, nothing to do."
    fi
} >> "$LOG" 2>&1
