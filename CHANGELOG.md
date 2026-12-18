# Changelog

The boot image (kernel and LineageOS recovery) and the vendor images. Each
KompaktOS release ships these inside its full update package; the recovery
image is also released here on its own.

## 1.4 (unreleased)

Boot 289, vendor 356 for Global and 356-usa for USA.

### Memory

- **MGLRU.** The kernel's choice of which memory to free is Linux 6.1's
  multi-gen LRU, backported to 4.19 from Kyle Anderson's kernel for the Palm
  PVG100, with the swap cache shadow entries it needs added for this tree, so
  refaults from zram are seen too. On by default. On the owner's phone, in a
  heavy round of 42 apps, a video and Maps: memory stalls 12.0 to 5.3 s a
  round, lmkd kills 21.5 to 3. By Jackson Goode. `kernel/patches/0053` to
  `0058`. Boot 285 on.

### Front light

- **Every brightness number is a step of light.** The previous kernel
  turned numbers 2 to 10 into light the LED cannot show, so the bottom of
  the brightness scale did nothing. The front light is now a straight line:
  each number adds the same light, from the dimmest at 2 to the same top as
  before at 255. Numbers saved under the old map mean a different light;
  KompaktOS converts them once at boot, so boot and system go together.
  `kernel/patches/0060`. Boot 287.

### Sound

- **The speaker's loudness can be chosen.** The speaker amplifier has a loud
  mode, which hisses faintly while it is on, and a quieter one with no hiss.
  MediaTek's code always used the loud one; the kernel now takes either, and
  the Kompakt app's Volume booster switches between them. Only the
  loudspeaker uses this amplifier, not the earpiece or headphones.
  `kernel/patches/0073`, `vendor/scripts/apply-speaker-amp-access.sh`. Boot
  300, vendor 365.

### Recovery

- **No more "Press power button to continue" at every start.** Mudita's
  bootloader remembers a dm-verity error, usually left by MuditaOS on a broken
  update, and from then on stops every start at that warning, KompaktOS
  included, and powers off after 5 s if nobody presses the button. It forgets
  the error only when the recovery leaves a mark that an update passed, which
  Mudita's recovery does and ours did not. Ours now leaves it after every
  successful install, so the next start clears the warning for good.
  `patches/bootable_recovery/0009`, boot 290.

### Update package

- **The package brings Mudita's 2.0.0 firmware for its slot.** MuditaOS keeps
  the bootloader (lk), the TEE, the power firmware (scp, sspm, spmfw) and two
  vbmeta images per slot, and rewrites them with every update. Our package did
  not, so an install ran on whatever the target slot last held: on a phone that
  shipped with MuditaOS 2.0.0, the factory's. The package now writes the
  region's 2.0.0 images, unmodified, as it already did with the modem.
  `tools/make-full-ota.sh`.

### E-ink

- **Fast speeds follow the panel's temperature.** Cold ink moves slower:
  Mudita's own fast waveform runs 7 frames from 24 °C up, 9 at 21 to 23 °C,
  11 at 18 to 20 °C, and more below. Speed 5 was 5 frames at any temperature,
  under half of what a 19 °C panel needs, and ghosted badly there. Each
  temperature band now has a floor, 5/7 of Mudita's count (`a2_min` of
  `meink_loader`: 19 17 15 13 11 9 7 6 5 5 5 5 5 5), and a lower speed is
  lifted to it: speed 5 is 5 frames on a warm panel, 6 at 21 to 23 °C and
  7 at 18 to 20 °C. Our driver reads the panel's real temperature (the
  sensor plus Mudita's +11, whatever the Text speed's offset), again every
  30 s while Fast runs, and ignores the sensor's short jumps 4 °C up: a
  warmer reading counts only after 2 minutes of warmer reads.
  `kernel/patches/0078`, vendor 368.
- **Two things changing at once update together in the Fast modes.** A frame
  with two separate changed areas took two panel passes, one after the other;
  it now takes one. Two areas moving at once update about twice as often
  (4.7 to 8.6 times a second at Fast speed 5). `kernel/patches/0061`,
  vendor 356.
- **No torn frames.** A moving object could show its top from one frame and
  its bottom from the next, because a new frame was captured while the last
  was still being copied. `kernel/patches/0062`, boot 289.
