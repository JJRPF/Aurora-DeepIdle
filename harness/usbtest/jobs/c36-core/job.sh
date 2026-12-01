#!/bin/bash
# C36 (GH-5, sleep-driver route) from B17 (GH-5 bisect): PMGR power-state diff, old kernel vs port kernel, same boot.bin (Aura 130, old route DT).
# The kernel's ps_dump=1 (kernel/power/psdump.c, debug) reads every apple,pmgr-pwrstate register before
# dpm_suspend_start and again at the pm_test=core point (after syscore_suspend, where psci would enter Aura),
# and prints "PSD <name>@<addr> <pre> <core>" after the resume. No firmware sleep: pm_test=core.
# Saved to main's /boot/deeptest/postwake/<ts>-b17-<kernel>/ (the R60A channel).
J=/run/usbtest/job; P=/sys/module/apple_sleep/parameters; PM=/sys/power
[ -f $J/env ] && . $J/env
# C36: the sleep driver's route (apple_sleep.deep=1 on the cmdline): what an untested SoC needs to reach the commit
[ -e $P/untested_commit ] && echo 1 > $P/untested_commit
[ -e $P/pmu_notes ] && echo 1 > $P/pmu_notes
# B26b: first the MSD reads one by one with no sleep (msdprobe.ko, old kernel only), so a read that would
# hang inside the suspend is named on netconsole instead; the sleep runs only if every read went through.
if [ -n "${MSDPROBE:-}" ] && [ "$(uname -r)" = 7.3.0-s2r73+ ]; then
    for i in $(seq 1 60); do lsmod | grep -q netconsole && break; sleep 1; done
    sleep 2; insmod $J/mod/msdprobe.ko which=7 delay_ms=10 >/dev/null 2>&1
    MP=$(dmesg | grep 'msdprobe: done' | tail -1)
    log "B26b msdprobe: ${MP:-NO done line (oops)}; $(dmesg | grep -c 'msdprobe: reading') reads"
    push "B26b MSDPROBE" "$(dmesg | grep -E 'msdprobe|Unable to handle|pc :' | sed -E 's/^\[ *[0-9.]+\] //')"
    [ -n "$MP" ] || { log "B26b: msdprobe failed, no sleep"; return 0; }
