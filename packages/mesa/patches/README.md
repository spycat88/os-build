# mesa patches

retroforge patches applied on top of the upstream mesa release source (currently `26.3.1`), in
the order listed by `patches:` in [`../source.pin`](../source.pin). Each is applied with
`patch -p1` from the mesa source root (the `mesa-<version>/` tree inside makepkg's `$srcdir`)
by [`packages/build-overlay.sh`](../../build-overlay.sh), inserted right after the first `cd`
in the PKGBUILD's `prepare()`.

Numbers are not reused: the gaps (0001, 0002, 0015, 0016) are patches upstream took, listed under
Dropped.

## Dropped

- **0001-add-a830-chip-id.patch** — dropped at 26.3.1 (2026-11-21). 26.3 registers both msm
  chip ids it added (`0xffff44050000` and `0xffff44050001`, the latter as "830v1"). The one id
  upstream still lacks is the KGSL `0x44050000`, and this image runs the msm kernel driver, never
  KGSL, so nothing here could reach it.
- **0002-tu-implement-VK_QCOM_rotated_copy_commands.patch** — dropped at 26.3.1 (2026-11-21).
  26.3 ships Turnip's `VK_QCOM_rotated_copy_commands` (`docs/features.txt`: DONE (tu)); every hunk
  of the patch was already in the tree. gamescope's rotated blits (`packages/gamescope`) keep using
  the extension, now upstream's.
- **0015, 0016** (`tu/autotune: Track binning pass for RP duration`, `Stabilize RP hash for
  replays`) — dropped at 26.3.1 as planned: they were backports of `79e16e72329` and `af16b1ceb1e`.
- **0024-freedreno-bypass-gmem-for-uncleared-one-or-two-draw-passes.patch** — dropped 2026-11-24, a
  day after it was added: sysmem for passes that clear nothing, have one or two draws and touch each
  pixel about once saved ~2.9 ms of GPU a frame in Megabonk (Air X), but no frame rate (17.9 against
  17.9 fps), and it changes the GMEM choice for every a6xx/a7xx GL game.

- **0002-freedreno-ir3-vulkan-disable-bindless-ubo-const-lowering.patch** — dropped 2026-08-19
  (this file's history has the full write-up). It was a ROCKNIX-origin workaround (added there
  2026-05-12, never upstreamed) that made ir3's UBO-range analysis treat a bindless UBO load as a
  constant range only when the offset was also constant. ROCKNIX removed it on 2026-08-11 as "no
  longer needed" (`ROCKNIX/distribution#3167`), the UBO-range analysis it patched was reworked
  between mesa 26.0.0 and 26.2.0, and this file already marked it a removal candidate.

  **HW retest still owed:** being wrong costs miscompiled shaders — a hang or corruption in a
  Vulkan title, found by a player, not by a build. On the next flashed card, play the Vulkan test
  titles (Super Meat Boy, Garage Circuit Rally, plus at least one Proton title) and watch for
  corruption. If anything reproduces, restore the patch from git history AND record what
  reproduced — the note that was always missing from it.

Patches apply `-p1` against the upstream mesa tree, in the order listed in
[`../source.pin`](../source.pin)'s `patches:` line. If a declared patch is missing or fails to
apply, `build-overlay.sh` / `makepkg` fails fast before the package is built.

## Pre-rotated presents (0003-0013), added 2026-10-09

The twelve commits sunshineinabox carries on top of upstream Mesa in ROCKNIX
(`projects/ROCKNIX/packages/graphics/mesa/patches/0001`-`0012` on `next`, which pins the same
26.2.4 tarball we do; also the fork at gitlab.freedesktop.org/sunshineinabox/mesa, `89ba0269`).
In order (the first, `tu` implementing `VK_QCOM_rotated_copy_commands`, is upstream since 26.3):
the Wayland WSI sorts surface formats, gets `vkCmdBlitImage2` in its dispatch table, supports a rotated `preTransform`, and
gains OPTIONAL pre-rotated presents (`vk_wsi_wayland_prerotate` driconf / env, 90/180/270: the
swapchain image is blitted, rotated, into a panel-oriented buffer at present time and committed
with the matching `wl_surface.set_buffer_transform`, re-sent on every present); it keeps the
modifier across feedback changes while doing so. Gallium's blit info learns a rotation, the util
blitter and freedreno implement it, DRI passes it through `dri2_blit_image`, and EGL's Wayland
platform gets the same optional pre-rotation (`egl_wayland_prerotate`).

What it is for: a board whose display plane cannot rotate (SM6115) otherwise pays a GPU composite
per frame in the compositor. With these the CLIENT rotates once at present, cheaply (a transfer
blit, `VK_QCOM_rotated_copy_commands` on Adreno), and a compositor that honours buffer transforms
(KWin, sway) scans the buffer out directly. ROCKNIX sets the two variables per board from
`prerotate_env` in its `001-functions`. Under gamescope the client side is NOT used: gamescope
rotates layers itself, and its own rotated-blit patches (`packages/gamescope`) use the same
`VK_QCOM_rotated_copy_commands`, upstream in Turnip since 26.3. Off unless the variable is set, so every
other board is unaffected. Applied cleanly on 26.2.4 (checked 2026-10-09). Rebased onto 26.3.1
(2026-11-21): two doc/caps lines next to new upstream ones (`needs_split_planar_samplers`, a2xx-only
`depth_clip_disable`), and EGL now calls upstream's merged `dri_create_image` (26.3 folded
`dri_create_image_with_modifiers` into it) and `dri2_surface_get_dri_drawable()` (26.3 removed the
display vtbl's `get_dri_drawable`).

## A610 registers from the stock blob (0014), added 2026-10-23

Mesa shares one register table (`a6xx_gen1_low`) between the A605 and the A610. 0014 gives the
A610 its own entry, using what the stock Android 14 driver (`Adreno610v1`) writes when it sets up
a context on the Air X. The values come from libwrap captures of a draw, a copy and a compute
dispatch, diffed against Turnip on drm-shim. In the table, TPL1_DBG_ECO_CNTL becomes 0x8000,
SP_CHICKEN_BITS 0x400 and UCHE_UNKNOWN_0E12 0x10000001. It adds the blob's writes of
UCHE_UNKNOWN_0E11, VFD_DBG_ECO_CNTL, RB_UNKNOWN_8E09 (0x4, the same value the A710 uses with one
CCU), SP_UNKNOWN_0CE2-0CE7 and RB_UNKNOWN_8A00-8A30. Two props change: `prim_alloc_threshold`
(3, the blob's value) and `highest_bank_bit` (14). The bank bit is only a fallback, since Turnip
asks the kernel, and every A610 SoC (SM6115, SM4250, SM6125) reports 14 there and in KGSL.

Left out on purpose: UCHE_CLIENT_PF, because the msm kernel sets it to 0x81 for its fault
handler and the blob's 0x4 would clear that. Also left out: values Turnip hardcodes for every A6XX
(TPL1_UNKNOWN_B605, GRAS_MODE_CNTL, TPL1_MODE_CNTL rounding), which would need code changes.
None of the new registers fall in the A610's CP protect list (`a630_protect`, kernel 7.2.11).
With 0014, Turnip's A610 init stream matches the blob for every register above.

Rebased onto 26.3.1 (2026-11-21): 26.3 dropped the `magic_regs` dict and writes `RB_DBG_ECO_CNTL`
and `RB_RBP_CNTL` through `raw_magic_regs` instead (`a6xx_gen1_low` ends with them now). The A610
table gets the same two writes at the values it inherited before (0x04100000, 0x1), and no longer
passes `magic_regs=`, which 26.3's `A6xxGPUInfo` rejects at build time.

**HW test still owed:** this was checked on drm-shim only. On the Air X, run a Vulkan title and a
GL one and watch for hangs or corruption.

## Turnip autotune (0017-0019), added 2026-11-08

The GMEM/sysmem choice from per-GPU costs, split the way it is meant to go upstream.

Built on upstream `79e16e72329` and `af16b1ceb1e` (the RP duration covers the binning pass, the RP
hash is stable across replays), which this series carried as 0015/0016 until 26.3 shipped them.

Rebased onto 26.3.1 (2026-11-21). Upstream's autotune now uses `static_cast` throughout and the
new lines follow it. The shader cache moved to one templated read/write routine
(`tu_shader_cache_process_blob`), so 0017's `nir_tex_count` is one `io.u32()` there. The msm max-clock
query sits after upstream's reworked `MSM_PARAM_GMEM_BASE` read. 0019's
`force_render_mode_reason` is upstream's rename of `gmem_disable_reason`, and its vs-params payload
count moved into upstream's rewritten `tu6_emit_vs_params`, which now loads `num_vec4` vec4s (2
with software multiview). That function still built `tu_draw_state` positionally, which would have put
the iova into the `payload_dwords` field 0017 adds first. It is designated now.
- **0017** — the bandwidth algorithm predicts both modes in microseconds instead of comparing byte
  counts. Costs come from a table per GPU (A610, A613, A650, A740, A750, A830) built from probe
  reports on retail devices, in cycles at the kernel's max clock and leaning cheap. A GPU without a
  row borrows the closest-sized one of its generation, preferring a bigger one.
  `TU_AUTOTUNE_CALIB=off` keeps the byte-count model.
- **0018** — `TU_AUTOTUNE_FLAGS=adapt` (or drirc `tu_autotune_flags`) times every render pass and
  corrects its prediction from what was measured for that pass, kept apart by draw count since one
  pass can be 5 draws one frame and 500 the next. Close calls now and then run in the other mode. `drirc.d/02-retroforge-turnip-autotune.conf` turns it on
  for every program, and the image lays that file into the FEX x86 guest too. That file also gives
  DXVK and vkd3d-proton the bandwidth algorithm instead of upstream's forced `prefer_sysmem`. On
  SM8550/SM8650, `retroforge-launch` sets `TU_AUTOTUNE_FLAGS=preempt_optimize,adapt` for games
  (the variable replaces the drirc flags).
- **0019** — developer tool: `TU_AUTOTUNE_CALIB=force` probes the costs on the running GPU
  (0.6 s on A610/A613) and `export=<path>` writes them out, which is how table rows are made.
  Also `dump`, `log`, `payload`, `replay` and `noshade`.

## EGL regression revert (0020), added 2026-11-21

Arch's `0002` from `mesa 1:26.3.1-2` (heftig, 2026-11-20), unchanged: it reverts upstream
`338afb32f86` ("mesa: don't advertise APIs that are not built"). In 26.3.1 that commit leaves
Wayland GL clients with "No EGL configuration available" (mesa work item 16934, reported on
radeonsi with GTK4, `gles1=disabled` as in our build too). The revert puts back 26.2's
`_mesa_get_version()`, so nothing changes compared to the mesa this image shipped before. Drop it
when a release fixes 16934 upstream, or when Arch drops it.

## A8xx GL hangs (0021, 0022), added 2026-11-21

Ported from Nova-Deck `b7585c0` (their `0003`/`0004`, renumbered: our `0003`/`0004` are the
pre-rotation series). Both are FeralAI's, armada PR #894 `0016`/`0017` (merged 2026-11-14), never
posted upstream, bodies identical to the source. A8xx only (SM8750 / A830 here), so every other
board builds the same code as before.

- **0021-freedreno-a8xx-wait-for-zpass-sample-counts.patch** — on A830 the GPU can hang at high
  clocks when it moves on after a ZPASS_DONE end event before the sample count write has landed.
  Turnip already waits there (`emit_counter_barrier()` after the occlusion-query end event in
  `tu_query_pool.cc`); freedreno had the same helper but used it only for pipeline-statistics
  queries. This calls it after every ZPASS_DONE end event: occlusion pause and resume, and the
  autotune end event. No switch: it mirrors Turnip and costs one WFI per query end. Applies at a
  90-line offset on 26.3.1 (upstream drift in `fd6_gmem.cc`, same as Nova-Deck sees).

- **0022-freedreno-a8xx-rb-done-ts-after-each-draw.patch** — on A830, freedreno GMEM rendering can
  hang the GPU during bursts of small blended draws (reported: Doom 2016 and Half-Life 2 under
  GL). An RB_DONE_TS event with a memory write after every draw prevents it. Empirical: no root
  cause.

  Nova-Deck A/B'd it 2026-11-14 on an Odin 3 with `0021` applied, in one build that carried a
  runtime switch for the event. Half-Life 2 (GL, under FEX) with the event off: `hangcheck detected
  gpu lockup` from `hl2_linux` twice in about 3½ minutes, each recovered by a GPU reset. With the
  event on: no lockup. The event costs frame rate (measured there, not quantified); the switch was
  dropped and the event is unconditional. The original commit says every 8th draw did NOT prevent
  the hang, so any cheaper variant needs the same HL2 A/B (`dmesg | grep -c hangcheck`).

**HW check owed here:** not run on our Odin 3. A GL title on it, `dmesg | grep -c hangcheck` after.

## Megabonk GPU hot path (0023), added 2026-11-24

Found on the MANGMI Air X (A610, 1050 MHz) in Megabonk (Unity, GL through FEX's thunk), 15 fps in a
Forest run with the GPU the limit: freedreno's u_trace (`MESA_GPU_TRACES=print_csv`) put ~56 ms of GPU
work in a frame. The patch is ours, not posted upstream.

- **0023-freedreno-a6xx-demote-ubwc-images-that-shaders-write.patch** — Unity's Post Processing v2
  ambient obscurance (MSVO) spent 22 ms a frame in compute, 12 ms in its first pass alone: it writes
  two R16F 16-layer atlases (a layer per thread) and a full-size R16F linear depth, and freedreno
  gives R16F UBWC. Shader stores into UBWC images are that slow before a7xx (`supports_uav_ubwc`);
  Turnip never compresses storage images there, freedreno only demoted coherent/volatile ones. Now
  an image a shader writes is demoted once, at its first bind, on GPUs without `supports_uav_ubwc`
  (every a6xx). The pass alone: 12.1 -> 2.0 ms. In game, interleaved: 14.6, 13.9 fps stock ->
  17.4, 16.7 fps (+20%).

## VRAM report limit layer (0025), added 2026-11-24

- **0025-vulkan-vram-report-limit-scale-heap-usage-with-the-budget.patch** — ours, not posted
  upstream. The vram-report-limit layer (an implicit layer here, see `../PKGBUILD`) reports a smaller
  heap and scales each heap's budget down by the same ratio, but passed the driver's usage through, so
  an app comparing usage with budget saw the heap fuller than it was by the inverse of that ratio.
  The shell's report (512 MiB of Turnip's 3.3 GiB on the Air X, `retroforge-session`) reaches
  Steam's and the stores' games, and Unity, which stops using a memory type past ~92% of its budget,
  logged `Vulkan - Out of memory! (allocating memory for buffer)` and crashed: Megabonk on Vulkan
  through FEX's thunk, ~40 s in. The usage is now scaled by the same ratio. Air X, same launch, the
  image's layer against this one: out of memory at ~40 s, against still running at 165 s, none
  logged. The x86 guest's copy (`../../mesa-x86`) is built from this list too.

## 8-bit storage on the Adreno 650 (0026), added 2026-11-28

- **0026-tu-enable-8-bit-storage-on-a6xx-gen3.patch** — ours, not posted upstream (upstream turned
  down the one-line version, mesa!45995: a6xx cannot address one descriptor at 8, 16 and 32 bits).
  DXVK 3.0 made `storageBuffer8BitAccess` a hard requirement, and Turnip offered it on a7xx only, so
  on the Retroid Pocket 5 (SM8250, A650) Valve's Proton Experimental ARM64 (DXVK 3.1.1) found no
  adapter and Unity read through a NULL in dxgi (Megabonk, `0xc0000005` at `dxgi.dll+0x2e8738`).
  a6xx gen3 has no isam.v, so a storage buffer already takes a 16-bit and a 32-bit descriptor; this
  gives it a third, R8_UINT, for 8-bit loads and stores. The stride of 3 makes resource indices a
  multiply, not a shift. The A650 is our only gen3 GPU; the A610/A613 (gen1_low) and a7xx are
  untouched. First written 2026-09-27 for ROCKNIX (stash on the buildbox), ported to 26.3.1 here.
  RP5: a compute check of 8-bit loads, neighbouring-byte stores, 16-bit read-modify-write, the
  reorderable 32-bit loads, a dynamic SSBO and SSBO arrays (uniform and nonuniform indices) passed
  24 of 24 runs against the CPU; stock Turnip with `FD_DEV_FEATURES=storage_8bit=1`, 0 of 24.
  Megabonk reached a Forest run, no GPU faults. Vulkan CTS 1.4.6.2 on the RP5, stock against patched:
  the 8- and 16-bit storage groups 456 -> 498 pass; the ssbo, binding_model, descriptor_indexing,
  robustness, atomics, compute, memory_model and push_descriptor groups 152,229 -> 153,887 pass, none
  failing either way; a 1-in-10 sweep of all 3.25M tests, 571 skip -> pass and nothing else changed.

## Tessellation hang on the Adreno 650 (0027), added 2026-11-28

- **0027-tu-modify-hull-shader-programming.patch** — upstream af60682ce52 (mesa!45416, Qualcomm), after
  26.3.1; drop at the bump that carries it. Turnip set `PC_HS_PARAM_0` to the control shader's output
  vertex count; with more input control points than that, the GPU hangs. Now the larger of the two,
  as Qualcomm's driver does. Found with the Vulkan CTS on the Retroid Pocket 5 (A650):
  `dEQP-VK.tessellation.misc_draw.triangles_instances` (4 control points in, 3 out, 4 instances)
  hung the GPU in every rendering mode. With the patch, the 1,167 tessellation and patch-control-point
  tests: 727 pass, none fail (stock: 726 pass, that one crash). The same MR's freedreno (GL) half,
  63edd5e7321, is not taken here.

## 16- and 8-bit storage on the Adreno 610 and 613 (0028), added 2026-11-28

- **0028-tu-enable-16-bit-and-8-bit-storage-on-a610-and-a613.patch** — ours, not posted upstream. The
  A610 and A613 (a6xx gen1_low) offered neither 16- nor 8-bit storage buffer access, two of the features
  DXVK 3 requires (it also needs multiViewport, which gen1_low still lacks, so DXVK 3 still finds no
  adapter there). Same three descriptors as 0026, and one more quirk: their 16-bit descriptor
  works for typed 16-bit access alone (untyped 32-bit ldib/stib/atomics through it scale the offset by
  the 16-bit texel size). With `storage_16bit_typed_only`, Turnip sends every 32-bit access through the
  32-bit descriptor and ir3 makes 16-bit stores scalar and typed. The A613 gets its own entry in
  freedreno_devices.py, split from the A608/A612 one with 26.3.1's values unchanged (26.3.1 folded that
  entry's magic_regs into raw_magic_regs, so the 26.2.2 version of this patch does not apply). Air X
  (A610), Vulkan CTS 1.4.6.2: the 8- and 16-bit storage groups 497 pass, none failing, one timeout in a
  slow compile (stock: all skipped; 0029 and 0030 take that test from 120 to 41 s); the ssbo,
  binding_model, descriptor_indexing, robustness, atomics, compute, memory_model and push_descriptor
  groups 152,989 -> 154,647 pass, none failing either way; the 8-bit compute check 24 of 24. With
  typed-only off, `8bit_storage.struct_mixed_types.storage_buffer_geom` fails. The A613 (SM4450): the
  typed-only behaviour was found on it with 26.2.2 for ROCKNIX (2026-09-27); not run on 26.3.1.

## Scheduler compile time (0029), added 2026-11-28

- **0029-ir3-sched-don-t-walk-use-sets-for-every-candidate.patch** — ours, not posted upstream yet (upstream main has
  the same code). ir3's pre-RA scheduler walked each value's use set for every ready instruction at
  every step: quadratic when a value has thousands of uses, ~60% of compiling the CTS's largest 8-bit
  storage geometry test. A count of unscheduled uses and an ip-sorted use list with a cursor replace the
  walks. The schedule is unchanged: the disassembly is byte-identical, a build that also ran the old
  walks and compared found no difference over ~181k CTS tests as an A610, A650 and A740 on drm-shim, and
  ordinary shaders compile in the same time. That test: 8.75 -> 6.5 s on drm-shim, 120.6 -> 100.6 s on
  the Air X.

## Preamble budget (0030), added 2026-11-28

- **0030-ir3-limit-the-preamble-to-the-safe-constlen-if-it-can-t-fit.patch** — ours, not posted upstream yet. When
  everything worth hoisting into the preamble does not fit in the free const space, the preamble filled
  the const file to the stage's limit; Turnip then compiles a second, safe-constlen variant (for every
  variant over 100 vec4, since 23.3), and the pipeline linked the safe one, so the first and costliest
  compile was thrown away. Now the preamble gets only the space below the safe constlen in that case,
  and the variant keeps its UBO pushes and immediates under it too, so it is the only compile. It needs
  a small NIR hook (`storage_size_cb` in `nir_opt_preamble_options`). Shaders whose preamble fits are
  unchanged: on drm-shim (A610, A650, A740), of ~36k sampled CTS tests all compile identically but two
  struct_mixed_types tessellation tests, which now compile once to their old safe variant, byte for
  byte; Megabonk's largest preamble is 8 vec4 (230 shaders, none compiled twice). The geometry test:
  7.6 -> 3.8 s on drm-shim, 102 -> 41 s on the Air X, and the 8/16-bit storage group passes with 2 jobs.

