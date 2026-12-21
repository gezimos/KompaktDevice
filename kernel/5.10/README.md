# kernel/5.10

The Kompakt on MediaTek's 5.10 BSP (`k61v1_64_bsp_k510`, MT6761), from
[minimalcompany/mp01-kernel](https://github.com/minimalcompany/mp01-kernel) 5.10.233.
**Built, not booted**: the kernel, every module and a test boot image build with AOSP clang 12.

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
| 0002 | `drm/tiny/kompakt-eink.c`, a DRM device with mtkfb's e-ink exports, blank events and a `doze` node for the always-on display; Mudita's e-ink loader, battery monitor, Offline+ switch, touch, fingerprint |
| 0003 | notification LED, front light, warm and white flash |
| 0004 | gc08a3 and ov8856 cameras, EEPROM, camera power gate |
| 0005 | battery capacity and cycles, gyro bias, USB serial, NXP eSE; Mudita's charger edits (1.5 A on a Qi pad, GPIO4) |
| 0006 | config: no LTO, CFI, shadow call stack or FPSGO, the system dma-heap built in |
| 0007 | SPI polarity through `sysirq` as on 4.19: the 5.10 DT has every SPI level high, and neither the preloader, ATF nor LK sets the polarity |
| 0008 | 5.10-only DT labels edited in `mt6761.dts`: LK applies the dtbo to its own 4.19 dtb too |

Out of tree: the GPU from Mudita's own DDK (`m1.15ED6070602`, the one the phone runs) ported to
gpufreq v2; Wi-Fi, Bluetooth, GPS and FM from Motorola's MediaTek connectivity repos; Mudita's
closed `meink.ko`, converted by `tools/port-meink.py`.

Checked against the stock blobs and the live phone: regulator limits, CPU and GPU voltage tables,
charger and gauge values, and the e-ink, touch and LED wiring are 4.19's.

## Open

- Thermal is `thermal_monitor.ko` here (it sets the hardware over-temperature reset), but it needs 47
  modules including the modem, too many for first stage. The first boot runs without it: with no CPU
  DVFS or GPU module loaded, the CPU stays at the bootloader's clock.
- Not carried: MGLRU, `mt6357-accdet` edits, `nvrom_write`; about 300 flagged Mudita files are unread.
- KompaktOS needs a DRM composer (the stock one drives `/dev/mtk_disp_mgr`), which writes `doze` for the
  always-on display; `init.project.rc` must load `pvrsrvkm` and drop `kompakt_eink`, `fpsgo`, `met`, `trace_mmstat`.
- A full mtkclient (BROM) backup before the first flash.
