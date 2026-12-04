#!/bin/bash
# Hammer the controller with Write Class of Device (0x0c24) for 3 s after each
# wake, inside hci_bcm4377's ~2.5 s post-sleep firmware boot.
N=${N:-10}
for i in $(seq 1 $N); do
  sync; sudo -n rtcwake -d rtc1 -m mem -s 20 >/dev/null 2>&1
  for d in 0 0.3 0.6 0.9 1.2 1.5 1.8 2.1 2.4 2.7; do (sleep $d; sudo -n timeout 4 btmgmt --index 0 class 1 $((4 + RANDOM % 3)) >/dev/null 2>&1) & done
  sleep 12
  echo "[$(date +%T)] after $i: hci=[$(ls /sys/class/bluetooth | tr '\n' ' ')] driver=[$(basename "$(readlink /sys/bus/pci/devices/0000:01:00.1/driver)" 2>/dev/null)]"
  [ -n "$(ls /sys/class/bluetooth)" ] || break
done
