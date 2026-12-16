# Our e-ink driver (`kompakt_eink.ko`)

Our own driver for the ED043WC5 panel, in place of Mudita's proprietary
`meink.ko`. Kernel patch `kernel/patches/0052`; test builds for 1.4 run it in
open mode. [E-inkdriver.md](E-inkdriver.md) describes the panel, the HAL and
the loader it works with.

## What it is

- Source: `drivers/misc/mudita/eink_loader/kompakt_eink.c` and
  `kompakt_eink.h`, with hooks in `loader.c` and `eink_spi_hal.c`.
- It reproduces meink's pipeline: RGB to grey, the tone table, Mudita's
  Floyd-Steinberg dither, packing to 1, 2 or 4 bpp, the waveform upload and
  the render state machine.
- `meink.ko` stays loaded. The waveform table and the four built-in pictures
  are read from it (from the file `/vendor/lib/modules/meink.ko` first, from
  its memory otherwise). The table is E Ink's and is never shipped in this
  repository.
- Recovery and fastbootd use the copy of meink in the boot image.

## Modes

| mode | who draws | use |
|---|---|---|
| `meink` | meink | the driver registers nothing |
| `shadow` | meink | the driver checks every image, waveform upload and refresh meink sends |
| `open` | our driver | |

- The vendor sets the mode: `ro.vendor.kompakt.eink` in `build.prop`, passed to
  the module as `driver=` (`vendor/scripts/apply-open-eink.sh <stage> <module dir> <mode>`).
- `/metadata/kompakt_eink` wins over the property.
- Fallback: an open driver that cannot start hands the panel to meink in the
  same probe, for that boot only; the reason goes to
  `/metadata/kompakt_eink_fallback` marked `this boot only`, and the next boot
  tries the mode again. `/metadata/kompakt_eink_boot` counts the shadow or open
  boots in a row that never reach boot completed (`boot_ok`); at 2 the next
  boot uses meink and writes `meink` to `/metadata/kompakt_eink`, with the
  reason in `/metadata/kompakt_eink_fallback` (kernel 0077, vendor 366; before
  it, one such boot was enough). Remove `/metadata/kompakt_eink` to return to
  the vendor's mode.
- Power-off charging (`on charger`) also writes `boot_ok`: a charging start
  never reaches boot completed. Before vendor 356 it turned the driver off.
- There is no switch to meink while running.

Check on a phone:

```sh
adb logcat -b kernel -d | grep -E "kompakt-eink: (open|shadow|meink) mode|boot completed in"
```

Back to the vendor's mode after a fallback (as root):

```sh
adb shell cat /metadata/kompakt_eink_fallback
adb shell rm /metadata/kompakt_eink
adb reboot
```

## What differs from meink

- **Newest frame.** The consumer waits for the refresh in progress, then takes
  the newest frame, and sends nothing if no newer frame came. meink takes the
  frame first and waits after, so its frame is a pass old (0051 puts a gate in
  front of meink for that; the gate is off while this driver draws).
- **Redraws.** The last-frame redraw, clear and refresh, and the switch clear
  send the frame as its dither draws it; meink sends it undithered.
- **The sleep screen.** Painted from `sleep_image` at the power-down, in A2
  dithered or in GL16 (`sleep_image_mode`); `sleep_image_keep` 1 leaves the
  page on the glass instead (E-reader mode). The picture, a repaint and a
  page painted while locked go through the start-up tone table (gamma 0.50,
  contrast 12, brightness 100, as in Fast + dither and Text), not the one the
  app in front set: Fast, soft's contrast 8 turned the white into dots
  (kernel 0079, vendor 369).
- **The reading app's next page.** While a kept page is on the sleeping
  panel, `sleep_image_page` (write 1, vendor 352) paints a picture written to
  `sleep_image` since over it, in GL16: the page a volume key turned while
  locked (KompaktOS frameworks_base 0172, KompaktKoreader). `-EBUSY` when no
  page is kept, `-EAGAIN` when nothing new was written. The glass then holds
  greys and not the newest frame, so the wake below draws the app again.
