#!/bin/bash
# GH-5: rebuild the default UKI (/EFI/Linux/omarchy_linux-aurora-main.efi, limine /OmarchyAurora) around
# the SAME kernel and cmdline it has now, with a fresh initramfs from the installed modules
# (to pick up a new appledrm.ko). Never takes the kernel from the build tree (that Image is a later build),
# unless KIMAGE=<Image> names a new kernel on purpose (then install its modules first: the initramfs and
# the appledrm check use /lib/modules).
#   sudo bash stage-main-uki.sh build     build + verify in /var/lib/deepidle/uki-build/<stamp>, ESP untouched
#   sudo bash stage-main-uki.sh install   install the last verified build (backup of the live UKI kept first)
#   sudo bash stage-main-uki.sh rollback  put the backed-up UKI and its hash back
# Every step must pass before the ESP is touched (rule after the 2026-12-04 install mistake).
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
KREL=7.3.0-port+
ESP=/boot/efi; CONF=$ESP/limine.conf; OUT=$ESP/EFI/Linux/omarchy_linux-aurora-main.efi
B=/var/lib/deepidle/uki-build; BAK=/var/lib/deepidle/esp-backup
mkdir -p $B $BAK /var/lib/deepidle/limine-backup
die() { echo "stage-main-uki: $*"; exit 1; }
hash_in_conf() { grep -oE 'omarchy_linux-aurora-main\.efi#[0-9a-f]+' $CONF | head -1 | cut -d# -f2; }

case "${1:-}" in
build)
	D=$B/$(date +%Y%m%d-%H%M%S); mkdir -p $D
	[ "$(b2sum $OUT | cut -d' ' -f1)" = "$(hash_in_conf)" ] || die "live UKI does not match limine's hash"
	if [ -n "${KIMAGE:-}" ]; then cp "$KIMAGE" $D/Image; else objcopy -O binary --only-section=.linux "$OUT" $D/Image; fi
	objcopy -O binary --only-section=.cmdline "$OUT" $D/cmdline.raw
	tr -d '\0' < $D/cmdline.raw | sed 's/[[:space:]]*$//' > $D/cmdline
	[ -s $D/Image ] || die "no kernel in the live UKI"
	grep -q 'root=UUID=' $D/cmdline || die "no root= in the live cmdline"
	strings $D/Image | grep -m1 "Linux version $KREL" > $D/kver || die "kernel is not $KREL"
	mkinitcpio -k $KREL -g $D/initramfs.img > $D/mkinitcpio.log 2>&1 || true
	grep -E "==> ERROR" $D/mkinitcpio.log | grep -v mt7932_fullmac && die "mkinitcpio errors (see $D/mkinitcpio.log)" || true
	[ -s $D/initramfs.img ] || die "initramfs failed"
	mkdir -p $D/x; (cd $D/x && lsinitcpio -x ../initramfs.img usr/lib/modules/$KREL/kernel/drivers/gpu/drm/apple/appledrm.ko 2>/dev/null) || true
	M=$(find $D/x -name 'appledrm.ko*' | head -1); [ -n "$M" ] || die "appledrm not in the initramfs"
	case $M in *.zst) zstd -qdf "$M" -o $D/appledrm.ko ;; *.xz) xz -dc "$M" > $D/appledrm.ko ;; *.gz) gzip -dc "$M" > $D/appledrm.ko ;; *) cp "$M" $D/appledrm.ko ;; esac
	cmp -s $D/appledrm.ko /lib/modules/$KREL/kernel/drivers/gpu/drm/apple/appledrm.ko || die "initramfs appledrm differs from the installed one"
	ukify build --linux $D/Image --initrd $D/initramfs.img --cmdline "$(cat $D/cmdline)" --uname $KREL --output $D/main.efi > $D/ukify.log 2>&1 || die "ukify failed"
	objcopy -O binary --only-section=.linux $D/main.efi $D/check.Image; cmp -s $D/Image $D/check.Image || die "kernel changed in the new UKI"
	objcopy -O binary --only-section=.cmdline $D/main.efi $D/check.cmdline; [ "$(tr -d '\0' < $D/check.cmdline | sed 's/[[:space:]]*$//')" = "$(cat $D/cmdline)" ] || die "cmdline changed"
	NEED=$(( $(stat -c %s $D/main.efi) + 1048576 )); AVAIL=$(df --output=avail -B1 $ESP | tail -1)   # the .new copy sits beside the live UKI
	[ $NEED -lt $AVAIL ] || die "UKI too big for the ESP ($NEED > $AVAIL)"
	b2sum $D/main.efi | cut -d' ' -f1 > $D/main.efi.b2
	ln -sfn $D $B/last
	echo "built $D: UKI b2 $(cut -c1-8 $D/main.efi.b2), $(cat $D/kver | cut -c1-60), appledrm sha $(sha256sum $D/appledrm.ko | cut -c1-16)"
	;;
