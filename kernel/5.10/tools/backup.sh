#!/bin/bash
# Read-only copy of every partition but super and userdata, for restoring after a bad test boot.
# Needs root through su (Magisk); adbd is not restarted. Each image is checked against a sha256
# taken on the phone.
#
#   backup.sh <out dir> [adb serial]
set -euo pipefail
OUT=${1:?usage: backup.sh <out dir> [adb serial]}
A=(adb ${2:+-s "$2"})
mkdir -p "$OUT"
cd "$OUT"
su() { "${A[@]}" shell "su -c '$1'" | tr -d '\r'; }

su 'getprop ro.boot.slot_suffix; getprop ro.build.fingerprint; uname -r' > device.txt
for p in $(su 'cd /dev/block/by-name; for p in *; do [ -e $p ] && echo $p; done'); do   # skip dangling links
    case $p in super | userdata | mmcblk0) continue ;; esac   # mmcblk0 is the whole eMMC
    "${A[@]}" exec-out "su -c 'dd if=/dev/block/by-name/$p bs=1M 2>/dev/null'" > "$p.img"
    want=$(su "sha256sum /dev/block/by-name/$p" | cut -d' ' -f1)
    have=$(sha256sum "$p.img" | cut -d' ' -f1)
    [ "$want" = "$have" ] || { echo "MISMATCH $p" >&2; exit 1; }
    echo "$have  $p.img"
done > SHA256SUMS
echo "$(wc -l < SHA256SUMS) partitions in $OUT"
