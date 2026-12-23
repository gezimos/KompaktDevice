#!/bin/bash
# Fast loop on a Kompakt that runs the 5.10 test boot image, root over adb. Local, not in the repo.
#
#   dev.sh build [all]        incremental modules (all: also Image.gz and dtbs), errors only
#   dev.sh load <module>...   stage with dependencies, push, insmod what is not loaded, show the log
#   dev.sh reload <module>... rmmod (reverse order, ignores failures), then load again
#   dev.sh log [pattern]      dmesg, without the SELinux noise
#   dev.sh crash              the last crash from pstore, first fault with its call trace
#   dev.sh swap test|stock    write the 5.10 test image or the 4.19 backup, verified twice, reboot
#   dev.sh wait               until adb and root answer
#   dev.sh gpu                load the GPU driver (pvrsrvkm)
#   dev.sh hwc                build the composer, put it in place, restart SurfaceFlinger, show what it says
#   dev.sh eink               load the e-ink set in order: the open driver draws as soon as spi is up
#   dev.sh wifi               load connfem, wmt_drv, wmt_chrdev_wifi, wlan_drv_gen4m
#   dev.sh install            the modules, load.sh and the composer to /data/adb/kompakt510, which kompakt510.rc loads at boot
#   dev.sh up                 install, load it all now on a running 5.10 boot, restart what started without it
#   dev.sh sf                 what SurfaceFlinger and the composer logged since the last restart
set -uo pipefail
T=$(cd "${0%/*}" && pwd); W=$(cd "$T/../../.." && pwd)/work/kernel-510
B=$W/bc; O=$B/out; K=$W/kernel
BAK=$W/backup/2026-12-20
S=${ADB_SERIAL:-$(adb -d get-serialno)}; SU=/debug_ramdisk/su
export PATH=$B/tc/clang-r416183b/bin:$B/shim:$PATH
adb_() { adb -s "$S" "$@"; }
su_() { printf '%s\n' "$*" | adb_ shell "$SU -c 'sh -s'"; }
rel() { cat "$O/include/config/kernel.release"; }

wait_() {
    for _ in $(seq 120); do adb_ shell "$SU -c true" > /dev/null 2>&1 && return 0; sleep 2; done
    echo "no root over adb after 4 min" >&2; return 1
}

build() {
    local t=modules
    [ "${1:-}" = all ] && t="Image.gz dtbs modules"
    (cd "$K" && make -j"$(nproc)" ARCH=arm64 O="$O" LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- \
        CRYPTO_LIBS="$B/engstub.o -lcrypto" $t 2>&1) | grep -E ' error:|ERROR:|\*\*\* |undefined' | sed "s|$K/||" | head -20
    [ "${PIPESTATUS[0]}" = 0 ] && echo "built"
}