## Geometry shader input hang on 16 KB parts (0031), added 2026-11-29

- **0031-freedreno-cap-the-gs-primitive-size-at-half-of-local-memory.patch** — ours, not posted upstream
  yet. Turnip and freedreno write the previous stage's per-vertex output size in dwords to `SP_GS_CNTL_1`,
  capped at 64. On the A610 any value above 32 hangs the GPU, which a geometry shader reading more than
  32 dwords per vertex reaches (fault status `00E5D005`). The cap is now half of local memory: 32 on the
  16 KB parts (A605, A608, A610, A612, A613), 64 as before on the rest. Tested on the Air X (A610) with
  adreno-blob-captures' `vktess gs`: 1 to 32 vec4s, after tessellation and from the VS, geometry shaders
  emitting 3 and 1 vertices, 256 of 256 correct (stock hangs from 9 vec4s); CTS geometry and tessellation
  groups 698 pass, none failing. The blob's own rule (measured on Android) depends on its wave layout and
  broke 55 CTS cases when copied, so it isn't used. The GL half compiles; not run on hardware.

## Tessellation invariance flakes on the A610 (0032), added 2026-11-29

- **0032-ir3-freedreno-keep-vs-hs-data-out-of-the-first-64-bytes-on-gen1-low.patch** — ours, not posted
  upstream yet. `dEQP-VK.tessellation.invariance.*` failed now and then on the A610 (upstream sees the same
  family as CI flakes on other a6xx): for the first patch of an HS wave, the TCS read stale values for its
  first control points because the VS's stores to the first 64 bytes of the wave's local memory hadn't
  arrived. A new gen1_low property, `vs_hs_lm_offset = 64`, starts the VS->HS data 64 bytes in (ir3), and
  Turnip and freedreno count those bytes in the HS wave size. On the Air X, alternating on one boot: 0
  non-passes in 4 invariance runs against 12 for 0030's driver; earlier test builds, 0 in 10 runs (256 B)
  and 4 (64 B) against 13-21 per 4-6 without. A 16-byte offset doesn't help. Cost, `vktess tperf` at a
  pinned 820 MHz: +0.2 to +3% GPU time on tessellation draws with up to 4 vec4s per control point, under
  1% at level 8, up to +10 to +19% with 8 vec4s per control point at level 1. Why the stores go missing
  is not known yet (adreno-blob-captures a610-air-x README).

