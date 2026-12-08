#!/bin/bash
# Opens the e-ink sysfs nodes and meink_hal module parameters to adb shell and
# KompaktService. See docs/Vendor.md.
# Usage: apply-eink-access.sh <vendor-stage-dir>   (idempotent)
# Edits in place so the files keep their SELinux labels.
# A new module_param needs a name in PARAMS.
set -euo pipefail
V="${1:?usage: apply-eink-access.sh <vendor-stage-dir>}"
RC="$V/etc/init/hw/init.project.rc"
CIL="$V/etc/selinux/vendor_sepolicy.cil"
test -f "$RC" || { echo "no init.project.rc under $V"; exit 1; }
test -f "$CIL" || { echo "no vendor_sepolicy.cil under $V"; exit 1; }

GENFS='(genfscon sysfs /einkinfo/sleep_image (u object_r sysfs_eink_misc ((s0) (s0))))'
# A prefix: one line labels every kompakt_wf_* waveform switch.
GENFS_WF='(genfscon sysfs /einkinfo/kompakt_wf_ (u object_r sysfs_eink_misc ((s0) (s0))))'
for G in "$GENFS" "$GENFS_WF"; do
if ! grep -qxF "$G" "$CIL"; then
  python3 - "$CIL" "$G" <<'EOF'
import sys
cil, line = sys.argv[1], sys.argv[2]
s = open(cil).read()
anchor = '(genfscon sysfs /einkinfo/log_level (u object_r sysfs_eink_misc ((s0) (s0))))\n'
assert s.count(anchor) == 1, 'anchor: the einkinfo/log_level genfscon not found'
s = s.replace(anchor, anchor + line + '\n')
with open(cil, 'r+') as f:
    f.write(s)
    f.truncate()
EOF
fi
done

# Apps run at their own MLS level (s0:c512,c768), and a file at plain s0 refuses their writes
# whatever the allow rules say, unless its type is an mlstrustedobject. SystemUI writes
# kompakt_wf_lockclear, so the type of the Kompakt nodes is one.
MLS='(typeattributeset mlstrustedobject (sysfs_eink_misc))'
grep -qxF "$MLS" "$CIL" || printf '%s\n' "$MLS" >> "$CIL"

# DisplayPowerController, in system_server, writes kompakt_wf_hold as it asks for screen-off
# (frameworks_base 0170): the loader holds frames from then until the panel is down.
SS='(allow system_server_31_0 sysfs_eink_misc (file (ioctl read write getattr lock append map open watch watch_reads)))'
grep -qxF "$SS" "$CIL" || printf '%s\n' "$SS" >> "$CIL"

# init's wait runs as vendor_init and stats sleep_image_page; the platform grants it setattr only.
VI='(allow vendor_init_31_0 sysfs_eink_misc (file (getattr)))'
grep -qxF "$VI" "$CIL" || printf '%s\n' "$VI" >> "$CIL"

NODES="dither_type dither_param dither_colors eink_temperature temperature_offset
       refresh_time refresh_mode manual_mode sleep_image sleep_image_repaint sleep_image_defer sleep_image_keep sleep_image_mode sleep_image_page
       kompakt_wf_gu16 kompakt_wf_a2grey kompakt_wf_a2short kompakt_wf_a2frames kompakt_wf_gl16trim kompakt_wf_dither kompakt_wf_dither_cut kompakt_wf_dither_step kompakt_wf_du4 kompakt_wf_dither_edge kompakt_wf_dither_light kompakt_wf_lockclear kompakt_wf_hold"
PARAMS="trace measure deghost_every partial partial_max_pct partial_full_every
        semi_partial semi_window one_window auto_busy_pct auto_busy_frames auto_idle_ms"

python3 - "$RC" "$NODES" "$PARAMS" <<'EOF'
import sys
rc, nodes, params = sys.argv[1], sys.argv[2].split(), sys.argv[3].split()
s = open(rc).read()
NODE = '    chmod 0666 /sys/einkinfo/'
PARAM = '    chmod 0666 /sys/module/meink_hal/parameters/'
ANCHOR = NODE + 'power\n'
assert s.count(ANCHOR) == 1, 'anchor: Mudita einkinfo/power chmod not found'

