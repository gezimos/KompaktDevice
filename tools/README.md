# tools

```
sleepimg.py            the pictures inside meink.ko
logoimg.py             the bootloader's logo partition
cpioedit.py            replace one file in the boot ramdisk
pack-recovery-boot.sh  boot.img with LineageOS recovery
make-full-ota.sh       the full update package
make-ota-json.py       the Updater's list for one package
make-erofs.sh          an ext4 system or vendor image as EROFS
make-empty-product.sh  the product image for our packages
check-dtbo.py          can the bootloader apply this dtbo
```

The picture tools need Python 3 and Pillow, take any image format, and never
change a file's size. [docs/Images.md](../docs/Images.md) maps every picture on
the phone.

## sleepimg.py: the pictures inside meink.ko

meink paints four pictures itself: the sleep screen, the power-off screen, the
boot logo while the kernel comes up, and the flat-battery screen. They are byte
arrays in the module, and the tool rewrites them in place: size, symbols, CRCs
and vermagic stay the same.

```sh
python3 tools/sleepimg.py extract meink.ko -o pictures/
python3 tools/sleepimg.py patch meink.ko --logo assets/boot-logo.jpg --no-dither -o meink-new.ko --preview preview/
```

`--lock`, `--poweroff`, `--logo` and `--battery` each take a picture. Use
`--no-dither` for line art; photos get 16-level Floyd-Steinberg by default.
Always check `--preview`: it is exactly what the panel will show. Format:
480 × 800, 4 bytes a pixel (R = G = B, then 0xff), stored rotated 180°; the tool
rotates both ways.

The result ships in the vendor image as `/vendor/lib/modules/meink.ko`;
`vendor/scripts/apply-boot-logo.sh` runs this with the pictures in `assets/`.
A user's own sleep picture is written at runtime by the Kompakt app through
`/sys/einkinfo/sleep_image` ([docs/E-inkdriver.md](../docs/E-inkdriver.md)); the
picture in the module is what the app's Default restores.

## logoimg.py: the bootloader's logo partition

The `logo` partition holds 60 pictures; the boot screen is slot 0, repeated at
slot 38. The tool repacks it byte-identically (`verify` proves this) and keeps
the signing certificates that follow the pictures.

```sh
python3 tools/logoimg.py verify logo.bin
python3 tools/logoimg.py extract logo.bin -o pictures/
python3 tools/logoimg.py patch logo.bin --slot 0 assets/boot-logo.jpg --slot 38 assets/boot-logo.jpg -o logo-new.bin --preview preview/
```

Pictures here are upright, 8-bit grey. Flash from the **bootloader**
(`adb reboot bootloader`), not fastbootd:

```sh
fastboot flash logo logo-new.bin
```

Keep the original partition: it is the only way back to Mudita's boot screen,
and Mudita's updates do not carry it.

## cpioedit.py: one file in the boot ramdisk

Replaces one entry in a newc cpio (the boot ramdisk format) without unpacking
it; every other entry keeps its bytes, order, modes and inodes. With no entry
name it only checks that it can rebuild the archive byte for byte and prints
`ROUNDTRIP_IDENTICAL=True`. Run that first.

```sh
python3 tools/cpioedit.py ramdisk.cpio unused.cpio
python3 tools/cpioedit.py ramdisk.cpio new.cpio system/etc/init/hw/init.rc my-init.rc
```

It works on the decompressed cpio; unpack it from the boot image and repack it
around this.

## pack-recovery-boot.sh: boot.img with LineageOS recovery

Packs our kernel and dtb with the LineageOS recovery the device target builds
(`lunch lineage_kompakt-bp4a-userdebug; m bootimage`, with
[patches/](../patches/README.md) applied), using the header, offsets and
command line of Mudita's boot image. It leaves out tools the phone does not
need and puts our pictures into the recovery's `meink.ko`.

```sh
tools/pack-recovery-boot.sh <lineage tree> <Image.gz> <dtb> kompakt_boot_lineage_recovery.img
```

## make-full-ota.sh: the full update package