- **The e-ink mode settings read back right.** Reading gamma, contrast,
  brightness or the dither settings from `/sys/einkinfo` could give 0 while
  the mode had set something else: with the screen off, and for the dither
  type whenever our pattern dither was on. They now give the values in
  effect. `kernel/patches/0063`, vendor 357.
- **The PIN pad after a restart no longer shows over the sleep screen.** The
  screen is cleared to black and white at every lock and wake, but before the
  first unlock 7 of every 8 clears were dropped, so a wake to the PIN pad
  showed it over the sleep picture and the two stayed mixed on the screen.
  `kernel/patches/0064`, vendor 357.
- **Text and Quality start clean after a Fast mode.** Going from a Fast or
  Fast + dither app to a Text or Quality app left the first app's ghost on
  the white background, and nothing in Text or Quality ever removed it: those
  modes only change pixels whose grey changes. The first frame after such a
  switch now gets one full flash, then the mode carries on as before. The
  other direction already cleared. `kernel/patches/0067`, vendor 360.
- **Our e-ink driver runs the panel.** `kompakt_eink.ko` renders the frames
  in place of Mudita's `meink.ko`: the grey conversion and Mudita's dither,
  the waveform upload, the panel commands and meink's render state machine.
  meink stays loaded for its waveform table and as the fallback: two boots in
  a row that never complete with our driver go back to meink for good, and a
  start that fails inside a boot uses meink for that boot only, with the
  reason in `/metadata/kompakt_eink_fallback`. It sends only the newest frame,
  and sends nothing when no newer one came. Vendor 333 on.
  `kernel/patches/0052`, `0077` (vendor 366), `docs/Open-eink-driver.md`.
- **Charging while switched off no longer turns our e-ink driver off.** A
  start in power-off charging never reaches boot completed, so the next normal
  start took it for a failed boot and went back to meink for good. Charging
  mode now ends the boot as well. Phones already on meink: see
  `docs/Open-eink-driver.md`. Vendor 356, `vendor/scripts/apply-open-eink.sh`.
- **The sleep screen is painted by the driver**, from the picture in
  `sleep_image`: dithered to black and white as Fast shows it, or in 16 greys
  (`sleep_image_mode`). A picture written while the phone sleeps is painted on
  the sleeping panel (`sleep_image_repaint`), and the power-down can wait
  1.5 s for the first one (`sleep_image_defer`). KompaktOS's always-on display
  and Kompakt Sleep's screens are shown this way, in the tones of Fast + dither
  whatever mode the app in front uses. `kernel/patches/0052`, `0079`
  (vendor 369).
- **A reading app's page stays when the phone locks** (`sleep_image_keep`,
  set by the Kompakt app in E-reader mode), and a page written since is
  painted over it in 16 greys (`sleep_image_page`): KOReader's next page,
  turned with a volume key while locked. `kernel/patches/0052`.
- **No black frame at screen-off.** Android hides the app before the panel
  blanks, and the frame composed in between is black; on e-ink it was painted,
  and E-reader mode kept it. `kompakt_wf_hold`, written as the screen-off is
  asked for, holds frames and mode writes until the power-down.
  `kernel/patches/0052`.
- **A mode change shows.** A mode write paints nothing by itself, so 150 ms
  after the last one (400 ms after a wake) the frame goes through again when
  it was made before the change. Switching from Text or Quality into a Fast
  mode clears black, white, then the frame, so no greys stay; waking under a
  Fast mode clears the greys a sleep picture or a kept page left.
  `kernel/patches/0052`.
- **meink gets the newest frame, not one held through a refresh.** With meink
  painting, a gate lets one frame through at a time and reopens when only
  meink's own time with a frame is left in the pass. Proton Mail scroll in
  Fast: frame age 196 to 124 ms, outdated frames 63 % to 0 %. By Jackson Goode.
  `kernel/patches/0051`.
- **The chosen sleep screen shows from the first lock after power-on.** The
  e-ink controls were opened to apps at the moment Android says it has
  booted, which is also when the Kompakt app starts before the first unlock.
  The Kompakt app found them still closed, and until the first unlock the
  phone showed Android's always-on display instead of the chosen sleep
  screen. They now open before Android starts (vendor 354).
  `vendor/scripts/apply-eink-access.sh`.

### Mobile network