def insert_after(s, prefix, names, fallback, header):
    missing = [n for n in names if prefix + n + '\n' not in s]
    if not missing:
        return s, 0
    lines = ''.join(prefix + n + '\n' for n in missing)
    present = [s.index(prefix + n + '\n') + len(prefix + n + '\n')
               for n in names if n not in missing]
    if present:
        at = max(present)
    else:
        at = s.index(fallback) + len(fallback)
        lines = header + lines
    return s[:at] + lines + s[at:], len(missing)

s, a = insert_after(s, NODE, nodes, ANCHOR,
    '    # Kompakt: the four chmods above name nodes that do not exist. The driver\n'
    '    # calls them dither_type, dither_param and dither_colors, not dithering_*,\n'
    '    # so those three were left 0664 and only the owner could write them.\n'
    '    # eink_temperature was never listed at all.\n')
node_end = NODE + nodes[-1] + '\n'
s, b = insert_after(s, PARAM, params, node_end,
    '\n'
    '    # Kompakt: the e-ink tunables, so a threshold can be tested over adb instead\n'
    '    # of costing a build. SELinux still gates these to shell and system_app via\n'
    '    # sysfs_eink_param; module_param cannot declare them world writable itself,\n'
    '    # because VERIFY_OCTAL_PERMISSIONS rejects the write bit at compile time.\n'
    '    # A new module_param needs a line here.\n')
if a or b:
    with open(rc, 'r+') as f:
        f.write(s)
        f.truncate()
print(f'nodes_added={a} params_added={b}')
EOF

# Mudita opens the nodes at boot_completed, which is also when LOCKED_BOOT_COMPLETED goes out:
# the Kompakt app found sleep_image still root-only and the sleep screen waited for the first
# unlock. post-fs-data runs before zygote; boot_completed runs it again in case the loader is late.
python3 - "$RC" <<'EOF'
import sys
rc = sys.argv[1]
s = open(rc).read()
OLD = 'on property:sys.boot_completed=1\n    chown system system /sys/einkinfo\n'
# Mudita's two lines at the block's end stay at boot_completed.
TAIL = ('    start health-hal-2-1\n'
        '    #SerialPort - temporary solution. Remove if it will be possible to add MuditaCenter radio group\n'
        '    chmod 0666 /dev/ttyGS0\n')
NEW = ('on post-fs-data\n'
       '    wait /sys/einkinfo/sleep_image_page 5\n'
       '    trigger kompakt-eink-access\n'
       '\n'
       'on property:sys.boot_completed=1\n'
       '    trigger kompakt-eink-access\n'
       + TAIL +
       '\n'
       'on kompakt-eink-access\n'
       '    chown system system /sys/einkinfo\n')
if NEW not in s:
    assert s.count(OLD) == 1, 'anchor: the boot_completed einkinfo block not found'
    assert s.count(TAIL) == 1, 'anchor: health HAL start not found'
    s = s.replace(TAIL, '').replace(OLD, NEW)
    with open(rc, 'r+') as f:
        f.write(s)
        f.truncate()
    print('eink_access_moved=1')
EOF

N=$(for n in $NODES;  do grep -c "chmod 0666 /sys/einkinfo/$n\$" "$RC"; done | grep -c '^1$')
P=$(for p in $PARAMS; do grep -c "chmod 0666 /sys/module/meink_hal/parameters/$p\$" "$RC"; done | grep -c '^1$')
echo "nodes=$N/$(echo $NODES | wc -w) params=$P/$(echo $PARAMS | wc -w)"
test "$N" = "$(echo $NODES | wc -w)" && test "$P" = "$(echo $PARAMS | wc -w)"
G=$(grep -cxF "$GENFS" "$CIL")
echo "sleep_image genfscon=$G"
test "$G" = "1"
G=$(grep -cxF "$GENFS_WF" "$CIL")
echo "kompakt_wf_ genfscon=$G"
test "$G" = "1"
G=$(grep -cxF "$MLS" "$CIL")
echo "sysfs_eink_misc mlstrustedobject=$G"
test "$G" = "1"
G=$(grep -cxF "$SS" "$CIL")
echo "system_server may write sysfs_eink_misc=$G"
test "$G" = "1"
G=$(grep -cxF "$VI" "$CIL")
echo "vendor_init may stat sysfs_eink_misc=$G"
test "$G" = "1"
G=$(grep -cxE 'on kompakt-eink-access|    trigger kompakt-eink-access|    wait /sys/einkinfo/sleep_image_page 5' "$RC")
echo "eink access before zygote=$G"
test "$G" = "4"
echo EINK_ACCESS_OK