stage() {
    local tree=() ext=() m dep
    for m in "$@"; do   # out-of-tree modules are not in the kernel out dir: take their in-tree dependencies
        x=$O/vendor-modules/$m.ko; [ -f "$x" ] || x=$O/$m.ko      # out-of-tree, and the converted meink
        if [ -f "$x" ]; then
            ext+=("$m")
            for dep in $(modinfo -F depends "$x" | tr , ' '); do
                [ -f "$O/vendor-modules/$dep.ko" ] || [ -f "$O/$dep.ko" ] || tree+=("$dep")   # out-of-tree ones are given in order
            done
        else tree+=("$m"); fi
    done
    rm -rf /tmp/dev-stage
    python3 -I "$T/boot-modules.py" "$O" /tmp/dev-stage "$(rel)" "${tree[@]}" | cut -c1-70
    local d; d=$(ls -d /tmp/dev-stage/lib/modules/*)
    for m in "${ext[@]}"; do
        x=$O/vendor-modules/$m.ko; [ -f "$x" ] || x=$O/$m.ko
        llvm-strip --strip-debug -o "$d/$m.ko" "$x"; echo "$m.ko" >> "$d/modules.load"
    done
    cat > "$d/load.sh" <<'EOF'
cd "${0%/*}"
for m in $(cat modules.load); do
    n=$(echo "${m%.ko}" | tr - _)
    grep -q "^$n " /proc/modules && continue
    a=""; [ "$n" = kompakt_eink ] && a="driver=open"
    out=$(insmod $m $a 2>&1) || echo "insmod $m: $out"
done
EOF
    echo "$d"
}

load() {
    local d; d=$(stage "$@" | tail -1) || return 1
    adb_ shell "rm -rf /data/local/tmp/dev; mkdir -p /data/local/tmp/dev" && adb_ push -q "$d"/. /data/local/tmp/dev/
    su_ "dmesg -c > /dev/null; sh /data/local/tmp/dev/load.sh; sleep 2; dmesg | grep -v 'avc:' | grep -vE 'init:|servicemanager|libprocessgroup|wdtk|dvfsrc' | tail -${LINES_MAX:-25}" | cut -c1-190
}

reload() {
    for m in $(printf '%s\n' "$@" | tac); do su_ "rmmod $(echo ${m%.ko} | tr - _)" 2>&1 | grep -v '^$'; done
    load "$@"
}

crash() {
    local f=/tmp/dev-crash.txt
    su_ "cat /sys/fs/pstore/console-ramoops-0" > $f 2>/dev/null
    wc -l < $f
    local n; n=$(grep -anE 'kernel BUG|Unable to handle|Internal error|Kernel panic|BRK handler' $f | head -1 | cut -d: -f1)
    [ -z "$n" ] && { echo "no fault in the last console"; tail -5 $f | cut -c1-160; return; }
    sed -n "$((n-12)),$((n+90))p" $f | grep -avE 'avc:|Mem abort|ESR|EC =|SET =|FnV|EA =|S1PTW|ISV|ISS|CM =|WnR|pgtable|\] x[0-9]+ ' | cut -c1-170 | head -60
}

swap() {
    local img dt tag
    case "${1:-}" in
        test) img=$O/test-boot_b.img; dt=$O/test-dtbo_b.img ;;
        stock) img=$BAK/boot_b.img; dt=$BAK/dtbo_b.img ;;
        *) echo "swap test|stock"; return 1 ;;
    esac
    [ "$1" = test ] && ( cd "$T" && ./try-boot.sh "$O" "$BAK" 2>&1 | grep -E 'FAIL|built' )
    for p in boot dtbo; do
        local f=$img; [ $p = dtbo ] && f=$dt
        adb_ exec-in "$SU" -c "cat > /dev/block/by-name/${p}_b; sync" < "$f"
        for i in 1 2; do
            adb_ exec-out "$SU -c 'cat /dev/block/by-name/${p}_b'" | cmp -s - "$f" || { echo "$p read $i DIFFERS: not rebooting"; return 1; }
        done
        echo "$p verified"
    done
    timeout 8 adb -s "$S" shell "$SU -c reboot" > /dev/null 2>&1
    sleep 25; wait_ && adb_ shell 'uname -r; cat /proc/uptime'
}

EINK_ORDER="meink_hal meink kompakt_eink meink_loader"   # meink before the open driver
CONN_SET="connfem wmt_drv wmt_chrdev_wifi bt_drv_connac1x gps_drv"
GPU_SET="pvrsrvkm"

# load.sh's groups, in its order; eink one module at a time, in exactly this order
LOAD_GROUPS="gpu eink conn wlan"
group_sets() {
    case $1 in
        gpu) echo "$GPU_SET" ;; eink) echo "$EINK_ORDER" ;; conn) echo "${CONN_SET// /,}" ;; wlan) echo wlan_drv_gen4m fmradio_drv_mt6631 ;;
    esac
}

install_() {
    local a=/tmp/dev-install g s d
    rm -rf "$a"; mkdir -p "$a"; rel > "$a/release"; : > "$a/.seen"
    for g in $LOAD_GROUPS; do
        : > "$a/$g.load"
        for s in $(group_sets $g); do    # each module once, in the first group that needs it
            d=$(stage ${s//,/ } | tail -1) || return 1
            cp "$d"/*.ko "$a/"; grep -vxF -f "$a/.seen" "$d/modules.load" | tee -a "$a/.seen" >> "$a/$g.load"
        done
    done
    rm "$a/.seen"
    cp "$T/load.sh" "$T/fixup.sh" "$T/perms.sh" "$W/hwc/hwcomposer.mt6761.so" "$a/"
    adb_ shell "rm -rf /data/local/tmp/kompakt510" && adb_ push -q "$a" /data/local/tmp/kompakt510 || return 1
    su_ "rm -rf /data/adb/kompakt510; mv /data/local/tmp/kompakt510 /data/adb/; chown -R 0:0 /data/adb/kompakt510; chmod 700 /data/adb/kompakt510"
    echo "installed $(ls "$a"/*.ko | wc -l) modules for $(cat "$a/release")"; rm -rf "$a"
}

sf() {
    adb_ logcat -d | grep -E 'kompakt-hwc|composer@2.1|Abort message|Fatal signal|SurfaceFlinger.*(E|F) |GraphicBufferAllocator|IMGSRV|ion  ' \
        | grep -v 'avc:' | tail -${LINES_MAX:-20} | cut -c1-210
    su_ 'ps -A | grep -E "surfaceflinger|composer@"' | cut -c1-90
}

hwc() {
    "$W/hwc/build.sh" > /tmp/hwc-build.log 2>&1 || { grep -E 'error' /tmp/hwc-build.log | head -10; echo "composer build FAILED, nothing deployed"; return 1; }
    "$W/hwc/deploy.sh" && sleep "${WAIT:-7}" && sf
}

cmd=${1:-}; shift || true
case $cmd in
    build) build "$@" ;;
    load) load "$@" ;;
    reload) reload "$@" ;;
    log) su_ "dmesg | grep -v 'avc:' | grep -iE '${1:-.}' | tail -40" | cut -c1-190 ;;
    crash) crash ;;
    swap) swap "$@" ;;
    wait) wait_ && adb_ shell 'uname -r; cat /proc/uptime' ;;
    gpu) load $GPU_SET | tail -5 ;;
    install) install_ ;;
    up) wait_ && install_ || exit 1
        su_ "sh /data/adb/kompakt510/load.sh; sh /data/adb/kompakt510/load.sh late"
        "$0" perms
        su_ 'stop cameraserver; stop camerahalserver; start camerahalserver; start cameraserver; stop media; start media; stop vendor.light-default; start vendor.light-default; stop surfaceflinger; stop vendor.hwcomposer-2-1; start vendor.hwcomposer-2-1; start surfaceflinger'
        su_ 'dmesg | grep kompakt510' | cut -c1-120 ;;
    wifi) for m in $CONN_SET wlan_drv_gen4m; do load $m 2>&1 | grep -E 'insmod|wmt|WMT|wlan|conn|Oops|BUG|firmware'; done ;;
    eink) for m in $EINK_ORDER; do load $m 2>&1 | grep -E 'insmod|kompakt-eink' ; done; su_ "dmesg | grep -E 'kompakt-eink' | tail -6" | cut -c1-170 ;;
    perms) adb_ push -q "$T/perms.sh" /data/local/tmp/perms.sh && su_ 'sh /data/local/tmp/perms.sh | while read -r c a f; do [ -e "$f" ] && $c "$a" "$f"; done; rm -f /data/local/tmp/perms.sh' && echo "perms replayed" ;;
    hwc) hwc ;;
    sf) sf ;;
    *) sed -n 2,12p "$0" ;;
esac
