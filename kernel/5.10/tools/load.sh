#!/system/bin/sh
# Kompakt 5.10: loads the drivers first stage does not carry, one group after another in the order
# dev.sh install wrote them. kompakt510.rc runs it at post-fs-data, before the HALs start on boot;
# `late` is the slow part, in the background: the sensor hub firmware.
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
    load sensor; sleep 5
    echo 666 > /sys/class/misc/scp/scp_reset; sleep 15    # the sensor firmware only answers a restart
    sh $D/perms.sh
    stop vendor.sensors-hal-2-0-multihal; start vendor.sensors-hal-2-0-multihal    # it found no hubs before the restart
    until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
    echo 0 > $D/unfinished
    exit 0
fi
n=$(cat $D/unfinished 2>/dev/null || echo 0)    # boots that never completed: two in a row, and it loads nothing
[ "$n" -ge 2 ] && { log "skipped: $n boots in a row did not complete; echo 0 > $D/unfinished to retry"; exit 0; }
echo $((n + 1)) > $D/unfinished
sh $D/fixup.sh
for g in gpu light eink cam keys audio power conn; do load $g; done
load modem 5    # before ccci_mdinit starts the modem on boot; one at a time: all three at once hung the phone
sh $D/perms.sh; log "perms replayed"
f=$D/hwcomposer.mt6761.so    # the composer, over the vendor's, which wants /dev/mtk_disp_mgr
chcon u:object_r:vendor_file:s0 $f && mount --bind $f /vendor/lib64/hw/hwcomposer.mt6761.so
log "composer bound"
setenforce 0    # the composer and the 5.10 nodes have no policy yet
log "done"
