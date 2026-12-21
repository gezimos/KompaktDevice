# kernel/5.10

The Kompakt on MediaTek's 5.10 BSP (`k61v1_64_bsp_k510`, MT6761), from
[minimalcompany/mp01-kernel](https://github.com/minimalcompany/mp01-kernel) 5.10.233.
**Boots to Android with adb and root, and the open e-ink driver draws.** No display composer yet,
and no battery, charger or thermal driver loads, so a 5.10 session is kept short.

```
patches/    the kernel series
modules/    GPU and connectivity modules, fetched at pinned commits
tools/      build, meink.ko for 5.10, boot ramdisk modules, backup, one test boot
```

## Build and test

```sh
git clone --depth 1 https://github.com/minimalcompany/mp01-kernel kernel/mudita/k510
git -C kernel/mudita/k510 am "$PWD"/kernel/5.10/patches/*.patch
kernel/5.10/modules/fetch.sh kernel/mudita/k510-modules
TOOLCHAIN=<clang-r416183b> MODS=kernel/mudita/k510-modules \
    kernel/5.10/tools/build.sh kernel/mudita/k510 out510 <stock vendor/lib/modules>
kernel/5.10/tools/backup.sh <backup dir>
kernel/5.10/tools/try-boot.sh out510 <backup dir>        # --go writes boot_b and dtbo_b through mtkclient, --restore puts them back
```

From a running system with root (4.19 or 5.10) the swap needs no BROM:
`adb exec-in su -c "cat > /dev/block/by-name/boot_b; sync" < image`, then read it back and compare.
Under 5.10 the first read after a write can differ; a second read and `sha256sum` on the phone agree.

The config is `gki_defconfig`, MediaTek's `k61v1_64_bsp_k510_defconfig`, then `kompakt.config`
(no LTO, CFI or shadow call stack: the prebuilt `meink.ko` was built without them).

The phone has no vendor_boot ramdisk, but MediaTek's config builds the eMMC, clocks, pinctrl, PMIC
and regulators as modules, so `try-boot.sh` adds them to the boot ramdisk under `/lib/modules/<release>/`,
after `mtk_wdt`: LK leaves the watchdog running (about 32 s), so a hang resets the phone.
Logs come back through ramoops (`0x47c90000`, set by LK on the command line).
Never write `preloader*`, `lk*`, `nvram`, `nvdata`, `nvcfg`, `protect*`, `proinfo`, `seccfg`, `efuse`,
`persist`, `md1img*`. The bootloader is locked (`seccfg` lock state 1): fastboot refuses to write, so writes go through
mtkclient in BROM, which needs no authentication on this phone (SLA and DAA off). vbmeta disables
verification, so custom boot images run; slot B is marked successful, so a bad `boot_b` does not fall
back to A. `expdb` holds the preloader, LK and kernel console of the last boot.
LK applies the dtbo to its own 4.19 dtb too and panics in a loop if a label is missing, so 5.10-only
labels are edited in `mt6761.dts`, not in `Kompakt.dts`; `try-boot.sh` checks the overlay against LK's dtb.

## Patches

Mudita's changes to MediaTek's 4.19 were found by diffing their tree against Unplugged UP01 and
Rabbit R1 (same base) and merged into the 5.10 files; only the files named here were read.

| patch | what |
|---|---|
| 0001 | board: `Kompakt.dts`, `Kompakt/cust.dtsi` from the shipping dtbo, Mudita's SoC, PMIC, SD, camera and touch DT, the DSI panel off, EMI ranks LK does not write, `kompakt.config` |
| 0002 | `drm/tiny/kompakt-drm.c` (renamed in 0012), a DRM device with mtkfb's e-ink exports, blank events and a `doze` node for the always-on display; Mudita's e-ink loader, battery monitor, Offline+ switch, touch, fingerprint |
| 0003 | notification LED, front light, warm and white flash |
| 0004 | gc08a3 and ov8856 cameras, EEPROM, camera power gate |
| 0005 | battery capacity and cycles, gyro bias, USB serial, NXP eSE; Mudita's charger edits (1.5 A on a Qi pad, GPIO4) |
| 0006 | config: no LTO, CFI, shadow call stack or FPSGO, the system dma-heap built in |
| 0007 | SPI polarity through `sysirq` as on 4.19: the 5.10 DT has every SPI level high, and neither the preloader, ATF nor LK sets the polarity |
| 0008 | 5.10-only DT in `mt6761.dts`: LK applies the dtbo to its own 4.19 dtb too; `microtrust,real-drv`, without which the Microtrust driver leaves the TEE down |
| 0009 | USB device only (`dr_mode = "peripheral"`) until the MT6370 Type-C chain is ported |
| 0010 | no `dummy_udc`, which Android could bind adb to |
| 0011 | the open e-ink driver (`kompakt_eink.ko`) and loader as KompaktDevice 1.4's patches 0020–0079 leave them, on 5.10 |
| 0012 | the DRM file is `kompakt-drm.c`: `kompakt_eink` is the open driver's module name |
| 0013 | the open driver's ops are a GPL export, as 5.10's `symbol_get` wants |

Out of tree: the GPU from Mudita's own DDK (`m1.15ED6070602`, the one the phone runs) ported to
gpufreq v2; Wi-Fi, Bluetooth, GPS and FM from Motorola's MediaTek connectivity repos; Mudita's
closed `meink.ko`, converted by `tools/port-meink.py`.

Checked against the stock blobs and the live phone: regulator limits, CPU and GPU voltage tables,
charger and gauge values, and the e-ink, touch and LED wiring are 4.19's.

## On the phone

What each boot stopped at, in order:

1. LK panicked in a loop: the dtbo used labels its 4.19 dtb lacks (0008).
2. `vold` waited for keymaster: the Microtrust driver loaded but left the TEE down without
   `microtrust,real-drv` (0008). With it, `/data` unlocks and SurfaceFlinger and zygote start.
3. No adb: `musb_main.ko`, the controller driver for the `musb-hdrc` device the glue creates, was not
   loaded, so `/sys/class/udc` stayed empty (`try-boot.sh`'s module list, 0009, 0010).
4. The closed `meink.ko` drew the first frame and then corrupted memory in its own start-up. The open
   driver in open mode runs none of meink's code (it reads meink's tables only) and draws (0011–0013).

Modules loaded by hand for the e-ink test, in order: `meink_hal`, `meink`, `kompakt_eink driver=open`,
`meink_loader`, `spi-mt65xx`. The open driver counts unfinished boots in `/metadata/kompakt_eink_boot`
and falls back after two; reset it after testing.

## Open

- The power stack: no battery gauge, charger or thermal driver loads, so `/sys/class/power_supply` is
  empty and nothing watches the battery.
- The display composer: the vendor's `hwcomposer.mt6761.so` aborts (it wants `/dev/mtk_disp_mgr`);
  `/dev/dri/card0` is there for a DRM one, which writes `doze` for the always-on display.
- Loading at boot: the e-ink modules, `spi-mt65xx` and `pvrsrvkm` are loaded by hand; first stage needs
  `kompakt_eink driver=open` (`modules.options`), and `/vendor` is not mounted yet for its file read.
- The Type-C role (MT6370 TCPC under the MFD) for OTG.
- Thermal is `thermal_monitor.ko` here (it sets the hardware over-temperature reset), but it needs 47
  modules including the modem, too many for first stage. The first boot runs without it: with no CPU
  DVFS or GPU module loaded, the CPU stays at the bootloader's clock.
- Not carried: MGLRU, `mt6357-accdet` edits, `nvrom_write`; about 300 flagged Mudita files are unread.
- `init.project.rc` loads the 4.19 vendor modules by name; 5.10 rejects them.
