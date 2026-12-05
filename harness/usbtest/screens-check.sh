#!/bin/bash
# GH-5: are both screens showing, without asking the owner?
#   bash screens-check.sh [<dmesg line to start from>]
# Checks: DRM connectors enabled + DPMS On, Hyprland monitors on, eDP backlight lit, no DCP power/link
# timeouts in the kernel log since the given line, and the HDMI monitor's own power mode over DDC/CI
# (VCP 0xD6: 0x01 = On; a monitor with no signal drops to standby, so read it again after a wait).
# Not provable from here: that the internal panel physically lights (no sensor). Prints SCREENS OK or lists failures.
FROM=${1:-1}; FAIL=()
for c in /sys/class/drm/card*-eDP-1 /sys/class/drm/card*-HDMI-A-1; do
	n=${c##*-}; [ -e "$c" ] || { FAIL+=("$n missing"); continue; }
	[ "$(cat $c/status)" = connected ] || FAIL+=("$n $(cat $c/status)")
	[ "$(cat $c/enabled)" = enabled ] || FAIL+=("$n not enabled")
	[ "$(cat $c/dpms)" = On ] || FAIL+=("$n dpms $(cat $c/dpms)")
done
H=$(hyprctl monitors -j 2>/dev/null | python3 -I -c 'import json,sys; print(" ".join(m["name"]+("" if m["dpmsStatus"] and not m["disabled"] else ":off") for m in json.load(sys.stdin)))' 2>/dev/null)
for m in eDP-1 HDMI-A-1; do [[ " $H " == *" $m "* ]] || FAIL+=("hyprland $m: ${H:-no answer}"); done
for b in /sys/class/backlight/*; do
	[ "$(cat $b/bl_power)" = 0 ] && [ "$(cat $b/actual_brightness)" -gt 0 ] || FAIL+=("backlight ${b##*/} off")
done
E=$(sudo -n dmesg | tail -n +$FROM | grep -iE "wait for power timed out|connector will be broken|set_digital_out_mode timed out|link training failed|dcp.*crashed")
[ -z "$E" ] || FAIL+=("kernel: $(echo "$E" | head -2 | tr '\n' ' ')")
BUS=$(basename "$(readlink -f /sys/class/drm/card*-HDMI-A-1/ddc 2>/dev/null)" 2>/dev/null)
if [ -n "$BUS" ]; then
	P=""; for i in 1 2 3; do P=$(timeout 15 sudo -n ddcutil --bus ${BUS#i2c-} getvcp D6 --terse 2>/dev/null | awk '$1=="VCP" && $2=="D6" {print $4}'); [ -n "$P" ] && break; sleep 2; done
	case "$P" in x01) ;; "") FAIL+=("HDMI monitor: no DDC answer") ;; *) FAIL+=("HDMI monitor power mode $P (not On)") ;; esac
else FAIL+=("HDMI: no DDC bus"); fi
if [ ${#FAIL[@]} -eq 0 ]; then echo "SCREENS OK (eDP + HDMI; monitor reports On over DDC)"; else printf 'SCREENS FAIL: %s\n' "${FAIL[@]}"; exit 1; fi