A full A/B update package from the images we flash by hand (boot with LineageOS
recovery, dtbo, vbmeta, system, vendor and Mudita's product), built with
LineageOS's OTA tool and signed with the release key the recovery trusts. Every
partition carries the package's date, or the installer refuses it as a
downgrade.

```sh
tools/make-full-ota.sh <lineage tree> vendor/lineage-priv/keys/releasekey out.zip \
    boot.img dtbo.img vbmeta.img system.img vendor.img product.img md1img.img \
    firmware-dir
```

`md1img` is the modem firmware, which the phone keeps per A/B slot. Pass the
region's image from the MuditaOS release the vendor comes from, unmodified:
V236.P8 for Global, V236.P6 for USA (MuditaOS 1.6.1). MuditaOS updates write it
with every install; a package without it runs on whatever the target slot held,
and Global MuditaOS shipped P6 until 1.4.0, so a Global phone could get the old
modem and lose calls. The argument is optional only so older packages can be
rebuilt.

`firmware-dir` holds the region's `lk`, `tee`, `scp`, `sspm`, `spmfw`,
`vbmeta_system` and `vbmeta_vendor` images from MuditaOS 2.0.0, unmodified.
They are per slot too, and MuditaOS updates write them with every install; a
package without them runs on whatever firmware the target slot held, which on
a phone that shipped with 2.0.0 is the factory's. `preloader` is left out:
2.0.0's differs from 1.6.1's only in its stamp and signature, and a bad
preloader write is the one that needs BROM to recover. Optional, like `md1img`.

The GSI build makes no target-files, so the script assembles one from the
system image's `build.prop`, with the device set to `Kompakt` (the recovery
checks it), the date set to now, and `ro.treble.enabled=false` to skip a VINTF
check this set cannot pass. `product` comes from `make-empty-product.sh`:
KompaktOS never mounts that partition. The system and vendor images can be ext4
or EROFS; reading an EROFS image needs root.

## make-ota-json.py: the Updater's list for one package

The LineageOS Updater on the phone reads
`releases/latest/download/<type>-<region>-from-1.2.json` from the KompaktOS
repo, where type is `gapps` or `vanilla` and region is `global` or `usa`. Each
release therefore carries four lists beside its four packages, one per package:

```sh
tools/make-ota-json.py KompaktOS-1.3-USA-GApps.zip system-gapps.img \
    https://github.com/gezimos/KompaktOS/releases/download/v1.3/KompaktOS-1.3-USA-GApps.zip \
    > gapps-usa-from-1.2.json
```

The date in the list comes from the system image, not the package: the package
is stamped with the time it was made, which would offer a phone its own build
again. The system image can be ext4 or EROFS; EROFS needs root.

## make-erofs.sh: system and vendor as EROFS

Turns a finished ext4 image into EROFS, compressed with lz4hc in 16 KB blocks,
then compares every file with the ext4 image: contents, owner, mode, time and
SELinux label. It prints `EROFS_SAME` and `EROFS_OK`, and needs root.

```sh
tools/make-erofs.sh <lineage tree> system-gapps.img system-gapps-erofs.img
```

Only the 5.10 kernel can mount the result; 4.19 has no EROFS. The fstab lines
come from `kernel/5.10/tools/pack-boot.sh` and
`vendor/scripts/apply-kernel-510.sh`.

| | ext4 | EROFS |
|---|---|---|
| system (GApps) | 3420 MB | 2025 MB |
| vendor | 428 MB | 211 MB |

Startup takes the same time. The update package gets larger, because EROFS data
is already compressed and the package cannot compress it as well.

The kernel logs `EXPERIMENTAL big pcluster feature in use` for each image. That
is the 16 KB block size; every file reads back correctly on the phone.

## make-empty-product.sh: the product image for our packages

A 1 MB ext4 image with only a `build.prop`. KompaktOS keeps its product files in
`/system/product` and never mounts the partition (`skip_mount.cfg`), and Mudita's
image takes about 100 MB of every package. MuditaOS updates write their own
product again.

```sh
tools/make-empty-product.sh product.img
```
