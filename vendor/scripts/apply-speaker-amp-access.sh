#!/bin/bash
# Lets the Kompakt app's Volume booster set the speaker amp's mode (kernel 0073: mtk_soc_codec_6357
# extamp_mode), labelled like the meink_hal parameters. The codec is built in, so the file exists at init.
# Usage: apply-speaker-amp-access.sh <vendor-stage-dir>   (idempotent)
# Edits in place so the files keep their SELinux labels.
set -euo pipefail
V="${1:?usage: apply-speaker-amp-access.sh <vendor-stage-dir>}"
CIL="$V/etc/selinux/vendor_sepolicy.cil"
RC="$V/etc/init/hw/init.project.rc"
test -f "$CIL" || { echo "no vendor_sepolicy.cil under $V"; exit 1; }
test -f "$RC"  || { echo "no init.project.rc under $V"; exit 1; }

# sysfs_eink_param already lets system_app and shell write; the directory only needs the same label.
grep -qxF "(type sysfs_eink_param)" "$CIL" || { echo "type not declared by vendor: sysfs_eink_param"; exit 1; }
grep -qxF "(allow system_app_31_0 sysfs_eink_param (file (ioctl read write getattr lock append map open watch watch_reads)))" "$CIL" \
  || { echo "system_app may not write sysfs_eink_param"; exit 1; }
GENFS='(genfscon sysfs /module/mtk_soc_codec_6357/parameters (u object_r sysfs_eink_param ((s0) (s0))))'
ANCHOR='(genfscon sysfs /module/meink_hal/parameters (u object_r sysfs_eink_param ((s0) (s0))))'
# The parameter comes up root 0644; init opens it in "on init", beside Mudita's camera switch.
NODE='    chmod 0666 /sys/module/mtk_soc_codec_6357/parameters/extamp_mode'
RC_ANCHOR='    chmod 0666 /sys/bus/platform/drivers/pmic-codec-accdet/cameragpio_state'

python3 - "$CIL" "$ANCHOR" "$GENFS" "$RC" "$RC_ANCHOR" "$NODE" <<'PY'
import sys
cil, anchor, add, rc, rc_anchor, node = sys.argv[1:7]
for path, a, line in ((cil, anchor, add), (rc, rc_anchor, node)):
    s = open(path).read()
    if (line + '\n') in s:
        continue
    assert s.count(a + '\n') == 1, 'anchor not found once in ' + path
    s = s.replace(a + '\n', a + '\n' + line + '\n', 1)
    with open(path, 'r+') as f:
        f.write(s)
        f.truncate()
PY

G=$(grep -cxF "$GENFS" "$CIL" || true); echo "extamp genfscon=$G"; test "$G" = 1
C=$(sed -n '/^on init$/,/^on /p' "$RC" | grep -cxF "$NODE" || true); echo "extamp chmod in on init=$C"; test "$C" = 1
echo SPEAKER_AMP_ACCESS_OK