## Fragment shader wave size on the Adreno 610 (0033, 0034), added 2026-11-29

- **0033-freedreno-allow-double-threadsize-for-fragment-shaders-on-a610.patch** — ours, the pending
  branch MR_A610FsThreadsize (not in 26.3.1). The A610 was marked as having no double threadsize
  because compute cannot use it, so every fragment shader ran at THREAD64. Fragment shaders run fine
  at THREAD128, as the stock Android driver programs them (SP_PS_CNTL_0 bit 20 in the blob capture),
  and ir3 can pick it per shader: `supports_fs_double_threadsize` on the A610's entry. A fragment
  shader that uses subgroup operations or reads a subgroup value keeps the single size, since gallium
  offers ARB_shader_ballot to every stage. GL and Turnip both.
- **0034-freedreno-fix-the-compute-threadsize-explanation-for-a610.patch** — ours, the same branch. On
  the A610 compute's wave width follows SP_CS_CNTL_0/SP_CS_WGE_CNTL (THREAD64 = 32-wide, THREAD128 =
  64-wide, counted with subgroupAdd(1) and ballots), not SP_PS_WAVE_CNTL, so the compute state's
  SP_PS_WAVE_CNTL write did nothing; it goes, and the comments say what the hardware does.
  Air X (A610), GPU time per frame, 2026-11-26, against the same Mesa without them: Megabonk's title
  screen in GL 56.6 -> 53.3 ms (-5.9%), in Vulkan 56.3 -> 55.6 ms; Hollow Knight (DXVK) 51.3 -> 50.8 ms.
  The branch's own figures: God of War (ARMSX2) -8.7%, NBA 2K2 (Flycast) -7.4%.

