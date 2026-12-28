#!/bin/bash
# Build the 5.10 kernel for the Kompakt, then the out-of-tree modules.
#
# usage: build.sh <kernel src> <out dir>
# EXTRA_CONFIG=<fragment> is merged last (for example without debug info, which saves a few GB).
# needs: TOOLCHAIN (AOSP clang-r416183b), a modules tree from modules/fetch.sh in $MODS, bc
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KSRC=$(realpath "${1:?usage: build.sh <kernel src> <out dir>}")
OUT=$(realpath -m "${2:?}")
TC=$(realpath "${TOOLCHAIN:?set TOOLCHAIN to AOSP clang-r416183b}")
MODS=$(realpath "${MODS:?set MODS to the tree modules/fetch.sh made}")

export PATH=$TC/bin:$PATH
M=(ARCH=arm64 O="$OUT" LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-)

cd "$KSRC"
make "${M[@]}" gki_defconfig
scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" \
    arch/arm64/configs/k61v1_64_bsp_k510_defconfig arch/arm64/configs/kompakt.config "$HERE/../size.config" ${EXTRA_CONFIG:-}
make "${M[@]}" olddefconfig

make -j"$(nproc)" "${M[@]}" Image.gz dtbs modules

"$HERE/../modules/build.sh" "$KSRC" "$OUT" "$MODS" "$OUT/vendor-modules"
ls -l "$OUT/arch/arm64/boot/Image.gz" "$OUT/arch/arm64/boot/dts/mediatek/"{mt6761,Kompakt}.dtb