- **The SIM connects before you unlock.** Since vendor 325 the modem was
  started from a check of the Offline+ switch at boot, and that check never
  worked: it set its property with a tool that only prints its usage, so the
  modem waited until the Kompakt app started it after the first unlock, about
  74 s after power-on. The check now uses the vendor's own `setprop`, and the
  modem starts at about 24 s: signal shows on the lock screen, in service
  about 52 s after power-on (measured on vendor 353).
  `vendor/scripts/apply-offline-modem-gate.sh`.

### Fingerprint

- **A vendor without fingerprint, for a phone whose sensor is dead.** When the
  TEE finds no sensor, the fingerprint HAL crashes on its first call.
  `vendor/scripts/apply-no-fingerprint.sh` takes the feature away, so Android
  never starts the fingerprint service and the HAL is not started. Not in the
  release vendor; flashing the normal vendor of the same build undoes it.
- **The fingerprint driver no longer frees its interrupt twice.** Each restart
  of the fingerprint service left a kernel warning with a stack trace, again
  and again on a phone whose sensor service keeps restarting.
  `kernel/patches/0074`.

### Battery

- **The Wi-Fi driver logs less.** It wrote every firmware hand-off and a link
  report each second, 61 % of all kernel log lines (34 lines a second). Its
  log level is now set to warnings, errors and state changes when the driver
  loads and again each time Wi-Fi starts. `vendor/scripts/apply-wlan-log-level.sh`.
- **The kernel logs less.** MediaTek's drivers wrote routine readings into the
  kernel log: four lines on every temperature read, every battery and charger
  reading, and Bluetooth, SD card and I2C lines on every sleep and wake; the
  touch driver wrote a line for every point of every touch. They are now at
  debug level, off by default, so the log keeps what matters for longer. Touch
  down and up are still logged. `kernel/patches/0075`, `0076`.
- **The display stops waking the phone 36 times a second.** The Kompakt has
  no LCD, so the display driver's vsync is a stand-in: it slept 20 ms and
  gave no time. Android threw each one away as a repeat and kept asking, 36
  times a second for as long as the screen was on, with a line in the log
  each time (46 % of all log lines) and a kick that kept the display hardware
  out of its idle state. The stand-in now keeps a 60 Hz beat with real times,
  so Android learns it and stops asking, as on a phone with an LCD. With the
  phone asleep sooner, a finger that wakes it now keeps it awake until the
  sensor is read. `kernel/patches/0080`, `0081`. Boot 304.

## 1.3 (2026-11-21)

Boot 284 (released on its own as recovery 1.3), vendor 331 for Global and USA.

### Front light

- **Dim light has steps.** Android sends the front light 255 levels, and the
  kernel mapped them to the PWM in steps of 4 of 1023, so the bottom few
  percent the light runs at on e-ink had five levels, each a visible jump. The
  map is now a square law over a 4096-step PWM period at the same PWM
  frequency: the same light at the top, sixteen times the steps at the dim
  end, so the automatic brightness can fade a change of room through steps
  too small to see. Needs KompaktOS 1.3 for the fade and the curve.
  `kernel/patches/0041`.

### Offline+

- **Camera access is a real block, and only the app's choice.** The kernel cut
  the camera's power whenever the switch was engaged, so the camera could not
  open in Offline+ even with Camera access left alone in the Offline page, and
  turning it on only asked Android to block the camera, which a tap on the
  "unblock" prompt undid. The switch no longer touches the camera. With Camera
  access on, the Offline page now cuts the camera's power as well while the
  switch is on, and nothing on the phone can turn it back on until you flip
  the switch or turn the row off. Needs KompaktOS 1.3.
  `kernel/patches/0050`, `vendor/scripts/apply-camera-switch-access.sh`.

- **Started with Offline+ on, the modem no longer resets every 14 seconds.**
  With the switch engaged the modem fails its radio self-check as it boots, and
  MediaTek's init daemon restarted it without end, with the phone process dying
  and restarting alongside, for as long as the switch stayed on. The modem is
  now only started once the switch is off, at boot or when you flip it, and
  comes up within seconds of the flip. Needs KompaktOS 1.3 for the phone
  process half. `vendor/scripts/apply-offline-modem-gate.sh`.

### Memory

- **Apps you leave are frozen.** Android freezes an app a few seconds after
  you leave it, so it uses no processor until you come back. Two things kept
  it off at every boot ("Freezer disabled"): the kernel lacked the binder half
  of it, and Mudita's vendor pointed Android's freezer profile at a cgroup v1
  file this phone does not have. `kernel/patches/0040`,
  `vendor/scripts/apply-freezer-profiles.sh`.

