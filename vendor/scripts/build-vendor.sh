#!/bin/bash
# Builds vendor.img from a labelled stage. See docs/Vendor.md.
#
#   WORK=<dir> LINEAGE=<tree> SYSTEM_IMG=<system.img> \
#       vendor/scripts/build-vendor.sh <build number>
#
# WORK holds the inputs and receives vendor-<build number>.img and its log:
#   vstage2/                    the labelled stage (STAGE= to use another)
#   vendorx/                    the stock vendor, extracted, for comparison
#   meink_hal-0035.ko           our meink_hal build (kernel patches 0020, 0035)
#   meink_loader-0035.ko        our meink_loader build (kernel patches 0020, 0035, 0038)
#   meink-kompakt-pictures.ko   meink.ko with our pictures (apply-boot-logo.sh)
# SYSTEM_IMG is the system image this vendor ships with; its policy is compiled
# together with the vendor's.
# EDITION=usa with STAGE=<usa stage> (make-usa-vendor.sh) names the image
# vendor-<build number>-usa.img.
# KERNEL510=<out dir> HWC510=<hwcomposer.mt6761.so> builds it for the 5.10 kernel instead
# (apply-kernel-510.sh, with a stage of its own); the 4.19 loader and HAL are then replaced, so
# IMAGE_LOADER_MATCH and IMAGE_HAL_MATCH say NO.
# LINEAGE must have built android.hardware.light-service.kompakt (KompaktOS
# patch hardware_lineage_interfaces/0001): m android.hardware.light-service.kompakt
BN=${1:?usage: build-vendor.sh <build number>}
W=${WORK:?set WORK to the folder with the stage and inputs}
L=${LINEAGE:?set LINEAGE to a built LineageOS tree}
SYS=${SYSTEM_IMG:?set SYSTEM_IMG to the system image this vendor ships with}
V=${STAGE:-$W/vstage2}
HERE=$(cd "$(dirname "$0")/../.." && pwd)
E=${EDITION:+-$EDITION}
exec > $W/vendor$BN$E.log 2>&1
set -euxo pipefail
export V
AVB=$L/out/host/linux-x86/bin/avbtool
KO=$W/meink_loader-0035.ko
HAL=$W/meink_hal-0035.ko
IMG=$W/vendor-$BN$E.img
LIGHTS=$L/out/target/product/generic_arm64/vendor/bin/hw/android.hardware.light-service.kompakt

# gate: loader build and vermagic
grep -qa "kompakt-sleepimg" $KO || { echo GATE_LOADER_NOT_SLEEPIMG; exit 1; }
grep -qa "hook wrapped after EinkInit" $KO || { echo GATE_LOADER_NO_HOLD; exit 1; }
grep -qa "kompakt-poweroff" $KO || { echo GATE_LOADER_NO_POWEROFF_HOOK; exit 1; }
grep -qa "acquire_screen_buffer" $KO || { echo GATE_LOADER_NO_DRAIN; exit 1; }
grep -qa "vermagic=4.19.191-00095-g83b1ab1a9a4b-dirty" $KO || { echo GATE_VERMAGIC; exit 1; }
grep -qa "4 blue noise" $KO || { echo GATE_LOADER_NOT_0035; exit 1; }
grep -qa "buffer mutex given back" $KO || { echo GATE_LOADER_NOT_0038; exit 1; }
grep -qa "no box budget left" $HAL || { echo GATE_HAL_NOT_0035; exit 1; }
# gate: the lights HAL is built
test -f $LIGHTS || { echo GATE_LIGHTS_HAL_NOT_BUILT; exit 1; }
# gate: meink.ko from apply-boot-logo.sh, only picture bytes changed
KL=$W/meink-kompakt-pictures.ko
test "$(md5sum < $KL | cut -d' ' -f1)" = "e6e0eb22b4ac73fd1d38555e9ed5fb84" || { echo GATE_LOGO_KO_MD5; exit 1; }
test "$(stat -c %s $KL)" = "7463280" || { echo GATE_LOGO_KO_SIZE; exit 1; }
(cmp -l $W/vendorx/lib/modules/meink.ko $KL || true) | awk '{ p=$1-1; if (!((p >= 1267592 && p < 1267592+1536000) || (p >= 2803592 && p < 2803592+1536000) || (p >= 5877512 && p < 5877512+1536000))) bad++ } END { print "LOGO_KO_BYTES_OUTSIDE_ARRAY=" bad+0; exit (bad>0) }' || { echo GATE_LOGO_KO_TOUCHES_CODE; exit 1; }
cp $KL $V/lib/modules/meink.ko
chown root:root $V/lib/modules/meink.ko; chmod 644 $V/lib/modules/meink.ko
python3 -c "import os;os.setxattr('$V/lib/modules/meink.ko', b'security.selinux', b'u:object_r:vendor_file:s0\0')"

