#!/bin/bash
# For a phone whose fingerprint sensor is dead (the TEE finds no sensor, the HAL
# crashes on its first call): the fingerprint feature is taken away, so Android
# starts no FingerprintService and never calls the HAL, and the HAL is not started.
# The system image declares the feature too and MediaTek's FrameworkResOverlay
# sets config_biometric_sensors, so removing the vendor's feature file is not
# enough: <unavailable-feature> removes it whichever partition declared it.
# Undo by flashing the normal vendor image for the same build.
# Usage: apply-no-fingerprint.sh <vendor-stage-dir> (idempotent, run as root on
# the build server: the new file needs its SELinux label). Edits the .rc in place
# so it keeps its label.
set -euo pipefail
V="${1:?usage: apply-no-fingerprint.sh <vendor-stage-dir>}"
XML="$V/etc/permissions/android.hardware.fingerprint.xml"
OFF="$V/etc/permissions/kompakt-no-fingerprint.xml"
RC="$V/etc/init/android.hardware.biometrics.fingerprint@2.1-service.rc"
test -f "$RC" || { echo "no fingerprint HAL .rc under $V"; exit 1; }
rm -f "$XML"
cat > "$OFF" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<!-- Kompakt: this phone's fingerprint sensor is dead (apply-no-fingerprint.sh). -->
<permissions>
    <unavailable-feature name="android.hardware.fingerprint" />
</permissions>
EOF
chmod 0644 "$OFF"
python3 -c "import os, sys; os.setxattr(sys.argv[1], 'security.selinux', b'u:object_r:vendor_configs_file:s0\0')" "$OFF"
python3 - "$RC" <<'PY'
import sys
rc = sys.argv[1]
s = open(rc).read()
if '\n    disabled\n' in s:
    print('fingerprint HAL already disabled')
    sys.exit(0)
OLD = 'service vendor.fps_hal /vendor/bin/hw/android.hardware.biometrics.fingerprint@2.1-service\n'
assert s.count(OLD) == 1, 'anchor: the vendor.fps_hal service line not found'
s = s.replace(OLD, OLD + '    # Kompakt: sensor dead on this phone (apply-no-fingerprint.sh)\n    disabled\n')
with open(rc, 'r+') as f:
    f.write(s)
    f.truncate()
print('fingerprint HAL disabled')
PY
test ! -e "$XML"
u=$(grep -c '<unavailable-feature name="android.hardware.fingerprint" />' "$OFF")
n=$(grep -cx '    disabled' "$RC")
echo "fingerprint_feature=removed unavailable_feature=$u hal_disabled=$n"
test "$u" = 1 && test "$n" = 1