- **The wake.** At the unblank the loader puts the mode writes held for the
  wake in, then calls `wake(fast)`:
  - greys on the glass (a GL16 sleep picture, or a kept Text or Quality page)
    under a Fast mode get a black and white clear;
  - a kept page under Text or Quality is left as it is: no flash, no redraw;
  - the clear draws no frame itself. The frame follows through the normal
    path, in the mode asked for.
- **A mode change redraws.** A mode write paints nothing: mtkfb sends a frame
  only when the picture changes. The loader notes the settings each frame was
  handed over with and asks the driver (`stale()`) whether the glass is blank
  or in another waveform than asked. 150 ms after the last mode write, and
  400 ms after an unblank, a frame that is behind goes through again
  (`kompakt_request_repaint`). Log: `einkmode: ..., the frame goes through again`.
- **Nothing is drawn after the screen-off request.** Android tells
  WindowManager the screen is off, which hides the app, 100 to 260 ms before
  the panel blanks; the frame composed in between is black.
  `DisplayPowerController` writes `kompakt_wf_hold` 1 as it asks for screen-off
  (KompaktOS frameworks_base 0170): frames and mode writes are held until the
  power-down. A 0, the unblank or 3 s end the hold. Without the write, a kept
  page that a black frame less than a second old covered is put back.
- **Tone while asleep.** Gamma, contrast and brightness written while the
  panel is closed are kept; meink refuses them.

## E-ink fixes and this driver

| Kernel patch | What it does | With this driver |
|---|---|---|
| 0036 | The always-on display can start straight from an awake screen | The loader goes through GL16 and asks the driver for its clear (`want_next_clear`) |
| 0038 | A failed upload, open or clear gives meink's buffer mutex back | For meink only; this driver's upload always unlocks |
| 0039 | meink's event thread no longer spins | For meink only; this driver's queue is locked |
| 0043 | Mode writes made while asleep wait for the wake | Applies |
| 0045 | meink's redraws use the dithered frame | For meink; this driver's redraws do the same |
| 0046 | A wake that draws nothing is logged | Applies |
| 0047 | The lock clears the panel before the AOD | The driver gets `want_next_clear`, as at the AOD entry |
| 0048 | Fast speed is the count asked for, 2 to 11 | Applies; one table rewrite feeds both drivers |
| 0049 | Panel writes wait out a system suspend | Applies (HAL) |
| 0078 | Fast speed follows the panel's temperature | Applies; the floor is in the shared table, the spike filter and the 30 s re-read are this driver's only |
| 0051 | meink gets the newest frame | Gate off; see above |

## Experiments in the patch

| Node | State | What |
|---|---|---|
| `/sys/einkinfo/kompakt_clean` | not writable by the app | one whole-screen pass with the cleanup table (stock GL16 plus a white-on-white push) |
| `kompakt_wf_fgrey`, `kompakt_wf_fgrey_light`, `kompakt_wf_a2move` | off | fast grey in the DU2 slot; A2 driving grey sources |
| Auto (`auto_touch_px`, `auto_lift_ms`) | unused by the Kompakt app | touch-driven fast and settle phases |

## Tests

- Pixel code against a transcription of meink's decompile, under ASan: grey,
  tone table, dither, packing, temperature band.
- Waveform table rewrites against the table in the real `meink.ko`: every
  speed and band.
- Never run in shadow or open mode before vendor 333; open mode first ran on
  a phone with vendor 333.

## Credits

As in [E-inkdriver.md](E-inkdriver.md) §15, and for the parts only this driver has:

- **Caster, by Wenting Zhang (Modos)**, CERN-OHL-P v2: the fast grey recipe and
  the design Auto was modelled on. Re-implemented in C from reading its pixel
  processing; no code copied.
- **Mudita's meink**: the render state machine, grey conversion and
  Floyd-Steinberg dither this driver reproduces.
- **Jackson Goode** (KompaktDevice PR #1): the newest-frame finding.
