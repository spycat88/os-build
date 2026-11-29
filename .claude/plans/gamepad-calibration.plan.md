# Gamepad stick and trigger calibration — plan

Status: agreed in chat 2026-11-28 (branch feat/gamepad-calibration). Kernel phase (steps 1-4)
DONE and HW-OK 2026-11-29 on seven boards (RG55G1, Air X, Thor Lite, Pocket Max, Air Y Pro,
Odin 3, Odin 2); RP Classic not tested (no unit). Userspace (steps 5-9) written 2026-11-29,
offline-tested; plugin (10-11), docs (12) and the final HW pass (13) are next.

## Why

The MCU gamepad drivers (every board except Konkr and AYANEO) each had their own calibration
knobs: ~30 global `module_param`s per driver written for GPcal (`axis_*_{min,center,max,deadzone,
antideadzone}`, `trigger_*`, `update_params`), `button-adc-*` and DT `abs_*-tuning` percentages on
the RG55G1, Odin 3 values on the kernel cmdline. They were global per module, changed the absinfo
under open clients (InputPlumber and SDL cache it at open), did not rescale or clamp, and used
different units per driver. The goal: one interface for all of them, then an OGUI page in Settings
to calibrate.

| driver (patch) | compatible | boards |
|---|---|---|
| rsinput (`0745`, later `0790` `0791` `0795` `0797` `0798` `0799`) | `gamepad,rsinput` | Odin 2 family, RP6, Nova, Odin 3, RP Classic (digital triggers) |
| retroid (`0750`, `0775` `0776`) | `retroid,retroid-pocket-gamepad` | RP5 / Mini / Flip 2, Thor Lite |
| mangmi-pocket-max (`0755`) | `mangmi,pocket-max-joypad`, `mangmi,air-y-pro-joypad` | Pocket Max, Air Y Pro (digital triggers) |
| mangmi (`0760`) | `rocknix,mangmi-air-x-joypad`, `rocknix,mangmi-air-y-joypad` | Air X, Air Y |
| singleadc-joypad (`0762`, `0763` `0764`) | `singleadc-joypad` (+ `mcu,spi_joystick`) | RG55G1 |

## Decisions (agreed 2026-11-28)

- **D1 Fixed output range for every driver:** sticks -32767..32767, triggers 0..32767, absinfo set
  once at probe. Applying a calibration is invisible to clients (no re-open, no stale absinfo).