### Flashlight

- **The warm light stays on when the white one goes off.** With both on,
  switching the white flashlight off turned the warm one off too, while its
  tile still showed it on. `kernel/patches/0037`.

### E-ink

meink draws, as in 1.2; these add to the tables and dithers it uses
(`kernel/patches/0035`).

- **No frozen screen after a wake right after locking.** With the always-on
  display coming straight from an awake screen, a wake within a second or two
  could meet a frame still being uploaded; a failed SPI write inside meink then
  left its buffer lock held, the next upload waited on it forever, and the wake
  behind that. The screen kept the clock until a forced restart. The loader
  now gives the lock back when an upload is rejected. `kernel/patches/0038`.
- **No black screen that never changes after locking.** The panel's clear as
  the phone locks could still be running when the phone went into deep
  sleep; its SPI write failed, meink kept its buffer lock, and the next
  always-on display update waited on it forever. The phone kept working
  (calls, unlock) behind a screen that never changed until a forced restart.
  Panel writes now wait for the phone to wake, and the loader gives the lock
  back after a clear or an open as well. `kernel/patches/0038`, `0049`.
- **No frozen screen when a mode changes as the phone locks.** A mode or
  waveform change that reached the panel after the always-on display had put
  it to sleep sent a waveform table to an unpowered panel; it never returned,
  and every wake after it hung until a forced restart. Changes made while the
  screen is off now wait for the wake. `kernel/patches/0043`.
- **Normal dither stays dithered when the driver redraws by itself.** meink
  redraws its last frame on its own when the always-on display comes on, on
  the full refresh every few updates and when clearing ghosts, and it took
  that frame undithered. With Normal dither the always-on wallpaper came out
  as hard black shapes after locking, and apps in Fast + dither could pick up
  grey patches that only a mode change cleared. Those redraws now use the
  dithered frame. `kernel/patches/0045`.
- **A wake that draws nothing is logged.** A wake within a few seconds of
  locking could leave the screen on an old picture while the phone ran
  normally. Two seconds after each wake the loader checks that something
  was drawn and logs it if not (`kompakt-eink: wake drew nothing`). It does
  not clear the screen: that never brought a frozen screen back, and it
  flashed healthy wakes. `kernel/patches/0046`.
- **No ghost of the previous screen after a slide-in.** A partial refresh
  could leave one changed area out (two separated areas, the first in two
  parts, such as the app drawer sliding over the home screen); that area kept
  the old picture until something redrew it. Every changed area now gets
  refreshed, or the whole screen is. The HAL.
- **Fast speed is the count asked for.** `kompakt_wf_a2frames` takes 2 to 11
  and gives the fast waveform exactly that many frames; 0 leaves Mudita's.
  The panel reports about 8 °C in a 20 °C room, so at Mudita's +11 offset the
  fast waveform has 11 frames, not 7. `kernel/patches/0048`.
- **Blue noise dithering** (`kompakt_wf_dither 4`): dots that stay put like
  Pattern, without its grid.
- **Text stays sharp with the Pattern, Hybrid and Noise dithers.** A pixel at a
  sharp edge (text, lines, icons) is cut to black or white instead of dotted;
  photos and gradients are still dithered. `kompakt_wf_dither_edge` sets how
  sharp, 0 turns it off.
- **Text in the Pattern, Hybrid and Noise dithers is as bold as in Normal.**
  They follow the mode's tone curve, as meink's own dither does, and cut text
  edges at the same grey; before, they saw lighter greys and drew thinner
  strokes.
- **Dither brightness** (`kompakt_wf_dither_light`, 0 to 3): lifts the dark
  greys of Pattern, Hybrid and Noise so photos keep their shadows; text keeps
  its weight.
- **Waking keeps your e-ink mode.** meink switched to Fast on every wake, so
  a Quality or Text phone drew the lock screen in Fast. The loader sets your
  mode again right after.
- **Locking goes straight to the always-on display.** No panel power-down
  and no sleep picture before it: the panel clears once as you lock, then
  draws the always-on display, whose clock and notification updates draw in
  Fast, whatever mode is chosen. The sleep picture still shows when the
  always-on display is off. `kernel/patches/0036`, `0047`.

## 1.2 (2026-10-20)