# our meink_hal and meink_loader; removes what an install of the parked open driver left
bash $HERE/vendor/scripts/apply-open-eink.sh $V $W off
bash $HERE/vendor/scripts/apply-eink-access.sh $V
bash $HERE/vendor/scripts/apply-wifi-calling-access.sh $V
bash $HERE/vendor/scripts/apply-offline-modem-gate.sh $V
bash $HERE/vendor/scripts/apply-camera-switch-access.sh $V
bash $HERE/vendor/scripts/apply-speaker-amp-access.sh $V
python3 - <<'PY'
import os, sys
V = os.environ['V']
for p in ('lib/modules/meink_hal.ko', 'lib/modules/meink_loader.ko', 'lib/modules/modules.dep', 'etc/selinux/vendor_sepolicy.cil', 'etc/init/hw/init.project.rc',
          'etc/init/init.cccimdinit.rc', 'etc/init/kompakt-modem.rc', 'etc/kompakt-modem-gate.sh', 'etc/selinux/vendor_property_contexts'):
    label = os.getxattr(os.path.join(V, p), 'security.selinux')
    print('LABEL', p, label)
    if not label.startswith(b'u:object_r:vendor_'):
        sys.exit('GATE_LABEL_LOST ' + p)
PY

# the 5.10 kernel's modules are larger than 4.19's: 8 MiB more
BLOCKS=100852 PART=419803136
if [ -n "${KERNEL510:-}" ]; then
  bash $HERE/vendor/scripts/apply-kernel-510.sh $V $KERNEL510 $HWC510
  BLOCKS=102868 PART=428191744
fi
# gate: policy compiles as init compiles it
bash $HERE/vendor/scripts/check-vendor-policy.sh $V $SYS $L || { echo GATE_POLICY_DOES_NOT_COMPILE; exit 1; }

# fingerprint navigation: patched HAL from the stock one, plus its ini
bash $HERE/vendor/scripts/apply-fp-navigator.sh $V $W/vendorx/lib64/hw/fpsensor_fingerprint.default.so
bash $HERE/vendor/scripts/apply-usb-no-mass-storage.sh $V
bash $HERE/vendor/scripts/apply-volume-curves.sh $V
bash $HERE/vendor/scripts/apply-speech-volume.sh $V
bash $HERE/vendor/scripts/apply-lights-hal.sh $V $LIGHTS
bash $HERE/vendor/scripts/apply-power-hints.sh $V
bash $HERE/vendor/scripts/apply-freezer-profiles.sh $V
bash $HERE/vendor/scripts/apply-wlan-log-level.sh $V
bash $HERE/vendor/scripts/stamp-build-number.sh $V $BN
python3 - <<'PY'
import os, sys
V = os.environ['V']
for p in ('lib64/hw/fpsensor_fingerprint.default.so', 'etc/fpsensor_nav.ini', 'etc/init/hw/init.mt6761.usb.rc', 'etc/audio_policy_volumes.xml', 'etc/audio_param/SpeechVol_AudioParam.xml', 'etc/init/hw/init.project.rc', 'etc/task_profiles.json', 'etc/init/init.wlan_drv.rc', 'build.prop'):
    label = os.getxattr(os.path.join(V, p), 'security.selinux')
    print('LABEL', p, label)
    if not label.startswith(b'u:object_r:vendor_'):
        sys.exit('GATE_LABEL_LOST ' + p)