## GMEM restores in GL on the Adreno 610 (0035), added 2026-11-29

- **0035-freedreno-weigh-gmem-restores-against-sysmem-samples-on-a610.patch** — ours, not posted
  upstream. This is freedreno's GL autotune (freedreno_autotune.c), not Turnip's (0017-0019). It sends a
  pass with more than five draws, a clear or a GMEM reason to GMEM unless its history says the pass is
  tiny, so a pass that must restore its attachments reloads and stores the whole framebuffer for every
  bin, 90 bins at 1280x720 RGBA16F + Z24S8 in the A610's 128 KiB. With `autotune_weigh_restore` (the
  A610 only), the bytes GMEM moves for the restored attachments are weighed against the bytes the
  pass's average passed samples touch, and the cheaper one wins. Megabonk (GL through FEX's thunk), its
  1280x720 forward pass: 5.45 ms in GMEM, 3.63 ms in sysmem; the title screen 56.3 -> 55.3 ms per frame,
  and the depth-only pass that is faster in GMEM stays there.

## Conditional rendering hang with a630_sqe.fw (0036), added 2026-11-29

- **0036-tu-restore-old-predicated-binning-workaround-for-a630-sqe-fw.patch** — upstream 8aa6218125a
  (mesa!45497, Igalia), after 26.3.1; drop at the bump that carries it. In newer a630_sqe.fw builds,
  linux-firmware's included, CP_DRAW_INDX skips by visibility before it skips by predicate, so a render
  pass whose draws are only partly predicated hangs the GPU under hardware binning. Turnip renders such
  a pass in sysmem again (`predicated_binning_quirk`, a6xx gen1_low, gen1 and gen2 but the A620 and
  A702): on our boards the A610 and A613; the A650 (gen3) and a7xx/a8xx are untouched. Upstream's tests:
  `dEQP-VK.conditional_rendering.draw_clear.draw.case_*_host_memory` and `.maintenance5`. Not run here.

