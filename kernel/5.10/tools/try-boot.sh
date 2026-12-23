#!/bin/bash
# One test boot of a 5.10 build on the phone.
#
#   try-boot.sh <build out dir> <backup dir> [--go]       write the test boot_b and dtbo_b, then reset
#   try-boot.sh <build out dir> <backup dir> --restore    put the backed up boot_b and dtbo_b back
#
# The test image is the phone's own boot_b with the kernel, the dtb and the three e-ink modules in
# its ramdisk replaced and the boot modules added; header and offsets stay Mudita's, and the command line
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
# mtk_wdt: LK leaves the watchdog running (about 32 s), so it has to be fed from first stage on
# isee: the Microtrust TEE, which keymaster and with it vold need. spi-mt65xx: built in on 4.19, so the fingerprint
# driver sets up SPI0 before the TEE claims it. The rest: USB device mode, for adb
BOOT_MODULES="mtk_wdt mtk_dramc dvfsrc-opp-mt6761 clk-common clk-mt6761 clkbuf mtk-scpsys mtk-scpsys-mt6761 pinctrl-mtk-v2
    pinctrl-mt6761 mtk-pmic-wrap mt6397 mt6357-regulator mtk-dvfsrc-regulator mtk-dvfsrc-helper mtk_qos_legacy nvmem_mtk-devinfo CPU_DVFS mt6577_auxadc mtk-mmc isee spi-mt65xx
    i2c-mt65xx mt6370 mt6370-adc mt6370-regulator mt6370-charger tcpc_mt6370 rt_pd_manager phy-mtk-tphy
    extcon-mtk-usb musb_hdrc musb_main mt635x-auxadc rtc-mt6397 mt6357-charger-type mt6357_battery
    mtk_pd_adapter mtk_charger_framework mtk_chg_type_det regulator-vibrator cfg80211"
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
for m in meink_hal meink_loader; do
    python3 -I "$HERE/../../../tools/cpioedit.py" "$W/rd.cpio" "$W/rd.new" lib/modules/$m.ko \
        "$OUT/drivers/misc/mudita/eink_loader/$m.ko" > /dev/null
    mv "$W/rd.new" "$W/rd.cpio"
done
python3 -I "$HERE/../../../tools/cpioedit.py" "$W/rd.cpio" "$W/rd.new" lib/modules/meink.ko "$OUT/meink.ko" > /dev/null
mv "$W/rd.new" "$W/rd.cpio"
# the eMMC stack is modules in this config and first-stage init needs it: /lib/modules/<release>/
REL=$(cat "$OUT/include/config/kernel.release")
python3 -I "$HERE/boot-modules.py" "$OUT" "$W/stage" "$REL" \
    $BOOT_MODULES
args=("lib/modules/$REL" "$W/stage/lib/modules/$REL")
for f in "$W/stage/lib/modules/$REL"/*; do args+=("lib/modules/$REL/$(basename "$f")" "$f"); done
args+=(overlay.d/kompakt510.rc "$HERE/kompakt510.rc")    # the rest of the drivers at post-fs-data (load.sh)
python3 -I "$HERE/../../../tools/cpioedit.py" "$W/rd.cpio" "$W/rd.new" "${args[@]}" > /dev/null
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