- **D2 All triggers on `ABS_Z`/`ABS_RZ`.** Retroid and Pocket Max moved off `ABS_HAT2X/Y`
  (InputPlumber's defaults translate Z/RZ to the triggers); retroid's phantom Z/RZ stick axes went.
- **D3 Small inner deadzone in the kernel,** rescaled (no jump at its edge), output clamped.
- **D4 Folded into the driver patches,** not a separate patch on top. The shared helper is its own
  patch `0742` (it must land before the first driver); later patches on the same files regenerated.
- **D5 No GPcal compatibility:** every calibration `module_param` removed.
- **D6 (HW, 2026-11-28/29) No evdev fuzz on any calibrated axis.** The input core's smoothing left
  a released axis up to fuzz/2 short of 0, and drivers skip identical frames, so nothing corrected
  it (RG55G1 trigger at 473, Air X sticks at 28..47). `joypad_cal_set_abs_params()` has no fuzz
  argument; the rest deadzone absorbs the noise.
- **D7 (HW) Every driver samples its rest points at start-up** and uses them when within a bound of
  the nominal value (else keeps the nominal one: an axis held at power-on). No driver's old
  defaults gave 0 at rest; units scatter. For a trigger only the rest moves, its full-press point
  stays (`joypad_cal_set_default_center()`); an axis the device does not calibrate is ignored.
- **D8 (HW) Stick travel differs per unit within one MCU family** (Odin 3 ~1000, RP6 1024, Thor Lite
  ~1150, Odin 2 ~1550..1790 counts): the compiled rsinput default stays 0x580 (lowering it to 1024
  was rejected after the Odin 2 capture); short- and long-travel boards set `joypad,axis-*` in DT.
  The calibration page owns per-unit precision.

## Kernel interface (as built)

- `drivers/input/joystick/joypad-cal.{c,h}`, `CONFIG_JOYSTICK_PAD_CAL` (hidden tristate, selected by
  each driver). Per axis `struct joypad_cal_range { min, center, max, deadzone }`; for a trigger
  `center` = rest, `max` = full press (either direction). Asymmetric scaling: travel <= deadzone -> 0,
  beyond it rescaled to full output and clamped.
- API: `devm_joypad_cal_create()`, `joypad_cal_set_abs_params()`, `joypad_cal_map()`,
  `joypad_cal_report()`, `joypad_cal_set_default_center()`.
- sysfs `/sys/class/input/inputN/device/calibration/`: `axes` (RO), `raw` (0444, orientation-fixed
  raw values in `axes` order), `left_x left_y right_x right_y` (0644, `min center max deadzone`),
  `left_trigger right_trigger` (0644, `rest full deadzone`), `reset` (WO). Absent axes are hidden.
- DT defaults: `joypad,axis-<left-x|left-y|right-x|right-y> = <min center max deadzone>`,
  `joypad,axis-<left|right>-trigger = <rest full deadzone>`.

### Range normalization

Every driver feeds the helper its raw sample in its own units, after orientation only (invert,
mirror, axis swap); the helper maps it onto the one fixed output range, so InputPlumber, Steam and
the emulators see the same scale on every board.

| driver | raw unit at `calibration/raw` | typical span |
|---|---|---|
| rsinput, retroid | MCU signed stick word (negated: left/up low); trigger word, falls when pressed | sticks +-1000..1800, triggers ~1500..1870 -> 0 |
| mangmi (Air X/Y) | 12-bit ADC, inverted axes mirrored about the nominal rest | sticks ~650..3500, triggers 2900 -> 4080 |
| mangmi-pocket-max | 12-bit ADC after the variant's inversion; trigger falls when pressed | sticks rest +-1000..1400, triggers ~1760 -> 10 |
| singleadc (RG55G1) | 15-bit ADC; trigger fed as `abs(raw - boot rest)` | sticks ~4200..29000, triggers 0 -> 14500 |

Stick (per axis, `min center max deadzone`, asymmetric: each side scaled by its own half-span):

```
d = raw - center
side = d < 0 ? center - min : max - center
|d| <= deadzone          -> 0
|d| >= side              -> +-32767            (clamped)
otherwise                -> sign(d) * (|d| - deadzone) * 32767 / (side - deadzone)
```

Trigger (`rest full deadzone`, `full` above or below `rest`): `travel = (raw - rest)` in the
direction of `full`, `span = |full - rest|`; `travel <= deadzone` -> 0, `travel >= span` -> 32767,
else `(travel - deadzone) * 32767 / (span - deadzone)`. Raw on the far side of rest reads 0.

Consequences for userspace (steps 5-10):

- The daemon, the state file and the wizard work in **raw units of that device**: the wizard
  records `min/center/max` from `calibration/raw` and writes them as they are; nothing converts
  between boards.
- The page's deadzone stepper (0-15 %) is converted per axis to raw counts as
  `pct * min(center - min, max - center)` (the shorter side), and shown back the same way.
- Validation mirrors the kernel's `joypad_cal_valid()` (deadzone >= 0; stick `min < center < max`
  and deadzone smaller than the shorter side; trigger `rest != full` and deadzone smaller than
  `|full - rest|`), so a bad candidate is refused before the sysfs write (which returns EINVAL).
- The live test (wizard step 4) reads the calibrated output through Godot `Input`, i.e. the fixed
  range, not raw.

### Compiled defaults per driver (after the HW pass)

| driver | sticks | triggers | rest sampling |
|---|---|---|---|
| rsinput | +-0x580, dz 64 | rest 0x610, full 0, dz 64 | 16th status frame; sticks +-300, triggers +-400 |
| retroid | +-1100, dz 64 | rest 0x610, full 0, dz 64 | 16th frame; +-300 |
| mangmi-pocket-max | +-1000 around rest, dz 64 | rest 1910/1758, full 0, dz 40 | power-on two-read sample; sticks +-500, triggers +-300 |
| mangmi (Air X/Y) | +-1200 around rest, dz 40 | rest 2900, full 4000 | first frame after warm-up; +-300 |
| singleadc (RG55G1) | per-axis span (175/170/155 %), dz 1500 | `abs(raw - boot rest)`, full 13653, dz 1500 | start-up zero sampling |