All four together, on the Air X with the image's Mesa of 2026-11-26 underneath (before 0026-0030):
Megabonk's title screen 56.6 -> 51.8 ms per frame in GL (-8.4%) and 56.9 -> 54.8 ms in Vulkan (-3.7%);
Hollow Knight on Proton r3 47.3 -> 45.9 ms (-3.0%). Not run: the Vulkan CTS, and the
four with 0026-0030 on hardware (the patches apply on them, and on 0031-0032, without fuzz).

## Perfetto only with Developer tools on (0037), added 2026-11-29

- **0037-util-perfetto-start-only-when-a-tracing-service-is-there.patch** — ours. perfetto=true
  (packages/mesa/PKGBUILD) started Perfetto's system backend in every process that creates a Vulkan
  instance or an EGL display: a thread that retried the producer socket for the life of the process
  (Air X: 1 extra thread, about 6 context switches per 20 s). Now it starts only when
  `/tmp/perfetto-producer` exists, which is while Settings > General > Developer tools runs traced,
  or with `MESA_PERFETTO=1`; `MESA_PERFETTO=0` keeps it off. Programs started before the switch is
  turned on are not traced.
  Pocket FIT, 2026-11-30: no service, 2 threads as stock; traced running, 3 threads and
  `gpu.renderstages.msm` / `gpu.memory.msm` registered; `MESA_PERFETTO=0` with traced, 2. A
  socket left behind brings the retrying thread back, so retroforge-traced.service deletes its
  sockets on stop.

