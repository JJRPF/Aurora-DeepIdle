#!/bin/bash
# C98: aurora/main + the legacy GPU sleep commit that stops the firmware at the sleep commit, on the desktop.
# (C97 ran the earlier idle-at-prepare version; its pm_test=platform run hung this Mac, so T3 is devices only.)
# Run as the desktop user (needs WAYLAND_DISPLAY); uses sudo -n for rtcwake and pm_test.
#   T1 idle desktop deep sleeps after audio, T2 deep sleeps with GPU load running,
#   T3 a refused sleep (pm_test devices: refused before the commit), T4 a deep sleep after it.
# Audio goes only to the Headphones sink (no speaker playback).
set -u
OUT=${OUT:-$HOME/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths/docs/postwake/c98-run.log}
log() { echo "[$(date +%T)] $*" | tee -a "$OUT"; }
mark() { sudo -n sh -c "echo 'C98: $*' > /dev/kmsg"; }
gpu_lines() { sudo -n dmesg | grep -E "s2r: GPU|aurora 406400000.gpu|boot object resumes|suspend entry|suspend exit|falling back|failed to suspend|PM: .*error|asahi.*(fault|timeout|crash)" | tail -n "$1" | tee -a "$OUT"; }
sleep_once() { # $1 mode, $2 seconds
    sync; local t0=$(date +%s) m0=$(cut -d' ' -f1 /proc/uptime)
    sudo -n rtcwake -d rtc1 -m "$1" -s "$2" >/dev/null 2>&1; local rc=$?
    log "rtcwake -m $1 -s $2 rc=$rc wall=$(( $(date +%s) - t0 ))s uptime+$(awk -v a="$m0" '{printf "%.1f", $1-a}' /proc/uptime)s"
}
: > "$OUT"
# A reset during the test must land on the stock kernel, not the port entry or a menu.
sudo -n bash "$(dirname "$0")/limine-default.sh" stock | tee -a "$OUT"
# C100 reset on its first sleep ~40 s after boot: start no earlier than MINUP s of uptime.
MINUP=${MINUP:-180}; while [ "$(cut -d. -f1 /proc/uptime)" -lt "$MINUP" ]; do sleep 5; done
log "kernel $(uname -rv)"; log "mem_sleep: $(cat /sys/power/mem_sleep)"; log "cmdline: $(cat /proc/cmdline)"
sudo -n dmesg | grep -E "sleep-tested|deep sleep is the default|OS firmware" | head -3 | tee -a "$OUT"

SINK=$(wpctl status | sed -n '/Sinks:/,/Sources:/p' | grep -m1 Headphones | grep -oE '[0-9]+\.' | head -1 | tr -d .)
[ -n "$SINK" ] || { log "no Headphones sink, refusing to play audio"; exit 1; }
SND=/usr/share/sounds/freedesktop/stereo/complete.oga
log "audio: pw-play to Headphones sink $SINK"; pw-play --target "$SINK" --volume 0.2 "$SND"; log "pw-play rc=$?"

mark T1 idle; log "T1: idle desktop, 30 + 3 x 45 s"
for s in 30 45 45 45; do sleep_once mem $s; sleep 8; done; gpu_lines 30

mark T2 load; log "T2: GPU load (eglgears_wayland + es2gears_wayland), 3 x 30 s"
eglgears_wayland >/dev/null 2>&1 & G1=$!; es2gears_wayland >/dev/null 2>&1 & G2=$!; sleep 5
for s in 30 30 30; do sleep_once mem $s; sleep 6
    for p in $G1 $G2; do kill -0 $p 2>/dev/null && log "gears $p alive" || log "gears $p DIED"; done
done
kill $G1 $G2 2>/dev/null; wait 2>/dev/null; gpu_lines 30

for lvl in devices; do
    mark T3 $lvl; log "T3: pm_test=$lvl (refused before the commit)"
    echo $lvl | sudo -n tee /sys/power/pm_test >/dev/null
    sleep_once mem 10
    echo none | sudo -n tee /sys/power/pm_test >/dev/null
    eglgears_wayland >/dev/null 2>&1 & G=$!; sleep 4; kill -0 $G 2>/dev/null && log "gears after $lvl alive" || log "gears after $lvl DIED"; kill $G 2>/dev/null; wait 2>/dev/null
    gpu_lines 12
done

mark T4 after; log "T4: deep sleep after the refused ones, 30 s"
sleep_once mem 30; sleep 6; gpu_lines 10
pw-play --target "$SINK" --volume 0.2 "$SND"; log "pw-play after rc=$?"
log "CPUs online: $(cat /sys/devices/system/cpu/online)  wlan: $(cat /sys/class/net/wlan0/operstate 2>/dev/null)  hci0: $(ls /sys/class/bluetooth 2>/dev/null | tr '\n' ' ')"
log "suspend_stats success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail)"
sudo -n dmesg > "${OUT%.log}-dmesg.txt"
log "GPU errors this boot: $(sudo -n dmesg | grep -cE 'GPU is crashed|warm restart failed|stop failed|IOP power acknowledgment failed')"
log "C98 END"
