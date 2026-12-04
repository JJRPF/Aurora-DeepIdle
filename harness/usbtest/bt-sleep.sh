#!/bin/bash
# GH-5: Bluetooth (hci_bcm4377) across deep sleeps on the default boot. N sleeps of S s; after each: hci0 present?,
# a 'bluetoothctl show' power state, and the driver's post-sleep lines. Never touches limine or boot.bin.
set -u
N=${N:-6}; S=${S:-30}; OUT=${OUT:-$HOME/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths/docs/postwake/bt-sleep.log}
log() { echo "[$(date +%T)] $*" | tee -a "$OUT"; }
: > "$OUT"; log "kernel $(uname -r) stage2 $(tr -d '\0' < /proc/device-tree/chosen/asahi,m1n1-stage2-version 2>/dev/null) mem_sleep $(cat /sys/power/mem_sleep)"
mark=$(sudo -n dmesg | tail -1 | sed 's/^\[ *\([0-9.]*\)\].*/\1/')
for i in $(seq 1 "$N"); do
    sync; t0=$(date +%s); sudo -n rtcwake -d rtc1 -m mem -s "$S" >/dev/null 2>&1; rc=$?
    sleep 10
    hci=$(ls /sys/class/bluetooth 2>/dev/null | tr '\n' ' '); drv=$(basename "$(readlink /sys/bus/pci/devices/0000:01:00.1/driver 2>/dev/null)" 2>/dev/null)
    pw=$(timeout 5 bluetoothctl show 2>/dev/null | awk '/Powered:/ {print $2}')
    log "sleep $i rc=$rc wall=$(( $(date +%s) - t0 ))s hci=[$hci] driver=[$drv] powered=[$pw]"
    sudo -n dmesg | awk -v m="$mark" '{ t=$0; sub(/^\[ */, "", t); sub(/\].*/, "", t); if (t+0 > m+0) print }' | grep -E "hci0|bcm4377|resumes" | tee -a "$OUT" | tail -0
    mark=$(sudo -n dmesg | tail -1 | sed 's/^\[ *\([0-9.]*\)\].*/\1/')
    [ -n "$hci" ] || { log "hci0 gone after sleep $i"; break; }
done
log "suspend_stats success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail)"
log "BT END"
