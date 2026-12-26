#!/system/bin/sh
# Kompakt 5.10: loads the out-of-tree drivers the kernel does not build in, one group after another in the order
# dev.sh install wrote them. kompakt510.rc runs it at post-fs-data, before the HALs start on boot;
# `late` is the slow part, in the background: Wi-Fi and FM.
D=${0%/*}
log() { echo "kompakt510: $*" > /dev/kmsg; }
[ "$(uname -r)" = "$(cat $D/release)" ] || { log "modules are for $(cat $D/release), not $(uname -r)"; exit 1; }

load() {    # <group> [seconds after each module]
    local have=" $(echo $(cut -d' ' -f1 /proc/modules)) " m n
    for m in $(cat $D/$1.load); do
        n=${m%.ko}; n=${n//-/_}
        case $have in *" $n "*) continue ;; esac
        insmod $D/$m 2>/dev/null || log "$1: $m failed"
        [ -n "${2:-}" ] && sleep $2
    done
    log "$1 loaded"
}

if [ "${1:-}" = late ]; then
    [ -e /dev/.kompakt510-skipped ] && exit 0    # nothing was loaded, and the count stays for the retry
    # as init.wlan_drv.rc and init.fmradio_drv.rc do: Wi-Fi takes the firmware's memory from wmt_drv, which only has it once the chip is up
    { until [ "$(getprop vendor.connsys.driver.ready)" = yes ]; do sleep 0.2; done; load wlan; } &
    until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
    [ "$(getprop vendor.connsys.driver.ready)" = yes ] && wait    # a Wi-Fi load that takes the boot down counts too
    echo 0 > $D/unfinished
    exit 0
fi
n=$(cat $D/unfinished 2>/dev/null || echo 0)    # boots that never completed: two in a row, and it loads nothing
[ "$n" -ge 2 ] && { touch /dev/.kompakt510-skipped; log "skipped: $n boots in a row did not complete; echo 0 > $D/unfinished to retry"; exit 0; }
echo $((n + 1)) > $D/unfinished
sync    # on disk before the modules that could take the boot down
sh $D/fixup.sh
# what init has already run for nodes that are not there yet; it does the later sections itself
perms=$(sh $D/perms.sh '^on (early-init|init|early-fs|fs|post-fs|late-fs)[[:space:]]*$' |
    while read -r c a f; do [ -e "$f" ] || echo "$c $a $f"; done)
for g in gpu eink conn; do load $g; done
echo "$perms" | while read -r c a f; do [ -e "$f" ] && $c "$a" "$f"; done
log "perms replayed"
f=$D/hwcomposer.mt6761.so    # the composer, over the vendor's, which wants /dev/mtk_disp_mgr
chcon u:object_r:vendor_file:s0 $f && mount --bind $f /vendor/lib64/hw/hwcomposer.mt6761.so
log "composer bound"
f=$D/powercontable.xml    # the power service's launch boost goes to the standard uclamp node, not 4.19's /proc/perfmgr
sed 's|/proc/perfmgr/boost_ctrl/eas_ctrl/perf_ta_uclamp_min|/dev/cpuctl/top-app/cpu.uclamp.min|' /vendor/etc/powercontable.xml > $f
chcon u:object_r:vendor_configs_file:s0 $f && mount --bind $f /vendor/etc/powercontable.xml
label() { find "$2/" -maxdepth 1 -type f -exec chcon u:object_r:$1:s0 {} +; }    # 5.10's paths, with the labels the policy has for 4.19's
label sysfs_batteryinfo /sys/class/power_supply/mt6370-charger
label sysfs_vibrator /sys/devices/platform/regulator_vibrator/timed_output/vibrator
for c in red green blue; do label sysfs_leds /sys/class/leds/$c; done
log "done"
