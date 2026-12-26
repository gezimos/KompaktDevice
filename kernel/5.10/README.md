# kernel/5.10

The Kompakt on MediaTek's 5.10 BSP (`k61v1_64_bsp_k510`, MT6761), from
[minimalcompany/mp01-kernel](https://github.com/minimalcompany/mp01-kernel) 5.10.233.
**Boots to Android on the panel; after `dev.sh up`: touch, GPU, e-ink, USB/adb with unplug detection, the
TEE, front light, vibration, Wi-Fi, Bluetooth, modem, audio, sensors, charger and gauge, fingerprint, camera
(preview, photo through the hardware JPEG encoder), hardware video encode and decode, vcore and DRAM DVFS,
and deep sleep plugged and unplugged.** In-tree drivers are built in, as 4.19; the out-of-tree ones (GPU,
connectivity, the e-ink driver) load from `load.sh` at post-fs-data.

```
patches/    the kernel series
modules/    GPU and connectivity modules, fetched at pinned commits
tools/      build, backup, one test boot, dev.sh, load.sh, fixup.sh; eink-test/ records every panel transfer through a fixed run and compares two runs
hwc/        the display composer (hwcomposer.mt6761.so): SurfaceFlinger's frame into the DRM device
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

`tools/dev.sh` is the fast loop on a phone running the test image (its work tree is the ignored `work/kernel-510`): `build`,
`load <modules>`, `reload`, `crash` (the last pstore fault), `swap test|stock` (verified), and `up`, which brings
a fresh 5.10 boot to a working screen (`fixup.sh`, GPU, front light, e-ink, composer). Modules are loaded by hand
for now; the vendor's `init.project.rc` loads 4.19 ones. `hwc/build.sh <ndk>` then `hwc/deploy.sh` put the
composer over the vendor's by bind mount.

The config is `gki_defconfig`, MediaTek's `k61v1_64_bsp_k510_defconfig`, then `kompakt.config`
(no LTO, CFI or shadow call stack: they were off for the prebuilt `meink.ko`, which is no longer loaded).

The in-tree drivers are built in, as 4.19, so first stage loads no modules. Built in, they keep the
DVFSRC order (see DVFSRC below): `mtk_dramc` and `dvfsrc-opp-mt6761` probe before `mtk-dvfsrc`, and CPU
DVFS starts at `late_initcall`, after the helper's kick. The secure OS prints to UART0, so the console stays
there (`console=ttyS0`, warnings only), as on 4.19; otherwise its clock goes as unused and the TEE stalls.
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
| 0009 | USB device only (`dr_mode = "peripheral"`) until the MT6370 Type-C chain was ported; undone by 0061 |
| 0010 | no `dummy_udc`, which Android could bind adb to |
| 0011 | the open e-ink driver (`kompakt_eink.ko`) and loader as KompaktDevice 1.4's patches 0020–0079 leave them, on 5.10 |
| 0012 | the DRM file is `kompakt-drm.c`: `kompakt_eink` is the open driver's module name |
| 0013 | the open driver's ops are a GPL export, as 5.10's `symbol_get` wants |
| 0014, 0015 | `ION` with the system heap: the PowerVR EGL opens `/dev/ion`, asks for MediaTek's heap id 10 (served from the system heap) and sends `ION_IOC_CUSTOM` (accepted) |
| 0016, 0017 | the front light: `leds-mtk` forced 80 levels; now 255 and a straight line (`kompakt,duty-per-level`), as KompaktOS 1.4's patch 0060 |
| 0018 | 8 MB for the Wi-Fi driver's reserved buffers: 3 MB held 230 of its 768 TX buffers |
| 0019 | the vibrator has the `timed_output/vibrator/enable` node the vendor's HAL writes |
| 0020 | the MT6370 MFD adopts the Type-C I²C client the stock overlay declares at 0x4e |
| 0021 | `i2c-mt65xx` honours `mediatek,hs_only`, as MediaTek's 4.19 driver |
| 0022 | i2c5 for the MT6370 as on 4.19: 3.4 MHz, high-speed only |
| 0023 | the Type-C controller starts as the notifier its consumers wait for |
| 0024 | the battery gauge runs in the kernel |
| 0025 | camera ISP interrupts follow the device tree |
| 0026, 0036 | i2c2/3/4/6 use the APMCU register bank, and shared buses leave NACK interrupts off, as 4.19 |
| 0027 | the MediaTek display pipeline (`dispsys`) stays off: `kompakt_eink` draws |
| 0028 | `dramc` publishes its device only once probe succeeds |
| 0029–0031 | headset jack: `mt6357-accdet` static wait queue, Mudita's mic select, the card name the HAL expects |
| 0032 | the CLDMA exception dump skips queues that were never set up |
| 0033, 0038 | fingerprint: the IRQ freed once; the SPI clock held for the secure world, as 4.19 |
| 0034, 0035, 0037 | front light full range with AAL off it, the thermal cap kept; MT6370 flash switches at 4.19's sysfs paths |
| 0039 | `dramc` gets the RAM type and speeds this LK does not pass: LPDDR3, 1866/1534/1466 |
| 0040, 0041 | USB repeats its SPM resource request when the sleep driver loads after it (plugged-in deep sleep); device-only USB follows unplug and replug from charger detection (the latter undone by 0061) |
| 0042 | ION serves the 4.19 handle ioctls and MediaTek's custom commands (`GET_PHYS`, `GET_IOVA`, cache sync); a buffer's device address lives as long as the buffer, as with 4.19's M4U, for 32-bit callers too; replaces 0015's stub |
| 0043 | the ISP driver keeps 4.19's ioctl numbering and structs; the HAL's bandwidth request (bytes a frame, fps) is voted as 4.19 did, ×1.33, on the IMGO port |
| 0044 | MDP: `/dev/mtk_cmdq`, 4.19's `cmdqSecDataStruct` and 4.19's cmdq event numbering |
| 0045 | the SMI debug driver maps larbs without device-managed resources, so larb1 (video codec, JPEG) binds |
| 0046 | the video codec requests its interrupts level-low, as 4.19 |
| 0047 | the 4.19 JPEG encoder interface (`/proc/mtk_jpeg`), 4.19's register code with buffers from ION |
| 0048 | DVFSRC writes the MT6761 register setup this ATF leaves to the kernel |
| 0049 | the DVFSRC helper kicks vcore DVFS and reports the screen state (`FB_ACTION`) to ATF, as 4.19's `dvfsrc-up` |
| 0059 | config: no generic NFC stack, as 4.19; its `/sys/class/nfc` kept the NXP driver from probing |
| 0060, 0061 | USB host: the extcon waits for the charger driver and reads its type at probe; dual role again |
| 0062 | SMI clocks go off and on around system sleep, as upstream: sleep gated them while still counted on, and the camera domain could not power off |
| 0063 | i2c2/3/4/6 get multi-channel mode back on resume, as 4.19; the camera sensor and NFC stopped answering after deep sleep |
| 0064–0103 | Multi-gen LRU, as 4.19: Google's android13-5.10 backport with its fixes and upstream prerequisites, each `cherry picked from` there; conflicts with the android12-5.10 vendor hooks and MediaTek changes are noted in the commit |
| 0104 | Multi-gen LRU on at boot, as 4.19 |
| 0105 | No MediaTek disable-unused clock pass, as 4.19: it switches off clocks only the secure world uses |
| 0106 | DVFSRC start driver as its own option, off here: the DVFSRC helper starts it, as 4.19 |
| 0107 | RPMB multi-block access on Microtrust phones, as 4.19, so the driver builds without Trustonic |
| 0108, 0109 | Console on UART0, as 4.19: the secure OS prints there and stalls once its clock is switched off as unused; warnings and errors only, which saves about 3 s of boot |
| 0110 | First-stage drivers built in, as 4.19 (Trustonic off, as 4.19); CPU DVFS and PPM wait for the display group |
| 0111–0114 | zram; keys, LEDs and flash; DCM, cpuidle, power status and PMIC efuse; CCMNI, RPS, conn_md and BTIF: built in, as 4.19 |
| 0115 | MDP allocates its engine callback table at init: built in, engines register before the CMDQ device probes |
| 0116 | The rest of the in-tree drivers built in, as 4.19, as one group since they link to each other; headset detection too, which 4.19 kept a module, because the 5.10 codec calls it |
| 0117 | Watchdog interrupt gets a trigger type (level high, as MT6768): IRQ_TYPE_NONE tripped the GIC's boot warning |
| 0118, 0119 | Hardware RNG under the 5.10 driver's name (`arm,sec-rng`, as MT6765/MT6768), built in as 4.19 |
| 0120 | The display pipeline stays off because there is no DSI panel (0027's message gave the IOMMU oops as the reason) |
| 0121 | No CMDQ test node or power-domain checker, as 4.19: built in, the test driver kept MDP from initializing (its resume notifier oopsed) and the checker failed suspend |
| 0122 | EMI MPU takes the DRAM range from memblock, as 4.19: this LK does not pass it, so the AP, SCP and SSPM regions were never protected |
| 0123 | DVFSRC helper checks the perf path it just got (MediaTek checked the HRT path) |
| 0124 | Touch virtual keys listed without snprintf copying the buffer into itself: the list was the first key repeated |
| 0125 | MUSB VBUS supply is optional: the dummy was disabled unbalanced at init; extcon drives the OTG VBUS |
| 0126 | MMC debug registers once when the eMMC and SD hosts probe in parallel |
| 0127 | The resume call gives ATF the multi-DMA register (0xf8c), not its table index: 0063 passed the index, so after enough suspends i2c3 (NFC) and i2c4 (camera) stopped answering. 300 forced suspends clean, against 75 before |
| 0128 | The camera ISP drops and retakes its clocks in the device suspend and resume callbacks, as 4.19. MediaTek's 5.10 port dropped them in a PM notifier, before the freezer, and never took them back: a camera open across a suspend came back with its clocks off, and closes disabled them again |
| 0129 | SMI larb0 is not held on from boot. The hold is for a bootloader-lit DSI panel that the display driver releases; there is no panel and that driver is off, so the display domain and SMI clocks stayed on and blocked SODI3 and deep idle |
| 0130 | The open e-ink driver has no shadow mode: it read meink's live objects and tapped the HAL's writes to check meink against the open driver |
| 0131 | The open e-ink driver only: no meink mode, no fallback to it, no boot counter in `/metadata`; the waveform table, gamma curves, pictures and temperature correction come only from `/vendor/lib/modules/meink.ko`, read as a file |
| 0132 | The e-ink loader drives only the open driver: the patches into meink's code, the reads of its objects and the latch thread started only for it are gone, and the waveform dials and sleep picture work on the open driver's copies. meink is no longer loaded |
| 0133 | The e-ink hooks are registered with their own types: the frame hook returns int but was stored and called as returning void, which CFI does not let through |
| 0134 | Only reviewed commands and tables reach the panel, as InkBoy does: one allow-list of the commands Mudita's driver sends, and a check before every table upload (drive codes 1 and 2, frame count, zero tail, and no transition driven harder or more one-sidedly than in any stock table of the same temperature band) |
| 0135 | No experimental waveform modes: GL16 trim, Fast with greys, direct DU2, fast grey, A2's grey release, the ghost cleanup and Auto go. The app never offered them, and the trim and the cleanup pushed pixels one way on every refresh |
| 0136 | A fast table for A2, off by default (`kompakt_wf_fast`): 55% of each band's frames, at least 4, and every changed level driven to black or white within the stock bound, as InkBoy drives changed pixels to their target. 109 ms per pass instead of 189 at room temperature, measured before the stock bound was taken per band |
| 0137 | The e-ink DRM buffers are cached shmem, not write-combined CMA: nothing scans them out by DMA, and the kernel's copy of each frame drops from 16 ms to 2 ms |
| 0138 | Frames are handed to the panel driver on the high-priority workqueue: 1 ms of waiting instead of 3 |
| 0139 | No frame delay after a wake: meink held the first frame after an unblank or AOD entry for 250 ms (and an early power-down for a second). Wake key to first image: 540–640 ms before, 277–384 ms after |
| 0140 | No frame rate cap unless `fps_limit` asks for one: meink slept up to 16 ms after each frame with the screen lock held; the render thread draws the newest frame anyway |
| 0141 | The end of a pass is noticed within a millisecond: the busy wait slept `msleep(3)`, two 4 ms ticks, and counted 3 ms a loop. The fixed cost of an A2 pass drops from about 24 ms to 16 ms |
| 0142 | The GPU and modem power throttling and the modem power meter are built in, as 4.19: modules nothing loaded. 5.10's extra CPU cap (850 MHz) stays off: PPM's power budget limits the CPU, as 4.19 |
| 0143 | `dvfsrc_req_ddr_opp -1` releases the DRAM request, as 4.19's helio-dvfsrc took it: the vendor's init holds DRAM at its top level during boot and lets go with -1, which this driver refused, so the hold stayed (Vcore 0.8 V, DRAM 1866 MHz while awake) once the interconnect was built in |
| 0144 | The CPU-memory manager (cm_mgr) is built in, as 4.19 |
| 0145 | The EMI and multimedia interconnect providers are built in: cm_mgr's and the camera's bandwidth requests now reach the DVFSRC. Idle with the screen on: Vcore 0.7 V, DRAM 1534 MHz |
| 0146 | A throttling callback registered before its driver probes is kept, as 4.19: the camera flash asked first and never heard of a weak battery |
| 0147, 0148 | EEM: the preloader's calibration is applied, as 4.19's Picachu; the interrupt is active low; a wrong boot voltage ends in the stock voltages, not an endless loop |
| 0149 | The DVFSRC devfreq driver is built in: the vendor's power service raises the memory speed through it on an app launch |
| 0150 | EEM is built in, as 4.19's PTPOD: CPU voltages from this chip's calibration, 0.925 V instead of 1.025 V at 2.0 GHz on the test phone |
| 0151 | Idle: every psci state gets MCDI's own latency and residency (5 ms, as 4.19) instead of the device tree's 1.2 to 2 ms; the last two had a latency of 0 and passed every latency limit |
| 0152 | The front light no longer asks MediaTek's unused DRM driver for a connector on every change, which logged an error each time |
| 0153 | The eMMC is `bootdevice` and the SD slot `externdevice`, as 4.19: vold takes SD cards only by that name, so none could mount |
| 0154 | recovery: the e-ink driver reads `meink.ko`'s data from the ramdisk, as `/vendor` is not mounted there |
| 0155 | reading `low_battery_modify_threshold` crashed the kernel: it shows a table this phone's DT does not have; no node then, as 4.19 |
| 0156 | Suspend reports which interrupt woke the phone again, as 4.19 did, so batterystats can attribute wake-ups; MediaTek's 5.10 port had commented it out for want of its GIC helper |
| 0157 | E-ink: the next frame is dithered and packed while the pass before it ends, from the HAL's measured pass length, so only its upload follows; scrolling in Fast 163.7 → 154.2 ms a pass (`prep_early`, from KompaktDevice #6) |
| 0158 | E-ink: the render thread runs at the lowest real-time priority; with every core busy the longest wait between passes fell from up to 11 s to 0.25 s |
| 0159, 0160 | E-ink temperature: read at the controller's read speed (4 MHz, UC8179 needs a 230 ns cycle), not 13.65 MHz, where the byte came back halved and now and then with a bit flipped; then halved again on purpose, since Mudita's correction (+11) and the app's Text speeds are set on that scale, so every waveform keeps its 4.19 band; below zero reads as negative |
| 0161 | `reboot recovery` (and bootloader, charger) works: the reboot-mode driver, which leaves the mode in the watchdog's register for LK, is built in as 4.19; as a module nothing loaded it and the phone started Android again |
| 0162 | The DRM driver turns each frame 180 degrees for the upside-down panel, as 4.19's display overlay did for every layer (`MTK_LCM_PHYSICAL_ROTATION_HW`); the composer copies straight, and recovery is upright |

Out of tree: the GPU from Mudita's own DDK (`m1.15ED6070602`, the one the phone runs) ported to
gpufreq v2; Wi-Fi, Bluetooth, GPS and FM from Motorola's MediaTek connectivity repos; Mudita's
closed `meink.ko` is not loaded: the open e-ink driver reads its tables and pictures from the file (0130–0132).

Checked against the stock blobs and the live phone: regulator limits, CPU and GPU voltage tables,
charger and gauge values, and the e-ink, touch and LED wiring are 4.19's.

## On the phone

What each boot stopped at, in order (5 and later were fixed in the tools or the composer, not in patches):

1. LK panicked in a loop: the dtbo used labels its 4.19 dtb lacks (0008).
2. `vold` waited for keymaster: the Microtrust driver loaded but left the TEE down without
   `microtrust,real-drv` (0008). With it, `/data` unlocks and SurfaceFlinger and zygote start.
3. No adb: `musb_main.ko`, the controller driver for the `musb-hdrc` device the glue creates, was not
   loaded, so `/sys/class/udc` stayed empty (`try-boot.sh`'s module list, 0009, 0010).
4. The closed `meink.ko` drew the first frame and then corrupted memory in its own start-up. The open
   driver in open mode runs none of meink's code (it reads meink's tables only) and draws (0011–0013).

5. SurfaceFlinger needs a composer: the vendor's wants `/dev/mtk_disp_mgr`. `hwc/` replaces it; the GPU
   needs `fhctl` (the frequency-hopping module) before `mtk_gpufreq_mt6761`.
6. `system_server` crashed in a loop: `PersistentDataBlockService` reads `/dev/block/platform/bootdevice/by-name/frp`,
   which 5.10 names `11230000.mmc`, with permissions `ueventd` gives by that path (`tools/fixup.sh`).

7. The camera opened but crashed: the vendor userspace (Android 12, built for 4.19) talks to the
   handle-based ION, the 4.19 ISP ioctls, `/dev/mtk_cmdq` with 4.19's job struct and event numbers, and the
   4.19 JPEG encoder (0042–0047). Two lessons from the way there: MediaTek's custom ION structs hold a
   `u64`, so their union starts at 8 for 32-bit callers too (the video codec HAL is 32-bit); and the
   camera keeps a buffer's device address after freeing its handle, which 4.19's M4U allowed.
8. larb1 (codec and JPEG memory port) never bound: the SMI debug driver put device-managed mappings on
   the unbound larb, the core refused its probe with `-EBUSY` and left its supplier links stuck (0045).
9. Loading the video codec froze the phone in an interrupt storm: 5.10 asked for level-high (0046).
10. The codec list lacked the hardware codecs because `mediaserver` built it before `/dev/Vcodec` existed;
    `dev.sh up` restarts it.

### DVFSRC

On 5.10 vcore sat at 0.65 V, DRAM never switched and the DVFSRC reported `idle timeout` constantly. That
was behind the GPU panic at 660 MHz (gpufreq reads vcore back and aborts), slow camera and media, and the
unplugged deep-sleep hang. 4.19's sequence on this ATF: `SET_FREQ` and the SPM firmware index
(`dvfsrc-opp-mt6761`, at `fs_initcall`), `DVFSRC_INIT`, the register table (0048), then the helper's
`KICK` (0049). On 5.10 every `KICK` reset the phone (`HW_reboot` or `SSPM_reboot`).

Splitting the first transition showed voltage changes worked and the first DRAM switch hung within
0.5 ms. Register dumps of both kernels at the same level (a 4.19 module built against the stock tree,
with CRCs from the vendor modules) then showed the SPM running a different firmware: `PCM_IM_PTR`
`0x77ff8d24`/`0xb9e` on 5.10, `0x77ff0044`/`0xb78` on 4.19. `mtk-dvfsrc` probes in first stage (the eMMC
needs it) and sent `DVFSRC_INIT` before the index arrived, so ATF loaded the firmware for another DRAM
type. With `mtk_dramc` and `dvfsrc-opp-mt6761` first, it loads LPDDR3-1866, and the DRAM switches.
Ruled out on the way: clocks (`clk_ignore_unused`), the SSPM IPI layout and QoS, the EMI MPU (off on
4.19 too), FHCTL and the DRAMC shuffles (equal), the modem and SPM drivers running.

Checked after: vcore and DRAM follow requests both ways, the GPU runs 660 MHz at 0.80 V, MDP jobs take
8 ms instead of 50, and unplugged deep sleep passed 10 of 10.

The e-ink modules load in order: `meink_hal`, `kompakt_eink`, `meink_loader`; the SPI controller is up from first stage.

## Left out on purpose

- MediaTek's 5.10 scheduler, and FPSGO with it: four equal cores gain little from its placement, and its frequency
  tables come from a node this DT does not have. `uclamp` replaces SchedTune and `mq-deadline` CFQ, both gone from 5.10.
- 4.19's `/proc/perfmgr`: the vendor's power service sets the CPU floor through cpufreq, memory through devfreq (0149)
  and the foreground boost through `uclamp`, where `load.sh` points its config. 4.19's own touch boost needs
  MediaTek's `libtouch_ll_wrap`, which KompaktOS does not have; the service's touch hint works.
- The GPU cap at 15 % battery (390 MHz on 4.19): 4.19's own code marks it `todo: disable it` and MediaTek's 5.10 DT
  sets no limit. The low-voltage and over-current caps (485 MHz) are kept.
- An SPI clock above 13.65 MHz: image data at 18.2 MHz put the panel's controller out of step until a restart, as on 4.19.

## Open

- Recovery boots and draws upright in black on white, with this build's e-ink modules from the ramdisk (0154, 0161, 0162).
- Video recording runs at about 3 fps: the sensor and pass 1 run at 30 fps and the preview at about 16,
  but frames drop once the 1080p recording stream is added; some MDP jobs take up to 416 ms.
- Standby: the kernel sleeps 20 to 50 s at a time with the radios off. With them on it wakes every few seconds, mostly
  for Wi-Fi packets and the modem (0156 names the interrupt). With Wi-Fi calling on, the modem reports signal every
  5 s: QNS asks for reports while idle and the vendor RIL answers with `AT+ECSQ=1`, the same on 4.19.
- Boot-time policy: `load.sh` loads the out-of-tree modules from `/data`, runs `fixup.sh`, binds the
  composer; SELinux stays enforcing.
- Boot: 8 of 10 boots reach post-fs-data at about 22.7 s (4.19: 22.0 s); 2 of 10 lose about 4 s in first stage.
- Fingerprint works after a boot with no manual step. A match takes 0.2 to 0.8 s (the sensor retries weak images);
  a press of the key it sits in discards a match made just before it, which is Android's rule for such sensors.
- SELinux denials left, all in KompaktOS's policy: `system_suspend` cannot read `/sys/class/wakeup` (new in 5.4,
  so unlabelled); the codec's `emi_ctrl/concurrency_scenario` and some `vendor_default_prop` reads are denied on
  4.19 too.
- 2 of 5 boots log an EMI MPU read violation by the connectivity chip at `0x80000000`: its default window, read
  between `wmt_drv` protecting its memory and remapping the window to it. Blocked, and the order is 4.19's.
- Phone settings, not in this tree: FUSE passthrough (`persist.sys.fuse.passthrough.enable`, reads through
  `/sdcard` 176 to 240 MB/s) and ART's userfaultfd GC (`runtime_native_boot/enable_uffd_gc_2`; 4.19 has no
  userfaultfd and falls back). KompaktOS would set them in its build.
- DOZE paints and DOZE_SUSPEND sleeps the panel, as on 4.19; untested, KompaktOS 1.4 shows its always-on display as
  the sleep picture with the display off and asks for neither.
- Known warnings at boot: `/proc/mtk_usb` is created by both the PHY and MUSB drivers; `MAINAF` registers twice
  (a static device and the DT node). Both are MediaTek's and were there before.
- EEM is tested under load at every step and across fast frequency changes, not yet through suspend.
- Video recording is untested since the interconnect is built in.
- The boot logo stays about 8 s after the boot animation starts: SurfaceFlinger's RenderEngine is busy until its first
  frame, most likely priming its shader cache.
- Idle: SODI is entered now that unused clocks go off at boot; SODI3 too, with the cable out; deep idle is not.
- Not carried: `nvrom_write`; about 300 flagged Mudita files are unread.
- `init.project.rc` loads the 4.19 vendor modules by name; 5.10 rejects them.
