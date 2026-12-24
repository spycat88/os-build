# packages/

Pacman packages layered on top of the upstream aarch64 base — overlays rebuilt from
source with retroforge patches (`source.pin`) and pinned precompiled tarballs
(`prebuilt.pin`). (Static files baked straight into the rootfs live under `rootfs/overlay/`,
not here.)

## Precompiled external packages (`prebuilt.pin`)

Components that aren't in the holo pacman repo and aren't built from source here are
pulled in as **pinned precompiled artifacts**. Drop a `packages/<name>/prebuilt.pin`:

```
name: inputplumber                 # staged as work/prebuilt/<name>.{tar,blob}; manifest key
version: 0.77.6
url: https://.../inputplumber-aarch64.tar.gz
sha256: 0e0f7600…                  # from the asset's .sha256.txt sidecar
kind: tar                          # optional: tar (default) | zip | file
strip: 1                           # tar/zip only: --strip-components to land files at /usr
dest: /                            # optional: where to put it (default /)
mode: 0755                         # file only, optional: install mode (default 0644)
deps: libiio                       # optional: holo-repo runtime deps (space-separated)
```

`kind: tar` extracts the archive into `dest` (any tar compression; autodetected). `kind: zip` does
the same with bsdtar, for a zip GNU tar cannot read. `kind: file` copies the artifact verbatim
**to** `dest`, which is then the full destination *file* path — for artifacts that aren't archives
at all — with `mode` (default 0644).

