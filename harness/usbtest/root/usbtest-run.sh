#!/bin/bash
# GH-5, runs inside the DeepTest RAM root (usbtest-run.service). One job per boot, then back to main.
#   /run/usbtest/job/job.sh    the job (copied from the drive's /deeptest/job by the initramfs); none = "hello"
#   /run/usbtest/job/topic     ntfy topic (default agent-notify)
#   /run/usbtest/job/keep      if present, do not reboot at the end (the deadline service still does)
# Every line also goes to the kernel log, so the Pi's kmsg stream has it if the Mac dies.
J=/run/usbtest/job
TOPIC=$(cat $J/topic 2>/dev/null || echo agent-notify)
LOG=/run/usbtest/run.log
SINK=${SINK:-http://192.168.1.112:8765/}   # the Pi's LAN log sink (s2rlog.service; no daily cap)
log() { echo "$(date '+%F %T') $*" | tee -a $LOG; echo "usbtest-run: $*" > /dev/kmsg; curl -sS -m 2 -o /dev/null -H "Title: log" --data-binary "$*" "$SINK" 2>/dev/null; }
push() {  # push <title> <body>: the Pi sink first (retried while the network comes up), ntfy.sh once as a best effort
    local i
    for i in $(seq 1 ${PUSH_TRIES:-45}); do
        if curl -fsS -m 8 -o /dev/null -H "Title: $1" --data-binary "$2" "$SINK" 2>/dev/null; then
            curl -fsS -m 6 -o /dev/null -H "Title: $1" -H "Tags: test_tube" --data-binary "$(printf '%s' "$2" | head -c 3500)" "https://ntfy.sh/$TOPIC" 2>/dev/null
            return 0
        fi
        curl -fsS -m 8 -o /dev/null -H "Title: $1" -H "Tags: test_tube" --data-binary "$2" "https://ntfy.sh/$TOPIC" 2>/dev/null && return 0
        sleep 2
    done
    echo "$(date '+%F %T') push failed: $1" | tee -a $LOG; return 1
}
facts() {
    echo "kernel $(uname -r), cpus $(cat /sys/devices/system/cpu/online), mem $(free -m | awk '/Mem/{print $2}') MB"
    echo "root: $(findmnt -no FSTYPE,OPTIONS / | cut -c1-80)"
    echo "disk mounts: $(findmnt -rno SOURCE,TARGET -t ext4,btrfs,vfat,apfs | tr '\n' ' ' | sed 's/^$/none/')"
    echo "nvme opened: $(grep -c nvme /proc/mounts) mounts; usb drive present: $([ -e /dev/disk/by-label/DEEPTEST_ROOT ] && echo yes || echo no)"
    echo "mem_sleep: $(cat /sys/power/mem_sleep 2>/dev/null); wdt: $(ls /sys/class/watchdog 2>/dev/null | tr '\n' ' ')$(cat /sys/class/watchdog/watchdog0/state 2>/dev/null) $(cat /sys/class/watchdog/watchdog0/timeout 2>/dev/null)s, systemd $(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null)"
    echo "wifi: $(ip -4 -o addr 2>/dev/null | awk '$2!="lo"{print $2, $4}' | tr '\n' ' ')"
    echo "cmdline: $(cut -c1-160 /proc/cmdline)"
}
# kernel log to the Pi over UDP (netconsole, s2rkmsg.service on the Pi), so a panic or SError is seen even with no /boot save
netcon() {
    local i ip
    for i in $(seq 1 90); do
        ip=$(ip -4 -o addr show wlan0 2>/dev/null | awk '{print $4}' | cut -d/ -f1)
        [ -n "$ip" ] && break; sleep 1
    done
    [ -n "$ip" ] || { log "netconsole: no wlan0 address"; return; }
    dmesg -n 8
    modprobe netconsole netconsole="6665@$ip/wlan0,6666@${SINK_IP:-192.168.1.112}/${SINK_MAC:-2c:cf:67:f0:7c:72}" 2>&1 | head -2
    log "netconsole: $(dmesg | grep -i netconsole | tail -1 | cut -c1-140)"
}
netcon &
log "start; $(facts | head -1)"
if [ -x $J/job.sh ]; then
    log "job: $(head -2 $J/job.sh | tail -1)"
    ( . $J/job.sh ) 2>&1 | tee -a $LOG
    log "job ended rc=${PIPESTATUS[0]}"
    push "DeepTest job ended" "$(tail -25 $LOG)"
else
    F=$(facts); log "hello job"; echo "$F" | tee -a $LOG
    push "DeepTest RAM root booted" "$F"
fi
# results onto the drive's small results partition, if the drive is (still) there
save() {
    local dev m=/run/usbtest/out d
    dev=$(blkid -L DEEPTEST_BOOT 2>/dev/null) || { log "results: no drive"; return; }
    mkdir -p $m; mount -t ext4 "$dev" $m 2>/dev/null || { log "results: mount failed"; return; }
    d=$m/results/$(date +%Y%m%d-%H%M%S); mkdir -p $d
    cp $LOG $d/run.log; dmesg > $d/dmesg.txt; journalctl -b --no-pager > $d/journal.txt 2>/dev/null
    cp -r /run/usbtest/job $d/job 2>/dev/null; [ -d /run/usbtest/results ] && cp -r /run/usbtest/results $d/
    sync; umount $m && log "results: saved to the drive"
}
save
[ -e $J/keep ] && { log "keep: not rebooting"; exit 0; }
log "rebooting to main in 15 s"
sleep 15
sync
systemctl reboot || echo b > /proc/sysrq-trigger
