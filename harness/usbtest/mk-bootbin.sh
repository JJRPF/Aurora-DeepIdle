#!/bin/bash
# GH-5: build a boot.bin the way update-m1n1 does (its /etc/default overrides: DTBs, U-Boot, m1n1.conf),
# but with the given stage 2 instead of the persisted one. Writes only <out>.
#   bash mk-bootbin.sh <m1n1.bin> <out>
# Check: with /usr/local/lib/deepidle/boot/m1n1.bin it must rebuild /boot/efi/m1n1/boot.bin byte for byte.
set -eu
M=${1:?m1n1.bin}; OUT=${2:?out}
export LC_ALL=C
eval "$(bash -c '. /etc/default/update-m1n1 >/dev/null 2>&1; : ${U_BOOT:=/usr/lib/asahi-boot/u-boot-nodtb.bin}; : ${CONFIG:=/etc/m1n1.conf}; declare -p DTBS U_BOOT CONFIG')"
[ -n "$DTBS" ] || { echo "no DTBS"; exit 1; }
CONFTXT=$(mktemp)
if [ -e "$CONFIG" ]; then
  while read -r line; do case "$line" in ""|\#*) ;; chosen.*=*|display=*|mitigations=*) echo "$line" >> "$CONFTXT" ;; esac; done < "$CONFIG"
fi
cat "$M" $DTBS > "$OUT.new"; gzip -c "$U_BOOT" >> "$OUT.new"; cat "$CONFTXT" >> "$OUT.new"; rm -f "$CONFTXT"
mv -f "$OUT.new" "$OUT"
echo "$(sha256sum "$OUT" | cut -c1-16) $OUT ($(echo $DTBS | wc -w) DTBs)"
