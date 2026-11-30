#!/bin/bash
# P1: the sleep.c port's pm_test levels, in the RAM root (no desktop, no disk). A line is pushed BEFORE each level, so a hang still leaves the level it died in.
# LEVELS (default "devices platform processors core none") and SKIP (dbg_skip mask) come from /run/usbtest/job/env if present.
J=/run/usbtest/job; P=/sys/module/apple_sleep/parameters; PM=/sys/power
[ -f $J/env ] && . $J/env
LEVELS=${LEVELS:-devices platform processors core none}
PUSH_TRIES=8
log "P1 kernel $(uname -r); deep=$(cat $P/deep) untested_commit=$(cat $P/untested_commit); mem_sleep $(cat $PM/mem_sleep); LEVELS=$LEVELS SKIP=${SKIP:-0}"
grep -q deep $PM/mem_sleep || { log "no deep in mem_sleep, stopping"; return 0; }
w() { echo "$2" > "$1" 2>/dev/null || log "write of $2 to $1 FAILED"; }
w $PM/mem_sleep deep
w $P/pmu_notes 0
SN=/sys/module/macsmc/parameters/sleep_notices
[ -n "${SMC_NOTICES:-}" ] && w $SN $SMC_NOTICES
log "macsmc sleep_notices: $(cat $SN 2>&1)"
[ -n "${SKIP:-}" ] && w $P/dbg_skip $SKIP
K=/sys/module/apple_wdt/parameters/suspend_keepalive
if [ -n "${KEEPALIVE:-}" ]; then [ -e $K ] && w $K 1; log "wdt keepalive: $(cat $K 2>&1)"; push "P1 setup" "wdt keepalive: $(cat $K 2>&1); dbg_skip $(cat $P/dbg_skip); $(tail -2 $LOG | tr '
' '|')"; fi
[ -e $P/deadman_s ] && w $P/deadman_s ${DEADMAN:-60} && log "dead-man $(cat $P/deadman_s) s"
for drv in ${UNBIND:-}; do   # UNBIND="apple-sio rtkit-helper": drivers unbound before the run, to bisect
    for d in /sys/bus/*/drivers/$drv; do [ -d $d ] || continue
        for l in $d/*; do [ -L $l ] && [ -e $l/driver ] && echo "$(basename $l)" > $d/unbind && log "unbound $drv $(basename $l)"; done
    done
    done
echo 1 > $PM/pm_print_times; echo 1 > $PM/pm_debug_messages 2>/dev/null
WDT_P=/sys/module/apple_wdt/parameters/suspend_timeout; [ -e $WDT_P ] && echo 120 > $WDT_P
run_levels() {
    for lv in $LEVELS; do
        echo $lv > $PM/pm_test || { log "pm_test $lv rejected"; continue; }
        log "BEGIN level=$lv"; push "P1 BEGIN $lv" "$(tail -3 $LOG)"
        echo mem > $PM/state; rc=$?
        log "END level=$lv rc=$rc; online $(cat /sys/devices/system/cpu/online); $(dmesg | grep -E 'apple-sleep|dry run' | tail -2 | cut -c1-160 | tr '\n' '|')"
        sleep 3
    done
}
# MODULES="aurora snd_soc_macaudio hci_bcm4377": each is loaded in turn (modprobe pulls its dependencies) and the levels run after each,
# so a dead-man reset names the module whose presence makes the sleep hang. Empty: just the levels.
MODS_BEFORE=$(awk '{print $1}' /proc/modules | tr '\n' ' ')
log "modules at start: $(awk '{print $1}' /proc/modules | sort | tr '\n' ' ')"
D=/sys/kernel/debug/dynamic_debug/control; mount -t debugfs none /sys/kernel/debug 2>/dev/null
for m in apple_sart nvme_apple apple_rtkit; do echo "module $m +p" > $D 2>/dev/null; done
log "dyndbg: $(grep -cE 'sart|nvme_apple|rtkit' $D 2>&1) sites"
SEL() { dmesg | grep -E 'nvme-apple 34bcc|apple-sart 34bc' | sed -E 's/nvme-apple 34bcc0000.nvme: /N /; s/apple-sart 34bc50000.sart: /S /; s/RTKit: //; s/^\[ *([0-9.]+)\]/\1/' | grep -vE 'Starting system endpoint|Discovered endpoint|PM: calling|returned [0-9]+ after|will remove|cleared entry' | cut -c1-90 | tr '\n' '|'; }
DRV=$(basename "$(readlink /sys/bus/platform/devices/34bcc0000.nvme/driver)")
log "stage U: unbind and rebind nvme-apple ($DRV), no suspend"
dmesg -C; echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/unbind; sleep 2; echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/bind; sleep 4
A=$(SEL); log "U> ${A:0:1400}"
log "stage S: s2idle, pm_test platform"
dmesg -C; echo s2idle > $PM/mem_sleep; echo platform > $PM/pm_test; echo mem > $PM/state; echo "s2idle rc=$?" >> /dev/null; sleep 4
A=$(SEL); log "S> ${A:0:1400}"
echo deep > $PM/mem_sleep; dmesg -C

echo deep > $PM/mem_sleep
echo 0 > $PM/pm_print_times; echo 0 > $PM/pm_debug_messages 2>/dev/null   # the ring must not wrap over the ANS lines
nv() { ls /sys/class/nvme 2>/dev/null | wc -l; }
for sk in ${SWEEP:-0}; do   # one value per boot: ANS stays dead after a failed deep level, a rebind does not revive it
    echo $sk > $P/dbg_skip
    [ -e /sys/bus/platform/devices/34bcc0000.nvme/driver ] && { echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/unbind; sleep 1; }
    dmesg -C
    echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/bind 2>/dev/null; sleep 3
    pre="$(dmesg | grep -c 'ANS booted successfully')/nvme$(nv)"
    [ -n "${NVME_OFF:-}" ] && { echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/unbind; sleep 1; log "nvme-apple unbound for the deep level"; }
    echo platform > $PM/pm_test; echo mem > $PM/state; rc=$?
    sleep 4
    [ -n "${NVME_OFF:-}" ] && { dmesg -C; echo 34bcc0000.nvme > /sys/bus/platform/drivers/$DRV/bind; sleep 4; }
    post="$(dmesg | grep -c 'ANS booted successfully')/nvme$(nv)"; bad=$(dmesg | grep -c 'ANS did not boot'); ack=$(dmesg | grep -c 'IOP power acknowledgment failed')
    log "SMC> $(dmesg | grep -E 'S2RTEST|SMC did not|SMC notice|refused|BUG: using|apple-sio|ANS did not boot|IOP power ack|ANS booted|waiting for IOP' | sed -E 's/^\[ *([0-9.]+)\] [^:]*: /\1 /' | cut -c1-90 | tr '\n' '|')"
    log "SKIP=$sk: after rebind booted/ctrl=$pre; after deep platform level booted/ctrl=$post, did-not-boot=$bad ack-fail=$ack rc=$rc"
done
log "RESULT> $(grep -E '^[0-9: -]+ SKIP=' $LOG | sed -E 's/^[0-9: -]+//; s/after rebind booted.ctrl=//; s/after deep platform level booted.ctrl=//' | cut -c1-80 | tr '\n' '|')"
sleep 6
B=$(dmesg | grep -E '^\[ *[0-9]\.' | grep -E 'nvme-apple 34bcc|apple-sart 34bc' | sed -E 's/nvme-apple 34bcc0000.nvme: /N /; s/apple-sart 34bc50000.sart: /S /; s/RTKit: //; s/^\[ *([0-9.]+)\]/\1/' | grep -vE 'Starting system endpoint|Discovered endpoint' | cut -c1-100 | tr '\n' '|')
log "BOOT> ${B:0:3000}"
A=$(dmesg | grep -E '^\[ *(1[5-9]|[2-9][0-9])\.' | grep -E 'nvme-apple 34bcc|apple-sart 34bc' | sed -E 's/nvme-apple 34bcc0000.nvme: /N /; s/apple-sart 34bc50000.sart: /S /; s/RTKit: //; s/^\[ *([0-9.]+)\]/\1/' | grep -vE 'Starting system endpoint|Discovered endpoint' | cut -c1-110 | tr '\n' '|')
log "ANS> ${A:0:3300}"
dmesg | grep -cE 'apple-sart 34bc.*(will remove|cleared)' | while read n; do log "ANS> sart remove/clear lines: $n"; done
for m in ${MODULES:-}; do
    had=no; grep -q "^${m//-/_} " /proc/modules && had=yes
    modprobe $m && log "loaded $m (was already loaded: $had; $(lsmod | wc -l) modules; $(awk '{print $1}' /proc/modules | sort | comm -13 <(echo $MODS_BEFORE | tr ' ' '\n' | sort) - | tr '\n' ' '))" || { log "modprobe $m failed"; continue; }
    sleep 5; run_levels
    done
echo none > $PM/pm_test
log "P1 done; errors: $(dmesg -l err,crit,alert,emerg | wc -l); last: $(dmesg -l err,crit,alert,emerg | tail -3 | cut -c1-120 | tr '\n' '|')"
# D2: the GPU stays bound; its legacy sleep_prepare (RTKit idle) and sleep_complete (wake on a dry level) run
log "GPU> driver=$(basename $(readlink /sys/bus/platform/devices/406400000.gpu/driver 2>/dev/null) 2>/dev/null); $(dmesg | grep -E '406400000.gpu.*(s2r|sleep|idle|wake|crash|fault|error|refus)' | tail -6 | cut -c1-150 | tr '\n' '|')"
push "D2 GPU" "$(tail -1 $LOG | cut -c1-1500)"
