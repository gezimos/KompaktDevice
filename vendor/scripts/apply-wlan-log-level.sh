#!/bin/bash
# The Wi-Fi driver (wlan_drv_gen4m) logs at 0x2f, INFO included: a firmware and
# driver hand-off on every wake and a link-quality report every second, 61 % of
# all kernel log lines (34 lines/s, measured 2026-12-02). This writes 0x0f to
# every module of its debug level once the driver is loaded and again each time
# Wi-Fi starts, so only warnings, errors, state and events are logged (12
# lines/s with Wi-Fi working). vendor_init may write proc_net files.
# Usage: apply-wlan-log-level.sh <vendor-stage-dir> (idempotent). Edits in
# place so the file keeps its SELinux label.
set -euo pipefail
V="${1:?usage: apply-wlan-log-level.sh <vendor-stage-dir>}"
RC="$V/etc/init/init.wlan_drv.rc"
test -f "$RC" || { echo "no init.wlan_drv.rc under $V"; exit 1; }
python3 - "$RC" <<'PY'
import sys
rc = sys.argv[1]
s = open(rc).read()
if 'Kompakt: Wi-Fi driver log level' in s:
    print('wlan log level already set')
    sys.exit(0)
OLD = '  insmod /vendor/lib/modules/wlan_drv_${ro.vendor.wlan.gen}.ko\n'
assert s.count(OLD) == 1, 'anchor: the wlan_drv insmod not found'
WRITE = '  write /proc/net/wlan/dbgLevel 0xff:0x0f\n'
s = s.replace(OLD, OLD + '  # Kompakt: Wi-Fi driver log level, INFO off (apply-wlan-log-level.sh)\n' + WRITE)
s += '\n# Kompakt: Wi-Fi driver log level again when Wi-Fi starts\non property:init.svc.wpa_supplicant=running\n' + WRITE
with open(rc, 'r+') as f:
    f.write(s)
    f.truncate()
print('wlan log level set')
PY
n=$(grep -c '^  write /proc/net/wlan/dbgLevel 0xff:0x0f$' "$RC")
echo "wlan_log_level_writes=$n"
test "$n" = 2
