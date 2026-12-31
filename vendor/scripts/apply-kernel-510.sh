#!/bin/bash
# Makes a vendor stage run the 5.10 kernel (kernel/5.10): its modules in place of the 4.19 ones, its
# composer, and labels for the sysfs paths that moved. The 4.19 kernel does not boot on the result.
# Runs after apply-open-eink.sh and before the policy check. See kernel/5.10/README.md.
# Usage: apply-kernel-510.sh <vendor-stage-dir> <5.10 out dir> <hwcomposer.mt6761.so>   (idempotent)
#   STRIP=<llvm-strip> if it is not in PATH
set -euo pipefail
V="${1:?usage: apply-kernel-510.sh <vendor-stage-dir> <5.10 out dir> <hwcomposer.mt6761.so>}"
O="${2:?usage: apply-kernel-510.sh <vendor-stage-dir> <5.10 out dir> <hwcomposer.mt6761.so>}"
H="${3:?usage: apply-kernel-510.sh <vendor-stage-dir> <5.10 out dir> <hwcomposer.mt6761.so>}"
M="$V/lib/modules"
REL=$(cat "$O/include/config/kernel.release")

# meink.ko stays: kompakt_eink reads the waveforms and pictures from it. Headset detection is built in.
rm -f "$M"/{fpsgo,met,mt6357-accdet,trace_mmstat}.ko
for m in pvrsrvkm meink_hal kompakt_eink meink_loader connfem wmt_drv bt_drv_connac1x gps_drv \
         fmradio_drv_mt6631 wmt_chrdev_wifi wlan_drv_gen4m; do
  ko="$O/vendor-modules/$m.ko"
  [ -f "$ko" ] || ko="$O/drivers/misc/mudita/eink_loader/$m.ko"
  grep -qa "vermagic=$REL " "$ko" || { echo "$ko: missing, or not for $REL"; exit 1; }
  "${STRIP:-llvm-strip}" --strip-debug -o "$M/$m.ko" "$ko"
  chown root:root "$M/$m.ko"; chmod 644 "$M/$m.ko"
  python3 -c "import os;os.setxattr('$M/$m.ko', b'security.selinux', b'u:object_r:vendor_file:s0\0')"
done
cat "$H" > "$V/lib64/hw/hwcomposer.mt6761.so"

python3 - "$V" <<'EOF'
import glob, json, re, sys
V = sys.argv[1]

def edit(path, fn):
    s = open(path).read()
    t = fn(s)
    if t != s:
        with open(path, 'r+') as f:
            f.write(t)
            f.truncate()

# The GPU first, then the e-ink set in order; meink.ko is only read. The connectivity modules keep their
# names, so their own .rc files load them.
PROBE = '    exec u:r:vendor_modprobe:s0 -- /vendor/bin/modprobe -d /vendor/lib/modules '
def rc(s):
    s = re.sub(r'(?m)^ *exec\S* u:r:vendor_modprobe:s0 -- .*(?:meink|pvrsrvkm|kompakt_eink)\S*\.ko.*\n', '', s)
    return s.replace('on early-init\n', 'on early-init\n' + ''.join(
        PROBE + m + '.ko\n' for m in ('pvrsrvkm', 'meink_hal', 'kompakt_eink')) +
        PROBE.replace('exec ', 'exec_background ') + 'meink_loader.ko\n', 1)
for f in ('init', 'factory_init'):
    edit(f'{V}/etc/init/hw/{f}.project.rc', rc)
for f in glob.glob(f'{V}/etc/init/hw/*init*.rc'):    # the modules removed above
    edit(f, lambda s: re.sub(r'(?m)^ *(?:insmod|exec\S* u:r:vendor_modprobe).*/?(?:fpsgo|mt6357-accdet)\.ko\n', '', s))

# real-time tasks ask for the speed their load needs, not always the highest
RT = '    write /proc/sys/kernel/sched_util_clamp_min_rt_default 0\n'
edit(f'{V}/etc/init/hw/init.project.rc', lambda s: s if RT in s else s.replace('\non init\n', '\non init\n' + RT, 1))

# trace_mmstat.ko is gone; the trace folder made for it still holds about 9 MB of memory
for f in glob.glob(f'{V}/etc/init/hw/*init*.rc'):
    edit(f, lambda s: re.sub(r'(?m)^# start mmstat\non property:sys\.boot_completed=1\n(?: +.*/instances/mmstat.*\n)+\n?', '', s))

edit(f'{V}/lib/modules/modules.dep', lambda s: ''.join(
    l for l in s.splitlines(True) if not re.search(r'fpsgo|met\.ko|accdet|mmstat|eink|pvrsrvkm', l)) +
    '/vendor/lib/modules/pvrsrvkm.ko:\n'
    '/vendor/lib/modules/meink_hal.ko:\n'
    '/vendor/lib/modules/kompakt_eink.ko: /vendor/lib/modules/meink_hal.ko\n'
    '/vendor/lib/modules/meink_loader.ko: /vendor/lib/modules/kompakt_eink.ko /vendor/lib/modules/meink_hal.ko\n')
edit(f'{V}/lib/modules/modules.load', lambda s: ''.join(
    l for l in s.splitlines(True) if not re.search(r'fpsgo|met\.ko|accdet|mmstat|eink|pvrsrvkm', l)) +
    'pvrsrvkm.ko\nmeink_hal.ko\nkompakt_eink.ko\nmeink_loader.ko\n')

