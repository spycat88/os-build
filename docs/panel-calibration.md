# Panel frame-length calibration

Some of our panels self-time their refresh from a DDIC frame-length word whose stock constants
land measurably off nominal — an Odin 3 measured **118.35 Hz** on its "120 Hz" mode. gamescope's
fps limiter divides the refresh by the target with integer floor, so a panel running *under*
nominal makes every cap land one divisor high: ask 30, get ~39.5 (real/3); ask 20, get ~23.7
(real/5). HW-diagnosed 2026-10-20 on an Odin 3 (Darksiders 2, fps limiter "not working").

The fix is ROCKNIX's: trim the panel until it scans **at or just above** nominal (never below —
below is the floor-division failure itself), per rate, per unit.

## Pieces

| piece | where | role |
|---|---|---|
| kernel knobs | `frame_len_<rate>` sysfs on the mipi-dsi device (patch `0533` for the Odin 3's ICNA3520, `0557` for the VTDR6130 on the Pocket 6 and the Pocket 5 / Flip2 Visionox, `0558` for the Odin 3 Portal's VTDR6130; the knobs are per panel descriptor, so a VTDR6130 layout without a writer has none) | live trim of the DDIC frame length, replayed by the driver on every panel init incl. resume |
| `retroforge_panel.py` + `panel-calibration` CLI | `/usr/lib/retroforge/` | measure the real rate (DRM vblank timestamps, no DRM master needed), run the trim loop, persist |
| `retroforge-panel-calibration.service` | preset-enabled oneshot | boot-time re-apply of persisted values; Condition-gated, a no-op on boards without knobs |
| `retroforge-paneld` | `org.retroforge.Panel1` on the system bus, D-Bus activated | the root side of the Settings rows: `Status(b measure)` and `Calibrate()`, each the module's JSON; exits when idle |
| Settings > Display (end of Screen) | plugin `panel_settings.gd` + `panel_client.gd` | Refresh rate, the measured rate, on every board; Panel calibration, its state and a Calibrate button that trims every rate, where the knobs exist |

## Rules of the design

- **No calibration at boot.** Measuring and stepping the DDIC is operator-triggered: the Calibrate
  button on Settings > Display > Panel calibration, or `/usr/lib/retroforge/panel-calibration calibrate` as
  root over SSH. Boot only re-applies.
- **Root over D-Bus, not sudo.** The knobs and the state file are root's; the shell is player.
  `retroforge-paneld` does the work, and its bus policy lets `wheel` (player) call it, like
  `org.retroforge.Power`. A measurement or calibration while another one runs is refused
  (`Error.Busy`), never queued: an extra vblank waiter would jitter the running calibration.
- **Stamped to the unit.** `/var/lib/retroforge/panel-calibration.json` is keyed by the SoC
  serial; two boards of the same model hold separate entries, and a card moved to a unit that
  never calibrated applies nothing there.
- **`calibrate` trims the rate the panel is scanning now; the Settings button walks them all.**
  gamescope owns mode choice, so the switching is the shell's: Calibrate on Settings > Display
  trims the rate running first, then switches gamescope (`gamescopectl refresh_rate`, not stored in
  `display.conf`) to each other rate the panel has a knob for, highest first, waits until paneld
  measures the panel scanning it (up to 10 s, so a slow panel is not calibrated at the old rate)
  and calibrates it, then switches back to the rate it started at. A toast names
  each rate as it starts and the outcome at the end. Over SSH, switch the refresh rate and
  run `calibrate` again for each rate.

## Adding a board

Ship the kernel-side knob in that board's panel driver (hoist the frame-length words out of the
init sequence into per-mode fields with `frame_len_*` sysfs, defaults = the old constants — see
patches 0533, 0557 and 0558, or ROCKNIX's Thor equivalent). Everything above keys on the attributes
existing, so no userspace change is needed.

Offline coverage: `tests/test-panel-calibration.sh` (convergence policy, serial stamping,
failure restore, and `retroforge-paneld` live on a private bus: replies, Busy, failures, idle
exit) and the `panel client` case of `tests/test-plugin.sh` (the card's busctl against that
daemon), in `make test`.
