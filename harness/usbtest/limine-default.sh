#!/bin/bash
# GH-5: set limine's default_entry by NAME, never a hand-counted number.
#   sudo bash limine-default.sh stock     the Omarchy stock kernel (//linux-aurora under /+Omarchy)
#   sudo bash limine-default.sh port      /OmarchyPort (the port kernel UKI)
#   sudo bash limine-default.sh <name>    any entry, by the text after its slashes
# Limine numbers every entry line (/x, //x, also directories such as /+Omarchy) from 1 in file order;
# a number that lands on a directory is not bootable and stops at the menu (2026-12-04, after C101).
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
CONF=/boot/efi/limine.conf
case "${1:-}" in stock) NAME=linux-aurora ;; port) NAME=OmarchyPort ;; "") echo "usage: $0 stock|port|<name>"; exit 1 ;; *) NAME=$1 ;; esac
N=$(awk -v n="$NAME" '/^[ \t]*\/+/ { i++; s=$0; sub(/^[ \t]*\/+\+?/, "", s); sub(/[ \t]+$/, "", s); if (s == n) { print i; exit } }' "$CONF")
[ -n "$N" ] || { echo "limine-default: no entry named $NAME"; exit 1; }
sed -i "s/^default_entry:.*/default_entry: $N/" "$CONF"
limine-enroll-config >/dev/null
echo "limine-default: default_entry $N ($NAME)"
