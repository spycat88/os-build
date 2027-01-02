# Gamepad stick and trigger calibration

The MCU gamepads (every board except Konkr and AYANEO) report raw stick and trigger values in
units that differ per driver and, within one driver, per unit: stick travel measured from ~1000
counts (Odin 3) to ~1800 (Odin 2) on the same MCU family, triggers that rest 10-14 % into their
travel (Odin 3), sticks that rest ~11 % off their nominal centre (Air X). Before this, each driver
had its own knobs (about thirty `module_param`s written for GPcal, DT percentages, a kernel
cmdline): global per module, changing the absinfo under open clients, not rescaling, not clamping.

Now there is one interface. The kernel maps every pad onto one fixed output range. A page in
Settings calibrates a unit in a minute, and the result is re-applied at every boot.

## Pieces

| piece | where | role |
|---|---|---|
| `joypad-cal` helper | kernel patch `0742` (`drivers/input/joystick/joypad-cal.c`), folded into the drivers' patches `0745` `0750` `0755` `0760` `0762` | per-axis range and deadzone, the mapping, the sysfs group, DT defaults |
| `retroforge_gamepad.py` + `gamepad-calibration` CLI | `/usr/lib/retroforge/` | discover pads, validate, write, persist, re-apply |
| `70-retroforge-gamepad-calibration.rules` + `retroforge-gamepad-calibration@.service` | udev + oneshot | re-apply this unit's saved (or factory) values when a pad appears (boot, driver rebind) |
| `retroforge-gamepadd` | `org.retroforge.Gamepad1` on the system bus, D-Bus activated | the root side of the Settings page; exits when idle |
| Settings > Controllers > Calibration | plugin `gamepad_settings.gd`, `gamepad_wizard.gd`, `gamepad_client.gd`, `gamepad_math.gd` | state, Calibrate sticks / triggers, deadzone per stick, Reset |

| driver | compatible | boards |
|---|---|---|
| rsinput | `gamepad,rsinput` | Odin 2 family, RP6, Nova, Odin 3, RP Classic, RP Duo / Duo Lite / Duo Lite Plus |
| retroid | `retroid,retroid-pocket-gamepad` | RP5 / Mini / Flip 2, Thor Lite |
| mangmi-pocket-max | `mangmi,pocket-max-joypad`, `mangmi,air-y-pro-joypad` | Pocket Max, Air Y Pro |
| mangmi | `rocknix,mangmi-air-x-joypad`, `rocknix,mangmi-air-y-joypad` | Air X, Air Y |
| singleadc-joypad | `singleadc-joypad` | RG55G1, RG47G1 and RG DDS (sticks only) |

## Kernel interface

Output range, fixed at probe: sticks `-32767..32767` on `ABS_X/Y/RX/RY`, triggers `0..32767` on
`ABS_Z/RZ` (every driver, including the ones that used `ABS_HAT2X/Y`). No evdev fuzz: the input
core's smoothing left a released axis short of 0, and the drivers skip identical frames. A
calibration change is invisible to open clients (InputPlumber, SDL): only the mapping moves.

`/sys/class/input/inputN/device/calibration/` (the group sits on the input device's parent and
exists before the input device is registered):

| attribute | mode | content |
|---|---|---|
| `axes` | 0444 | the axes this pad has, e.g. `left_x left_y right_x right_y left_trigger right_trigger` |
| `raw` | 0444 | the latest raw sample of each, same order, after the driver's orientation fix |
| `left_x` `left_y` `right_x` `right_y` | 0644 | `min center max deadzone` |
| `left_trigger` `right_trigger` | 0644 | `rest full deadzone` (`full` above or below `rest`) |
| `reset` | 0200 | write anything: every axis back to the driver default |

Values are in the pad's raw units; nothing converts between boards. A write is validated
(`EINVAL` otherwise) and marks the axis custom.

Mapping, per stick axis (each side scaled by its own half-span):

```
d = raw - center;  side = d < 0 ? center - min : max - center
|d| <= deadzone -> 0;   |d| >= side -> +-32767;   else sign(d) * (|d| - deadzone) * 32767 / (side - deadzone)
```

Per trigger: `travel` = raw - rest in the direction of `full`, `span = |full - rest|`;
`travel <= deadzone` -> 0, `>= span` -> 32767, else `(travel - deadzone) * 32767 / (span - deadzone)`.

Valid ranges (`joypad_cal_valid()`): deadzone >= 0; stick `min < center < max` and deadzone smaller
than the shorter side; trigger `rest != full` and deadzone smaller than `|full - rest|`.

