#!/bin/bash
# Builds a full A/B update package for the Kompakt from the images we flash by
# hand, for adb sideload from our LineageOS recovery.
#
#   tools/make-full-ota.sh <lineage-tree> <signing key, no extension> <out.zip> \
#       boot.img dtbo.img vbmeta.img system.img vendor.img product.img [md1img.img [firmware dir]]
#
# Needs m otatools fdtoverlay. The key is the release key our recovery trusts.
# md1img is the modem firmware, one per A/B slot. MuditaOS updates write their
# region's modem with every install; without it an install runs on whatever
# modem the target slot last held (Global phones kept the old P6 in one slot).
# Pass the md1img of the MuditaOS release the vendor comes from, unmodified.
# The firmware dir holds the region's lk, tee, scp, sspm, spmfw, vbmeta_system
# and vbmeta_vendor images from a MuditaOS update, unmodified. They are per slot
# too, and MuditaOS updates write them with every install; without them an
# install depends on whatever firmware the target slot last held.
set -euo pipefail
L=${1:?lineage tree}; KEY=${2:?key}; OUT=${3:?out.zip}
BOOT=${4:?boot}; DTBO=${5:?dtbo}; VBMETA=${6:?vbmeta}; SYSTEM=${7:?system}; VENDOR=${8:?vendor}
PRODUCT=${9:?product}; MODEM=${10:-}; FW=${11:-}
H=$L/out/host/linux-x86
W=$(mktemp -d); T=$W/tf
trap 'rm -rf "$W"' EXIT
mkdir -p $T/IMAGES $T/META $T/SYSTEM $T/VENDOR $T/PRODUCT/etc

cp "$BOOT" $T/IMAGES/boot.img
cp "$DTBO" $T/IMAGES/dtbo.img
cp "$VBMETA" $T/IMAGES/vbmeta.img
cp "$SYSTEM" $T/IMAGES/system.img
cp "$VENDOR" $T/IMAGES/vendor.img
cp "$PRODUCT" $T/IMAGES/product.img
printf '%s\n' boot dtbo product system vbmeta vendor > $T/META/ab_partitions.txt
if [ -n "$MODEM" ]; then
  cp "$MODEM" $T/IMAGES/md1img.img
  echo md1img >> $T/META/ab_partitions.txt
fi
if [ -n "$FW" ]; then
  for p in lk tee scp sspm spmfw vbmeta_system vbmeta_vendor; do
    test -s "$FW/$p.img" || { echo "no $p.img in $FW" >&2; exit 1; }
    cp "$FW/$p.img" $T/IMAGES/$p.img
    echo $p >> $T/META/ab_partitions.txt
  done
  # LK panics in a loop on a dtbo that does not apply to its own device tree
  FDTOVERLAY=${FDTOVERLAY:-$H/bin/fdtoverlay} python3 "$(dirname "$0")/check-dtbo.py" "$DTBO" "$FW/lk.img"
fi

# Mudita's super layout: one group, plain virtual A/B. No compression: with an
# Android 12 vendor, a compressed update needs early boot to mount it through
# snapuserd in legacy mode, and slot B never booted that way. Plain snapshots
# are the kernel's own dm-snapshot.
DYN='use_dynamic_partitions=true
dynamic_partition_list=system vendor product
super_partition_groups=mudita_dynamic_partitions
super_mudita_dynamic_partitions_group_size=5366611968
super_mudita_dynamic_partitions_partition_list=system vendor product
virtual_ab=true'
echo "$DYN" > $T/META/dynamic_partitions_info.txt
cat > $T/META/misc_info.txt <<EOF
recovery_api_version=3
fstab_version=2
ab_update=true
avb_enable=false
super_block_devices=super
super_super_device_size=5368709120
$DYN
EOF
: > $T/META/postinstall_config.txt
cp $L/system/update_engine/update_engine.conf $T/META/update_engine_config.txt

# an EROFS image (tools/make-erofs.sh) has to be mounted, which needs root
readfile() {
  if [ "$(blkid -p -s TYPE -o value "$1")" = erofs ]; then
    mkdir -p "$W/m"; mount -t erofs -o loop,ro "$1" "$W/m"
    cp "$W/m$2" "$3" || true; umount "$W/m"
  else
    debugfs -R "dump $2 $3" "$1" 2>/dev/null
  fi
}
readfile "$SYSTEM" /system/build.prop $T/SYSTEM/build.prop
readfile "$VENDOR" /build.prop $T/VENDOR/build.prop
readfile "$PRODUCT" /etc/build.prop $T/PRODUCT/etc/build.prop
for f in $T/SYSTEM/build.prop $T/VENDOR/build.prop $T/PRODUCT/etc/build.prop; do
  test -s $f || { echo "no build.prop at $f" >&2; exit 1; }
done
# Android 17 writes only the ro.system.build.* forms; init derives the rest at boot.
sysprop() {
  local v; v=$(grep "^ro\.build\.$1=" $T/SYSTEM/build.prop | head -1 | cut -d= -f2-) || true
  [ -n "$v" ] || v=$(grep "^ro\.system\.build\.$1=" $T/SYSTEM/build.prop | head -1 | cut -d= -f2-) || true
  echo "$v"
}
FP=$(sysprop fingerprint); INC=$(sysprop version.incremental)
[ -n "$FP" ] && [ -n "$INC" ] || { echo "no fingerprint or incremental in the system build.prop" >&2; exit 1; }
NOW=$(date +%s)
# recovery checks the device name; the date must not read as a downgrade;
# treble off skips a VINTF check this hand-made set cannot pass
cat >> $T/SYSTEM/build.prop <<EOF
ro.treble.enabled=false
ro.product.device=Kompakt
ro.product.name=Kompakt
ro.build.date.utc=$NOW
ro.system.build.date.utc=$NOW
ro.system.build.fingerprint=$FP
ro.system.build.version.incremental=$INC
EOF
# Every partition gets the package date, or the installer rejects it as older.
echo "ro.vendor.build.date.utc=$NOW" >> $T/VENDOR/build.prop
echo "ro.product.build.date.utc=$NOW" >> $T/PRODUCT/etc/build.prop

(cd $T && zip -q -0 -r $W/target_files.zip .)
PATH=$H/bin:$PATH ota_from_target_files -p $H -k "$KEY" --skip_postinstall \
  $W/target_files.zip "$OUT"
unzip -p "$OUT" META-INF/com/android/metadata
echo "OTA_MD5=$(md5sum "$OUT" | cut -d' ' -f1)"
echo OTA_OK