## One shared Perfetto SDK (0038), added 2026-11-30

- **0038-perfetto-sdk-build-the-sdk-once-as-a-shared-library.patch** — ours. Mesa's perfetto-sdk
  subproject is a static library, so libgallium, libEGL_mesa, libdril_dri, libvulkan_freedreno and
  the screenshot layer each carried a copy (16.9 MB more in the release image than without
  Perfetto). Now it is `libmesa_perfetto.so` (3.8 MB), packaged as `mesa-perfetto`: 4.2 MB more
  than without Perfetto. As in Perfetto's component build, the SDK is compiled with hidden
  visibility and exports only what it marks `PERFETTO_EXPORT_COMPONENT`; the drivers see the macro
  empty, and their categories and data sources (`PERFETTO_COMPONENT_EXPORT`, empty) stay their
  own. A process with GL and Vulkan now has one Perfetto producer instead of one per driver; a
  second `Tracing::Initialize` with the same arguments does nothing. mesa-x86 builds with
  perfetto off, so the patch changes nothing there.
  Air X, 2026-11-30, the drivers from /tmp with tracebox traced: no service, 4 threads as without
  Perfetto; with traced, one producer with both `gpu.renderstages.msm`, `gpu.memory.msm` and
  `track_event` from three libraries; 200 GL frames gave 847 render-stage events; deqp-vk
  `api.smoke.*` 6/6 with 20; pps-producer registers `gpu.counters.msm`.

