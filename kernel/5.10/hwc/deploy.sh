#!/bin/bash
# Put the built composer over the vendor's by bind mount (no /vendor write), open SELinux for this boot, restart.
# Overwrites the bound file in place, so after the first time only the restart is needed.
S=${ADB_SERIAL:-$(adb -d get-serialno)}; SU=/debug_ramdisk/su
adb -s $S push -q "$(dirname "$0")/hwcomposer.mt6761.so" /data/local/tmp/hwc.stage || exit 1
adb -s $S shell "$SU -c 'f=/data/local/tmp/hwcomposer.mt6761.so; cat /data/local/tmp/hwc.stage > \$f; chcon u:object_r:vendor_file:s0 \$f; grep -q hwcomposer.mt6761 /proc/mounts || mount --bind \$f /vendor/lib64/hw/hwcomposer.mt6761.so; setenforce 0; logcat -c; stop surfaceflinger; stop vendor.hwcomposer-2-1; start vendor.hwcomposer-2-1; sleep 1; start surfaceflinger'"