DT overrides: Odin 3 sticks `<(-980) 0 980 70>` (was a boards.map cmdline), Odin 2 sticks
`<(-1500) 0 1500 96>`, RP6 sticks `<(-1024) 0 1024 0>`, Nova triggers `<0x610 0 100>`. The CQ8725S
gamepad node is labelled `gamepad:` like the QCS8550 one.

### HW results (dev cards, 2026-11-28/29)

Each board: directions, full range, rest 0, snap-backs (released stick lands inside the deadzone),
trigger pulls; InputPlumber's virtual pad checked in PortMaster (OGUI's menu intercepts input, so
IP's pad reads 0 while it has focus).

| board (driver) | result | worst snap-back vs dz |
|---|---|---|
| RG55G1 (singleadc) | OK after D6 | — |
| Air X (mangmi) | OK after D6 + rest sampling (rested ~1960, not 2100) | 10 / 40 |
| Thor Lite (retroid) | OK after range 1100 + D7; triggers reach IP Z/RZ 0..255 | 56 / 64 |
| Pocket Max (pocket-max) | OK after trigger rest sampling (L2 ~1760, not 1910); IP Z/RZ 253/255 | 17 / 50 |
| Air Y Pro (pocket-max) | OK; L2/R2 keys; stick dz raised 50 -> 64 | 47 / 50 |
| Odin 3 (rsinput) | OK after D7 (triggers rested 1813/1771: 10-14% dead pull, now 3%) and DT +-980 | 51 / 70 |
| Odin 2 (rsinput) | OK with DT +-1500 dz 96 | 72 / 96 |

Not tested: RP Classic (no unit; compiled 0x580 range unmeasured), Air Y non-Pro (mangmi
single-stick rest sampling around 2000), RP6, Nova, Odin 2 Portal/Mini, RP5/Mini/Flip 2.

