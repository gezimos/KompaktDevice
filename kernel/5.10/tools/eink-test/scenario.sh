# Phone side of run.sh, as root: drives the panel through a fixed sequence and
# marks each step in einkspy's record. Every setting it touches is put back.
D=${0%/*}
E=/sys/einkinfo
H=/sys/module/meink_hal/parameters
SPY=/sys/kernel/debug/einkspy
L=$D/state.log

log() { echo "$*" >> "$L"; }

# Wait until the panel has had no transfer for 1.5 s, at most $1 s (default 15).
idle() {
    local n last=-1 quiet=0 t=0 max=$((${1:-15} * 10))
    while [ $t -lt $max ]; do
        n=$(cat $SPY/count)
        if [ "$n" = "$last" ]; then
            quiet=$((quiet + 1)); [ $quiet -ge 15 ] && return 0
        else
            quiet=0; last=$n
        fi
        sleep 0.1; t=$((t + 1))
    done
    log "  idle: still busy after ${1:-15} s"
}

# What the panel was handed at the end of a step: a checksum of the screen, and the picture.
snap() {
    screencap $D/screen.raw
    log "  screen=$(md5sum $D/screen.raw | cut -c1-12)"
    screencap -p "$D/snap/$1.png"
}

# A step: the last one's screen, its marker, then what it does.
prev=
step() {
    [ -n "$prev" ] && snap "$prev"
    prev=$1
    echo "$1" > $SPY/mark
    log "$1"
}
state() {
    log "  wf=$(cat $E/waveform_mode) bpp=$(cat $E/pixelbits) gamma=$(cat $E/gamma) contrast=$(cat $E/contrast) brightness=$(cat $E/brightness) dither=$(cat $E/dither_type)/$(cat $E/dither_param) timings=$(cat $E/timings_mode) tcorr=$(cat $E/temperature_offset) power=$(cat $E/power)"
}

put() { echo "$2" > "$E/$1"; }

# The Kompakt app's refresh modes (docs/E-inkdriver.md 5).
mode() {
    case $1 in
        quality)    w=GL16 b=4 g=2 c=10 d=0 p=0 ;;
        text)       w=GL16 b=4 g=1 c=12 d=0 p=0 ;;
        fast)       w=A2 b=1 g=1 c=10 d=0 p=0 ;;
        fastsoft)   w=A2 b=1 g=3 c=8 d=0 p=0 ;;
        fastdither) w=A2 b=1 g=1 c=12 d=4 p=160 ;;
    esac
    put timings_mode clean; put brightness 100; put gamma $g; put contrast $c
    put dither_type $d; put dither_param $p; put pixelbits $b; put waveform_mode $w
    idle
}

# Wait for the panel to get something, at most $1 s, then for it to go quiet.
busy() {
    local n0=$(cat $SPY/count) t=0
    while [ "$(cat $SPY/count)" = "$n0" ] && [ $t -lt $(($1 * 10)) ]; do sleep 0.1; t=$((t + 1)); done
    [ $t -ge $(($1 * 10)) ] && log "  busy: nothing reached the panel in $1 s"
    idle 20
}

page() {
    cmd statusbar collapse
    am start -S -n com.android.htmlviewer/.HTMLViewerActivity --es android.intent.extra.TITLE "Display test" -d "data:text/html;base64,$(base64 -w0 $D/$1.html)" > /dev/null 2>&1
    busy 10
}

demo() { am broadcast -a com.android.systemui.demo -e command "$@" > /dev/null 2>&1; }

lock() { input keyevent KEYCODE_SLEEP; idle 20; }
wake() { input keyevent KEYCODE_WAKEUP; idle 20; }

# Put back what the save below kept; "scenario.sh restore" does only this, after a stopped run.
restore() {
    put sleep_image_keep 0; put kompakt_wf_dither 0
    for f in kompakt_wf_a2frames kompakt_wf_a2grey kompakt_wf_gl16trim kompakt_wf_gu16 kompakt_wf_du4; do put $f 0; done
    grep -v -e '^waveform_mode=' -e '^tcorr=' $D/saved.einkinfo | while IFS== read f v; do put "$f" "$v"; done
    put eink_temperature "$(sed -n 's/^tcorr=//p' $D/saved.einkinfo)"
    put waveform_mode "$(sed -n 's/^waveform_mode=//p' $D/saved.einkinfo)"
    cat $D/saved.sleep > $E/sleep_image
    cat $D/saved.trace > $H/trace
    demo exit
    cmd statusbar send-disable-flag none
    while read ns k v; do
        if [ "$v" = null ]; then settings delete $ns $k > /dev/null; else settings put $ns $k "$v"; fi
    done < $D/saved.settings
    echo kompakt_einktest > /sys/power/wake_unlock
}

[ "${1:-}" = restore ] && { restore; exit; }

# ------------------------------------------------------------------ save

SAVE="waveform_mode pixelbits gamma contrast brightness dither_type dither_param timings_mode manual_mode
kompakt_wf_a2frames kompakt_wf_a2grey kompakt_wf_gl16trim kompakt_wf_gu16 kompakt_wf_du4 kompakt_wf_dither
kompakt_wf_dither_cut kompakt_wf_dither_light kompakt_wf_dither_edge kompakt_wf_dither_step
sleep_image_defer sleep_image_keep sleep_image_mode"
for f in $SAVE; do echo "$f=$(cat $E/$f)" >> $D/saved.einkinfo; done
echo "tcorr=$(cat $E/temperature_offset)" >> $D/saved.einkinfo
cat $E/sleep_image > $D/saved.sleep
cat $H/trace > $D/saved.trace
for s in "global window_animation_scale" "global transition_animation_scale" "global animator_duration_scale" \
         "global sysui_demo_allowed" "global stay_on_while_plugged_in" "secure doze_always_on" \
         "system screen_off_timeout" "secure lock_screen_show_notifications"; do
    echo "$s $(settings get $s)" >> $D/saved.settings
done

# ------------------------------------------------------------------ setup

echo kompakt_einktest > /sys/power/wake_lock
mkdir -p $D/snap
echo 0 > $H/trace
for s in window_animation_scale transition_animation_scale animator_duration_scale; do settings put global $s 0; done
settings put global stay_on_while_plugged_in 7
settings put system screen_off_timeout 1800000
settings put secure doze_always_on 0
settings put secure lock_screen_show_notifications 0
cmd statusbar send-disable-flag notification-icons notification-peek statusbar-expansion
settings put global sysui_demo_allowed 1
sleep 2                                 # SystemUI listens once it has seen the setting
demo enter
demo clock -e hhmm 1200
demo battery -e level 100 -e plugged false
demo network -e wifi show -e level 4 -e mobile show -e level 4
input keyevent KEYCODE_WAKEUP
cmd statusbar collapse
sleep 2

step setup
page text
put clear 1; idle
mode quality
state

# ------------------------------------------------------------------ awake

for m in quality text fast fastsoft fastdither; do
    step "$m"; mode $m; state
    step "$m-grey"; page grey
    step "$m-fine"; page fine
    step "$m-text"; page text
    step "$m-clock"; demo clock -e hhmm 1201; idle
    demo clock -e hhmm 1200; idle
done

step dither-patterns
page grey
for d in 1 2 3 4 0; do step "dither-$d"; put kompakt_wf_dither $d; idle; done

mode fast
step a2frames-5; put kompakt_wf_a2frames 5; page fine; put kompakt_wf_a2frames 0; page grey
step a2grey; put kompakt_wf_a2grey 1; page fine; put kompakt_wf_a2grey 0; page grey
mode quality
step gl16trim-8; put kompakt_wf_gl16trim 8; page fine; put kompakt_wf_gl16trim 0; page grey
step gu16; put kompakt_wf_gu16 1; page fine; put kompakt_wf_gu16 0; page grey
for w in DU2 DU4 GC16; do step "wf-$w"; put waveform_mode $w; idle; page fine; page grey; done
step du4; put waveform_mode DU2; put kompakt_wf_du4 1; page fine; put kompakt_wf_du4 0; page grey
mode quality

for t in 7 18 0; do step "tcorr-$t"; put eink_temperature $t; page fine; page grey; done

step clear-black; put clear 0; idle
step clear-white; put clear 1; idle
step clean; echo 1 > $E/kompakt_clean; idle 20

step suspend
echo kompakt_einktest > /sys/power/wake_unlock
for i in 1 2 3; do
    echo 0 > /sys/class/rtc/rtc0/wakealarm; echo +3 > /sys/class/rtc/rtc0/wakealarm
    echo mem > /sys/power/state 2> /dev/null; sleep 1
done
echo 0 > /sys/class/rtc/rtc0/wakealarm
echo kompakt_einktest > /sys/power/wake_lock
page fine; page text
state

# ------------------------------------------------------------------ asleep

mode fastdither
cat $D/sleep.raw > $E/sleep_image
step lock-fast; put sleep_image_mode 0; lock; state
step wake-fast; wake; state
step lock-quality; put sleep_image_mode 1; lock
step wake-quality; wake
cat $E/sleep_image_stock > $E/sleep_image
step lock-stock; lock
step repaint; cat $D/sleep.raw > $E/sleep_image; echo 1 > $E/sleep_image_repaint; idle 20
step wake-stock; wake
step lock-keep; put sleep_image_keep 1; lock
step page; cat $D/sleep.raw > $E/sleep_image; echo 1 > $E/sleep_image_page; idle 20
step wake-keep; wake; state
put sleep_image_keep 0

step restore
restore
idle 20
state
snap restore
rm -f $D/screen.raw
log DONE
