#!/bin/bash
# GH-5: the owner's DEFAULT kernel = aurora-silicon main + needed unmerged PRs (#4313), built in
# ~/Work/src/linux-port (branch daily/aurora-main-4313, release 7.3.0-port+, modules already installed by port-uki.sh).
#   sudo bash main-uki.sh    UKI /EFI/Linux/omarchy_linux-aurora-main.efi with the exact stock cmdline (no test args),
#                            limine entry /OmarchyAurora, made the default by name
# Rollback: sudo bash limine-default.sh linux-aurora (stock Omarchy kernel) and bootbin.sh restore.
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
H=$(cd "$(dirname "$0")" && pwd)
SRC=${SRC:-/home/jjr/Work/src/linux-port}; KREL=$(cat $SRC/include/config/kernel.release)
[ "$KREL" = 7.3.0-port+ ] || { echo "kernel.release is $KREL"; exit 1; }
[ -d /usr/lib/modules/$KREL/kernel ] || { echo "modules for $KREL not installed (run port-uki.sh)"; exit 1; }
CONF=/boot/efi/limine.conf; OUT=/boot/efi/EFI/Linux/omarchy_linux-aurora-main.efi
T=$(mktemp -d)
objcopy -O binary --only-section=.cmdline /boot/efi/EFI/Linux/omarchy_linux-aurora.efi "$T/cmdline"   # the stock UKI's
CMD=$(tr -d '\0' < "$T/cmdline" | sed 's/[[:space:]]*$//')
echo "$CMD" | grep -q 'root=UUID=' || { echo "no cmdline in the stock UKI"; exit 1; }
mkinitcpio -k "$KREL" -g "$T/initramfs.img" 2>&1 | grep -iE "error|Image generation" || true
[ -s "$T/initramfs.img" ] || { echo "initramfs failed"; exit 1; }
ukify build --linux "$SRC/arch/arm64/boot/Image" --initrd "$T/initramfs.img" --cmdline "$CMD" --uname "$KREL" --output "$T/main.efi" 2>&1 | tail -1
OLD=$(stat -c %s "$OUT" 2>/dev/null || echo 0)
[ $(stat -c %s "$T/main.efi") -lt $(( $(df --output=avail -B1 /boot/efi | tail -1) + OLD )) ] || { echo "UKI too big for the ESP"; exit 1; }
cp "$T/main.efi" "$OUT.new" && sync -f "$OUT.new" && mv -f "$OUT.new" "$OUT" && sync -f "$OUT"
rm -rf "$T"
cp -a $CONF /var/lib/deepidle/limine-backup/limine.conf.before-main-$(date +%Y%m%d-%H%M%S)
python3 - "$CONF" "$(b2sum $OUT | cut -d' ' -f1)" <<'PY'
import sys, re
p, h = sys.argv[1:]
t = re.sub(r'(?m)^/OmarchyAurora\n(?:[ #].*\n)*?# --- OmarchyAurora end\n\n?', '', open(p).read())
L = t.split('\n'); i = next(k for k, l in enumerate(L) if l.startswith('/'))
L[i:i] = ['/OmarchyAurora', '  comment: aurora-silicon main + #4313 (deep sleep), default', '  protocol: efi',
          f'  path: boot():/EFI/Linux/omarchy_linux-aurora-main.efi#{h}', '# --- OmarchyAurora end', '']
open(p, 'w').write('\n'.join(L))
PY
bash $H/limine-default.sh OmarchyAurora
echo "main UKI $(b2sum $OUT | cut -c1-16), cmdline: $CMD"
