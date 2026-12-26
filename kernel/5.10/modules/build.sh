#!/bin/bash
# Build the out-of-tree modules against a built 5.10 tree.
# usage: build.sh <kernel src> <kernel out> <top dir given to fetch.sh> <install dir>
set -euo pipefail
KSRC=$(realpath "${1:?usage: build.sh <kernel src> <kernel out> <top dir> <install dir>}")
KOUT=$(realpath "${2:?}")
TOP=$(realpath "${3:?}")
INST=$(realpath -m "${4:?}")
B=$TOP/vendor/mediatek/kernel_modules
C=$B/connectivity

mk() { # <module dir> [make vars...]
    local m=$1; shift
    make -C "$KSRC" O="$KOUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- \
        MTK_PLATFORM=mt6761 KERNEL_OUT="$KOUT" TOP="$TOP" M="$m" "$@" modules -j"$(nproc)"
}
install_ko() { # <built file> <name on the vendor partition>
    mkdir -p "$INST"
    install -m 0644 "$1" "$INST/$2"
}
SYM=KBUILD_EXTRA_SYMBOLS=$C/common/Module.symvers

# wmt_drv first: the others link against its symbols
mk "$C/common"
install_ko "$C/common/wmt_drv.ko" wmt_drv.ko

mk "$C/wlan/adaptor/build/connac1x" CONNAC_VER=1_0 MODULE_NAME=wmt_chrdev_wifi "$SYM"
install_ko "$C/wlan/adaptor/build/connac1x/wmt_chrdev_wifi.ko" wmt_chrdev_wifi.ko

# soc1_0 (CONNAC1): the 6765 build is the one for this chip family
mk "$C/wlan/core/gen4m" SEGMENT=SP MODULE_NAME=wlan_drv_gen4m_6765 \
    "KBUILD_EXTRA_SYMBOLS=$C/common/Module.symvers $C/wlan/adaptor/build/connac1x/Module.symvers"
install_ko "$C/wlan/core/gen4m/wlan_drv_gen4m_6765.ko" wlan_drv_gen4m.ko

mk "$C/bt/mt66xx/wmt" BT_PLATFORM=connac1x "$SYM"
install_ko "$C/bt/mt66xx/wmt/bt_drv_connac1x.ko" bt_drv_connac1x.ko

mk "$C/gps/gps_stp" "$SYM"
install_ko "$C/gps/gps_stp/gps_drv_stp.ko" gps_drv.ko

# only the MT6631 FM; the SMC call it carries is for conn_infra chips and never runs here
mk "$C/fmradio/Build/mt6631" "$SYM" KCFLAGS=-DMTK_SIP_KERNEL_FM_CONTROL=0
install_ko "$C/fmradio/Build/mt6631/fmradio_drv_mt6631.ko" fmradio_drv_mt6631.ko

mk "$C/connfem" "$SYM"
install_ko "$C/connfem/connfem.ko" connfem.ko

# the PowerVR DDK of the running 4.19 kernel (1.15@6070602); the kernel has its GPU support built in (=y)
mk "$B/gpu/gpu_rgx/m1.15ED6070602" CONFIG_MTK_GPU_SUPPORT=m
install_ko "$B/gpu/gpu_rgx/m1.15ED6070602/pvrsrvkm.ko" pvrsrvkm.ko