## Lost texture uploads in GL on a6xx (0039, 0040), added 2026-11-30

- **0039-freedreno-a6xx-drop-cached-texture-state-when-a-bo-is-swapped.patch** — ours, not posted
  upstream (upstream main of 2026-11-28 still has the bug). An upload into a texture that a pending
  draw had already sampled was lost to the draws after it. A busy texture gets a new BO instead of a
  flush (`fd_try_shadow_resource()`, and `invalidate_resource()` on a discard), then
  `rebind_resource()` runs, whose a6xx hook drops cached texture state by the texture's seqno. Since
  upstream 6d14cad330a (Nov 2024) the seqno is already the new one by then, so nothing matched and
  later draws kept the descriptor of the old BO. The hook now gets the seqno from before the swap.
  Only linear textures take that path (1D, formats whose bytes per pixel are not a power of two,
  linear or shared ones), and 2D and up only when the upload covers a whole level; tiled and UBWC
  textures upload through staging. gfx's GL backend flushes before such uploads to avoid it, at
  about 2% in GL. Not compiled or run on hardware yet; the unpatched driver, built with asserts,
  trips the `view_rsc_seqno` assert in `fd6_texture_state()` on the same uploads.
- **0040-freedreno-a6xx-fix-sampler-view-indexing-in-set_sampler_views.patch** — ours, not posted
  upstream. `fd6_set_sampler_views()` read `views[i + start]`, but `views` holds one view per slot
  from `start`, so a call with `start` above 0 read past the array and skipped the format check and
  descriptor update for the views it bound. GL binds from slot 0, so nothing here is known to hit it.
  Not compiled yet.

## Wayland surfaces with Perfetto not started (0041), added 2026-11-30

- **0041-util-perfetto-don-t-name-tracks-when-perfetto-hasn-t-started.patch** — ours, fixes 0037.
  Mesa's Wayland loader names a presentation track (`util_perfetto_new_track()`) for every surface
  it wraps. With 0037 and no tracing service, Perfetto never starts, so there is no track registry
  and `SetTrackDescriptor()` crashed the process on its first Vulkan or EGL Wayland surface: OGUI
  segfaulted at startup and the session restarted it every ~13 s (2026-11-30; creating
  /tmp/perfetto-producer, which starts Perfetto, brought it up). Such a track now gets its id but
  no name. Not for upstream, which always starts Perfetto.

