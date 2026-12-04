#!/bin/bash
# C99: 4 h of deep sleep on aurora/main + #4313, on battery, as N back-to-back sleeps of S s (the PMU RTC alarm
# can't be set more than ~3591 s ahead: alarm_offset_max), then the GPU, CPUs, radios, audio checked.
# Run detached as the desktop user: nohup bash c99-long-sleep.sh [seconds] [count] &
set -u
S=${1:-3580}
N=${2:-4}
OUT=${OUT:-$HOME/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths/docs/postwake/c99-run.log}
log() { echo "[$(date '+%F %T')] $*" | tee -a "$OUT"; }
bat() { echo "$(cat /sys/class/power_supply/*/capacity 2>/dev/null | head -1)% $(cat /sys/class/power_supply/*/status 2>/dev/null | head -1)"; }
: > "$OUT"
log "kernel $(uname -rv)"; log "mem_sleep: $(cat /sys/power/mem_sleep)"; log "battery before: $(bat)"
SINK=$(wpctl status | sed -n '/Sinks:/,/Sources:/p' | grep -m1 Headphones | grep -oE '[0-9]+\.' | head -1 | tr -d .)
[ -n "$SINK" ] && pw-play --target "$SINK" --volume 0.2 /usr/share/sounds/freedesktop/stereo/complete.oga && log "pw-play before ok (Headphones $SINK)"
for i in $(seq 1 $N); do
    sudo -n sh -c "echo 'C99: long sleep $i/$N, $S s' > /dev/kmsg"; sync
    t0=$(date +%s)
    sudo -n rtcwake -d rtc1 -m mem -s "$S" >/dev/null 2>&1; rc=$?
    log "sleep $i/$N: rtcwake -m mem -s $S rc=$rc wall=$(( $(date +%s) - t0 ))s battery $(bat) $(sudo -n dmesg | grep -o 'boot object resumes [0-9]* -> [0-9]*' | tail -1)"
    [ $rc = 0 ] || break
    sleep 15
done
sleep 10
log "battery after: $(bat)"
log "resumes: $(sudo -n dmesg | grep -o 'boot object resumes [0-9]* -> [0-9]*' | tail -1)"
sudo -n dmesg | grep -E "C99:|s2r: GPU|back from sleep|suspend entry|suspend exit|refused|failed to suspend|WARNING|BUG" | tail -12 | tee -a "$OUT"
eglgears_wayland >/dev/null 2>&1 & G=$!; sleep 5; kill -0 $G 2>/dev/null && log "GPU client runs after" || log "GPU client DIED"; kill $G 2>/dev/null; wait 2>/dev/null
[ -n "$SINK" ] && pw-play --target "$SINK" --volume 0.2 /usr/share/sounds/freedesktop/stereo/complete.oga && log "pw-play after ok"
log "CPUs online: $(cat /sys/devices/system/cpu/online)  wlan: $(cat /sys/class/net/wlan0/operstate 2>/dev/null)  hci0: $(ls /sys/class/bluetooth 2>/dev/null | tr '\n' ' ')"
log "GPU errors this boot: $(sudo -n dmesg | grep -cE 'GPU is crashed|warm restart failed|stop failed|IOP power acknowledgment failed')"
log "suspend_stats success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail)"
sudo -n dmesg > "${OUT%.log}-dmesg.txt"
log "C99 END"
