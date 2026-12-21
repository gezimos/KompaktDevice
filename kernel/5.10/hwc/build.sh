#!/bin/bash
# The display composer: hwcomposer.mt6761.so for the vendor's composer service.
#   build.sh <android ndk dir>        fetches the AOSP headers it needs on the first run
set -euo pipefail
cd "$(dirname "$0")"
NDK=$(realpath "${1:?usage: build.sh <android ndk dir>}")
if [ ! -d inc ]; then
    G=https://android.googlesource.com/platform
    for f in hardware/libhardware:hardware/hwcomposer2 hardware/libhardware:hardware/hwcomposer_defs hardware/libhardware:hardware/hardware \
             hardware/libhardware:hardware/gralloc hardware/libhardware:hardware/fb; do
        mkdir -p inc/hardware
        curl -sf "$G/${f%%:*}/+/refs/heads/android12-release/include/${f##*:}.h?format=TEXT" | base64 -d > "inc/${f##*:}.h"
    done
    for h in graphics graphics-base graphics-base-v1.0 graphics-base-v1.1 graphics-base-v1.2 graphics-sw; do
        mkdir -p inc/system
        curl -sf "$G/system/core/+/refs/heads/android12-release/libsystem/include/system/$h.h?format=TEXT" | base64 -d > "inc/system/$h.h"
    done
    mkdir -p inc/cutils
    curl -sf "$G/system/core/+/refs/heads/android12-release/libcutils/include/cutils/native_handle.h?format=TEXT" | base64 -d > inc/cutils/native_handle.h
fi
"$NDK"/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android31-clang++ -std=c++17 -O2 -Wall -fvisibility=hidden \
    -fno-exceptions -fno-rtti -fPIC -shared -static-libstdc++ -Wl,--exclude-libs,ALL -Iinc hwc.cpp -o hwcomposer.mt6761.so -llog