install)
	D=$(readlink -f $B/last); [ -s $D/main.efi ] && [ -s $D/main.efi.b2 ] || die "no verified build"
	[ "$(b2sum $D/main.efi | cut -d' ' -f1)" = "$(cat $D/main.efi.b2)" ] || die "build changed since verification"
	OLDH=$(hash_in_conf); [ "$(b2sum $OUT | cut -d' ' -f1)" = "$OLDH" ] || die "live UKI does not match limine's hash"
	[ $(( $(stat -c %s $D/main.efi) + 1048576 )) -lt $(df --output=avail -B1 $ESP | tail -1) ] || die "no room on the ESP for the .new copy"
	cp -a $OUT $BAK/omarchy_linux-aurora-main.efi.${OLDH:0:8}; cmp -s $OUT $BAK/omarchy_linux-aurora-main.efi.${OLDH:0:8} || die "backup failed"
	echo "${OLDH}" > $B/rollback.hash
	cp -a $CONF /var/lib/deepidle/limine-backup/limine.conf.before-stage-$(date +%Y%m%d-%H%M%S)
	NEWH=$(cat $D/main.efi.b2)
	cp $D/main.efi $OUT.new && sync -f $OUT.new
	[ "$(b2sum $OUT.new | cut -d' ' -f1)" = "$NEWH" ] || { rm -f $OUT.new; die "copy to the ESP corrupted"; }
	mv -f $OUT.new $OUT && sync -f $OUT
	sed -i "s/omarchy_linux-aurora-main\.efi#$OLDH/omarchy_linux-aurora-main.efi#$NEWH/" $CONF
	[ "$(hash_in_conf)" = "$NEWH" ] || die "limine hash not updated (backup in /var/lib/deepidle/limine-backup)"
	limine-enroll-config >/dev/null
	echo "installed UKI ${NEWH:0:8} (previous ${OLDH:0:8} in $BAK); default entry: $(grep ^default_entry $CONF)"
	;;
rollback)
	OLDH=$(cat $B/rollback.hash); F=$BAK/omarchy_linux-aurora-main.efi.${OLDH:0:8}
	[ "$(b2sum $F | cut -d' ' -f1)" = "$OLDH" ] || die "backup $F does not match $OLDH"
	CURH=$(hash_in_conf)
	cp $F $OUT.new && sync -f $OUT.new && mv -f $OUT.new $OUT && sync -f $OUT
	sed -i "s/omarchy_linux-aurora-main\.efi#$CURH/omarchy_linux-aurora-main.efi#$OLDH/" $CONF
	[ "$(hash_in_conf)" = "$OLDH" ] || die "limine hash not restored"
	limine-enroll-config >/dev/null
	echo "rolled back to UKI ${OLDH:0:8}"
	;;
*) echo "usage: $0 build|install|rollback"; exit 1 ;;
esac
