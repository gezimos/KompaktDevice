#!/system/bin/sh
# Kompakt 5.10: loads the drivers first stage does not carry, one group after another in the order
# dev.sh install wrote them. kompakt510.rc runs it at post-fs-data, before the HALs start on boot;
# `late` is the slow part, in the background: Wi-Fi and the sensor hub firmware.
D=${0%/*}
log() { echo "kompakt510: $*" > /dev/kmsg; }
[ "$(uname -r)" = "$(cat $D/release)" ] || { log "modules are for $(cat $D/release), not $(uname -r)"; exit 1; }

load() {    # <group> [seconds after each module]
    local have=" $(echo $(cut -d' ' -f1 /proc/modules)) " m n a
    for m in $(cat $D/$1.load); do
        n=${m%.ko}; n=${n//-/_}
        case $have in *" $n "*) continue ;; esac
        a=; [ $n = kompakt_eink ] && a=driver=open
        insmod $D/$m $a 2>/dev/null || log "$1: $m failed"
        [ -n "${2:-}" ] && sleep $2
    done
    log "$1 loaded"
}

if [ "${1:-}" = late ]; then
    # as init.wlan_drv.rc does: the driver takes the firmware's memory from wmt_drv, which only has it once the chip is up
    { until [ "$(getprop vendor.connsys.driver.ready)" = yes ]; do sleep 0.2; done; load wlan; } &
    sleep 5
    echo 666 > /sys/class/misc/scp/scp_reset; sleep 15    # the sensor firmware only answers a restart
    stop vendor.sensors-hal-2-0-multihal; start vendor.sensors-hal-2-0-multihal    # it found no hubs before the restart
    until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
    echo 0 > $D/unfinished
    exit 0
fi
n=$(cat $D/unfinished 2>/dev/null || echo 0)    # boots that never completed: two in a row, and it loads nothing
[ "$n" -ge 2 ] && { log "skipped: $n boots in a row did not complete; echo 0 > $D/unfinished to retry"; exit 0; }
echo $((n + 1)) > $D/unfinished
sh $D/fixup.sh
# what init has already run for nodes that are not there yet; it does the later sections itself
perms=$(sh $D/perms.sh '^on (early-init|init|early-fs|fs|post-fs|late-fs)[[:space:]]*$' |
    while read -r c a f; do [ -e "$f" ] || echo "$c $a $f"; done)
for g in mem gpu light eink cam keys audio power conn sensor; do load $g; done
[ "$n" = 0 ] && gap= || gap=5    # loading all three at once has hung the phone: after such a boot, one at a time
load modem $gap    # before ccci_mdinit starts the modem on boot
echo "$perms" | while read -r c a f; do [ -e "$f" ] && $c "$a" "$f"; done
log "perms replayed"
f=$D/hwcomposer.mt6761.so    # the composer, over the vendor's, which wants /dev/mtk_disp_mgr
chcon u:object_r:vendor_file:s0 $f && mount --bind $f /vendor/lib64/hw/hwcomposer.mt6761.so
log "composer bound"
setenforce 0    # the composer and the 5.10 nodes have no policy yet
log "done"
