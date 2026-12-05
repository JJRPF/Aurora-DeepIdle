#!/bin/bash
# One deep sleep, then check the panel: brightness write and DRM connector state.
B=/sys/class/backlight/apple-panel-bl
S=${S:-20}
sync; sudo -n rtcwake -d rtc1 -m mem -s $S >/dev/null 2>&1
sleep 5
v=$(cat $B/brightness)
if echo $v | sudo -n tee $B/brightness >/dev/null 2>/tmp/panel-wake.err; then w="write OK"; else w="write FAIL: $(cat /tmp/panel-wake.err)"; fi
c=/sys/class/drm/card1-eDP-1
echo "[$(date +%T)] $w | eDP status=$(cat $c/status) enabled=$(cat $c/enabled) dpms=$(cat $c/dpms)"