# The launch boost goes to the standard uclamp node; 4.19's /proc/perfmgr came from fpsgo.ko.
edit(f'{V}/etc/powercontable.xml', lambda s: s.replace(
    '/proc/perfmgr/boost_ctrl/eas_ctrl/perf_ta_uclamp_min', '/dev/cpuctl/top-app/cpu.uclamp.min'))

# The composer reads each frame with the CPU. SurfaceFlinger then asks for a cached target: the copy
# takes 1.9 ms a frame, 7.6 ms from the uncached one. Needs KompaktOS frameworks_native 0003.
FB = 'debug.sf.kompakt.fb_cpu_read=1\n'
edit(f'{V}/build.prop', lambda s: s if FB in s else s.rstrip('\n') + '\n' + FB)

# System and vendor may be EROFS (tools/make-erofs.sh) or ext4: init tries the lines in order.
def erofs(s):
    return re.sub(r'(?m)^((?:system|vendor) /(?:system|vendor) )ext4( ro .*\n)(?!(?:system|vendor) \S+ erofs)',
                  r'\1ext4\2\1erofs\2', s)
edit(f'{V}/etc/fstab.mt6761', erofs)

# 5.10 has no schedtune. The vendor's profiles put every app in schedtune groups, so none reached the
# cpu groups the boost acts on. Without these entries Android's own profiles apply, which use cpuctl.
def no_schedtune(s):
    d = json.loads(s)
    for k in ('Attributes', 'Profiles'):
        d[k] = [x for x in d[k] if 'schedtune' not in json.dumps(x) and 'STune' not in json.dumps(x)]
    return json.dumps(d, indent=2) + '\n'
if 'schedtune' in open(f'{V}/etc/task_profiles.json').read():
    edit(f'{V}/etc/task_profiles.json', no_schedtune)
edit(f'{V}/etc/cgroups.json', lambda s: s if 'schedtune' not in s else json.dumps({'Cgroups': [
    {'Controller': 'cpu', 'Path': '/dev/cpuctl', 'Mode': '0755', 'UID': 'system', 'GID': 'system'}]}, indent=2) + '\n')
for f in glob.glob(f'{V}/etc/init/*.rc'):
    edit(f, lambda s: s.replace('writepid /dev/stune/', 'writepid /dev/cpuctl/'))

# 5.10's paths, with the types the policy gives 4.19's
P = '/devices/platform/'
I2C = P + '11016000.i2c5/i2c-5/5-0034/'
LABELS = {
    I2C + 'mt6370-charger.4.auto/power_supply': 'sysfs_batteryinfo',
    I2C + 'mt6370-indicator.6.auto/leds': 'sysfs_leds',
    P + 'regulator_vibrator/timed_output/vibrator': 'sysfs_vibrator',
    I2C + 'mt6370-charger.4.auto/power_supply/mt6370-charger/wakeup': 'sysfs_wakeup',
    I2C + 'mt6370-tcpc.7.auto/wakeup': 'sysfs_wakeup',
    P + '1100f000.i2c3/i2c-3/3-0028/wakeup': 'sysfs_wakeup',
    P + '10238000.gce_mbox/wakeup': 'sysfs_wakeup',
    P + '18002000.consys/wakeup': 'sysfs_wakeup',
    P + '1000d000.pwrap/1000d000.pwrap:main_pmic/mt6397-rtc/rtc/rtc0/alarmtimer.1.auto/wakeup': 'sysfs_wakeup',
}
ADD = [f'(genfscon sysfs {p} (u object_r {t} ((s0) (s0))))' for p, t in LABELS.items()]
# the bandwidth node is emi_ctrl's on 5.10: the codec service writes it, as it did mem_bw_ctrl's
ADD += [l.replace('sysfs_concurrency', 'sysfs_emi_ctrl_concurrency') for l in
        open(f'{V}/etc/selinux/vendor_sepolicy.cil').read().split('\n')
        if l.startswith('(allow mtk_hal_c2 sysfs_concurrency_scenario ')]
def cil(s):
    have = set(s.split('\n'))
    return s.rstrip('\n') + '\n' + ''.join(l + '\n' for l in ADD if l not in have)
edit(f'{V}/etc/selinux/vendor_sepolicy.cil', cil)
EOF

if grep -rnE '(fpsgo|mt6357-accdet|trace_mmstat|meink)\.ko' "$V"/etc/init | grep -v '#'; then echo "4.19 modules still loaded"; exit 1; fi
grep -c 'modprobe.*\(pvrsrvkm\|meink_hal\|kompakt_eink\|meink_loader\)\.ko$' "$V/etc/init/hw/init.project.rc" | grep -qx 4 || { echo "rc: modprobe lines"; exit 1; }
if grep -rn 'instances/mmstat' "$V"/etc/init; then echo "rc: mmstat trace left"; exit 1; fi
grep -q sched_util_clamp_min_rt_default "$V/etc/init/hw/init.project.rc" || { echo "rc: real-time clamp"; exit 1; }
[ "$(grep -cE '^(system|vendor) /(system|vendor) erofs ro ' "$V/etc/fstab.mt6761")" = 2 ] || { echo "fstab: erofs lines"; exit 1; }
if grep -l schedtune "$V/etc/task_profiles.json" "$V/etc/cgroups.json"; then echo "schedtune profiles left"; exit 1; fi
grep -q '/dev/cpuctl/top-app/cpu.uclamp.min' "$V/etc/powercontable.xml" || { echo "powercontable.xml: launch boost"; exit 1; }
[ "$(grep -c '^debug.sf.kompakt.fb_cpu_read=1$' "$V/build.prop")" = 1 ] || { echo "build.prop: cached target"; exit 1; }
echo "APPLY_KERNEL_510_OK $REL"