fi
w() { echo "$2" > "$1" 2>/dev/null || log "write of $2 to $1 FAILED"; }
grep -q deep $PM/mem_sleep || { log "no deep in mem_sleep, stopping"; return 0; }
w $PM/mem_sleep deep
V=$(tr -d '\0' < /proc/device-tree/chosen/asahi,m1n1-stage2-version 2>/dev/null)
log "B17 stage2 $V; psci $(dmesg | grep -i 'psci:' | head -3 | cut -c1-100 | tr '\n' '|'); apple-sleep bound: $(ls /sys/bus/platform/drivers/apple-sleep 2>/dev/null | grep -c '\.')"
S=/sys/module/pmgr_pwrstate/parameters/s2r_sleep_keep; [ -e $S ] && printf %s "afr,gpio,sep" > $S
# the scratch the notes and crumbs use, cleared so a later dump shows this run only
python3 -c 'import glob;n=sorted(glob.glob("/sys/bus/nvmem/devices/spmi_nvmem*"))[0]+"/nvmem";f=open(n,"r+b",buffering=0);f.seek(0x6004);f.write(bytes(36));f.seek(0x8308);f.write(bytes(8));f.seek(0x603e);f.write(bytes(0x22))' 2>&1 | head -2
K=/sys/module/apple_wdt/parameters/suspend_keepalive
[ -n "${KEEPALIVE:-}" ] && [ -e $K ] && w $K 1
WDT_P=/sys/module/apple_wdt/parameters/suspend_timeout; [ -e $WDT_P ] && echo 120 > $WDT_P
echo none > $PM/pm_test
# C31: the SIO axi2af tunables (macOS figs_1), applied by the old route's working runs (R52B..R56C) before the sleep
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
push "B17 axi2af" "$(tail -2 $LOG | head -1 | cut -c1-900)"
w() { echo "$2" > "$1" 2>/dev/null || log "write of $2 to $1 FAILED"; }
fi
# C27: the enclave. Nothing loads apple-sep in this root (its node is enabled by the module), so the port's
# commit-time SEP stop (pm_shim) never registered and the SEP stayed up through every commit. The old route's
# working runs bound it and waited for its idle word (0x1000030f) first.
if [ -n "${SEP:-}" ]; then
    [ -d /sys/module/apple_sep ] || modprobe apple-sep 2>&1 | tail -1 | while read l; do log "modprobe apple-sep: $l"; done
    SB=; for i in $(seq 1 30); do SB=$(ls -d /sys/bus/platform/drivers/apple_sep/*.sep 2>/dev/null | head -1); [ -n "$SB" ] && break; sleep 1; done
    sleep ${SEP_SETTLE:-30}
    log "SEP> module=$([ -d /sys/module/apple_sep ] && echo y || echo n) bound=${SB:-none}; $(dmesg | grep -iE 'apple_sep|sep:|enclave' | tail -4 | cut -c1-140 | tr '\n' '|')"
    push "B17 SEP" "$(tail -1 $LOG | cut -c1-900)"
fi
[ -n "${WAKE_MASK:-}" ] && w $P/t6020_wake_mask $WAKE_MASK
[ -n "${OBSERVER_MS:-}" ] && w $P/observer_ms $OBSERVER_MS
for dev in ${UNBIND_DEVS:-}; do   # "aurora/406400000.gpu": driver/device unbound before the sleep (C2: the G14X GPU refuses a real sleep)
    d=/sys/bus/platform/drivers/${dev%%/*}; dv=/sys/bus/platform/devices/${dev#*/}
    # C13: unbound before its probe had run, it bound later and refused the sleep. An override no driver
    # matches keeps it unbound whenever the probe comes; then it is unbound if it already was bound.
    echo usbtest-none > $dv/driver_override 2>/dev/null || log "driver_override of $dev FAILED"
    for i in $(seq 1 30); do
        [ -e $dv/driver ] && echo ${dev#*/} > $d/unbind 2>/dev/null
        [ -e $dv/driver ] || break
        sleep 1
    done
    if [ -e $dv/driver ]; then log "unbind $dev FAILED after 30 s: stopping"; push "B17 unbind failed" "$dev still bound"; return 0; fi
    log "unbound $dev (try $i)"
done
# The old route's working jobs (R61R..R62X): PCIe endpoint drivers unbound (the wake rescans them) and the
# USB-C controllers' wakeup off, so genpd powers them down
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
fi
# Bisect by driver: every device bound to each driver in UNBIND_DRV, in that order (users before providers)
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
nv() { ls /sys/class/nvme 2>/dev/null | wc -l; }
log "B17 kernel $(uname -r); keepalive=$(cat $K 2>&1); nvme=$(nv); online $(cat /sys/devices/system/cpu/online)"
RTC=/sys/class/rtc/rtc0
[ -e $RTC/wakealarm ] || { log "no wakealarm on $(cat $RTC/name 2>&1): stopping, nothing would wake the sleep"; push "B17 no wakealarm" "$(dmesg | grep -iE 'rtc|spmi' | tail -5 | cut -c1-120)"; return 0; }
for dev in ${UNBIND_DEVS:-}; do [ -e /sys/bus/platform/devices/${dev#*/}/driver ] && log "$dev bound again before the sleep"; done
dmesg -C
echo ${PMTEST:-platform} > $PM/pm_test
push "B17 BEGIN pm_test=${PMTEST:-platform}" "$(uname -r) ps_dump=$(cat /sys/module/kernel/parameters/ps_dump 2>&1)"
[ "${PMTEST:-platform}" = none ] && { echo 0 > $RTC/wakealarm; echo +${WAKE_S:-30} > $RTC/wakealarm; }
echo mem > $PM/state; rc=$?
echo none > $PM/pm_test
log "B17 END rc=$rc; PSD lines $(dmesg | grep -c ' PSD ')"
push "B17 END rc=$rc" "$(tail -1 $LOG)"
PWD_=/run/postwake; mkdir -p $PWD_; dmesg > $PWD_/dmesg.txt; dmesg | grep -E ' (PSD|MSD) ' | sed -E 's/^\[ *[0-9.]+\] //' > $PWD_/psd.txt
cp $LOG $PWD_/ 2>/dev/null; cat /proc/cmdline > $PWD_/cmdline.txt
BD=$(blkid -L OMARCHY_BOOT 2>/dev/null); [ -n "$BD" ] || BD=$(findfs LABEL=OMARCHY_BOOT 2>/dev/null); [ -n "$BD" ] || BD=$(ls /dev/disk/by-label/OMARCHY_BOOT 2>/dev/null); WOK=0
{ echo "BD=$BD"; blkid 2>&1 | head -20; grep -E 'nvme|boot' /proc/mounts; ls -l /dev/disk/by-label 2>&1; } >> $PWD_/mount.err
[ -n "$BD" ] && blockdev --setrw "$BD" 2>>$PWD_/mount.err
if [ -n "$BD" ] && mkdir -p /mnt/pwboot && mount -t ext4 -o rw,noatime "$BD" /mnt/pwboot 2>>$PWD_/mount.err; then
    OUT=/mnt/pwboot/deeptest/postwake/$(date +%Y%m%d-%H%M%S)-b17-$(uname -r)
    mkdir -p "$OUT" && cp -a $PWD_/. "$OUT"/ && sync && WOK=1
    umount /mnt/pwboot || WOK=0
fi
[ -n "$BD" ] && blockdev --setro "$BD" 2>/dev/null
log "B17 saved=$WOK mount.err: $(head -c 600 $PWD_/mount.err 2>/dev/null | tr '\n' '|')"; push "B17 PSD" "$(cat $PWD_/psd.txt)"; push "B17 PMSEQ" "$(dmesg | grep -E 'PM: calling|PM: .*returned [^0]|Disabling non-boot|Enabling non-boot|psci:|PM: suspend|PM: resume|apple-sleep|cold for sleep' | sed -E 's/^\[ *[0-9.]+\] //; s/ @ [0-9]+, parent: .*//')"; push "B17 DMESG" "$(dmesg)"; push "B17 saved=$WOK" "$(tail -1 $LOG)"
sleep 8
log "SLP> $(dmesg | grep -E 'apple-sleep|T6020|dry run|refused|committed|woke|wake status|S2RTEST|SMC|PM: suspend|PM: resume|Suspended for|timekeeping' | sed -E 's/^\[ *([0-9.]+)\] /\1 /' | cut -c1-150 | tr '\n' '|' | cut -c1-3500)"
log "DEV> nvme=$(nv); ANS booted=$(dmesg | grep -c 'ANS booted successfully'); sio: $(dmesg | grep -E 'apple-sio' | cut -c1-120 | tail -3 | tr '\n' '|'); aic/irq: $(dmesg | grep -iE 'irq.*(nobody|disabl)|aic' | tail -3 | cut -c1-120 | tr '\n' '|')"
log "ERR> $(dmesg -l err,crit,alert,emerg | wc -l): $(dmesg -l err,crit,alert,emerg | cut -c1-130 | head -12 | tr '\n' '|')"
log "WARN> $(dmesg | grep -cE 'WARNING:|BUG:|Oops|Call trace'): $(dmesg | grep -E 'WARNING:|BUG:|Oops' | cut -c1-140 | head -4 | tr '\n' '|')"
dd if=/dev/nvme0n1 of=/dev/null bs=1M count=64 iflag=direct 2>&1 | tail -1 | while read l; do log "NVME read> $l"; done
log "B17 done"