`rootfs/customize-base.sh` auto-discovers every `prebuilt.pin`, fetches + sha256-verifies
it on the host, and extracts it into the release base — **adding a package is just a new
pin file, no code change**. Any `deps:` a pin declares are pacman-installed into the base
alongside the prebuilt (e.g. shared libraries the binary links), so a prebuilt's runtime
deps live with the pin instead of being hardcoded in the install list. The set of installed
prebuilts **and their deps** is recorded in the base at `/usr/lib/retroforge/prebuilt.manifest`,
which keys the base reuse-cache (bump a pin, or change its deps, → the base rebuilds).
Currently there is one pin: `pygame-ce/` (2.5.8, `kind: zip`, an aarch64 wheel). `inputplumber/`,
a pin until then, moved to a from-source overlay package with its 0.82.0 bump (it now carries a
patch — upstream PR #757, input layers — and a patched package must be built, not pinned).

A `pack.pin` has the same fields, `kind: file` only, and goes into the dev images' developer tools
pack instead of the base (docs/developer-tools.md): `tracebox/`. It is not in the release lock.

## Built here, never in the image: `mesa-x86/`

`mesa-x86/` builds `mesa/`'s pinned tarball and patches for x86_64 + i686 (Turnip, zink GL) and
composes it over FEX's ArchLinux RootFS into a squashfs **guest image that devices download** for
x86 games under Valve's FEX tool. It has no `source.pin`, `prebuilt.pin` or `PKGBUILD`, so neither
`build-overlay.sh` nor `customize-base.sh` picks it up, and it is published by its own
manual-only workflow (`release-fex-guest.yml`), not by `overlay.yml` or `image.yml`. Its CPU
baseline is `-march=x86-64`, the guest's own; the aarch64 rules below do not apply to it. See
[`mesa-x86/README.md`](mesa-x86/README.md).

## What CI does with these packages

Nothing is published anywhere. `.github/workflows/overlay.yml` builds the packages a pull request
touches, purely to prove they still compile. On a push to `main` its `warm` job builds the whole set
into an `actions/cache` entry, and a release build (`.github/workflows/image.yml`) restores that and
rebuilds only the packages whose stamps no longer match — see `docs/ci.md`.

There used to be more: a GHCR **artifact store** that each package was published to, keyed by
`packages/inputhash.sh`, plus a per-package `artifact.pin` recording the sha256 of the published
bytes and a bot that opened a **pin-bump PR** to carry those shas into the tree. A release build
verified them, which meant a release image could only ever be built by CI.

All of it was sized against the cost of an overlay build **on a dev box**, where arm64 emulation
makes the set take hours. CI does not pay that. On the native `ubuntu-24.04-arm` runners it uses,
the packages measured `sddm 5m, mesa 5m, gamescope 4m, scx-scheds 4m, mangohud 3m, rauc 1m` —
**well under 30 minutes for everything**, against a release build
that already runs 33–41 minutes. It was retired on 2026-08-04. The `warm` cache that replaced it on
CI is just this directory and its stamps in `actions/cache` — no registry, pin or bot.

**Locally, the cache is the stamps.** `build-overlay.sh` records each package's input hash under
`work/repo/<arch>/.stamps/<name>.hash` and rebuilds only what moved, so a one-line gamescope patch
costs a gamescope build and nothing else. Change a `source.pin`, a patch or a `PKGBUILD` and the next
`make overlay` rebuilds that package; change nothing and it does nothing.

**On an x86 dev box, Rust packages compile natively.** Everything else in the overlay builds under
arm64 qemu, which for a large Rust crate is the entire cost: inputplumber was 53 min under qemu on a
4-core box and is 6-8 min with the compile moved out, powerstation 3 min, scx-scheds 5 min. A
PKGBUILD that defines `_rf_cross_build()` is prepared and packaged in the arm64 builder as always,
and compiled in between by [`cross-rust.sh`](cross-rust.sh) in the buildroot's pinned x86_64 Arch
container ([`mesa-x86/builder.pin`](mesa-x86/builder.pin)), with the builder's own rust release
installed over it ([`build/cross-rust.pin`](../build/cross-rust.pin)) and the builder rootfs as the
sysroot. Any failure falls back to the qemu compile; `RETROFORGE_CROSS_RUST=0`
turns it off, and aarch64 hosts (CI) never use it. See "Cross-compiling Rust" in `build-overlay.sh`.

**Shared PKGBUILD helpers live in `packages/lib/`.** The three Rust packages source
[`lib/rust.sh`](lib/rust.sh) (crate fetch, thin LTO, the kept target dir, the cross compile) by
naming it in their `source.pin`:

```
pkgbuild_libs: rust.sh
```

`build-overlay.sh` stages it beside the PKGBUILD (makepkg's `$startdir`) and `inputhash.sh` hashes it
as an input of exactly the packages that name it, so editing it moves their lock rows and rebuilds
them, and touches no other package (the rule in "CPU baseline" below). CI selects those packages
when it changes, and its overlay cache keys include `packages/lib/`.

`retroforge.db` is deliberately **not** pinned: `repo-add` is not byte-reproducible either, so a pin on
it could never hold. Nothing installs *from* the db in a locked build — `fetchlock.sh` hands pacman an
explicit file list — so it is an index, not an input.

## CPU baseline (`-march`) for from-source packages

The base `makepkg.conf` ships `CFLAGS="-O2 -pipe -fno-plt -fexceptions …"` with **no `-march`**, so
everything built from source targets the stock `armv8-a` baseline. `mesa` states the floor
explicitly in its own `PKGBUILD` rather than inheriting it, so the contract is visible where the
bytes are made:

```
-march=armv8-a+crc -moutline-atomics       # packages/mesa — the Cortex-A73/A53 level, see below
```

**The floor is set by the OLDEST SoC the image must serve, not the newest.** The overlay is built
once per architecture and the image is unified across every board, so one built byte has to run on
all of them. Raising the floor above what the oldest board supports does not fail at build time — it
produces packages that SIGILL on that device, after the pipeline has published them. That stopped
being hypothetical on the first MANGMI Air X boot.

**The oldest board is now SM6115 (Cortex-A73 + A53, ARMv8.0-A).** Until that port SM8250
(Cortex-A77/A55, ARMv8.2-A) was the floor, and mesa raised itself to
`-march=armv8.2-a+fp16+dotprod` — the exact level of those cores, verified per core in the GCC and
LLVM tables, for inline LSE atomics plus fp16/dotprod in the format-conversion paths (`armv8.2-a`
implies `armv8.1-a`, i.e. `CAS`/`LDADD` emitted inline instead of `ldxr/stxr` loops; `i8mm`, `bf16`
and SVE were checked absent on the A55 and left out). The A73 and A53 have none of it:

| core | GCC `aarch64-cores.def` | LSE | F16 | DOTPROD |
| --- | --- | --- | --- | --- |
| Cortex-A73 / A53 (SM6115) | `V8A, (CRC)` | no | no | no |
| Cortex-A77 / A55 (SM8250) | `V8_2A, (F16, RCPC, DOTPROD[, SSBS])` | yes | yes | yes |
| Cortex-X3/A715 (SM8550), X4/A720 (SM8650) | ARMv9-A | yes | yes | yes |

The Air X's first boot (2026-10-10) died in turnip on a `casal` during Vulkan device enumeration —
gamescope SIGILL every 20 s, the panel showing fbcon's cursor — with 3279 unguarded LSE instructions
in gallium + EGL and 345 in turnip, while every other package in the image was clean.
`packages/mesa/PKGBUILD` now pins `-march=armv8-a+crc`: ARMv8.0-A plus the CRC32 instructions,
which is exactly what both of those cores implement and nothing more.

**What the stock baseline costs the newer boards: nothing for atomics, the intrinsics for real.**
GCC's `-moutline-atomics` (its default, and written out in the mesa recipe) compiles every atomic as a call to a `__aarch64_*` helper that
tests `__aarch64_have_lse_atomics` (set once at load from the CPU's HWCAP) and runs the LSE
instruction on a core that has it — so every SoC but the SM6115 keeps its LSE atomics, behind a predictable
branch instead of inline. `fp16` and `dotprod` codegen is lost fleet-wide. If a measurement ever
shows mesa paying for that, the answer is a second, per-SoC mesa build selected at runtime — never a
floor the Air X cannot execute.

**How to check a built package, so this is caught before a device is.** Unguarded LSE is visible in
the binary: an `ldadd`/`cas`/`swp`-family instruction not preceded by the helper's `cbz w16` guard.

```sh
aarch64-linux-gnu-objdump -d lib.so | awk \
  '/^[ \t]+[0-9a-f]+:/ { if ($0 ~ /[ \t](ldadd|ldclr|ldeor|ldset|swp|cas|casp|ldumax|ldumin|ldsmax|ldsmin)[a-z]*[ \t]/) { t++; if (prev !~ /cbz[ \t]+w16/) u++ } prev=$0 }
   END { print t+0 " LSE, " u+0 " unguarded" }'
```

A clean overlay reads `N LSE, 0 unguarded` for every package (gamescope 13/0, opengamepadui 89/0,
scx-scheds 84/0; mesa before the fix 3281/3279). Run it on every ELF of a new or bumped package.

**Why these flags live in each `PKGBUILD` and not a shared toolchain file.**
`packages/inputhash.sh` hashes exactly these per package — `source.pin`, its declared patches, the
local `PKGBUILD` with the `*.install` scriptlets and `local_sources:` files beside it, and the
builder pin's sha256. A shared flags file would be **invisible** to it: changing the flags would
move the artifact bytes while leaving the inputhash unchanged, so `rootfs/manifest.lock` would keep
asserting the same provenance for different bytes, and — worse — `build-overlay.sh` would consider
every package up to date and never rebuild any of them, so the flag change would silently not happen
at all. Putting the flags in the `PKGBUILD` keeps them inside the hashed input set, so a flag change
rebuilds the package like any source change. **If this ever becomes a shared file, it must be
added to `inputhash.sh`'s input set in the same commit** — and that bumps every package's hash at
once.

`-mtune` is a scheduling hint, not an ISA floor, so it is chosen separately and more loosely; a
conservative pick across the big.LITTLE clusters is `cortex-a78`, which stays valid with A77 in
the fleet.

## From-source overlay packages (`source.pin`)

Holo packages that need a retroforge **code** patch are rebuilt from source instead of pulled as
binaries. Drop a `packages/<name>/source.pin` plus the patches under `packages/<name>/patches/`:

```
name: gamescope
pkgbuild_repo: holo/holo-core-aarch64-preview   # GitLab project hosting the PKGBUILD
pkgbuild_path: extra-aarch64/g/gamescope/3.16.17-1
pkgbuild_ref: 1a6f6e90...                        # commit SHA to pin (reproducible)
pkgrel_suffix: 1                                 # integer only: N -> N.1 (kept across upgrades)
patches: 0001-foo.patch 0002-bar.patch          # applied -p1 in the source root
```

`make overlay` (→ `packages/build-overlay.sh`) fetches the PKGBUILD from the monorepo raw endpoint
at the pinned commit (anonymous read; the PKGBUILD pulls the upstream source from public GitHub),
applies the patches, bumps `pkgrel`, and `makepkg`s it inside the pinned builder image
(`build/builder.pin`, the snapshot's own `system.rootfs.zst`) under arm64 qemu. Output is a local pacman repo at **`work/repo/<arch>/`** —
**arch-scoped**, since one aarch64 build serves every aarch64 SoC (NOT per-device). `customize-base.sh`
adds it as a `file://` repo **ahead of the holo repos** so the patched package wins (`pacman -S`
resolves by repo order, not version — the higher `pkgrel` only matters for later upgrades), and
folds the repo db's hash into the base reuse-cache key. `base` depends on `overlay` automatically.

### Rebuilds are incremental, and that is the only cache

`build-overlay.sh` hashes each package's committed inputs with `packages/inputhash.sh` and records
the result as `work/repo/<arch>/.stamps/<name>.hash`. A package is rebuilt when that hash moves or
its artifacts are missing, and skipped otherwise — so `make overlay` on a warm tree is a no-op, and
a one-line patch to one package costs one package's build.

```
make overlay                                # rebuild whatever moved, index the repo
packages/build-overlay.sh --only mesa       # mesa only (if its inputs moved), skip the rest
packages/build-overlay.sh --prune-retired   # also purge packages no source.pin names any more
packages/inputhash.sh packages/mesa         # the digest that decides
```

To force a rebuild of an up-to-date package, delete its `.stamps/<name>.hash` first.

**Several packages build at once.** The builds are independent (each container installs its
makedepends from the snapshot, never from another overlay package), so `build-overlay.sh` runs up to
`--jobs N` of them side by side, longest first, so mesa starts at once and the rest pack around it.
The default is auto on a dev box (one per 4 cores and per 8 GB of installed RAM, whichever is lower, at most 4)
and 1 on CI. Under qemu this pays even though ninja, cargo and go already use every core: emulated
configure scripts, pacman, links and packaging each sit on one core for long stretches.

```
RETROFORGE_OVERLAY_JOBS=3 make overlay      # or: packages/build-overlay.sh --jobs 3
tail -f work/overlay-build/aarch64/.logs/mesa.log   # follow one build when several run
RETROFORGE_OVERLAY_JOBS=1 make overlay      # one at a time, output streamed as before
```

Every build also gets `MAKEFLAGS=-j<cores> -l<cores>` and `CMAKE_BUILD_PARALLEL_LEVEL`, because plain
make (ffmpeg, moonlight-qt, sdl2_mixer, rmtfs) and `cmake --build` over Makefiles (sunshine) otherwise
compile one file at a time. `RETROFORGE_OVERLAY_THREADS` overrides the count. A failed build no longer
stops the others: they run to the end and keep their stamps, the run fails before indexing, and the
next run rebuilds only what failed. Each build's time lands in `.stamps/<name>.secs` and orders the
next run.

Cost matters here because it is what shapes the CI design: a cold build of the set takes **hours on
a dev box** under arm64 emulation but **well under 30 minutes on a native aarch64 runner**.
If a build starts unexpectedly, check the stamp before assuming something is broken:

```
cat work/repo/aarch64/.stamps/mesa.hash     # what was built
packages/inputhash.sh packages/mesa         # what the tree says now
```

`.stamps/<name>.files` is the other half, and the more load-bearing one: it maps a package directory
to the several artifacts it emitted (`mesa` emits seven), and both `genmanifest.sh` and `fetchlock.sh`
hard-fail without it.

**There is no shared artifact store.** (CI's `warm` cache is a copy of this directory and its stamps,
not a store: nothing is published or pinned.) A GHCR store keyed by the same input hash existed until
2026-08-04 — with `oras`, an `artifact.pin` per package, and a bot PR carrying published shas — and
it was retired because it was built for the emulated cost and CI never paid it. See *What CI does
with these packages* above for the measurements. `work/repo/<arch>/` is a plain pacman repo, so if
one is ever wanted again, serving that directory over HTTP and repointing the `[retroforge]` `Server`
is the cheap version.

### How these packages are pinned — `inputhash.sh`

`packages/inputhash.sh <package-dir>` prints a digest of a package's **committed inputs**: its
`source.pin`, the patches that pin declares, `pkgbuild_local` if it has one (with the `*.install`
scriptlets and `local_sources:` files beside it), and the sha256 in `build/builder.pin`. Four
readers share that one formula, and they have to agree byte for byte:

| reader | what it does with it |
|---|---|
| `build-overlay.sh` | incremental-rebuild cache key (`work/repo/<arch>/.stamps/<name>.hash`) |
| `rootfs/genmanifest.sh` | writes it into `rootfs/manifest.lock` as the `retroforge` rows' hash |
| `rootfs/fetchlock.sh` | re-derives it and refuses the install when the lock disagrees |
| `packages/verify-lock-rows.sh` | the same comparison from committed files only, so it can run **before** a build (`make verify-lock`) |

So the lock pins these rows to their **sources**, not to the built artifact's bytes — these builds
are not bit-reproducible, and an artifact hash moved on every rebuild from unchanged inputs, which
only ever verified on the machine that last ran `make relock`. Consequences worth knowing:

- Rebuilding a package changes nothing in the lock. Editing a patch or bumping a pin **does**, and
  `fetchlock` will say so by name and ask for `make relock`.
- One split PKGBUILD legitimately gives several rows the same hash (`mesa`'s rows `mesa`,
  `mesa-perfetto`, `vulkan-freedreno`, `vulkan-mesa-device-select`, `vulkan-mesa-layers`). **All of
  them move together.** Hand-editing the row whose name matches the package *directory* and
  stopping there is a real mistake that has happened: it looks correct on every package but two,
  because only `mesa` is split and only `libinput/` builds a package named otherwise
  (`libinput-tools`). `make verify-lock` catches it in a second and names the stale rows;
  `fetchlock` also catches it, but not until a repo exists to check against.
- `work/repo` therefore survives `make distclean`; `make clean-overlay` still forces a rebuild.

The hash is **path-independent** by construction, because it has to agree between a developer's
checkout and a CI runner's workspace. Do not "simplify" it to `sha256sum "${inputs[@]}" |
sha256sum`: that hashes `<hash>  <path>` lines and silently follows the directory.

### Local (checked-in) PKGBUILD — `pkgbuild_local`

When there is **no suitable holo PKGBUILD** to fetch — a version bump holo hasn't taken, or a
build the holo recipe doesn't cover — point the pin at a retroforge-owned PKGBUILD committed next
to it instead of the `pkgbuild_repo`/`pkgbuild_path`/`pkgbuild_ref` triple:

```
name: mesa
pkgbuild_local: PKGBUILD                          # checked-in recipe (relative to this dir)
pkgrel_suffix: 1
patches: 0001-foo.patch                           # optional; same -p1 injection as fetched pins
```

Everything else is identical: `build-overlay.sh` bumps `pkgrel`, injects the `patches:` after the
first `cd` in `prepare()`, and `makepkg`s it under arm64 qemu. The PKGBUILD still downloads its own
upstream source (e.g. a release tarball), so this stays "from-source", just with a recipe we own.

Current overlay (every `source.pin` here names a local PKGBUILD):
- `gamescope/` — **local PKGBUILD** building gamescope `3.17.0` (newer-Turnip/ROCKNIX parity)
  with our remaining patches under `packages/gamescope/patches/`. The composite-rotation patch for
  the portrait Pocket S2 panel is UPSTREAM as of 3.16.28 and no longer carried. (Was a fetched holo
  PKGBUILD at 3.16.17; moved local for the bump.)
- `mesa/` — **local PKGBUILD** building mesa `1:26.3.1` from the upstream tarball. It tracks the
  Arch/holo recipe (same `arch-meson` invocation + meson options) as closely as possible; the
  deviations (most marked `retroforge:` in its `meson_options`) are
  `gallium-drivers`/`vulkan-drivers` narrowed to **freedreno** (GL) + **freedreno** Vulkan
  (Turnip), `gallium-rusticl=false` (no OpenCL → no Rust crate chain), `llvm=disabled` (nothing
  in a freedreno build uses it; LLVM stays a makedepend only), `gallium-va=disabled`,
  `gles1=enabled`, `html-docs=disabled`, `force_fallback_for=wayland-protocols`,
  `android-libperfetto=disabled`, `vram-report-limit` in `vulkan-layers`, and `perfetto=true` +
  `datasources=freedreno` + `tools=freedreno` for Settings > General > Developer tools (split
  into `mesa-freedreno-tools` and `mesa-freedreno-extra-tools`, both in the dev tools pack,
  docs/developer-tools.md). Replaces holo's stale, all-driver `mesa`/`vulkan-freedreno`. Carries
  SM8750 / Adreno a830 enablement patches under `packages/mesa/patches/`.
- `ffmpeg/` — **local PKGBUILD**: the snapshot's own ffmpeg `2:9.0.1-4` recipe (read from its
  `sources/packages/`), plus FFmpeg master's V4L2 M2M encoder fix (`b8f159858e`, `c0c7f3366a`):
  release ffmpeg copies the driver's padded height from a shorter frame, and `h264_v4l2m2m`
  segfaults on iris at 1280x720 (padded to 736). In the release image since Play Together
  (moonlight-qt links it; was `DEV_PKGS` only). Drop `0002`-`0003` once the snapshot's ffmpeg has
  both commits, and the local recipe once `0004` is upstream too. Ours,
  `0004`: with the OUTPUT queue full at the end of a stream,
  `v4l2_receive_frame()` returned EAGAIN while still holding a packet, so ffmpeg asserted
  (`Assertion pkt failed at fftools/ffmpeg_dec.c`) before ever sending V4L2_DEC_CMD_STOP, on most
  short H.264 clips at 640x360 on the Air X (gen1 and gen2); it now queues that packet and starts
  over once. Air X, 2026-11-30: 20 of 20 runs whole at 640x360 and 640x368 (2-7 before), plain
  decodes frame-exact, a resolution change no worse (30 alternating runs: 21 whole against 18).
- `qcom-va-driver/` — **local PKGBUILD**: Radxa's VA-API driver over the iris V4L2 codec (master
  `0980a1d`), for Play Together's Sunshine and Moonlight. No `msm_drv_video.so` alias: only a client
  that sets `LIBVA_DRIVER_NAME=qcom` loads it. 0001 sends `BITRATE_PEAK` only when iris lists it
  (gen1 has none); 0002 decodes streams larger than iris accepts in software. Ported from Nova-Deck.
- `sunshine/` — **local PKGBUILD**: LizardByte's Sunshine (tag `v2026.914.233613`), Play Together's
  host. Builds its own trimmed static FFmpeg (VA-API, libx264, CBS) from the build-deps submodule the
  tag pins, a static miniupnpc, and fetches Boost 1.89.0 (URL_HASH-pinned) as upstream's CMake does.
  Tray, CUDA, Vulkan, KWin and portal capture off. Ported from Nova-Deck.
- `moonlight-qt/` — **local PKGBUILD**: Moonlight-qt `6.2.0` from the release's MoonlightSrc
  tarball (submodules included), Play Together's join side, against our ffmpeg and the snapshot's
  Qt6/SDL. Ported from Nova-Deck.
- `steamlink-libs/` — **local PKGBUILD**: FFmpeg `7.1.2` (only the V4L2 M2M H.264/HEVC decoders, with
  LibreELEC's DRM_PRIME output and our V4L2 fixes rebased) and libjpeg-turbo `3.1.2` (jpeg62 ABI), in
  `/usr/lib/retroforge/steamlink/lib`, for Valve's Steam Link, which retroforge-emu downloads from
  Valve. Private: only Steam Link's launch puts the folder on `LD_LIBRARY_PATH`.
- `tv-commander/` — **local PKGBUILD**: jwty's tv-commander (two-pane file manager, SDL2) from main at
  `1ca465f` (no releases), with lunasvg `v3.5.0` in place of upstream's FetchContent of `master` and
  SDL2_gfx `1.1.0` (not in the snapshot) built static in the same PKGBUILD, as an overlay package
  cannot build against another. Ships its own `.desktop` (`Categories=Game` so OGUI lists it) and a
  config prelude: start in `$HOME`, A opens, B goes up.
- `brightnessctl/` — **local PKGBUILD**: brightnessctl `0.5.1`, OpenGamepadUI's backlight provider
  (no brightness slider without it). Not in the holo snapshot.
- `f3/` — **local PKGBUILD**: f3 `10.0`, `f3probe` only, the format dialog's SD-card validation test.
  AUR-only.
- `fftest/` — **local PKGBUILD**: linuxconsoletools' `fftest` `1.8.1` only. Dev images only
  (`DEV_PKGS`), so it has no lock row.
- `hexagonrpcd/` — **local PKGBUILD**: hexagonrpcd `0.5.0`, the FastRPC file server the DSPs'
  sensors PDs read their registry and configs through, with seven patches (ours and kettlelinux's).
- `inputplumber/` — **local PKGBUILD**: InputPlumber `0.82.0` (a `prebuilt.pin` before that), the
  input daemon behind the one virtual pad, with upstream PR #757 (input layers, the Guide hotkey
  layer) and four more patches on top.
- `ksmbd-tools/` — **local PKGBUILD**: ksmbd-tools `3.5.7`, the userspace half of the in-kernel SMB3
  server behind the network shares (chosen over Samba for size).
- `libinput/` — **local PKGBUILD** emitting `libinput-tools` `1.31.3`: the snapshot's own recipe
  reduced to the CLI, without the gtk4 debug GUI, for the power-key and suspend scripts.
- `mangohud/` — **local PKGBUILD**: MangoHud `0.8.4` with the Qualcomm patch set and ours
  (`packages/mangohud/patches/README.md`). Not in holo.
- `msm-firmware-loader/` — **local PKGBUILD**: postmarketOS msm-firmware-loader `1.9.0` +
  make-dynpart-mappings, each board's own firmware from its Android partitions, with five patches.
- `opengamepadui/` — **local PKGBUILD**: OpenGamepadUI `0.47.0`, upstream's aarch64 release with
  `opengamepad-ui.pck` re-exported from the tag plus our patches (a `prebuilt.pin` until 2026-10-02).
- `powerstation/` — **local PKGBUILD**: PowerStation `0.8.4` (commit `b161e80`), the D-Bus service
  behind OGUI's performance menu, with four patches of ours (cores without SMT, a devfreq GPU
  backend).
- `retroforge-gpu-priority/` — **local PKGBUILD**: our implicit Vulkan layer (`1.0`, its source is
  patch `0001`) that runs a game's queues at low GPU priority under `RETROFORGE_GAME_LOWPRIO=1`.
- `rmtfs/` — **local PKGBUILD**: rmtfs `1.3` + libqrtr + tqftpserv in one package, for the SM6115's
  modem-hosted Wi-Fi firmware. Not in holo.
- `scx-scheds/` — **local PKGBUILD**: `scx_lavd`, `scx_bpfland` and `scx_rusty` from Valve's SteamOS
  scx tree (`1.1.4.linux.steamos.2`), not an upstream release. Holo has no scx-scheds.
- `sdl2_mixer/` — **local PKGBUILD**: SDL2_mixer `2.8.2`, which PortMaster's GUI imports. Not in the
  holo snapshot.
- `tailscale/` — **local PKGBUILD**: Tailscale `1.104.6` (`tailscaled` + CLI), for Settings > Network
  > VPN. Not in the holo snapshot.
- `upterm/` — **local PKGBUILD**: upterm `0.41.1`, terminal sharing over SSH. AUR-only.
- `pygame-ce/` — **`prebuilt.pin`**, not an overlay build: the pygame-ce `2.5.8` aarch64 wheel
  (`kind: zip`) the installer UI draws with.
