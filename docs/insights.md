# Device insights

About two minutes after each boot, `retroforge-insights.service` sends one small anonymous report to
`https://insights.retroforge.org/`, so the project knows which devices, SoCs and releases
are in use and how fast an update rolls out. It is off until the player turns it on: first boot asks,
and Settings > Developer > Anonymous insights changes it later. Unless it is on, the service never runs.

| Piece | Where |
|---|---|
| Client | `rootfs/overlay/usr/bin/retroforge-insights` (Python 3, stdlib only) |
| Units | `rootfs/overlay/usr/lib/systemd/system/retroforge-insights.service`, started by `retroforge-insights.timer` two minutes after boot (preset + `timers.target.wants` link) |
| Switch trigger | `retroforge-insights.path`: starts the service when the switch is written, so turning it on reports in the same boot |
| First-boot page | `packages/opengamepadui/patches/0088-first-boot-an-anonymous-insights-page-before-finished.patch`: between the network step and Finished |
| Settings toggle | `apps/ogui-retroforge-plugin/plugin/insights_setting.gd`: the last row of Settings > Developer |
| Server, schema, deploy notes | `insights-server/` (PHP + SQLite, with a stats page; not part of the image) |
| Tests | `tests/test-insights.sh` (client against the real server on localhost, fake sysfs; the screens name every field); `tests/test-plugin.sh` first-boot-insights (the page against the Settings row) |

## When it runs

About two minutes after boot (`retroforge-insights.timer`), and when the switch is written. Either
way it first checks that it is on, then waits while a game runs (`/usr/lib/retroforge/wait-no-game`,
which fstrim's weekly trim waits on too), and starts the moment none does. Attempt 1 straight away; on failure it waits 5 minutes and tries
again, three attempts in all. It exits on the first success, or after the third failure until the next
boot. `Restart=no`, so systemd never adds a fourth try. The last result is kept in
`/var/lib/retroforge/insights.json` with the boot's ID, and a boot that has already reported sends
nothing more (turned on at first boot, then the timer).

It is not started with `multi-user.target` after `network-online.target`: nothing else in the image
wants that target, so doing so made NetworkManager-wait-online run every boot and held
`multi-user.target` until Wi-Fi joined, or for 60 s offline. Two minutes in, the shell is up and Wi-Fi
has usually joined; the retries cover the rest.

### What it costs

Measured on the Air X (SM6115), the slowest board:

| | CPU | Peak memory |
|---|---|---|
| First report on a board (derives the device ID: scrypt, 64 MiB) | ~0.8 s | ~90 MiB |
| Every later report (ID kept) | ~0.3 s | ~25 MiB |
| Waiting 5 minutes to retry | none | ~27 MiB resident |

The unit runs at `SCHED_IDLE` with idle I/O, so it only gets a core nothing else wants;
`OOMScoreAdjust=1000` makes it the first process killed under memory pressure (earlyoom picks by the
same score), before any game; `MemoryMax=192M` is a ceiling well above its peak.

## What is sent

`retroforge-insights show` prints the exact JSON, and sends nothing. Example:

```json
{
  "schema": 1,
  "device_id": "e807f1fcf82d132f9bb0",
  "os_name": "RetroForge",
  "os_version_id": "1.2.0",
  "os_version": "1.2.0 (abc123)",
  "os_build_id": "20261126T000000Z",
  "os_variant": "unified",
  "os_git": "abc123",
  "build_mode": "release",
  "soc": "SM8550",
  "device_model": "AYN Odin 2",
  "device_profile": "ayn-odin-2",
  "kernel": "6.18.0",
  "arch": "aarch64",
  "cpu_count": 8,
  "ram_mb": 15625,
  "storage_gb": 256,
  "install_target": "ufs",
  "ota_channel": "stable",
  "boot_slot": "B",
  "uptime_s": 42
}
```

- **device_id** is reproducible but not reversible in practice. The device computes
  `scrypt(serial, salt="retroforge-insights-device-id-v1", N=2^16, r=8, p=1)`, keeping 10 bytes (20 hex
  digits), where `serial` is `/sys/devices/soc0/serial_number` with NULs and whitespace stripped. It
  stays the same across reflashes, card swaps and factory resets, and the serial never leaves the
  device. The server then stores only `HMAC-SHA256(id_secret, device_id)` (32 hex digits), with a
  secret that exists only in its `config.php`. A board that reports no serial sends nothing.

  The device derives it once per board and keeps it in `/var/lib/retroforge/insights-id.json` (root
  only), next to the board's model, SoC and a 4-bit check on the serial (the top 4 bits of a salted
  sha256), and derives it again when any of those differ: a card moved to another board of the same
  model is caught 15 times in 16. The file holds no more of the serial than those 4 bits, which cut
  the guesses needed against the kept ID by 16; a full hash would give the serial back in seconds.

  Why not a plain hash: the Qualcomm serial is a 32-bit number, so md5 of all ~4 billion of them takes
  seconds and would give the serial back to anyone holding an ID. scrypt at 64 MiB and ~0.1-0.5 s a
  guess puts that search at years of compute and out of reach of GPUs, and the salt stops the ID
  matching any other project's hash of the same serial. The server's secret means a leaked database
  cannot be matched to a device even by someone who knows its serial. Changing the salt's `-v1` or the
  server's `id_secret` makes every device look new.
- **soc** is qcom socinfo's `machine`, falling back to the device profile's SoC class.
- **install_target** is the bus of the disk the root was booted from (`ufs`, `sd`, `emmc`, `usb`,
  `nvme`), read from the initramfs handoff `/run/retroforge/boot`; **storage_gb** is that disk's size.
- **country** is not sent. The server derives it from the request IP with a GeoIP database and does
  not store the IP.

Nothing else is collected: no IP address, MAC, hostname, Wi-Fi name, user files, game list or usage.

## Turning it on or off

First boot asks, on a page of its own between the network step and Finished: **Send anonymous
insights** (focused) or **Don't send**. Later, **Settings > Developer > Anonymous insights**, the last
row of that page, changes it. Both write `INSIGHTS=on` or `INSIGHTS=off` to
`/home/player/.config/retroforge/insights.conf`. `INSIGHTS=on` sends, any other value does not.

With **no file**, it depends on whether first boot has finished (OpenGamepadUI's `[general]
first_boot = false`, the marker `retroforge-update` also reads):

- **Not finished: off.** The first-boot page has not been reached yet, and it writes the answer.
- **Finished: on.** Every first boot that asks writes the file before it finishes, so a finished setup
  with no file is a device set up before first boot asked and then updated. Its player was never
  asked; it reports until switched off in Settings > Developer, where the row shows on. Without this,
  no device updated from an older build ever reported.

Both screens say what is sent in the same sentence, naming every field above; `tests/test-insights.sh`
fails when a field added to the report is missing from it, or the two screens differ.

- The unit's `ExecCondition=retroforge-insights enabled` checks the switch before anything runs, so
  unless it is on, systemd skips the unit outright (it shows as "condition failed", not as a failure).
- The file is on `/home`, which both A/B slots share, so the choice survives every OTA. A factory
  reset clears `/home`, so first boot asks again.
- The switch is re-read before each attempt, so switching it off during the 5-minute wait is obeyed.

`retroforge-insights status` shows whether it is on, the device ID and the last result.
