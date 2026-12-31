# kernel/5.10

Linux 5.10 for the Kompakt, on MediaTek's 5.10 BSP for the MT6761 as published in
[minimalcompany/mp01-kernel](https://github.com/minimalcompany/mp01-kernel) (5.10.233). It runs KompaktOS 1.4 on
the same Android 12 vendor partition as the 4.19 kernel.

```
patches/    the kernel patches
modules/    fetches and builds the GPU and connectivity modules
hwc/        the display composer, which replaces the vendor's
tools/      build, backup, test boot
```

## Build

```sh
git clone --depth 1 https://github.com/minimalcompany/mp01-kernel kernel/mudita/k510
git -C kernel/mudita/k510 am --keep-cr "$PWD"/kernel/5.10/patches/*.patch     # some files have CRLF line ends
kernel/5.10/modules/fetch.sh kernel/mudita/k510-modules
TOOLCHAIN=<clang-r416183b> MODS=kernel/mudita/k510-modules \
    kernel/5.10/tools/build.sh kernel/mudita/k510 out510        # needs bc
kernel/5.10/hwc/build.sh <android ndk dir>
```

The config is `gki_defconfig`, MediaTek's `k61v1_64_bsp_k510_defconfig`, `kompakt.config`, then `size.config`, which keeps
the boot image under 32 MB. In-tree drivers are
built in, as on 4.19. The GPU, connectivity and e-ink drivers are modules.

## Test boot

```sh
kernel/5.10/tools/backup.sh <backup dir>
kernel/5.10/tools/try-boot.sh out510 <backup dir>              # builds the image
kernel/5.10/tools/try-boot.sh out510 <backup dir> --go         # writes boot_b and dtbo_b
kernel/5.10/tools/try-boot.sh out510 <backup dir> --restore    # puts the backup back
```

The bootloader is locked and fastboot refuses to write, so `try-boot.sh` writes through mtkclient in BROM. A bad
`boot_b` does not fall back to slot A, so keep the backup.

On a test boot the modules and the composer load from `/data/adb/kompakt510`, which needs root. `tools/dev.sh install`
puts them there, and they must come from the same build as the kernel.

## In a KompaktOS build

```sh
KERNEL510=out510 HWC510=<hwcomposer.mt6761.so> vendor/scripts/build-vendor.sh <build number>
```

This puts the modules, the composer and the SELinux labels into the vendor image, and nothing loads from `/data`. The
image is 8 MiB larger, and the 4.19 kernel does not run on it. KompaktOS 1.5's test
vendor image is made with it and runs on the phone, as ext4 and as EROFS (`tools/make-erofs.sh`).

It also sets `debug.sf.kompakt.fb_cpu_read=1`. With KompaktOS frameworks_native 0003 SurfaceFlinger then gives the
composer a frame it can read fast: 1.9 ms a frame for the copy, 7.6 ms without.

```sh
kernel/5.10/tools/pack-boot.sh <lineage tree> out510 <KompaktOS boot.img> <stock dtbo.img> <lk.img> boot.img dtbo.img
```

`pack-boot.sh` makes the boot image and dtbo that go with that vendor image. It keeps KompaktOS's recovery, swaps in
the kernel, the dtb and the e-ink modules, and stops if the bootloader could not apply the dtbo. The boot image, dtbo and
vendor image only work together.

## Patches

Most of these bring back what 4.19 does and the vendor partition expects. The commit messages have the reasons and the
measurements.

| patch | what |
|---|---|
| 0001 | board device tree, the DSI panel off, `kompakt.config` |
| 0002 | DRM device for the e-ink panel; Mudita's e-ink loader, battery monitor, Offline+ switch, touch and fingerprint drivers |
| 0003 | notification LED, warm and white flash, front light on 1.4's straight line |
| 0004 | gc08a3 and ov8856 cameras |
| 0005 | battery capacity, gyro bias, USB serial, NFC secure element, Mudita's charger changes |
| 0006 | config: no LTO, CFI, shadow call stack or FPSGO |
| 0007 | interrupt polarity set through `sysirq` |
| 0008 | device tree changes only 5.10 may see; LK panics on them in the dtbo |
| 0009 | no `dummy_udc`, which adb could bind to |
| 0010 | the open e-ink driver from KompaktDevice 1.4 |
| 0011 | ION, which the GPU's EGL opens |
| 0012 | 8 MB for the Wi-Fi driver's buffers |
| 0013 | the vibrator node the vendor's HAL writes |
| 0014 | MT6370: use the Type-C I²C client from the stock overlay |
| 0015, 0016 | MT6370's I²C bus at 3.4 MHz |
| 0017 | Type-C controller starts, so attach events arrive |
| 0018 | battery gauge in the kernel |
| 0019 | camera ISP interrupts from the device tree |
| 0020, 0030 | register bank and NACK interrupts on the shared I²C buses |
| 0021 | MediaTek's display pipeline off |
| 0022 | `dramc` published only after its probe succeeds |
| 0023–0025 | headset jack: wait queue, mic select, card name |
| 0026 | modem exception dump skips queues that were never set up |
| 0027, 0032 | fingerprint: IRQ freed once, SPI clock held for the TEE |
| 0028, 0029, 0031 | front light at full range, flash switches at 4.19's paths |
| 0033 | RAM type and speeds for `dramc`, which LK does not pass |
| 0034 | USB: deep sleep while plugged in |
| 0035 | 4.19's ION ioctls, for the camera and codecs |
| 0036 | 4.19's camera ISP ioctls and bandwidth request |
| 0037 | 4.19's `/dev/mtk_cmdq` interface |
| 0038 | SMI debug driver no longer blocks the codec's memory port |
| 0039 | video codec interrupts level-low |
| 0040 | 4.19's JPEG encoder interface |
| 0041, 0042 | DVFSRC: register setup, start and screen state |
| 0043 | TEE driver accepts kernel pointers, for fingerprint |
| 0044 | power-efficient workqueues, tmpfs xattrs and ACLs |
| 0045 | no `initcall_debug` |
| 0046, 0047 | idle: next timer from cpuidle, no s2idle in states that need the SPM |
| 0048, 0049 | front light PWM: duty changes while running, 4096-cycle period |
| 0050 | no generic NFC stack, which blocked the NXP driver |
| 0051 | USB host and device mode |
| 0052 | SMI clocks off and on around system sleep |
| 0053 | shared I²C buses work after deep sleep |
| 0054–0093 | multi-gen LRU, from Google's android13-5.10 |
| 0094 | multi-gen LRU: upstream fix for file pages read through descriptors |
| 0095 | multi-gen LRU on at boot |
| 0096 | no MediaTek pass that switches off unused clocks |
| 0097 | DVFSRC start driver as its own option, off |
| 0098 | RPMB multi-block access without Trustonic |
| 0099, 0100 | console on UART0, warnings and errors only |
| 0101–0107 | in-tree drivers built in |
| 0108 | trigger type for the watchdog interrupt |
| 0109, 0110 | hardware RNG |
| 0111 | no CMDQ test driver or power-domain checker |
| 0112 | EMI MPU protects the AP, SCP and SSPM memory |
| 0113 | DVFSRC helper checks the perf path for errors, not the HRT path |
| 0114 | touch: virtual key list no longer repeats the first key |
| 0115 | USB: VBUS supply optional |
| 0116 | MMC debug registers once |
| 0117 | camera clocks across suspend |
| 0118 | SMI larb0 not held on from boot |
| 0119–0121 | e-ink: only the open driver; `meink.ko` is read as a file for its tables and pictures, never loaded |
| 0122 | e-ink hooks registered with their own types |
| 0123 | e-ink: only reviewed commands, and tables within the stock drive limits |
| 0124 | e-ink: no experimental waveform modes |
| 0125 | e-ink: a faster table for the Fast modes, `kompakt_wf_fast`, off by default |
| 0126 | e-ink: cached frame buffers |
| 0127 | e-ink: frames handed over on the high-priority workqueue |
| 0128 | e-ink: no delay before the first frame after a wake |
| 0129 | e-ink: no frame rate cap unless `fps_limit` is set |
| 0130 | e-ink: end of a pass noticed within 1 ms |
| 0131 | GPU and modem power throttling |
| 0132 | `dvfsrc_req_ddr_opp -1` releases the DRAM request |
| 0133, 0134 | CPU-memory manager and interconnects built in |
| 0135 | throttling callbacks registered early are kept |
| 0136, 0137, 0139 | EEM: CPU voltages from the chip's calibration |
| 0138 | DRAM speed boost for the vendor's power service |
| 0140 | idle: MCDI's latency and residency for every state |
| 0141 | front light does not look for a DRM connector |
| 0142 | eMMC and SD named as vold and ueventd expect |
| 0143 | recovery: e-ink tables from the ramdisk |
| 0144 | crash on reading `low_battery_modify_threshold` |
| 0145 | suspend reports which interrupt woke the phone |
| 0146 | e-ink: next frame prepared before the pass ends, from #6 |
| 0147 | e-ink: render thread at real-time priority |
| 0148, 0149 | e-ink: panel temperature read at a speed the controller supports, kept on Mudita's scale |
| 0150 | `reboot recovery` and the other reboot modes |
| 0151 | frames turned for the upside-down panel in the DRM driver, so recovery is upright |
| 0152 | a finger that wakes the phone keeps it awake until read (4.19 patch 0081) |
| 0153–0155 | host tools build with OpenSSL 4 |
| 0156 | speaker amp mode for the Volume booster (4.19 patch 0073) |
| 0157, 0158 | quieter kernel log (4.19 patches 0076 and 0075) |
| 0159 | the shown battery percentage no longer falls twice as fast as the battery |
| 0160 | the battery shows 100% when the charger is done; it could stay at 95% |
| 0161 | page faults on files and swap without `mmap_lock`, as on 4.19: apps open faster when memory is full |
| 0162 | memory mapped in blocks and less GKI hardening (KFENCE, RODATA_FULL, INIT_ON_ALLOC, UBSAN off), as on 4.19 |
| 0163 | graphics memory no longer makes the kernel compact memory, as on 4.19 |
| 0164 | memory reclaim skips the per-app slab lists, which are not in use |
| 0165 | 0094 taken out again: slightly better without it |
| 0166 | memory reclaim no longer searches the memory map for every page it looks at, as on 4.19 |
| 0167 | file pages read ahead of use count as unused until an app uses them, as on 4.19 |
| 0168 | after a disk read only the page an app asked for is mapped, as on 4.19; its neighbours no longer look used |
| 0169 | swap compresses 6 to 11% faster, with a smaller lookup table |
| 0170 | freeing memory loads the next page ahead of time, as on 4.19 |

`0125`, `0127`–`0130`, `0146` and `0147` make e-ink faster than on 4.19.

Two boot orders matter:

- `mtk_dramc` and `dvfsrc-opp-mt6761` have to probe before `mtk-dvfsrc`. Otherwise ATF loads the SPM firmware for
  another RAM type, and the first DRAM switch hangs the phone.
- The e-ink modules load as `meink_hal`, `kompakt_eink`, `meink_loader`.

## Left out

- MediaTek's scheduler and FPSGO. `uclamp` replaces SchedTune, and `mq-deadline` replaces CFQ.
- `/proc/perfmgr`. The power service uses cpufreq, devfreq and `uclamp` instead. 4.19's own touch boost is missing.
- The GPU limit at 15% battery. 4.19's code marks it `todo: disable it`.
- 4.19 patch 0080. The composer already times vsync that way.
- SPI above 13.65 MHz. At 18.2 MHz the panel's controller lost sync until a restart.

## Open

- Not tested: headset calls, wireless charging, a weak battery.
- Deep idle is not entered. SODI and SODI3 are.
- About 2 in 5 boots log a blocked EMI MPU read by the connectivity chip at `0x80000000`. It is harmless.
- `/proc/mtk_usb` and `MAINAF` are registered twice, which logs a warning at boot.
