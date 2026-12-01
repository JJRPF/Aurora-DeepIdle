#!/bin/bash
# B26 (GH-5): psdump's MSD reads one at a time on the live old kernel (no sleep); netconsole names the read that hangs.
J=/run/usbtest/job
for i in $(seq 1 60); do lsmod | grep -q netconsole && break; sleep 1; done
log "B26 netconsole $(lsmod | grep -c netconsole); $(uname -r)"
sleep 3
for w in 1 2 4; do
    log "B26 which=$w start"
    insmod $J/mod/msdprobe.ko which=$w 2>&1 | tail -1
    log "B26 which=$w done: $(dmesg | grep 'msdprobe: done' | tail -1 | cut -c1-120)"
done
push "B26 MSDPROBE" "$(dmesg | grep msdprobe | sed -E 's/^\[ *[0-9.]+\] //')"
log "B26 END"
