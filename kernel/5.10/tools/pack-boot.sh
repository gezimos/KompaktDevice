#!/bin/bash
# Packs a boot image and a dtbo for an install package from a 5.10 build: a KompaktOS boot image with the
# kernel, the dtb and recovery's e-ink modules replaced. Nothing for root or Magisk goes in; the
# drivers load from the vendor image (vendor/scripts/build-vendor.sh with KERNEL510).
#
#   pack-boot.sh <lineage tree> <5.10 out dir> <KompaktOS boot.img> <stock dtbo.img> <lk.img> <out boot.img> <out dtbo.img>
#
#   FDTOVERLAY=<path>  if fdtoverlay is not in PATH; STRIP=<llvm-strip> likewise
set -euo pipefail
U='usage: pack-boot.sh <lineage tree> <5.10 out dir> <KompaktOS boot.img> <stock dtbo.img> <lk.img> <out boot.img> <out dtbo.img>'
L=${1:?$U}; O=${2:?$U}; BASE=${3:?$U}; DTBO=${4:?$U}; LK=${5:?$U}; OUT=${6:?$U}; OUTD=${7:?$U}
HERE=$(cd "$(dirname "$0")/../../.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail() { echo "PACK510_FAILED: $*" >&2; exit 1; }
unpack() { python3 "$L/system/tools/mkbootimg/unpack_bootimg.py" --boot_img "$1" --out "$2" > "$2.txt"; }
entry() { python3 -I - "$1" "$2" <<'EOF'
import sys
b, want, off = open(sys.argv[1], 'rb').read(), sys.argv[2].encode(), 0
while b[off:off + 6] == b'070701':
    size, nlen = int(b[off + 54:off + 62], 16), int(b[off + 94:off + 102], 16)
    name = b[off + 110:off + 110 + nlen - 1]
    data = (off + 110 + nlen + 3) & ~3
    if name == want:
        sys.stdout.buffer.write(b[data:data + size])
        break
    off = (data + size + 3) & ~3
else:
    sys.exit('no ' + sys.argv[2])
EOF
}

REL=$(cat "$O/include/config/kernel.release")
KERNEL=$O/arch/arm64/boot/Image.gz; DTB=$O/arch/arm64/boot/dts/mediatek/mt6761.dtb
E=$O/drivers/misc/mudita/eink_loader; M=lib/modules

unpack "$BASE" "$W/base"
gzip -dc "$W/base/ramdisk" > "$W/rd.cpio"
if grep -qa 'overlay\.d/\|\.backup/\.magisk' "$W/rd.cpio"; then fail "$BASE has Magisk or a test boot's files in it"; fi
entry "$W/rd.cpio" $M/meink.ko > "$W/meink.ko" || fail "no meink.ko in recovery: kompakt_eink reads its tables from it"

args=()
for m in meink_hal kompakt_eink meink_loader; do
  grep -qa "vermagic=$REL " "$E/$m.ko" || fail "$m.ko is not for $REL"
  "${STRIP:-llvm-strip}" --strip-debug -o "$W/$m.ko" "$E/$m.ko"
  args+=("$M/$m.ko" "$W/$m.ko")
done
printf '%s\n' meink_hal.ko kompakt_eink.ko meink_loader.ko > "$W/load"
printf '%s\n' "/$M/meink_hal.ko:" "/$M/kompakt_eink.ko: /$M/meink_hal.ko" \
    "/$M/meink_loader.ko: /$M/kompakt_eink.ko /$M/meink_hal.ko" > "$W/dep"
# system and vendor may be EROFS or ext4, as in the vendor image's fstab
for f in first_stage_ramdisk/fstab.mt6761 system/etc/recovery.fstab; do
  entry "$W/rd.cpio" $f | sed -E '/^(system|vendor) \S+ erofs /d; /^(system|vendor) \S+ ext4 /{p;s/ ext4 / erofs /}' > "$W/$(basename $f)"
  [ "$(grep -cE '^(system|vendor) \S+ erofs ro ' "$W/$(basename $f)")" = 2 ] || fail "$f: erofs lines"
  args+=("$f" "$W/$(basename $f)")
done
python3 -I "$HERE/tools/cpioedit.py" "$W/rd.cpio" "$W/rd.new" "${args[@]}" \
    $M/modules.load.recovery "$W/load" $M/modules.dep "$W/dep" > /dev/null
gzip -9 -n -c "$W/rd.new" > "$W/ramdisk"

# header, offsets and command line of the KompaktOS boot image
python3 "$L/system/tools/mkbootimg/mkbootimg.py" --kernel "$KERNEL" --ramdisk "$W/ramdisk" --dtb "$DTB" \
    --header_version 2 --base 0x40000000 --pagesize 2048 \
    --kernel_offset 0x00080000 --ramdisk_offset 0x11b00000 \
    --tags_offset 0x07880000 --dtb_offset 0x07880000 \
    --os_version 12.0.0 --os_patch_level 2026-07 \
    --cmdline "bootopt=64S3,32N2,64N2 buildvariant=user" -o "$W/boot.img"
echo "BOOT_CONTENT=$(stat -c %s "$W/boot.img") of 33554432"
"$L/out/host/linux-x86/bin/avbtool" add_hash_footer --image "$W/boot.img" --partition_name boot \
    --partition_size 33554432 --algorithm NONE || fail "the image does not fit the partition"

"$HERE/dtbo/mkdtbo.py" "$O/arch/arm64/boot/dts/mediatek/Kompakt.dtb" "$DTBO" "$W/dtbo.img" > /dev/null
python3 -I "$HERE/tools/check-dtbo.py" "$W/dtbo.img" "$LK" "$DTB" || fail "the bootloader would panic on this dtbo"

# read back what was packed
unpack "$W/boot.img" "$W/check"
cmp -s "$W/check/kernel" "$KERNEL" || fail "kernel differs after packing"
cmp -s "$W/check/dtb" "$DTB" || fail "dtb differs after packing"
gzip -dc "$W/check/ramdisk" | cmp -s - "$W/rd.new" || fail "ramdisk differs after packing"
diff <(grep -vE '^(kernel|ramdisk|dtb)[ _]size' "$W/base.txt") <(grep -vE '^(kernel|ramdisk|dtb)[ _]size' "$W/check.txt") || fail "header differs from $BASE"
for m in meink_hal kompakt_eink meink_loader; do
  entry "$W/rd.new" $M/$m.ko | cmp -s - "$W/$m.ko" || fail "$m.ko in the ramdisk is not this build's"
done
[ "$(stat -c %s "$W/boot.img")" = 33554432 ] || fail "boot size"

cp "$W/boot.img" "$OUT"; cp "$W/dtbo.img" "$OUTD"
echo "BOOT_MD5=$(md5sum "$OUT" | cut -d' ' -f1)"; echo "DTBO_MD5=$(md5sum "$OUTD" | cut -d' ' -f1)"
echo "PACK510_OK $REL"
