#!/bin/bash
# C49 (GH-5): T6020 Linux sleep driver commit with apple_pmp.defer_commit=0 so PMP
# stops cleanly in suspend_late via apple_rtkit_sleep_stop() (matching working B28,
# 22 ms, zero errors) while SEP (enclave) and SIO (0x01 OK in C47) stay on their
# normal commit paths. Full B28 env parity.
J=/run/usbtest/job; P=/sys/module/apple_sleep/parameters; PM=/sys/power
[ -f $J/env ] && . $J/env
w() { echo "$2" > "$1" 2>/dev/null || log "write of $2 to $1 FAILED"; }
grep -q deep $PM/mem_sleep || { log "no deep in mem_sleep, stopping"; return 0; }
w $PM/mem_sleep deep
w $P/pmu_notes 1
# Clear scratch bytes used by telemetry (avoids 0x6004, 0x600f, 0x6010, 0x601d..0x601f, 0x6020, 0x6027)
python3 -c 'import glob;n=sorted(glob.glob("/sys/bus/nvmem/devices/spmi_nvmem*"))[0]+"/nvmem";f=open(n,"r+b",buffering=0);f.seek(0x6005);f.write(bytes(10));f.seek(0x6011);f.write(bytes(12));f.seek(0x6021);f.write(bytes(6));f.seek(0x8308);f.write(bytes(8))' 2>&1 | head -2
w $P/untested_commit 1
[ -n "${T6020_REPLAY:-}" ] && w $P/t6020_replay $T6020_REPLAY
[ -n "${ASC_LATE:-}" ] && w $P/t6020_asc_late $ASC_LATE
[ -n "${T6020_WAKE_MASK:-}" ] && w $P/t6020_wake_mask $T6020_WAKE_MASK
[ -n "${T6020_RAISE_ON:-}" ] && w $P/t6020_raise_on $T6020_RAISE_ON
[ -n "${T6020_SIO_CPU_OFF:-}" ] && w $P/t6020_sio_cpu_off $T6020_SIO_CPU_OFF
PMP_P=/sys/module/apple_pmp/parameters/defer_commit
[ -n "${PMP_DEFER_COMMIT:-}" ] && w $PMP_P $PMP_DEFER_COMMIT
log "C49 params: replay=$(cat $P/t6020_replay 2>&1) asc_late=$(cat $P/t6020_asc_late 2>&1) wake_mask=$(cat $P/t6020_wake_mask 2>&1) raise_on=$(cat $P/t6020_raise_on 2>&1) sio_cpu_off=$(cat $P/t6020_sio_cpu_off 2>&1) pmp_defer=$(cat $PMP_P 2>&1)"
K=/sys/module/apple_wdt/parameters/suspend_keepalive
[ -n "${KEEPALIVE:-}" ] && [ -e $K ] && w $K 1
[ -e $P/deadman_s ] && w $P/deadman_s ${DEADMAN:-90}
WDT_P=/sys/module/apple_wdt/parameters/suspend_timeout; [ -e $WDT_P ] && echo 120 > $WDT_P
echo none > $PM/pm_test
if [ -n "${AXI2AF:-}" ]; then
w() { $J/mmio-read $1 1 2>/dev/null | awk '{print $2}'; }
AX=0x39a000000
AXB="afnc2 words before: $(for a in 0x290280160 0x290280168 0x290280170 0x290280178; do printf '%s ' "$(w $a)"; done)"
AXL=
for t in "0x0 0x3 0x1" "0xc 0xfffff 0xd" "0x10 0xfffff 0xc" "0x14 0xfff 0x1" "0x18 0xfff 0x1" "0x1c 0xfff 0x3" "0x20 0xfff 0x3" "0x24 0xfff 0x3" "0x28 0xfff 0x3" "0x2c 0xfff 0x3" \
         "0x108 0x3 0x1" "0x10c 0xfffff 0xd" "0x110 0xfffff 0xc" "0x114 0xfff 0x1" "0x118 0xfff 0x1" "0x11c 0xfff 0x3" "0x120 0xfff 0x3" "0x124 0xfff 0x3" "0x128 0xfff 0x3" "0x12c 0xfff 0x3" \
         "0x400 0xc00103ff 0xc0010010" "0xa00 0x1ffffff 0x1ffffff"; do
    set -- $t; a=$(printf '0x%x' $((AX+$1))); old=$(w $a)
    [ -n "$old" ] || { AXL="$AXL read-failed:$a"; continue; }
    new=$(printf '0x%x' $(( ((old & ~$2) | $3) & 0xffffffff )))
    $J/mmio-write $a $new >/dev/null 2>&1 || AXL="$AXL write-failed:$a"
    AXL="$AXL $1:$old>$(w $a)"
