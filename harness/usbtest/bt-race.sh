#!/bin/bash
# try to hit the post-wake recovery window with a Write Class of Device (0x0c24)
for i in $(seq 1 ${N:-8}); do
  sync; sudo -n rtcwake -d rtc1 -m mem -s 20 >/dev/null 2>&1
  sudo -n timeout 5 btmgmt --index 0 class 1 $((4 + i % 2)) >/dev/null 2>&1 &
  sleep 12
  echo "[$(date +%T)] after $i: hci=[$(ls /sys/class/bluetooth | tr '\n' ' ')] driver=[$(basename "$(readlink /sys/bus/pci/devices/0000:01:00.1/driver)" 2>/dev/null)]"
  [ -n "$(ls /sys/class/bluetooth)" ] || break
done
