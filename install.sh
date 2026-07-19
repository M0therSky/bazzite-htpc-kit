#!/bin/bash
# Reapplies the Bazzite HTPC/gaming-PC customizations documented in README.md.
# Run as root on a freshly-installed / factory-reset Bazzite system.
#
# Safe to re-run: every step either overwrites its own file or is idempotent.
set -euo pipefail

CEC_TOOLBOX_COMMIT="002446fd44bab65c5bd0cfba3b41a1e9e24edc03"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (e.g. sudo ./install.sh)." >&2
    exit 1
fi

echo "== Controller USB wakeup (wake PC from suspend via 8BitDo Ultimate 2 USB activity) =="
install -Dm644 "$REPO_DIR/etc/udev/rules.d/10-wakeup.rules" /etc/udev/rules.d/10-wakeup.rules
install -Dm755 "$REPO_DIR/usr-local/bin/delay-suspend.sh" /usr/local/bin/delay-suspend.sh
install -Dm644 "$REPO_DIR/etc/systemd/system/delay-suspend.service" /etc/systemd/system/delay-suspend.service

echo "== Controller dock-triggered auto-suspend (suspend PC when controller is docked) =="
install -Dm644 "$REPO_DIR/etc/udev/rules.d/20-controller-dock-suspend.rules" /etc/udev/rules.d/20-controller-dock-suspend.rules
install -Dm755 "$REPO_DIR/usr-local/bin/controller-dock-suspend.sh" /usr/local/bin/controller-dock-suspend.sh
install -Dm644 "$REPO_DIR/etc/systemd/system/controller-dock-suspend.service" /etc/systemd/system/controller-dock-suspend.service

echo "== DP-1 cold-boot link-training mitigation =="
install -Dm755 "$REPO_DIR/usr-local/bin/dp1-link-check.sh" /usr/local/bin/dp1-link-check.sh
install -Dm644 "$REPO_DIR/etc/systemd/system/dp1-link-check.service" /etc/systemd/system/dp1-link-check.service

echo "== cec-toolbox (TV power/input control via HDMI-CEC) =="
if ! command -v cec-ctl >/dev/null; then
    echo "WARNING: cec-ctl not found. Install the v4l-utils/libcec package providing it first." >&2
fi
WORKDIR="$(mktemp -d)"
git clone https://github.com/Lawstorant/cec-toolbox.git "$WORKDIR/cec-toolbox"
git -C "$WORKDIR/cec-toolbox" checkout "$CEC_TOOLBOX_COMMIT"

install -Dm755 "$WORKDIR/cec-toolbox/cec-toolbox" /usr/local/bin/cec-toolbox
mkdir -p /usr/local/share/cec-toolbox/input-daemon
install -Dm644 "$WORKDIR/cec-toolbox/input-daemon/"*.py /usr/local/share/cec-toolbox/input-daemon/

for f in cec-toolbox-suspend cec-toolbox-wakeup cec-toolbox-poweroff; do
    install -Dm644 "$REPO_DIR/etc/systemd/system/$f.service" "/etc/systemd/system/$f.service"
done
rm -rf "$WORKDIR"

echo "== Reloading udev & systemd =="
udevadm control --reload
systemctl daemon-reload

echo "== Enabling services =="
systemctl reenable delay-suspend.service dp1-link-check.service \
    cec-toolbox-suspend.service cec-toolbox-wakeup.service cec-toolbox-poweroff.service

echo "== Registering this device as a CEC playback device =="
/usr/local/bin/cec-toolbox configure || echo "WARNING: cec-toolbox configure failed - check /dev/cec0 exists (needs the DP-to-HDMI dongle connected)." >&2

cat <<'EOF'

Done. Manual steps this script cannot do for you:

1. BIOS: enable S3 sleep. On this board no separate "USB Wake" toggle was
   needed once S3 was on (PME wakeup was already enabled at the firmware
   level for the USB controller) - if wake-by-controller doesn't work,
   look for "ErP Ready" / "Deep Sleep Control" and make sure they're
   DISABLED (they cut USB power during sleep).

2. Verify the controller wakes the PC:
     cat /sys/bus/usb/devices/usb3/power/wakeup    # should print "enabled"
   If your controller enumerates on a different USB bus after reinstall,
   edit /etc/udev/rules.d/10-wakeup.rules and replace "usb3" accordingly
   (check with `lsusb` + `readlink -f /sys/bus/usb/devices/usbN`).

3. Controller dock-triggered auto-suspend is now enabled: docking the
   controller (idProduct switches to 6013) suspends the PC after a 5s
   debounce + re-check, unless it's within 120s of boot (coldplay guard).
   Note this also fires if the controller powers off on its own away from
   the dock (low battery, manual power-off), not just on a real dock -
   idProduct 6013 means "controller off", which the dock causes but isn't
   the only cause of.

4. Steam setting (not something this script can set): Big Picture/Deck UI
   -> Settings -> Power has a "suspend after idle" timer. Set it to
   "Never" - its idle counter doesn't account for time spent actually
   suspended, so any sleep longer than the threshold causes an immediate
   spurious re-suspend on next wake. This repo's own dock-triggered
   auto-suspend (step 3 above) already covers the "I'm done" case -
   see docs/spurious-suspend-investigation.md.

5. Known hardware quirks that this repo does NOT fully fix (see README):
   - The DP-to-HDMI dongle can need a manual physical unplug/replug after
     boot or resume if the picture doesn't come back - this dropped off
     sharply after fixing the Steam idle-suspend issue above (step 4),
     so do that first if you haven't. Software workarounds (link
     retrigger, DPCD power toggle) were tried and ruled out for the
     remaining cases - see docs/dp1-resume-link-investigation.md.
EOF