Boot 275 (released on its own as recovery 1.1), vendor 297 for Global and USA.

### Speed

- **Swiping and scrolling are smoother.** Each touch holds the CPU at
  1.075 GHz or more for a second, as MuditaOS does while scrolling.
  `vendor/scripts/apply-power-hints.sh`.

### Battery

- **Battery health reads 100%.** Full charge, the charge counter and the
  design capacity read 3037 mAh, what this phone charges the cell to.
  `kernel/patches/0026`.

### Sound

- **Quieter lowest ring and notification steps** on the speaker.
  `vendor/scripts/apply-volume-curves.sh`.
  - Android's default speaker curve instead of Mudita's.
  - Step 1 goes from -25.8 dB to -45.7 dB. Full volume is unchanged.
- **In-call earpiece volume goes much lower.** `vendor/scripts/apply-speech-volume.sh`.
  - The six call steps are -28, -21, -15, -8, -2 and +5 dB (Mudita's: -10 to
    +5 dB), on normal, VoLTE and Wi-Fi calls.
  - The loudest step is unchanged.
  - Needs KompaktOS 1.2, which drops MtkInCallService (device_phh_treble 0014).

### Notification light

- **The LED runs through LineageOS's lights HAL.** `kernel/patches/0027`,
  `0028`, `0029`, `vendor/scripts/apply-lights-hal.sh`.
  - Colours mix on the red, green and blue LEDs.
  - A steady light dims in 32 steps.
  - A pulsing light runs at full brightness: the PMIC's breath mode cannot be
    dimmed on this LED.
  - The driver logs each level it sets (`kompakt-led:` in logcat).

### E-ink

- **The last app no longer shows through the sleep screen.** `meink_loader`
  waits for a frame still on its way before the sleep picture.
  `kernel/patches/0020`, `loader.c`.
- **Waveform switches**, off by default. `kernel/patches/0020`,
  `vendor/scripts/apply-eink-access.sh`.
- **Waveform dials for experiments**, off by default: `kompakt_wf_a2frames`
  (Fast at 2 to 6 frames, every band) and `kompakt_wf_gl16trim` (frames
  dropped from the end of Quality). `kernel/patches/0030`, in the vendor's
  `meink_loader`; `apply-eink-access.sh` makes the two nodes writable like
  the switches.
- **`kompakt_wf_a2grey` works**: Fast with real greys. meink's `pixelbits`
  setter is a no-op and A2 is 1 bpp by its table, so the grey record never
  had grey input; the loader now lifts the depth to 4 after an A2 upload that
  carries it. Experiment, off by default. `kernel/patches/0031`.
- **Auto no longer flashes at the start of a scroll.** Its switch to the fast
  waveform went through meink's manual path, which clears black and white
  first; the loader now sets meink's own skip-once flag before that switch.
  `kernel/patches/0032`.
- **Bayer dithering as an option.** `kompakt_wf_dither` 1 or 2 replaces
  meink's Floyd-Steinberg with an ordered pattern (8x8 or 4x4) computed in the
  loader, so dithered pictures stop boiling while they move. Greys lighter
  than 208 or darker than 48 (`kompakt_wf_dither_cut`) stay pure white or
  black, so light backgrounds and text get no dots. Mode 3 is ordered error
  diffusion: Atkinson's diffusion rounding against a Bayer threshold
  (`kompakt_wf_dither_step`). Off by default, for testing over adb; the
  Kompakt app has no switch for it. `kernel/patches/0033`,
  `apply-eink-access.sh` makes the node writable.
- **A 4-grey fast mode for testing**: `kompakt_wf_du4` rebuilds the DU2
  table so every grey goes straight to every other in one push, balanced with
  Quality. About half of Quality's time. `kernel/patches/0034`.

## 1.1 (2026-10-03)

Boot 269, unchanged: the recovery stays `KompaktOS-Kernel-LineageOS-Recovery-1.0.img`.

- **Vendor 264** (Global) and **264-usa** (USA): `ipsec_mon` may read
  privileged route details (`nlmsg_readpriv`), which Android 16 asks for on the
  Wi-Fi calling tunnel's interface lookups.
  `vendor/scripts/apply-wifi-calling-access.sh`. The USA image is built from
  the same stage with `vendor/scripts/make-usa-vendor.sh`.

## 1.0

Boot 269, vendor 263 (Global) and 263-usa (USA).

- First release.
