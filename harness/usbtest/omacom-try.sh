#!/bin/bash
# GH-5 C105: one test boot of an Omarchy-branch stage 2 (omacom/m1n1 carry/edgeB6-7.3 = edgeB5 + aura#639,
# #659, #663) on the DEFAULT kernel entry (/OmarchyAurora), then back to the persisted default boot.bin.
#   sudo bash omacom-try.sh arm [<boot-test.bin>]  one-shot loader + test image + PMU flag a5; limine untouched
#   sudo bash omacom-try.sh restore                persist the default boot.bin again (aura main 193dcca3, 742fbd5f)
#   sudo bash omacom-try.sh status
# A test chain that hangs is reset by the loader's 120 s watchdog; that next boot falls back to the true stock
# boot.bin (it can boot, but not deep-sleep): run restore afterwards in every case.
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
H=$(cd "$(dirname "$0")" && pwd); BB=$H/bootbin.sh
E=/boot/efi/m1n1; LOADER=$E/boot-loader-oneshot.bin.bak-129
TEST=${2:-/home/jjr/Work/psci-test/omacom-b6/boot-omacom-edgeB6.bin}
GOOD=/home/jjr/Work/psci-test/boot-daily-auramain.bin; GOODSHA=742fbd5ff732efd6
case "${1:-}" in
arm)
	[ -s "$TEST" ] || { echo "no test image $TEST"; exit 1; }
	[ "$(sha256sum $GOOD | cut -c1-16)" = $GOODSHA ] || { echo "default image $GOOD changed"; exit 1; }
	[ -s $LOADER ] || { echo "no one-shot loader on the ESP"; exit 1; }
	bash $BB install $LOADER
	# install copies the old boot.bin over boot-stock.bin; the loader falls back to boot-stock.bin: put the true stock back
	cp $E/boot-stock.bin.bak-r62y $E/boot-stock.bin.new && sync -f $E/boot-stock.bin.new && mv -f $E/boot-stock.bin.new $E/boot-stock.bin
	[ "$(sha256sum $E/boot-stock.bin | cut -c1-16)" = 8166bf503562e46c ] || { echo 'boot-stock.bin is not the true stock'; exit 1; }
	bash $BB test "$TEST"
	[ "$(sha256sum $E/boot-test.bin | cut -c1-16)" = "$(sha256sum $TEST | cut -c1-16)" ] || { echo "boot-test.bin mismatch"; exit 1; }
	bash $BB flag set
	grep -n '^default_entry' /boot/efi/limine.conf
	bash $BB status ;;
restore)
	bash $BB flag clear || true
	bash $BB persist $GOOD
	[ "$(sha256sum $E/boot.bin | cut -c1-16)" = $GOODSHA ] || { echo "boot.bin is not the default image"; exit 1; }
	bash $BB status ;;
status) bash $BB status ;;
*) echo "usage: $0 arm [<boot-test.bin>] | restore | status"; exit 1 ;;
esac
