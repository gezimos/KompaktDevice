#!/system/bin/sh
# 5.10 names the eMMC platform device 11230000.mmc, the vendor expects bootdevice (ro.frp.pst, ueventd.rc).
# Make the link and give the partition nodes the modes and owners the vendor's ueventd.rc asks for.
mmc=$(ls -d /dev/block/platform/*.mmc 2>/dev/null | head -1)
[ -n "$mmc" ] || exit 0
ln -sfn "$mmc" /dev/block/platform/bootdevice
cat /vendor/ueventd.rc /vendor/etc/ueventd.rc 2>/dev/null | while read path mode user group rest; do
    case "$path" in /dev/block/platform/bootdevice/by-name/*) ;; *) continue ;; esac
    [ -e "$path" ] || continue
    chmod "$mode" "$path"; chown "$user:$group" "$path"
done
