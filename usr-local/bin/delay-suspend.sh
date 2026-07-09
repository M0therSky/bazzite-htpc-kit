#!/bin/bash
LOG="/tmp/controller-wakeup.log"
{
    echo "[$(date)] Delaying suspend by 20 seconds..."
    sleep 20
    echo "[$(date)] Proceeding with suspend."
} >> "$LOG" 2>&1