## Single-prim passes timed in both modes (0042), added 2026-12-01

- **0042-tu-autotune-time-single-prim-mode-passes-in-both-modes.patch** — ours, on top of 0018, not
  posted upstream. On a6xx, whose UBWC flag caches are not coherent (here the A610, A613 and A650;
  a7xx and a8xx never set the mode), a pass that reads its attachments while drawing to them (a
  feedback loop, rasterization-order access or dynamic rendering local reads) sets SINGLE_PRIM_MODE
  for sysmem, and Turnip rendered every such pass in GMEM ("Uses SINGLE_PRIM_MODE, which is expensive
  in sysmem") before reading any autotune setting, so no `TU_AUTOTUNE_*` variable or drirc option
  reached it. armN64's GL renderer on gfx (Vulkan) draws the N64 blender with framebuffer fetch, so
  OoT's frame pass always went GMEM, though it is faster in sysmem. With adapt on (drirc's default
  here), such a pass starts in GMEM, sysmem is timed for it, and then the measured times decide. The
  costs price neither mode's flushes (that pass measured 10-25x its GMEM estimate and 20-35x its
  sysmem one), so for these passes the measured/estimated ratio is not capped at 20 (the cap hid most
  of sysmem's cost, and an earlier version picked sysmem where GMEM had measured faster), and either
  mode is timed again once its time is 10 s old, whatever the estimates say: one frame in the slower
  mode per pass and draw-count bucket every 10 s. A pass adapt does not time (fewer than 5 draws, a
  simultaneous-use command buffer, `TU_AUTOTUNE_FLAGS` without adapt, another `TU_AUTOTUNE_ALGO`)
  stays in GMEM as before. DXVK's feedback loops sample textures, which sends their passes to sysmem
  before the autotune runs (`feedback_loop_may_involve_textures`), so DX games are not affected.
  Air X (A610), OoT through armN64's GL renderer, 3000 fields, interleaved runs of the same build
  with and without 0042 (2026-12-01), medians:

  | scale | before | 0042 | `TU_DEBUG=sysmem` |
  |---|---|---|---|
  | 1x (CPU-bound), 6 runs (sysmem 3) | 11.56 s | 11.57 s | 11.59 s |
  | 2x, 10 runs | 13.96 s | 13.08 s (-6.3%) | 13.10 s |
  | 4x, 3 runs | 49.08 s | 45.91 s (-6.5%) | 45.12 s |

  The first run of each new build is left out (cold shader cache). Four 2x runs were disturbed
  (sysmem 23.0, 19.2 and 14.8 s, before 18.4 s; another session's GPU benchmark was running during
  one of them); the medians include them.
  armPSX's Crash Team Racing attract mode at 2x on Vulkan, which has no such pass: 4.91 ms of GPU a
  frame and 185-188 fps before and after. Not run: the Vulkan CTS, the A613 and A650, other emulators
  that read their attachments (PPSSPP, DuckStation, Dolphin), and the x86 guest build (mesa-x86).

## Adreno 722 / Retroid Pocket Duo (0043-0048), added 2026-12-02

From armada-os/armada `1b91794` (`packages/mesa/patches/0005`-`0009`, `0013`), each body as armada
wrote it; they apply at `--fuzz=0` on 26.3.1 after `0042` (line offsets only). Upstream 26.3.1
already knows the A722 (chip id `0x43020100`) but describes it with the A730's placeholder values.
None is upstream. Not built or run here yet.

- **0043-freedreno-a722-blob-regs.patch** — armada `0005`: the A722's magic registers from the blob
  (Vauzi-17's `add_710_720_722.py`, `SP_UNKNOWN_AB01` from sherft2607's A722 turnip). armada
  measured about 4% more FPS than the A730 placeholder.
- **0044-freedreno-a722-skip-bv-bin-preamble.patch** — armada `0006`: the A722 has no BV pipe, so
  turnip registers only the BR bin preamble; the BV one replaced it and a preempted bin resumed
  with the compositor's RB_BUFFER_CNTL (CCU faults at iova 0, flickering tiles). Matches the
  kernel's `0292`.
- **0045-freedreno-a722-no-lpac.patch** — armada `0007`: no LPAC pipe on the A722 (KGSL's
  gen7_14_0 family).
- **0046-freedreno-a722-disable-uav-ubwc.patch** — armada `0008`: no UBWC on the A722's internal
  storage images (flashing black blocks); images with an explicit modifier keep it.
- **0047-freedreno-a722-tile-align-32.patch** — armada `0009`: 32-row tile alignment, as the A720.
- **0048-freedreno-a7xx-gen1-no-early-preamble.patch** — armada `0013`: no early preamble on a7xx
  gen1 (A710, A720, A722, A725, A730); HUD sprites flickered with it.
