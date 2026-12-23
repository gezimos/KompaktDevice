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
#   dev.sh gpu                load the GPU set (fhctl, power-domain clocks, gpufreq, pvrsrvkm)
#   dev.sh hwc                build the composer, put it in place, restart SurfaceFlinger, show what it says
#   dev.sh eink               load the e-ink set in order: the open driver draws as soon as spi is up
#   dev.sh wifi               load connfem, wmt_drv, wmt_chrdev_wifi, wlan_drv_gen4m
#   dev.sh up                 bring a fresh 5.10 boot to a working screen: fixup, GPU, e-ink, front light, composer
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

EINK_ORDER="meink_hal meink kompakt_eink meink_loader spi-mt65xx"   # meink before the open driver, the SPI controller last
CONN_SET="connfem wmt_drv wmt_chrdev_wifi wlan_drv_gen4m bt_drv_connac1x gps_drv"
POWER_SET="mt6370 mt6370-adc mt6370-regulator mt6370-charger leds-mt6370-flash leds-mt6370-rgb mt635x-auxadc rtc-mt6397 mt6357_battery mtk_pd_adapter mtk_charger_framework"
CAM_SET="clk-mt6761-mipi0a clk-mt6761-vcodec clk-mt6761-cam mtk-smi mtk_iommu mtk-icc-core mmprofile mtk-smi-dbg mtk-cmdq-drv-ext cmdq-platform-mt6761 cmdq_helper_inf mdp_drv_mt6761 camera_mem camera_isp_3_m imgsensor_isp3_m camera_eeprom_isp3_m mainaf vcodec_kernel_common_driver vcodec_kernel_driver-v1 jpeg_enc"
AUDIO_SET="mtk_dramc clk-mt6761-audio mtk-auddrv-gpio mtk-soc-sound mtk-soc-sound-cycle-dependent snd-soc-rt5509 mtk-soc-speaker-amp snd-mtk-soc-codec-6357 nvmem-mt635x-efuse mt6357-accdet mtk-soc-codec-dummy mtk-soc-dai-routing mtk-soc-dai-stub mtk-soc-pcm-capture2 mtk-soc-pcm-capture mtk-soc-pcm-bt-dai mtk-soc-pcm-dl1-awb mtk-soc-pcm-deep-buffer-dl mtk-soc-pcm-dl1-i2s0Dl1 mtk-soc-pcm-dl1-bt mtk-soc-pcm-fm-i2s mtk-soc-pcm-fm-i2s-awb mtk-soc-pcm-dl1 mtk-soc-pcm-fmtx mtk-soc-pcm-i2s0-awb mtk-soc-pcm-hp-impedance mtk-soc-pcm-mrgrx-awb mtk-soc-pcm-i2s2-adc2 mtk-soc-pcm-routing mtk-soc-pcm-mrgrx mtk-soc-pcm-uldlloopback mtk-soc-pcm-voice-usb-echoref mtk-soc-tdm-capture mtk-btcvsd mtk-soc-machine"
SENSOR_SET="mtk-dvfsrc-helper scp hwmon sensor_list sensorHub accelhub gyrohub maghub alspshub barohub stepsignhub situationhub gravityhub linearacchub orienthub rotatvechub gamerotvechub gmagrotvechub uncali_acchub uncali_gyrohub uncali_maghub sensor_probe"   # sensor_probe last: it creates the devices for the hubs before it
GPU_SET="fhctl nvmem_mtk-devinfo clk-mt6761-pg clk-mt6761-mm clk-mt6761-cam mtk_gpufreq_mt6761 pvrsrvkm"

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
    up) wait_ || exit 1
        adb_ push -q "$W/boot/fixup.sh" /data/local/tmp/fixup.sh && su_ "sh /data/local/tmp/fixup.sh" && echo "fixup done"
        load $GPU_SET > /dev/null 2>&1; echo "gpu: $(su_ 'lsmod | grep -c pvrsrvkm') pvrsrvkm"
        su_ 'echo set 1 2 2 > /proc/gpufreqv2/limit_table'   # TEMP: 390 MHz, the OPP 0.65 V Vcore covers until DVFSRC can raise it
        load pwm-mtk-disp leds-mtk-pwm mt6370-backlight > /dev/null 2>&1; echo "front light: $(su_ 'ls /sys/class/leds | tr "\n" " "; cat /sys/class/leds/lcd-backlight/max_brightness')"
        su_ 'echo 0 > /metadata/kompakt_eink_boot; rm -f /metadata/kompakt_eink_fallback /metadata/kompakt_eink'   # a failed boot makes the open driver fall back to the closed meink
        [ -n "${NOEINK:-}" ] || for m in $EINK_ORDER; do load $m > /dev/null 2>&1; done; echo "e-ink: $(su_ 'dmesg | grep -c "open driver started"') started"
        load $CAM_SET > /dev/null 2>&1
        load regulator-vibrator > /dev/null 2>&1; echo "vibrator: $(su_ 'ls /sys/class/timed_output 2>&1')"
        for m in $CONN_SET; do load $m > /dev/null 2>&1; done; su_ 'echo 1 > /dev/wmtWifi'; sleep 3; echo "wifi: $(su_ 'ls /sys/class/net | tr "\n" " "')"
        for m in ccci_md_clk ccci_ccif ccci_cldma; do load $m > /dev/null 2>&1; sleep 5; done
        su_ '[ "$(getprop vendor.kompakt.modem)" = 1 ] && start ccci_mdinit'; sleep 20   # it gave up before its drivers existed
        echo "modem: $(su_ 'getprop gsm.version.baseband')"   # one at a time: all three in one go hung the phone
        load mtk-kpd mtk-pmic-keys > /dev/null 2>&1; echo "keys: $(su_ 'grep -c "mtk-kpd\|mtk-pmic-keys" /proc/bus/input/devices')"
        load $AUDIO_SET > /dev/null 2>&1; echo "audio: $(su_ 'cat /proc/asound/cards | head -2 | tr "\n" " "')"
        load dvfsrc-opp-mt6761 > /dev/null 2>&1; echo "dvfsrc opp: $(su_ 'lsmod | grep -c dvfsrc_opp') loaded"
        load $SENSOR_SET > /dev/null 2>&1; sleep 5
        su_ 'echo 666 > /sys/class/misc/scp/scp_reset'; sleep 15   # the sensor firmware only answers a restart
        load $POWER_SET > /dev/null 2>&1; echo "power: $(su_ 'ls /sys/class/power_supply | tr "\n" " "')"
        adb_ push -q "$W/boot/perms.sh" /data/local/tmp/perms.sh && su_ "sh /data/local/tmp/perms.sh" && echo "perms replayed"
        su_ 'stop cameraserver; stop camerahalserver; start camerahalserver; start cameraserver; stop media; start media'   # after the drivers and the node permissions; media lists codecs once
        su_ 'stop vendor.sensors-hal-2-0-multihal; start vendor.sensors-hal-2-0-multihal'; echo "sensors: $(su_ 'ls /sys/class/sensor | tr "\n" " "')"
        echo "camera: $(su_ 'ls /dev | grep -E "camera|mdp" | tr "\n" " "')"
        su_ 'stop vendor.light-default; start vendor.light-default'   # it lists no lights until restarted after the LED drivers; the framework must restart too
        WAIT=6 hwc | tail -4 ;;
    power) load $POWER_SET > /dev/null 2>&1; su_ 'cd /sys/class/power_supply; for p in *; do echo "$p: $(cat $p/type) $(cat $p/capacity 2>/dev/null)% $(cat $p/status 2>/dev/null) online=$(cat $p/online 2>/dev/null)"; done' ;;
    wifi) for m in $CONN_SET; do load $m 2>&1 | grep -E 'insmod|wmt|WMT|wlan|conn|Oops|BUG|firmware'; done ;;
    eink) for m in $EINK_ORDER; do load $m 2>&1 | grep -E 'insmod|kompakt-eink' ; done; su_ "dmesg | grep -E 'kompakt-eink' | tail -6" | cut -c1-170 ;;
    perms) adb_ push -q "$W/boot/perms.sh" /data/local/tmp/perms.sh && su_ "sh /data/local/tmp/perms.sh; rm -f /data/local/tmp/perms.sh" && echo "perms replayed" ;;
    hwc) hwc ;;
    sf) sf ;;
    *) sed -n 2,12p "$0" ;;
esac