Defaults, in order: the driver's compiled values; the DT's `joypad,axis-<left|right>-<x|y> =
<min center max deadzone>` and `joypad,axis-<left|right>-trigger = <rest full deadzone>` (signed
cells; today the Odin 3, Odin 2, RP6, Nova and RP Duo set them, and the Duo Lite and Duo Lite Plus their
sticks); then the driver's start-up rest sampling,
which moves a stick's range with its rest point and only a trigger's rest. rsinput takes a stick's sampled rest only
within 300 of the compiled centre (0), unless the DT sets `auto-center` (kernel `0801`, the Duo
Lite), when it takes it wherever it settles. An axis written from
sysfs is no longer moved by that sampling; `reset` brings back the sampled defaults.

## Userspace

### State file

`/var/lib/retroforge/gamepad-calibration.json`:

```json
{"792179577": {"mangmi,pocket-max-joypad": {"left_x": [988, 2091, 3146, 106], "left_trigger": [1762, 64, 40]}}}
```

Keyed by the SoC serial (`/sys/devices/soc0/serial_number`), then the pad's first DT compatible
(its driver's name without an `of_node`). A card moved to another unit, or to another board,
applies nothing there, and the entries of each unit live side by side. Entries that no longer
validate or name an axis the pad lacks are skipped; a corrupt file reads as nothing saved. Writes
go through a temporary file, fsync and rename.

### CLI

As root (`/usr/lib/retroforge/gamepad-calibration`, JSON out, `{"error"}` + exit 1):

| command | does |
|---|---|
| `status` | pads, axes, current, saved and factory values |
| `apply [inputN]` | re-apply saved values, factory ones where nothing is saved (all pads, or the one behind `inputN`) |
| `set AXIS V... [--device ID] [--preview]` | write one axis and save it; `--preview` only writes |
| `revert` | `reset`, then the factory and saved values (drops unsaved writes) |
| `reset` | `reset`, then the factory values; saved entries of this unit's pads deleted |

### D-Bus

`org.retroforge.Gamepad1` at `/org/retroforge/Gamepad` (bus name `org.retroforge.Gamepad`), policy:
root and `wheel`. Every method returns the module's JSON as one string; failures are
`org.retroforge.Gamepad.Error.Failed` with the reason.

| method | |
|---|---|
| `Status() -> s` | as `status` |
| `Preview(s device, a{sai} axes) -> s` | write, persist nothing |
| `Save(s device, a{sai} axes) -> s` | write, merge into the saved entry |
| `Revert() -> s` | as `revert` |
| `Reset() -> s` | as `reset` |

`device` is an id from `Status()`, `""` with one pad. The arguments are typed rather than a JSON
string because the shell calls busctl through Godot's `OS.execute`, which with captured output
runs the command through `sh` with naive quoting (inner `"` stripped, `$` expanded).

```sh
busctl call org.retroforge.Gamepad /org/retroforge/Gamepad org.retroforge.Gamepad1 Status
busctl -- call org.retroforge.Gamepad /org/retroforge/Gamepad org.retroforge.Gamepad1 \
  Preview 'sa{sai}' '' 1 left_x 4 -1500 0 1500 96      # -- : negative values are not options
```

### Re-apply

`70-retroforge-gamepad-calibration.rules` matches an input device whose parent has
`calibration/axes`, tags it for systemd (systemd's own rules do not tag input devices) and wants
`retroforge-gamepad-calibration@inputN`, a oneshot running `apply inputN`, conditioned on the
state file or the factory file below, and ordered after `msm-firmware-loader-hexagonrpc.service`
(which it pulls in: that run mounts persist). It runs at boot (~4 s) and again whenever the input
device is re-added: InputPlumber re-triggers `add` when it hides the pad's event node, and a
driver rebind creates a new `inputN`. Writing the same values twice is harmless. Suspend needs
nothing: the kernel keeps them.

### Factory calibration (Retroid, rsinput)

Retroid measures each unit's sticks and triggers at the factory and keeps them on the persist
partition, `retrostation/joys`; stock Android's rsinput daemon applies them at boot. It is
key=value in the MCU's own counts: `left_x_min` / `_center` / `_max` (and `left_y`, `right_x`,
`right_y`), `l2_min` / `l2_max`, `r2_min` / `r2_max`, and a 72-point `left_radius_N` /
`right_radius_N` gate profile. `retroforge_gamepad.factory()` reads it from
`/run/msm-firmware-loader/mnt/persist/retrostation/joys` (persist read-only, noload) on a pad whose
compatibles include `gamepad,rsinput`, and converts it to the driver's raw units:

- sticks: rsinput negates each word unless the DT sets `invert-x` / `invert-y` / `invert-rx` /
  `invert-ry`, so `[min, center, max]` = `[-max, -center, -min]` (as is with the flag);
- triggers: never negated; `rest` / `full` are `max` / `min` when the pad's current trigger falls
  as it is pressed (the Duo's), `min` / `max` when it rises;
- deadzone: the axis' current one (the DT's at boot); the radius profile is not used (each axis
  is mapped on its own).

An axis whose factory centre or rest does not fit the pad's current range is left out (a file in
other units or orientation). Every re-apply, `revert` and `reset` writes the factory values to the
axes this unit has nothing saved for: a saved axis always wins, and factory values never go into
the state file. A deadzone change from Settings saves that stick's current (factory) range with it.

