#!/bin/bash
# One test boot of a 5.10 build on the phone.
#
#   try-boot.sh <build out dir> <backup dir> [--go]       write the test boot_b and dtbo_b, then reset
#   try-boot.sh <build out dir> <backup dir> --restore    put the backed up boot_b and dtbo_b back
#
# The test image is the phone's own boot_b with the kernel, the dtb and the e-ink modules recovery
# loads from the ramdisk replaced; meink.ko stays there as data. Header and offsets stay Mudita's, and the command line
# after LK's grows the pstore console (LK's values come first, ours win); CMDLINE_EXTRA is appended. Without --go it only
# builds the image. Writes go through mtkclient in BROM (fastboot refuses them while the bootloader
# is locked): with the phone off, hold Volume-Up and Volume-Down and plug in USB. Only boot_b and
# dtbo_b are written, and a backup of both must be in <backup dir>. After a test boot, --restore,
# then read the log from /sys/fs/pstore on the old kernel, or from the expdb partition.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(realpath "${1:?usage: try-boot.sh <build out dir> <backup dir> [--go|--restore]}")
BAK=$(realpath "${2:?}")
MODE=${3:-}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

for f in boot_b dtbo_b; do [ -f "$BAK/$f.img" ] || fail "no backup of $f in $BAK"; done
( cd "$BAK" && grep -E ' (boot_b|dtbo_b)\.img$' SHA256SUMS | sha256sum -c --quiet ) || fail "backup checksums"

# run from $W: mtkclient leaves hwparam.json, with the phone's IDs, in the working directory
write() { echo "waiting for the phone in BROM"; (cd "$W" && ${MTK:-mtk} multi "w boot_b,dtbo_b $1,$2;reset"); }

if [ "$MODE" = --restore ]; then
    write "$BAK/boot_b.img" "$BAK/dtbo_b.img"
    echo RESTORED
    exit 0
fi

# the image
unpack_bootimg --boot_img "$BAK/boot_b.img" --out "$W/stock" > /dev/null
gzip -dc "$W/stock/ramdisk" > "$W/rd.cpio"
# the out-of-tree drivers at post-fs-data (load.sh); recovery's e-ink modules, which init loads or panics
E=$OUT/drivers/misc/mudita/eink_loader; M=lib/modules
printf '%s\n' meink_hal.ko kompakt_eink.ko meink_loader.ko > "$W/load"
printf '%s\n' "/$M/meink_hal.ko:" "/$M/kompakt_eink.ko: /$M/meink_hal.ko" \
    "/$M/meink_loader.ko: /$M/kompakt_eink.ko /$M/meink_hal.ko" > "$W/dep"
python3 -I "$HERE/../../../tools/cpioedit.py" "$W/rd.cpio" "$W/rd.new" overlay.d/kompakt510.rc "$HERE/kompakt510.rc" \
    $M/meink_hal.ko "$E/meink_hal.ko" $M/kompakt_eink.ko "$E/kompakt_eink.ko" $M/meink_loader.ko "$E/meink_loader.ko" \
    $M/modules.load.recovery "$W/load" $M/modules.dep "$W/dep" > /dev/null
gzip -9 -n -c "$W/rd.new" > "$W/ramdisk"
mkbootimg --kernel "$OUT/arch/arm64/boot/Image.gz" --ramdisk "$W/ramdisk" \
    --dtb "$OUT/arch/arm64/boot/dts/mediatek/mt6761.dtb" \
    --header_version 2 --base 0x40000000 --pagesize 2048 \
    --kernel_offset 0x00080000 --ramdisk_offset 0x11b00000 \
    --tags_offset 0x07880000 --dtb_offset 0x07880000 \
    --os_version 12.0.0 --os_patch_level 2026-07 \
    --cmdline "bootopt=64S3,32N2,64N2 buildvariant=user ramoops.console_size=0xc0000 log_buf_len=8M ${CMDLINE_EXTRA:-}" -o "$W/boot.img"
avbtool add_hash_footer --image "$W/boot.img" --partition_name boot \
    --partition_size 33554432 --algorithm NONE
[ "$(stat -c %s "$W/boot.img")" = 33554432 ] || fail "boot image size"

# the overlay, for this tree's base dtb
"$HERE/../../../dtbo/mkdtbo.py" "$OUT/arch/arm64/boot/dts/mediatek/Kompakt.dtb" "$BAK/dtbo_b.img" "$W/dtbo.img" > /dev/null
# LK applies the dtbo to its own 4.19 dtb as well and panics in a loop if that fails
python3 -I -c 'import sys, struct; d = open(sys.argv[1], "rb").read(); i = d.find(b"\xd0\x0d\xfe\xed")
sys.stdout.buffer.write(d[i:i + struct.unpack_from(">I", d, i + 4)[0]])' "$BAK/lk_b.img" > "$W/lk.dtb"
fdtoverlay -i "$W/lk.dtb" -o /dev/null "$OUT/arch/arm64/boot/dts/mediatek/Kompakt.dtb" || fail "the dtbo does not apply to LK's dtb"

cp "$W/boot.img" "$OUT/test-boot_b.img"; cp "$W/dtbo.img" "$OUT/test-dtbo_b.img"
echo "built $OUT/test-boot_b.img"
[ "$MODE" = --go ] || exit 0

write "$OUT/test-boot_b.img" "$OUT/test-dtbo_b.img"
echo "written; unplug to boot 5.10, or hold Power and Volume-Up for recovery"
