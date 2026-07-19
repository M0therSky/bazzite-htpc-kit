#!/bin/bash
# Delay chosen to land BEFORE gamescope's own ~5s DPMS-forcing timeout
# (hhd's overlay plugin gives up forcing the screen off after ~5s and
# un-blanks it) - real suspend needs to happen first, or the screen
# visibly flashes back on for the gap between the two. 8s measured a
# real ~3s visible flash; 4s should land before the ~5s DPMS timeout.
# Originally 20s - this was for the controller to power down cleanly
# before the USB bus loses power (see README); not empirically re-tested
# at 4s for that purpose, only for eliminating the DPMS flash.
LOG="/tmp/controller-wakeup.log"
{
    echo "[$(date)] Delaying suspend by 4 seconds..."
    sleep 4
    echo "[$(date)] Proceeding with suspend."
} >> "$LOG" 2>&1