The Retroid Pocket Duo's file (one unit) gives `left_x [-3280 -1983 -708 64]`, `left_y [-3564 -2090
-805 64]`, `right_x [-3258 -1987 -694 64]`, `right_y [-3451 -2055 -623 64]`, `left_trigger [1894 225
64]`, `right_trigger [1894 69 64]`: full deflection where the DT's `-3500 -2000 -500` stopped at ~85 %.
Other Retroid boards' files are not known yet.

## Settings > Controllers > Calibration

A section under OGUI's Gamepad Settings button, on boards where some input device has
`calibration/axes`. Its rows follow `Status()` each time the page shows (nothing wakes the daemon
at the shell's start):

- **Calibrate Gamepad**: "Gamepad calibrated" once every stick and trigger axis has a saved
  entry, otherwise "Gamepad not calibrated"; **Calibrate**.
- **Left / Right stick deadzone (%)**: 0-15 % of the axis' shorter side, saved 0.6 s after the
  slider rests.
- **Reset calibration**: "Removes the calibration data and resets the controller": driver
  defaults, then the factory values where the pad has them; this unit's saved entry deleted.

The wizard replaces the rows while it runs, for the sticks and the triggers in one pass:

1. **Center**: let go of everything, A; the rest is averaged over 2 s. Its noise can raise
   the deadzone (twice the noise, kept within 15 %); the current deadzone is the floor.
2. **Range**, one part at a time: left stick, right stick, left trigger, right trigger (those the
   pad has). Rotate the stick around its edge until its ring is full, or press the trigger fully.
   Only the part on screen records. Once it is done its outline turns green and OGUI's
   `confirmation_002.ogg` plays. Letting go of a done part (its output back under 25 % through
   its candidate) moves on by itself, and after the last part writes the candidate; A does the
   same early, but only once the part is done. A failed write stays on the range step for A to
   retry. An axis not moved past half its current range refuses A and is named. The
   recorded edges are pulled in 3 % so full output is reached without forcing the gate.
3. **Test**: the candidate is written with `Preview`; the dots and bars show the output. A saves,
   Y retries, B cancels and reverts.

The live test reads `calibration/raw` every frame and draws `gamepad_math.gd`'s copy of the
kernel mapping, which is what the pad reports once the candidate is written. Godot's `Input`
cannot be used: while OGUI has focus its `ogui_focus.json` profile turns the sticks into
`ui_left`... actions.

While it runs the wizard is a focus trap: it holds the focus (OGUI's InputManager otherwise finds
a new one when a stick tilts) and consumes every action reaching it (stick directions,
L1/R1/L2/R2, B before the page's Back). A, B and Y act on release. The letters in its texts follow
"Nintendo button layout" and the board's print, as OGUI's prompts do (`button_layout.gd`). Guide, the quick bar and the
keyboard are handled by OGUI's InputManager first. The main menu opens over the page without
hiding it, so the wizard cancels (and reverts) when it loses the focus or the page hides.

## Rules of the design

- **Per unit, never per model.** Two units of one model differ (rest offsets of 100+ counts,
  travel differing by 10 %+); saved values are stamped with the SoC serial.
- **Raw units end to end.** The page records `raw` and writes it back; deadzone percentages are
  converted per axis. No board-to-board table.
- **The kernel validates; userspace validates first.** The whole candidate is checked against
  the same rules before any write, so a multi-axis save is never half applied by a refusal.
- **Root over D-Bus, not sudo**, like `org.retroforge.Panel`: the attributes and the state file
  are root's, the shell is player. `raw` is world readable so the wizard samples without D-Bus.

## Adding a board

A pad driver calls `devm_joypad_cal_create()` with its axes and compiled defaults, sets its absinfo
with `joypad_cal_set_abs_params()`, reports through `joypad_cal_report()` after its orientation
fix, and (for rest sampling) calls `joypad_cal_set_default_center()`. If the unit's travel is far
from the driver default, add `joypad,axis-*` to the board's DT. Userspace and the page key on
`calibration/axes` and need no change.

Offline coverage: `tests/test-gamepad-calibration.sh` (validation, keying, apply/revert/reset,
corrupt state, CLI, the daemon on a private bus, udev/systemd wiring) and the `gamepad wizard` and
`gamepad client` cases of `tests/test-plugin.sh` (the maths against HW-measured values, the wizard
step by step, the client against the real daemon), all in `make test`.
