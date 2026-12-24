#!/bin/bash
# Display regression run on an unlocked Kompakt with root over adb:
#   run.sh <label>          record every panel transfer through a fixed sequence of modes, pages,
#                           dials, clears, suspends and locks, into /tmp/kompakt-eink/<label>
#   compare.py <a> <b>      step by step, what the panel got in run a and in run b
# The phone is left as it was, except on the lock screen.
set -euo pipefail
T=$(cd "${0%/*}" && pwd); W=$(cd "$T/../../../.." && pwd)/work/kernel-510
B=$W/bc; O=$B/out; K=$W/kernel
S=${ADB_SERIAL:-$(adb -d get-serialno)}; SU=/debug_ramdisk/su
P=/data/local/tmp/einktest
label=${1:?usage: run.sh <label>}
R=/tmp/kompakt-eink/$label; M=/tmp/kompakt-eink/build
export PATH=$B/tc/clang-r416183b/bin:$B/shim:$PATH

adb_() { timeout "${TMO:-30}" adb -s "$S" "$@"; }
su_() { adb_ shell "$SU -c '$*'"; }

[ -e "$R" ] && { echo "$R exists" >&2; exit 1; }
mkdir -p "$R" "$M"

# The recorder, built against the kernel the phone runs.
cp "$T/einkspy.c" "$T/Kbuild" "$M/"
make -s -C "$K" O="$O" ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- M="$M" modules \
    2> >(grep -v elfedit >&2)
python3 -I "$T/gen.py" "$M"

[ "$(adb_ shell uname -r | tr -d '\r')" = "$(cat "$O/include/config/kernel.release")" ] ||
    { echo "the phone does not run this tree's kernel" >&2; exit 1; }
for i in $(seq 100); do
    adb_ shell dumpsys window | grep -q isKeyguardShowing=false && break
    [ "$i" = 1 ] && echo "unlock the phone"
    [ "$i" = 100 ] && { echo "still locked after 5 min" >&2; exit 1; }
    adb_ shell input keyevent KEYCODE_WAKEUP
    sleep 3
done

su_ "rm -rf $P"; adb_ shell mkdir -p $P
adb_ push "$M/einkspy.ko" "$T/scenario.sh" "$M"/*.html "$M/sleep.raw" $P/ > /dev/null
su_ "insmod $P/einkspy.ko"
# Stopped part way: end the script, put the phone back, clean up.
abort() {
    trap - INT TERM
    TMO=60 su_ "for p in \$(ps -A -o PID,ARGS | grep \"[e]inktest/scenario.sh\" | cut -c1-6); do kill \$p; done; sh $P/scenario.sh restore; rmmod einkspy; rm -rf $P"
    echo "stopped; the phone is put back" >&2
    exit 1
}
trap abort INT TERM
su_ "(nohup sh $P/scenario.sh > $P/scenario.out 2>&1 &)"
echo "running; the screen changes for about 10 minutes, leave the phone alone"

# The script runs on the phone, so adb may drop and come back.
for _ in $(seq 240); do
    sleep 5
    TMO=10 su_ "tail -1 $P/state.log" 2> /dev/null | grep -q DONE && break
done
TMO=10 su_ "tail -1 $P/state.log" | grep -q DONE || { echo "no DONE after 20 min; $P left on the phone" >&2; exit 1; }

su_ "cat /sys/kernel/debug/einkspy/log" > "$R/spi.log"
su_ "cat $P/state.log $P/scenario.out" > "$R/state.log"
adb_ pull $P/snap "$R/" > /dev/null
su_ "dmesg" | grep -aiE 'eink|kompakt|meink|WARNING|BUG|Oops' | grep -avE 'einkspi |einktime|einkpart' > "$R/dmesg.log" || true
{
    adb_ shell uname -v
    su_ "sha256sum /dev/block/by-name/boot_b" | cut -c1-16
    su_ "cat /proc/modules" | cut -d' ' -f1 | sort | tr '\n' ' '; echo
} > "$R/info"
trap - INT TERM
su_ "rmmod einkspy; rm -rf $P"
head -1 "$R/spi.log"
grep -c '^  idle: still busy' "$R/state.log" | sed 's/^/steps that never went quiet: /'
echo "$R"
