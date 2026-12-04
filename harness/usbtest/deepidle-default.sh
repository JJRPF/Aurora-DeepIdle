#!/bin/bash
# GH-5: keeps /OmarchyAurora (aurora-silicon linux main + #4313, UKI omarchy_linux-aurora-main.efi, made by
# main-uki.sh) the default Limine entry. Idempotent. Installed as /usr/local/sbin/deepidle-s2r-default, which the
# pacman hook 99-deepidle-s2r-default.hook runs after kernel/limine/asahi-boot updates: limine-entry-tool
# regenerates limine.conf and drops custom entries and default_entry. Stock Omarchy stays below as the fallback.
# Never touches boot.bin (update-m1n1 rebuilds it from /etc/default/update-m1n1's GH-5 block).
#   sudo deepidle-s2r-default          (re)install the /OmarchyAurora entry and make it the default
#   sudo deepidle-s2r-default status
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
ESP=/boot/efi; CONF=$ESP/limine.conf; UKI=$ESP/EFI/Linux/omarchy_linux-aurora-main.efi; BAK=/var/lib/deepidle/limine-backup
KVER=7.3.0-port+
mkdir -p "$BAK"
[ -e "$UKI" ] || { echo "deepidle: no main UKI at $UKI; leaving limine.conf as it is"; exit 0; }
H=$(b2sum "$UKI" | cut -d' ' -f1)
if [ "${1:-}" = status ]; then
    grep -n 'default_entry\|OmarchyAurora' "$CONF"; echo "UKI b2sum ${H:0:16}"; grep -c "#$H" "$CONF" | sed 's/^/entries with the current hash: /'; exit 0
fi
[ -d /usr/lib/modules/$KVER ] && touch /usr/lib/modules/$KVER/.keep   # linux-modules-cleanup must never move these aside
cp -a "$CONF" "$BAK/limine.conf.before-default-$(date +%Y%m%d-%H%M%S)"
python3 - "$CONF" "$H" <<'PY'
import sys, re
p, h = sys.argv[1], sys.argv[2]
t = re.sub(r'(?m)^/OmarchyAurora\n(?:[ #].*\n)*?# --- OmarchyAurora end\n\n?', '', open(p).read())
L = t.split('\n'); i = next(k for k, l in enumerate(L) if l.startswith('/'))
L[i:i] = ['/OmarchyAurora', '  comment: aurora-silicon main + #4313 (deep sleep), default', '  protocol: efi',
          f'  path: boot():/EFI/Linux/omarchy_linux-aurora-main.efi#{h}', '# --- OmarchyAurora end', '']
t = '\n'.join(L)
if not re.search(r'(?m)^default_entry:', t):
    t = re.sub(r'(?m)^(timeout:.*\n)', r'\1default_entry: 1\n', t, count=1) if re.search(r'(?m)^timeout:', t) else 'default_entry: 1\n' + t
open(p, 'w').write(re.sub(r'\n{3,}', '\n\n', t).rstrip('\n') + '\n')
PY
# by name, never a counted number (a number on a directory stops at the menu)
N=$(awk '/^[ \t]*\/+/ { i++; s=$0; sub(/^[ \t]*\/+\+?/, "", s); sub(/[ \t]+$/, "", s); if (s == "OmarchyAurora") { print i; exit } }' "$CONF")
sed -i "s/^default_entry:.*/default_entry: $N/" "$CONF"
limine-enroll-config >/dev/null
grep -q "#$H" "$CONF" && grep -q "^default_entry: $N\$" "$CONF" || { echo "deepidle: install failed, restoring"; cp -a "$(ls -t $BAK/limine.conf.before-default-* | head -1)" "$CONF"; limine-enroll-config >/dev/null; exit 1; }
echo "deepidle: /OmarchyAurora is the default Limine entry ($N, UKI ${H:0:16})"
