#!/bin/bash
# GH-5 desktop bisect: stop groups of userspace, run the staged dry run at one level, start them again if it returns.
#   sudo bash bisect-userspace.sh "<groups>" [level]      groups: wm audio bt wifi misc (space separated)
# A hang is logged by staged-dryrun.sh (BEGIN with no END); the dog / owner resets it.
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
# env: MODS="wifi bt audio media usb" unloads those drivers too; UNBIND_GPU=1 unbinds the GPU (needs wm stopped)
U="sudo -u jjr XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus systemctl --user"
if [ -z "$BISECT_UNIT" ]; then   # re-run as a transient system service: stopping the graphical session must not kill this script
    exec systemd-run --unit=s2r-bisect --collect -E BISECT_UNIT=1 -E "MODS=$MODS" -E "UNBIND_GPU=$UNBIND_GPU" -E "HOLD=$HOLD" /bin/bash "$(readlink -f "$0")" "$@"
fi
G=" $1 "; LEVEL=${2:-platform}
H=$(cd "$(dirname "$0")" && pwd)
LOG=/home/jjr/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths/docs/postwake/staged-$(date +%Y%m%d-%H%M%S).log
export LOG
echo "$(date +%T) bisect groups:$G level $LEVEL" >> "$LOG"; sync -f "$LOG"
[[ $G == *" misc "* ]]  && $U stop owed.service mac-autobrightness.service superwhisper.service power-log.service omarchy-audio-watchdog.service omarchy-asahi-mic.service 2>/dev/null
[[ $G == *" audio "* ]] && { $U stop omarchy-audio-watchdog.service pipewire-pulse.service wireplumber.service pipewire.service pipewire.socket pipewire-pulse.socket 2>/dev/null; systemctl stop speakersafetyd.service; }
[[ $G == *" bt "* ]]    && systemctl stop bluetooth.service
[[ $G == *" wifi "* ]]  && systemctl stop NetworkManager.service iwd.service
[[ $G == *" wm "* ]]    && $U stop wayland-wm@hyprland.desktop.service
# kernel-side groups (MODS="wifi bt audio media usb"): unload the drivers, log what refused
declare -A M=( [wifi]="brcmfmac_wcc brcmfmac brcmutil" [bt]="hci_bcm4377" [audio]="snd_soc_macaudio snd_soc_cs42l84 snd_soc_tas2764 snd_soc_aop snd_soc_apple_mca apple_admac" [media]="apple_isp apple_avd ane_t6021 ane_h16_preload ane_h16_program ane_h16_load ane_h16_hwx" [usb]="xhci_plat_hcd dwc3_apple dwc3" )
for g in $MODS; do for m in ${M[$g]}; do modprobe -r $m 2>/dev/null || echo "$(date +%T) rmmod $m refused" >> "$LOG"; done; done
echo "$(date +%T) mods:$MODS gpu_unbind:${UNBIND_GPU:-0}" >> "$LOG"
echo "$(date +%T) stopped, running" >> "$LOG"; sync -f "$LOG"
sleep 3
HOLD=${HOLD:-0} KEEPALIVE=1 SKIP=1 DEADMAN=60 UNBIND_GPU=${UNBIND_GPU:-} bash $H/staged-dryrun.sh "$LEVEL"
echo "$(date +%T) returned, restarting services" >> "$LOG"
[[ $G == *" wifi "* ]]  && systemctl start iwd.service NetworkManager.service
[[ $G == *" bt "* ]]    && systemctl start bluetooth.service
[[ $G == *" audio "* ]] && { systemctl start speakersafetyd.service; $U start pipewire.socket pipewire-pulse.socket pipewire.service wireplumber.service pipewire-pulse.service; }
[[ $G == *" wm "* ]]    && $U start wayland-wm@hyprland.desktop.service
