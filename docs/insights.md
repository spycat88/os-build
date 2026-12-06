# Device insights

Every boot, `retroforge-insights.service` sends one small anonymous report to
`https://insights.retroforge.org/`, so the project knows which devices, SoCs and releases
are in use and how fast an update rolls out. It is on by default and switched off with one toggle,
Settings > Developer > Anonymous insights. Switched off, the service never runs.

| Piece | Where |
|---|---|
| Client | `rootfs/overlay/usr/bin/retroforge-insights` (Python 3, stdlib only) |
| Boot unit | `rootfs/overlay/usr/lib/systemd/system/retroforge-insights.service` + preset + `multi-user.target.wants` link |
| Switch trigger | `retroforge-insights.path`: starts the service when the switch is written, so switching it on reports in the same boot |
| Settings toggle | `apps/ogui-retroforge-plugin/plugin/insights_setting.gd`: the last row of Settings > Developer |
| Server, schema, deploy notes | `insights-server/` (PHP + SQLite, with a stats page; not part of the image) |
| Test | `tests/test-insights.sh` (client against the real server on localhost, fake sysfs) |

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

## Switching it off

The setting is in **Settings > Developer > Anonymous insights**, the last row of that page, on by
default. It writes `INSIGHTS=on` or `INSIGHTS=off` to `/home/player/.config/retroforge/insights.conf`;
no file is on.

- The unit's `ExecCondition=retroforge-insights enabled` checks the switch before anything runs, so
  switched off, systemd skips the unit outright (it shows as "condition failed", not as a failure).
- The file is on `/home`, which both A/B slots share, so the choice survives every OTA. A factory
  reset clears `/home`, which puts it back on.
- The switch is re-read before each attempt, so switching it off during the 5-minute wait is obeyed.

`retroforge-insights status` shows whether it is on, the device ID and the last result.
