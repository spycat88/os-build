#!/usr/bin/env bash
# retroforge read-only root assembler — stages Settings > Developer > Developer tools, DEV-ONLY.
#
# SOURCED by rootfs/assemble-rootfs.sh inside its RETROFORGE_DEV gate: it puts the switch's units,
# polkit rule, retroforge-trace and the pack's merge script (rootfs/devpack/) in the stage there,
# and defines devpack_image, which the assembler runs once rootfs.img is written. Reads the
# assembler's globals: $BASE, $stage, $IMGDIR, $ROOT. A release image carries none of it.
#
# customize-base.sh installs PACK_PKGS (gdb, valgrind, renderdoc, perf, trace-cmd, the freedreno
# tools, fastrpc...), packages/*/pack.pin (tracebox, qairt) and whatever of their dependencies the
# base lacks into work/devpack/root. devpack_image turns that tree into out/images/retroforge-devtools.raw, a
# system extension: make-sdcard.sh puts it in
# /home/.retroforge/devtools/<level>/ and /usr/lib/retroforge/devtools-pack merges it over /usr
# while Settings > Developer > Developer tools is on. <level> is the image's SYSEXT_LEVEL, a hash of
# the base's package marker, so the pack also serves later images assembled from the same base.
# docs/developer-tools.md has the whole path and what it does not cover.

dp="$ROOT/rootfs/devpack"
install -Dm0755 "$dp/devtools-pack" "$stage/usr/lib/retroforge/devtools-pack"
install -Dm0755 "$dp/retroforge-trace" "$stage/usr/bin/retroforge-trace"
install -Dm0644 "$dp/perfetto-system.pbtxt" "$stage/usr/share/retroforge/perfetto/system.pbtxt"
install -Dm0644 "$dp/50-retroforge-devtools.rules" "$stage/usr/share/polkit-1/rules.d/50-retroforge-devtools.rules"
install -Dm0644 -t "$stage/usr/lib/systemd/system" "$dp/retroforge-devtools.target" "$dp"/retroforge-*.service
echo "  [DEV] developer tools: retroforge-devtools.target, the pack merged while it runs"

devpack_image() {
  local src
  src="$(dirname "$BASE")/devpack"
  local img="$IMGDIR/retroforge-devtools.raw"
  local level tree lost f
  level="$(sed -n 's/^SYSEXT_LEVEL=//p' "$stage/etc/os-release")"

  [ -n "$level" ] || { echo "no SYSEXT_LEVEL in the staged os-release" >&2; exit 1; }
  if [ ! -d "$src/root/usr" ] \
     || [ "$(cat "$src/pkgs" 2>/dev/null)" != "$(cat "$BASE/usr/lib/retroforge/pkgs")" ]; then
    echo "no developer tools pack for this base in ${src#"$ROOT"/} (rebuild the base: FORCE=1)" >&2
    exit 1
  fi

  # Inside the stage, so the assembler's exit trap removes it; the root image is already written.
  tree="$stage/.devpack"
  mkdir -p "$tree"
  cp -a "$src/root/usr" "$tree/"

  # A system extension carries /usr only. Vulkan layer manifests (renderdoc's capture layer) move
  # to /usr/share/vulkan, which the loader reads too; the rest of /etc is left out (on 2026-11-30:
  # an empty gdbinit, perl's PATH snippet, tslib's defaults and an ld.so.conf entry for a directory
  # with no libraries in it).
  if [ -d "$src/root/etc/vulkan" ]; then
    mkdir -p "$tree/usr/share/vulkan"
    cp -a "$src/root/etc/vulkan/." "$tree/usr/share/vulkan/"
  fi
  lost="$(cd "$src/root" && find etc -type f ! -path 'etc/vulkan/*' 2>/dev/null | sort | tr '\n' ' ')"
  [ -z "$lost" ] || echo "  [DEV] pack: left out, outside /usr: $lost"

  # The release root's trim: the device has no man or info reader and no compiler.
  rm -rf "$tree"/usr/{include,lib/cmake,lib/pkgconfig,share/pkgconfig,share/aclocal,share/doc,share/man,share/info,share/gtk-doc}
  find "$tree/usr/lib" -maxdepth 1 -name '*.a' -delete

  # Mesa installs the freedreno register database gzipped, and cffdump/crashdec read it with
  # libxml2, which here (2.15) opens no gzip: they could decode nothing. The pack carries it plain.
  [ ! -d "$tree/usr/share/freedreno" ] || find "$tree/usr/share/freedreno" -name '*.gz' -exec gzip -d {} +

  # Where the root has the same path, the root's copy stays.
  while IFS= read -r -d '' f; do
    if [ -e "$stage/$f" ] || [ -L "$stage/$f" ]; then
      rm -f "$tree/$f"
      echo "  [DEV] pack: /$f is in the root, keeping the root's"
    fi
  done < <(cd "$tree" && find usr ! -type d -print0)

  install -d "$tree/usr/lib/extension-release.d"
  printf 'ID=retroforge\nSYSEXT_LEVEL=%s\nARCHITECTURE=arm64\n' "$level" \
    >"$tree/usr/lib/extension-release.d/extension-release.retroforge-devtools"

  rm -f "$img"
  mksquashfs "$tree" "$img" -comp zstd -all-root -noappend -quiet >/dev/null
  echo "  ok   developer tools pack -> ${img#"$ROOT"/} ($(du -h "$img" | cut -f1), level $level)"
}
