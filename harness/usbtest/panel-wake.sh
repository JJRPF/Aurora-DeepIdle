#!/bin/bash
# One deep sleep, then check the panel: brightness write and DRM connector state.
B=/sys/class/backlight/apple-panel-bl
S=${S:-20}
# s2idle is the default while the display fix is tested: ask for deep for this sleep only.
PREV=$(grep -o "\[[a-z0-9]*\]" /sys/power/mem_sleep | tr -d "[]")
echo deep | sudo -n tee /sys/power/mem_sleep >/dev/null
sync; sudo -n rtcwake -d rtc1 -m mem -s $S >/dev/null 2>&1
echo $PREV | sudo -n tee /sys/power/mem_sleep >/dev/null
sleep 5
v=$(cat $B/brightness)
if echo $v | sudo -n tee $B/brightness >/dev/null 2>/tmp/panel-wake.err; then w="write OK"; else w="write FAIL: $(cat /tmp/panel-wake.err)"; fi
c=/sys/class/drm/card1-eDP-1
echo "[$(date +%T)] $w | eDP status=$(cat $c/status) enabled=$(cat $c/enabled) dpms=$(cat $c/dpms)"