done
log "AXI> $AXL"
log "AXI> $AXB; after: $(for a in 0x290280160 0x290280168 0x290280170 0x290280178; do printf '%s ' "$(w $a)"; done)"
push "C49 axi2af" "$(tail -2 $LOG | head -1 | cut -c1-900)"
w() { echo "$2" > "$1" 2>/dev/null || log "write of $2 to $1 FAILED"; }
fi
if [ -n "${SEP:-}" ]; then
    [ -d /sys/module/apple_sep ] || modprobe apple-sep 2>&1 | tail -1 | while read l; do log "modprobe apple-sep: $l"; done
    SB=; for i in $(seq 1 30); do SB=$(ls -d /sys/bus/platform/drivers/apple_sep/*.sep 2>/dev/null | head -1); [ -n "$SB" ] && break; sleep 1; done
    sleep ${SEP_SETTLE:-60}
    log "SEP> module=$([ -d /sys/module/apple_sep ] && echo y || echo n) bound=${SB:-none}; $(dmesg | grep -iE 'apple_sep|sep:|enclave' | tail -4 | cut -c1-140 | tr '\n' '|')"
    push "C49 SEP" "$(tail -1 $LOG | cut -c1-900)"
fi
[ -n "${OBSERVER_MS:-}" ] && w $P/observer_ms $OBSERVER_MS
for dev in ${UNBIND_DEVS:-}; do
    d=/sys/bus/platform/drivers/${dev%%/*}; dv=/sys/bus/platform/devices/${dev#*/}
    echo usbtest-none > $dv/driver_override 2>/dev/null || log "driver_override of $dev FAILED"
    for i in $(seq 1 30); do
        [ -e $dv/driver ] && echo ${dev#*/} > $d/unbind 2>/dev/null
        [ -e $dv/driver ] || break
        sleep 1
    done
    if [ -e $dv/driver ]; then log "unbind $dev FAILED after 30 s: stopping"; push "C49 unbind failed" "$dev still bound"; return 0; fi
    log "unbound $dev (try $i)"
done
RTC=/sys/class/rtc/rtc0
[ -e $RTC/wakealarm ] || { log "no wakealarm on $(cat $RTC/name 2>&1): stopping"; push "C92 no wakealarm" "$(dmesg | grep -iE 'rtc|spmi' | tail -5 | cut -c1-120)"; return 0; }
irq_sum() { grep -iE 'rtc|macsmc-rtc|spmi' /proc/interrupts | awk '{for(i=2;i<=NF;i++) if($i~/^[0-9]+$/) s+=$i} END{print s+0}'; }
pmu_mark() { python3 -c "import glob;n=sorted(glob.glob('/sys/bus/nvmem/devices/spmi_nvmem*'))[0]+'/nvmem';f=open(n,'r+b',buffering=0);f.seek(0x6027);f.write(bytes([$1]));f.seek(0x8309);f.write(bytes([$1]))" 2>/dev/null || true; }
IRQ0=$(irq_sum)
echo 0 > $RTC/wakealarm; echo +2 > $RTC/wakealarm
sleep 4
WA1=$(cat $RTC/wakealarm 2>/dev/null || true)
IRQ1=$(irq_sum)
echo 0 > $RTC/wakealarm; echo +2 > $RTC/wakealarm
sleep 4
WA2=$(cat $RTC/wakealarm 2>/dev/null || true)
IRQ2=$(irq_sum)
log "C92 rtc-selftest: irq=$IRQ0->$IRQ1->$IRQ2 wa1='${WA1}' wa2='${WA2}' RuntimeWatchdogUSec=$(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null)"
push "C92 rtc-selftest" "$(tail -1 $LOG)"
if [ "$IRQ1" -le "$IRQ0" ] || [ "$IRQ2" -le "$IRQ1" ] || [ -n "$WA1" ] || [ -n "$WA2" ]; then
    log "C92 rtc-selftest FAILED (irq=$IRQ0->$IRQ1->$IRQ2 wa1='$WA1' wa2='$WA2'); aborting before sleep"
    push "C92 rtc-selftest FAILED" "$(tail -1 $LOG)"
    return 0
fi

if [ -n "${PCI_UNBIND:-}" ]; then
    for b in 0000:01:00.0 0000:01:00.1 0000:02:00.0; do
        [ -e /sys/bus/pci/devices/$b/driver ] && echo $b > /sys/bus/pci/devices/$b/driver/unbind 2>/dev/null
    done
    log "PCI> unbound: $(for b in 0000:01:00.0 0000:01:00.1 0000:02:00.0; do [ -e /sys/bus/pci/devices/$b ] && printf '%s=%s ' $b $([ -e /sys/bus/pci/devices/$b/driver ] && echo bound || echo free); done)"
fi
if [ -n "${USB_NOWAKE:-}" ]; then
    for dev in 702280000.usb b02280000.usb f02280000.usb; do
        for f in /sys/bus/platform/devices/$dev/power/wakeup /sys/bus/platform/devices/$dev/xhci-hcd.*/power/wakeup; do
            [ -e "$f" ] && echo disabled > "$f"
        done
    done
    log "USB_NOWAKE applied"
fi
if [ -n "${UNBIND_DRV:-}" ]; then
    UL=
    for drv in $UNBIND_DRV; do
        dd=/sys/bus/platform/drivers/$drv; [ -d $dd ] || { UL="$UL $drv:none"; continue; }
        for dv in $dd/*.*; do
            [ -e "$dv" ] || continue
            n=$(basename $dv); echo usbtest-none > /sys/bus/platform/devices/$n/driver_override 2>/dev/null
            timeout 20 sh -c "echo $n > $dd/unbind" 2>/dev/null; UL="$UL $drv/$n:$([ -e /sys/bus/platform/devices/$n/driver ] && echo STILL || echo off)"
        done
    done
    log "DRV> unbound:$UL"
    push "unbind" "$(tail -1 $LOG | cut -c1-1500)"
fi
echo 1 > $PM/pm_print_times
# C92 split: usbcore.autosuspend=-1 only (no apple_sep reload)
[ -e /sys/module/usbcore/parameters/autosuspend ] && echo -1 > /sys/module/usbcore/parameters/autosuspend
log "C92 usbcore.autosuspend=$(cat /sys/module/usbcore/parameters/autosuspend 2>&1)"
# C92: keep NVMe ext4 (LABEL=OMARCHY_BOOT) mounted READ-ONLY across SLP_S2R (zero write risk)
BD_RO=$(timeout 10 blkid -L OMARCHY_BOOT 2>/dev/null || true)
[ -n "$BD_RO" ] || BD_RO=$(timeout 10 findfs LABEL=OMARCHY_BOOT 2>/dev/null || true)
if [ -n "$BD_RO" ] && mkdir -p /mnt/testro && mount -t ext4 -o ro "$BD_RO" /mnt/testro; then
    timeout 15 dd if="$BD_RO" of=/dev/null bs=1M count=64 2>&1 | tail -1 | while read l; do log "C92 pre-sleep read: $l"; done
    log "C92 mounted $BD_RO ro at /mnt/testro"
else
    log "C92 mount $BD_RO ro FAILED"
fi
[ -r /sys/kernel/debug/pm_genpd/pm_genpd_summary ] && log "C92 genpd_on: $(awk '/\ton\t|  on  /{printf "%s ", $1}' /sys/kernel/debug/pm_genpd/pm_genpd_summary)"
# C92: open and then release the audio devices once, as a desktop audio server does at login (DjDeveloperr/muness: NCO channel programmed then disabled blocks the sleep)
modprobe snd_soc_macaudio 2>/dev/null; sleep 3
log "C92 aplay -l: $(aplay -l 2>&1 | tr '\n' '|' | cut -c1-700)"
log "C92 nco clocks before: $(grep -i nco /sys/kernel/debug/clk/clk_summary 2>&1 | tr -s ' ' | cut -c1-120 | tr '\n' '|' | cut -c1-800)"
aplay -l 2>/dev/null | sed -nE 's/^card ([0-9]+):.*device ([0-9]+):.*/\1 \2/p' | while read c d; do
    timeout 15 aplay -q -D plughw:$c,$d -d 1 -f S16_LE -r 48000 -c 2 /dev/zero 2>&1 | head -2 | tr '\n' ' ' | while read l; do log "C92 aplay plughw:$c,$d: $l"; done
    log "C92 aplay plughw:$c,$d rc=${PIPESTATUS[0]}"
done
sleep 2
log "C92 nco clocks after release: $(grep -i nco /sys/kernel/debug/clk/clk_summary 2>&1 | tr -s ' ' | cut -c1-120 | tr '\n' '|' | cut -c1-800)"
nv() { ls /sys/class/nvme 2>/dev/null | wc -l; }
log "C49 kernel $(uname -r); untested_commit=$(cat $P/untested_commit) deadman=$(cat $P/deadman_s 2>&1) keepalive=$(cat $K 2>&1) pmp_defer=$(cat $PMP_P 2>&1); nvme=$(nv); online $(cat /sys/devices/system/cpu/online)"
dmesg -C
( sleep ${HARD_FAILSAFE_S:-180}; echo "C92 hard-deadline ${HARD_FAILSAFE_S:-180}s" > /dev/kmsg; echo 1 > /proc/sys/kernel/sysrq; echo b > /proc/sysrq-trigger; reboot -f ) &
FS_PID=$!
t0=$(date +%s.%N); m0=$(cut -d' ' -f1 /proc/uptime)
for try in 1 2 3; do
    echo 0 > $RTC/wakealarm; echo +${WAKE_S:-30} > $RTC/wakealarm
    log "C92 BEGIN commit (try $try): alarm $(cat $RTC/wakealarm) now $(date +%s)"
    echo mem > $PM/state; rc=$?
    [ $rc = 0 ] && break
    log "REFUSED try $try rc=$rc: $(dmesg | grep -E 'PM: |refused|failed|returns -|wakeup|abort|apple-sleep|apple_pmp|apple_sep' | grep -v 'calling\|returned 0' | tail -12 | sed -E 's/^\[ *([0-9.]+)\] /\1 /' | cut -c1-150 | tr '\n' '|')"
    dmesg -C; sleep 5
done
t1=$(date +%s.%N); m1=$(cut -d' ' -f1 /proc/uptime)
pmu_mark 0x90
log "C92 END rc=$rc wall=$(awk "BEGIN{print $t1 - $t0}") s, monotonic=$(awk "BEGIN{print $m1 - $m0}") s; online $(cat /sys/devices/system/cpu/online)"
log "SLP> $(dmesg | grep -E 'apple-sleep|T6020|dry run|refused|committed|woke|wake status|S2RTEST|SMC|PM: suspend|PM: resume|Suspended for|timekeeping|apple_pmp' | sed -E 's/^\[ *([0-9.]+)\] /\1 /' | cut -c1-150 | tr '\n' '|' | cut -c1-3500)"
log "DEV> nvme=$(nv); ANS booted=$(dmesg | grep -c 'ANS booted successfully'); sio: $(dmesg | grep -E 'apple-sio' | cut -c1-120 | tail -3 | tr '\n' '|'); aic/irq: $(dmesg | grep -iE 'irq.*(nobody|disabl)|aic' | tail -3 | cut -c1-120 | tr '\n' '|')"
log "NVME dmesg> $(dmesg | grep -iE 'nvme|ans|apple-sart|pcie-apple' | tail -25 | sed -E 's/^\[ *([0-9.]+)\] /\1 /' | cut -c1-140 | tr '\n' '|')"
log "ERR> $(dmesg -l err,crit,alert,emerg | wc -l): $(dmesg -l err,crit,alert,emerg | cut -c1-130 | head -12 | tr '\n' '|')"
log "WARN> $(dmesg | grep -cE 'WARNING:|BUG:|Oops|Call trace'): $(dmesg | grep -E 'WARNING:|BUG:|Oops' | cut -c1-140 | head -4 | tr '\n' '|')"
timeout 15 dd if=/dev/nvme0n1 of=/dev/null bs=1M count=64 iflag=direct 2>&1 | tail -1 | while read l; do log "NVME read> $l"; done
if mountpoint -q /mnt/testro 2>/dev/null; then
    umount /mnt/testro 2>&1 || true
    log "C92 testro umount=$?"
fi
pmu_mark 0x91
PWD_=/run/postwake; mkdir -p $PWD_; dmesg > $PWD_/dmesg.txt
cp $LOG $PWD_/ 2>/dev/null; cat /proc/cmdline > $PWD_/cmdline.txt
grep "NVME read>" $LOG > $PWD_/nvme.txt 2>/dev/null || true
BD=$(timeout 10 blkid -L OMARCHY_BOOT 2>/dev/null); [ -n "$BD" ] || BD=$(timeout 10 findfs LABEL=OMARCHY_BOOT 2>/dev/null); [ -n "$BD" ] || BD=$(ls /dev/disk/by-label/OMARCHY_BOOT 2>/dev/null); WOK=0
[ -n "$BD" ] && timeout 10 blockdev --setrw "$BD" 2>>$PWD_/mount.err
if [ -n "$BD" ] && mkdir -p /mnt/pwboot && timeout 15 mount -t ext4 -o rw,noatime "$BD" /mnt/pwboot 2>>$PWD_/mount.err; then
    pmu_mark 0x92
    OUT=/mnt/pwboot/deeptest/postwake/$(date +%Y%m%d-%H%M%S)-c92-$(uname -r)
    mkdir -p "$OUT" && timeout 15 cp -a $PWD_/. "$OUT"/ && timeout 15 sync && WOK=1
    timeout 15 umount /mnt/pwboot || WOK=0
    pmu_mark 0x93
fi
[ -n "$BD" ] && timeout 10 blockdev --setro "$BD" 2>/dev/null
log "C92 saved=$WOK"
if [ -n "${PCI_UNBIND:-}" ] && [ -d /sys/bus/pci/drivers/brcmfmac ] && [ -e /sys/bus/pci/devices/0000:01:00.0 ]; then
    [ -e /sys/bus/pci/devices/0000:01:00.0/driver ] || timeout 10 sh -c "echo 0000:01:00.0 > /sys/bus/pci/drivers/brcmfmac/bind" 2>/dev/null || true
    for i in $(seq 1 15); do
        ip route 2>/dev/null | grep -q default && break
        sleep 1
    done
fi
push "C92 END rc=$rc saved=$WOK" "$(grep -E 'C92 END|NVME read>|C92 saved=' $LOG | tr '\n' ' | ' | cut -c1-1200)"
# Restore boot-stock.bin.bak-r62y -> boot.bin so post-test Omarchy boot has writable efivarfs
ESP_DEV=/dev/nvme0n1p4
if [ -b "$ESP_DEV" ] && timeout 10 blockdev --setrw "$ESP_DEV" 2>/dev/null && mkdir -p /mnt/esp && timeout 15 mount -t vfat -o rw "$ESP_DEV" /mnt/esp 2>/dev/null; then
    if [ -s /mnt/esp/m1n1/boot-stock.bin.bak-r62y ]; then
        cp -f /mnt/esp/m1n1/boot-stock.bin.bak-r62y /mnt/esp/m1n1/boot.bin.new && sync -f /mnt/esp/m1n1/boot.bin.new && mv -f /mnt/esp/m1n1/boot.bin.new /mnt/esp/m1n1/boot.bin && sync
        log "C92 esp boot.bin restored to boot-stock.bin.bak-r62y"
    fi
    timeout 15 umount /mnt/esp 2>/dev/null || true
    timeout 10 blockdev --setro "$ESP_DEV" 2>/dev/null || true
fi
kill $FS_PID 2>/dev/null || true
log "C92 done"