PY
rm -f $IMG
# the system mke2fs: AOSP's drops the SELinux labels
/usr/sbin/mke2fs -q -t ext4 -b 4096 -O ^has_journal,^metadata_csum,^64bit,^resize_inode -m 0 \
  -N 2245 -d $V $IMG $BLOCKS
PATH=$L/out/host/linux-x86/bin:$PATH $AVB add_hashtree_footer \
  --image $IMG --partition_name vendor --partition_size $PART \
  --salt 65aced7271cad1e1a596ceafde6e37ea8fd3dae2bb8f0e5151723d900462d45f \
  --hash_algorithm sha256 --fec_num_roots 2

# read back what the image carries
IMG_KO=$(debugfs -R "cat /lib/modules/meink_loader.ko" $IMG 2>/dev/null | md5sum | cut -d' ' -f1)
IMG_HAL=$(debugfs -R "cat /lib/modules/meink_hal.ko" $IMG 2>/dev/null | md5sum | cut -d' ' -f1)
IMG_MEINK=$(debugfs -R "cat /lib/modules/meink.ko" $IMG 2>/dev/null | md5sum | cut -d' ' -f1)
echo "IMAGE_MEINK_MATCH=$([ "$IMG_MEINK" = "$(md5sum < $KL | cut -d' ' -f1)" ] && echo yes || echo NO)"
echo "IMAGE_LOADER_MATCH=$([ "$IMG_KO" = "$(md5sum < $KO | cut -d' ' -f1)" ] && echo yes || echo NO)"
echo "IMAGE_HAL_MATCH=$([ "$IMG_HAL" = "$(md5sum < $HAL | cut -d' ' -f1)" ] && echo yes || echo NO)"
echo "IMAGE_OPEN_DRIVER=$( (debugfs -R "ls /lib/modules" $IMG; for f in /lib/modules/modules.dep /etc/init/hw/init.project.rc /build.prop; do debugfs -R "cat $f" $IMG; done) 2>/dev/null | grep -c kompakt_eink)"
echo "IMAGE_GENFSCON=$(debugfs -R "cat /etc/selinux/vendor_sepolicy.cil" $IMG 2>/dev/null | grep -c 'genfscon sysfs /einkinfo/sleep_image ')"
echo "IMAGE_IPSEC_MON_READPRIV=$(debugfs -R "cat /etc/selinux/vendor_sepolicy.cil" $IMG 2>/dev/null | grep -cxF '(allow ipsec_mon self (netlink_route_socket (nlmsg_readpriv)))')"
echo "IMAGE_CHMOD=$(debugfs -R "cat /etc/init/hw/init.project.rc" $IMG 2>/dev/null | grep -c 'chmod 0666 /sys/einkinfo/sleep_image$')"
echo "IMAGE_LOADER_LABEL=$(debugfs -R "ea_get /lib/modules/meink_loader.ko security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "IMAGE_FP_MATCH=$([ "$(debugfs -R "cat /lib64/hw/fpsensor_fingerprint.default.so" $IMG 2>/dev/null | md5sum | cut -d' ' -f1)" = "$(md5sum < $V/lib64/hw/fpsensor_fingerprint.default.so | cut -d' ' -f1)" ] && echo yes || echo NO)"
echo "IMAGE_INI=$(debugfs -R "cat /etc/fpsensor_nav.ini" $IMG 2>/dev/null | grep -c navigator=1) IMAGE_INI_ZERO_KEYS=$(debugfs -R "cat /etc/fpsensor_nav.ini" $IMG 2>/dev/null | grep -c "_key_code=0")"
echo "IMAGE_INI_LABEL=$(debugfs -R "ea_get /etc/fpsensor_nav.ini security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "IMAGE_USB_MASS_STORAGE_LINKS=$(debugfs -R "cat /etc/init/hw/init.mt6761.usb.rc" $IMG 2>/dev/null | grep -c "mass_storage.usb0 /config/usb_gadget/g1/configs/b.1/f1")"
echo "IMAGE_USB_NOTE=$(debugfs -R "cat /etc/init/hw/init.mt6761.usb.rc" $IMG 2>/dev/null | grep -c "Kompakt: no mass storage here")"
echo "IMAGE_MD_APPS=$(debugfs -R "cat /etc/init/init.md_apps.rc" $IMG 2>/dev/null | grep -o 'V236.P[0-9]*' | head -1)"
echo "IMAGE_BUILD_NUMBER=$(debugfs -R "cat /build.prop" $IMG 2>/dev/null | grep "^ro.vendor.build.version.incremental=")"
echo "IMAGE_BUILDPROP_LABEL=$(debugfs -R "ea_get /build.prop security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "IMAGE_SPEECH_LEVELS=$(debugfs -R "cat /etc/audio_param/SpeechVol_AudioParam.xml" $IMG 2>/dev/null | grep -c 'value="36,29,23,16,10,3,3"')"
echo "IMAGE_LIGHTS_HAL_MATCH=$([ "$(debugfs -R "cat /bin/hw/android.hardware.lights-service.mediatek" $IMG 2>/dev/null | md5sum | cut -d' ' -f1)" = "$(md5sum < $LIGHTS | cut -d' ' -f1)" ] && echo yes || echo NO)"
echo "IMAGE_LIGHTS_HAL_LABEL=$(debugfs -R "ea_get /bin/hw/android.hardware.lights-service.mediatek security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "IMAGE_LED_CHOWNS=$(debugfs -R "cat /etc/init/hw/init.project.rc" $IMG 2>/dev/null | grep -cE '^    chown system system /sys/class/leds/(red|green|blue)/')"
echo "IMAGE_CAMERAGPIO_GENFSCON=$(debugfs -R "cat /etc/selinux/vendor_sepolicy.cil" $IMG 2>/dev/null | grep -c "genfscon sysfs /bus/platform/drivers/pmic-codec-accdet/cameragpio_state ")"
echo "IMAGE_EXTAMP_GENFSCON=$(debugfs -R "cat /etc/selinux/vendor_sepolicy.cil" $IMG 2>/dev/null | grep -c "genfscon sysfs /module/mtk_soc_codec_6357/parameters ")"
echo "IMAGE_EXTAMP_CHMOD=$(debugfs -R "cat /etc/init/hw/init.project.rc" $IMG 2>/dev/null | grep -cx "    chmod 0666 /sys/module/mtk_soc_codec_6357/parameters/extamp_mode")"
echo "IMAGE_LMK_SWAP_LOW_20=$(debugfs -R "cat /build.prop" $IMG 2>/dev/null | grep -c '^ro.lmk.swap_free_low_percentage=20$')"
echo "IMAGE_ZRAM_LZ4=$(debugfs -R "cat /etc/init/hw/init.ago.rc" $IMG 2>/dev/null | grep -c '^    write /sys/block/zram0/comp_algorithm lz4$')"
echo "IMAGE_AGO_RC_LABEL=$(debugfs -R "ea_get /etc/init/hw/init.ago.rc security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "IMAGE_FREEZER_OVERRIDES=$(debugfs -R "cat /etc/task_profiles.json" $IMG 2>/dev/null | grep -cE '^      "Name": "(FreezerState|Frozen|Unfrozen)"')"
echo "IMAGE_CCCI_MDINIT_DISABLED=$(debugfs -R "cat /etc/init/init.cccimdinit.rc" $IMG 2>/dev/null | grep -c 'Kompakt: started by kompakt-modem.rc')"
echo "IMAGE_MODEM_GATE_RC=$(debugfs -R "cat /etc/init/kompakt-modem.rc" $IMG 2>/dev/null | grep -c '^    start ccci_mdinit$')"
echo "IMAGE_MODEM_GATE_DOMAIN=$(debugfs -R "cat /etc/selinux/vendor_sepolicy.cil" $IMG 2>/dev/null | grep -cx '(type kompakt_modem_gate)')"
echo "IMAGE_MODEM_GATE_PROP=$(debugfs -R "cat /etc/selinux/vendor_property_contexts" $IMG 2>/dev/null | grep -cE '^vendor\.kompakt\. ')"
echo "IMAGE_MODEM_GATE_SH_LABEL=$(debugfs -R "ea_get /etc/kompakt-modem-gate.sh security.selinux" $IMG 2>/dev/null | tr -d '\0\n')"
echo "VENDOR_MD5=$(md5sum $IMG | cut -d' ' -f1)"
echo VENDOR_DONE