HW capture method: python over ssh polling `calibration/raw` and `EVIOCGABS` values every 20 ms;
time with `time.monotonic()` (a fresh card's clock jumps at NTP sync).

## Remaining phases

Steps 5-9 done 2026-11-29 (7a1e651c, 44979c82), HW-OK on Pocket Max (dev card bebf1f28): a saved
`left_x` moves evdev X exactly per the formula, survives reboot (the udev-wanted unit applies at
~4 s; InputPlumber's evdev hiding re-triggers `add`, so it runs a second time, idempotent) and a
driver unbind/bind (new inputN); as player `raw` is readable and `busctl` Status/Preview/Revert
work, an invalid Save is refused, a direct sysfs write is denied; `reset` returns the sampled
defaults.

5. **`retroforge_gamepad.py` + `gamepad-calibration` CLI** in `/usr/lib/retroforge/`, mirroring
   panel calibration: `status`, `apply [inputN]`, `set AXIS V... [--device ID] [--preview]`,
   `revert`, `reset`; JSON out, `{"error"}` + exit 1.
6. **`retroforge-gamepadd`**, D-Bus activated, `org.retroforge.Gamepad1`, every method returns one
   JSON string: `Status()`, `Preview(s req)` (write, persist nothing), `Save(s req)` (write + merge
   into the saved entry), `Revert()` (sysfs `reset`, then the saved values), `Reset()` (defaults,
   saved entry deleted); `req` = `{"device": id (optional with one pad), "axes": {axis: [values]}}`
   in raw units, whole candidate validated before any write. Synchronous on the main loop (sysfs
   writes only); idle exit; `wheel` policy; failures `Error.Failed`.
7. **Re-apply at boot/hotplug:** `70-retroforge-gamepad-calibration.rules` (`TEST=="device/calibration/axes"`,
   `TAG+="systemd"`: systemd does not tag input devices) wants
   `retroforge-gamepad-calibration@inputN` (oneshot, `apply inputN`, Condition on the state file).
   A saved calibration overrides the sampled defaults (sysfs writes mark the axis custom).
8. **State** `/var/lib/retroforge/gamepad-calibration.json` = `{serial: {compatible: {axis:
   values}}}` (compatible = first DT string, else driver name); invalid or unknown entries are
   skipped, a corrupt file reads as nothing saved.
9. **`tests/test-gamepad-calibration.sh`** (in `make test`): fake `/sys/class/input` tree,
   validation table, keying, revert/reset, CLI, daemon on `dbus-run-session`, wiring +
   `udevadm verify`.
Steps 10-11 done 2026-11-29, HW-OK on Pocket Max (hot-deployed on dev card bebf1f28): sticks and
triggers calibrated and saved (this unit's sticks travel ~+-1300, beyond the +-1000 default),
Reset, B before and after Preview (reverted), Guide cancels (fixed on HW: the main menu opens over
the page, so the wizard cancels on losing the focus), no focus wandering with sticks/L1/R1/L2/R2,
deadzone sliders saved per stick, a reboot re-applies everything saved through the page. Retry is
on OGUI's north action: on the Max that is physical X (pre-existing X/Y mapping, same on main; user:
keep "Y", do not touch InputPlumber config). Not yet: a game seeing the range, other boards,
docs/gamepad-calibration.md (step 12) written 2026-11-29.
Changes from the plan below, all decided on the way:
- **Placement (user, 2026-11-29):** OGUI already has Settings > Controllers (a "Gamepad Settings"
  button); the rows are a **Calibration** section on that page, not a new entry.
- **Live test from raw, not Godot `Input`:** while OGUI has focus its `ogui_focus.json` profile
  (OGUI patch 0024) turns the sticks into `ui_left`... DBus actions at 50 %, so Godot never sees
  axes. The wizard draws `gamepad_math.gd`'s copy of the kernel mapping over `calibration/raw`
  (= what the pad reports once Preview wrote the candidate).
- **Typed D-Bus arguments:** `Preview`/`Save` are `(s device, a{sai} axes)`. Godot's `OS.execute`
  with captured output runs through `sh` with naive quoting (inner `"` stripped, `$` expanded),
  so a JSON argument cannot survive; busctl gets `--` so negative values are not options. The
  client turns JSON's floats back into ints (`whole_numbers`).
- Files: `gamepad_math.gd` (pure), `gamepad_client.gd`, `gamepad_wizard.gd` (a Control, no OGUI
  types), `gamepad_settings.gd` (rows), wired in `plugin.gd`. Status() only when the page shows.

10. **Plugin Settings > Controller** (only when `Status()` lists a calibratable device), built like
    Settings > Stores on `steam_settings.gd`'s page builder: state per stick, **Calibrate sticks**,
    **Calibrate triggers** (analog only), deadzone stepper per stick (0-15 %), **Reset to
    defaults**. Wizard: (1) let go, ~2 s averaged centre, rest noise suggests the deadzone;
    (2) rotate both sticks around the edge, min/max per axis with a coverage ring; (3) press both
    triggers fully, release; (4) live test through `Preview` (dots from Godot `Input`), then
    Save / Retry / Cancel (`Revert`). Raw sampled by polling sysfs with `FileAccess` (no busctl per
    sample); D-Bus calls on a worker thread as in `panel_client.gd`. A focus trap consumes `ui_*`
    and L2/R2 while the wizard runs; only A/B advance or cancel.
11. **`gamepad_client.gd`, `gamepad_settings.gd`, `gamepad_wizard.gd`** wired in `plugin.gd`; Godot
    tests in `tests/test-plugin.sh` (needs `QEMU_LD_PREFIX` + the arm64 Godot).
12. **`docs/gamepad-calibration.md`** (ABI, state file, rules) and README rows.
13. **HW pass on a dev card:** wizard on one board per driver; calibration survives reboot and
    suspend; the wizard does not navigate the UI; Steam and one emulator see the calibrated range.

## Risks

| risk | level | mitigation |
|---|---|---|
| A board whose stick travel is far from its default (RP Classic unmeasured) | MEDIUM | rest sampling + deadzone cover rest; range waits for the page or a DT value from an owner |
| Rest sampled while an axis is held at power-on | LOW | bounded acceptance, nominal kept otherwise; the saved calibration wins |
| Calibration writes from userspace race the report path | LOW | helper swaps ranges under its spinlock |
| The wizard's stick input moves OGUI focus | MEDIUM | focus trap control (step 10) |
