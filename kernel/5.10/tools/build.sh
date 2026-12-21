#!/bin/bash
# Build the 5.10 kernel for the Kompakt, then the meink blob and the out-of-tree modules.
#
# usage: build.sh <kernel src> <out dir> <stock vendor modules dir (with meink.ko)>
# EXTRA_CONFIG=<fragment> is merged last (for example without debug info, which saves a few GB).
# needs: TOOLCHAIN (AOSP clang-r416183b), a modules tree from modules/fetch.sh in $MODS
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KSRC=$(realpath "${1:?usage: build.sh <kernel src> <out dir> <stock modules dir>}")
OUT=$(realpath -m "${2:?}")
STOCK=$(realpath "${3:?}")
TC=${TOOLCHAIN:?set TOOLCHAIN to AOSP clang-r416183b}
MODS=${MODS:-$OUT/modules-top}

export PATH=$TC/bin:$PATH
M=(ARCH=arm64 O="$OUT" LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-)

cd "$KSRC"
make "${M[@]}" gki_defconfig
scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" \
    arch/arm64/configs/k61v1_64_bsp_k510_defconfig arch/arm64/configs/kompakt.config ${EXTRA_CONFIG:-}
make "${M[@]}" olddefconfig
# the blob cannot take these (see arch/arm64/configs/kompakt.config)
for s in CFI_CLANG SHADOW_CALL_STACK LTO_CLANG_FULL LTO_CLANG_THIN; do
    ! grep -q "^CONFIG_$s=y" "$OUT/.config" || { echo "CONFIG_$s is on"; exit 1; }
done

make -j"$(nproc)" "${M[@]}" Image.gz dtbs modules

# meink.ko for this kernel
rm -rf "$OUT/module-offsets"; cp -r "$HERE/module-offsets" "$OUT/module-offsets"
make "${M[@]}" M="$OUT/module-offsets" offsets.s
sed -n 's/.*"->OFF_\([A-Z]*\) \([0-9]*\) .*/\L\1=\2/p' "$OUT/module-offsets/offsets.s" > "$OUT/module.offsets"
python3 -I "$HERE/port-meink.py" "$STOCK/meink.ko" "$OUT/meink.ko" \
    --symvers "$OUT/Module.symvers" \
    --vermagic-from "$OUT/drivers/misc/mudita/eink_loader/meink_hal.ko" \
    --pahole "$OUT/module.offsets"

[ -d "$MODS" ] && "$HERE/../modules/build.sh" "$KSRC" "$OUT" "$MODS" "$OUT/vendor-modules"
ls -l "$OUT/arch/arm64/boot/Image.gz" "$OUT/arch/arm64/boot/dts/mediatek/"{mt6761,Kompakt}.dtb
