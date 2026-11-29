#!/usr/bin/env bash
# retroforge GRUB build: the FALLBACK bootloader, for firmware that does not read Boot Loader
# Specification entries.
#
# Builds GRUB for arm64-efi from the pinned GNU GRUB 2.14 release tarball plus boot/patches/grub/
# (the retroforge modules), and generates the two configs that go with it. Emits, in out/boot/grub:
#   grub-esp.efi            the ESP's \EFI\BOOT\BOOTAA64.EFI, the slot picker in its memdisk
#                           (boot/gen-esp-cfg.sh)
#   grub.cfg                the board menu, copied to each slot's boot partition as
#                           \EFI\retroforge\grub.cfg (boot/gen-grub-cfg.sh)
#   fonts/dejavu-mono.pf2   the menu font, beside it
#
#   boot/grub.sh
#
# Needs out/boot/boards.tsv (boot/gen-bls.sh) for the board menu. Run inside the build image (the
# arm64 toolchain, the autotools + autogen, gawk and grub-common -- see build/Dockerfile):
#   docker run --rm -v "$PWD":/src -w /src retroforge-build boot/grub.sh
#
# There is no ./bootstrap step and no gnulib checkout: the release tarball already vendors gnulib.
# See boot/grub.pin for why that matters and what the patch set covers.
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/out/boot/grub"
BOARDS_TSV="$ROOT/out/boot/boards.tsv"
WORK="${WORK:-$ROOT/work/grub}"
PATCHES="$ROOT/boot/patches/grub"
[ -f "$BOARDS_TSV" ] || { echo "no ${BOARDS_TSV#"$ROOT"/} (run boot/gen-bls.sh)" >&2; exit 1; }
mkdir -p "$OUT/fonts" "$WORK"

PIN="$ROOT/boot/grub.pin"
[ -f "$PIN" ] || { echo "missing pin: $PIN" >&2; exit 1; }
pin() { sed -n "s/^$1:[[:space:]]*//p" "$PIN" | head -1; }
GRUBVER="$(pin version)"
TARBALL="$WORK/grub-${GRUBVER}.tar.xz"

[ -f "$TARBALL" ] || curl -fSL -o "$TARBALL" "$(pin url)"
echo "$(pin sha256)  $TARBALL" | sha256sum -c - \
  || { echo "sha256 mismatch for grub — refusing to build" >&2; exit 1; }

SRCDIR="$WORK/src"
rm -rf "$SRCDIR"; mkdir -p "$SRCDIR"
tar -C "$SRCDIR" --strip-components=1 -xf "$TARBALL"

# Applied in lexical order, exactly as kernel/build.sh does (rename files to reorder). A reject is
# fatal: a partially patched GRUB builds fine and silently omits the module.
for p in "$PATCHES"/*.patch; do
  echo "[grub] patch $(basename "$p")"
  patch -p1 -d "$SRCDIR" --no-backup-if-mismatch <"$p" \
    || { echo "patch FAILED: $(basename "$p")" >&2; exit 1; }
done

# Patch 0003 adds a module to grub-core/Makefile.core.def, GRUB's module manifest. That file is
# input to autogen (via gentpl.py), which writes grub-core/Makefile.core.am, which automake INLINES
# into grub-core/Makefile.in — and the release tarball ships all of those pre-generated, from
# before our module existed. So the manifest edit does nothing until the chain is re-run:
# autogen.sh is gentpl.py + autogen + autoreconf, in that order.
#
# This is the one autotools step in the GRUB build. It is not the tarball's `bootstrap`: bootstrap
# is what needs a separately-checked-out gnulib at an exact revision, and the release tarball
# already vendors gnulib under grub-core/lib/gnulib. Hence no gnulib pin.
echo "[grub] autogen.sh (regenerating the module tables for the retroforge stanza)"
( cd "$SRCDIR" && ./autogen.sh )
grep -q retroforge "$SRCDIR/grub-core/Makefile.in" \
  || { echo "autogen.sh did not pick up the retroforge module — is patch 0003 applied?" >&2; exit 1; }
grep -q retroforge_radiomac "$SRCDIR/grub-core/Makefile.in" \
  || { echo "autogen.sh did not pick up the retroforge_radiomac module — is patch 0007 applied?" >&2; exit 1; }

BUILDDIR="$WORK/build"
rm -rf "$BUILDDIR"; mkdir -p "$BUILDDIR"
cd "$BUILDDIR"

# TARGET_CFLAGS carries -fshort-wchar, which the retroforge module needs so its L"..." UCS-2 path
# literals are 2-byte as the firmware expects (see boot/grub.pin). -Os has to be repeated:
# configure only defaults TARGET_CFLAGS to -Os when it is EMPTY, and then appends its own flags to
# whatever it found (configure.ac:93-101), so setting it here replaces the default rather than
# adding to it.
echo "[grub] configuring arm64-efi"
"$SRCDIR/configure" \
  --target=arm64-pc-linux \
  --disable-nls \
  --with-platform=efi \
  --disable-werror \
  TARGET_CFLAGS="-Os -fshort-wchar" \
  TARGET_CC=aarch64-linux-gnu-gcc \
  TARGET_OBJCOPY=aarch64-linux-gnu-objcopy \
  TARGET_STRIP=aarch64-linux-gnu-strip \
  TARGET_NM=aarch64-linux-gnu-nm \
  TARGET_RANLIB=aarch64-linux-gnu-ranlib \
  TARGET_LD=aarch64-linux-gnu-ld

# AWK=gawk: grub-core/genmoddep.awk uses asorti(), which mawk does not implement, and mawk is
# Ubuntu's default /usr/bin/awk. Without this the module dependency table comes out empty and the
# resulting image fails at runtime rather than at build time.
echo "[grub] building (AWK=gawk)"
make -j"$(nproc)" AWK=gawk

# The module set. GRUB 2.14 has no `saveenv` (merged into `loadenv`) and no `menu` (merged into
# `normal`).
#   part_gpt fat            the GPT and the FAT partitions the chain reads: the ESP, and the slots'
#                           boot partitions, where the kernel, initramfs and DTBs are
#   loadenv                 load_env/save_env: the ESP's grubenv (slot state, saved board) and the
#                           slot's slot.env
#   regexp                  the ESP and its disk out of $cmdpath, and the wildcard over the
#                           disk's partitions; see boot/gen-esp-cfg.sh
#   search*                 the fallback when $cmdpath says nothing
#   retroforge              retroforge_dt_model: the model of the devicetree the firmware installed
#   retroforge_radiomac     the Wi-Fi and Bluetooth addresses from the SoC serial
MODULES="boot linux part_gpt fat loadenv search search_fs_file \
search_fs_uuid search_label chain reboot halt sleep test true echo read \
configfile regexp probe normal minicmd gfxterm efi_gop font all_video retroforge \
retroforge_radiomac"

echo "[grub] grub-mkimage"
test -f grub-core/retroforge.mod || { echo "retroforge.mod was not built — is patch 0003 applied?" >&2; exit 1; }
test -f grub-core/retroforge_radiomac.mod || { echo "retroforge_radiomac.mod was not built — is patch 0007 applied?" >&2; exit 1; }

# The ESP GRUB: the modules with the slot picker (boot/gen-esp-cfg.sh). A loader that does not read
# the entries starts it as \EFI\BOOT\BOOTAA64.EFI; it picks the slot, points $root/$prefix at that
# slot's boot partition and sources the board menu there.
#
# IN A MEMDISK, NOT AS THE EMBEDDED CONFIG. A `-c` config runs under the RESCUE parser, before normal
# mode exists: plain commands only, so every `if`, `for` and comment in esp.cfg is "Unknown command"
# and the boot ends at a grub> prompt (seen under QEMU/AAVMF). The embedded config is one plain
# command that enters normal mode on the memdisk's esp.cfg, the pattern distribution images use.
"$ROOT/boot/gen-esp-cfg.sh" "$WORK/esp.cfg"
rm -rf "$WORK/memdisk"; mkdir -p "$WORK/memdisk"
cp "$WORK/esp.cfg" "$WORK/memdisk/esp.cfg"
tar -C "$WORK/memdisk" --mtime=@0 --owner=0 --group=0 --numeric-owner -cf "$WORK/memdisk.tar" esp.cfg
printf 'normal (memdisk)/esp.cfg\n' >"$WORK/early.cfg"
./grub-mkimage -d grub-core -O arm64-efi -p /EFI/retroforge -c "$WORK/early.cfg" -m "$WORK/memdisk.tar" \
  $MODULES memdisk tar -o "$OUT/grub-esp.efi"

# Boot font. Prefer the tree-built grub-mkfont (needs libfreetype-dev in the container); fall back
# to the distro grub-common one, which is the same GRUB 2.14.
#
# SIZE IS THE ONLY MENU-SCALE LEVER WE HAVE. gfxterm draws the menu in a fixed-size bitmap font at
# whatever resolution the firmware hands us, and we never set gfxmode -- GRUB's default is already
# `auto`, i.e. the panel's preferred (native) mode. So the menu's physical size is set here and
# nowhere else; adding `set gfxmode=auto` to grub.cfg would parse, ship and change nothing.
#
# Forcing a small gfxmode instead is NOT the alternative it looks like: these are Qualcomm ABL/GOP
# devices that generally expose only the native mode, so the request falls back to native silently
# -- and it would also change what gfxpayload=keep hands the kernel.
#
# 32px because the catalog spans 1.78x in linear density: most boards are 1080 wide, the Pocket
# S2/S2K are 1440x2560. At 16px the menu was unreadable there. Rotated 270 this gives roughly
# 60x33 cells on a 1080 board and 80x45 on an S2 -- comfortable at both ends. Revisit if a panel
# outside that range joins the catalog.
MKFONT="$BUILDDIR/grub-mkfont"
[ -x "$MKFONT" ] || MKFONT="$(command -v grub-mkfont)"
"$MKFONT" -s 32 /usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf \
  -o "$OUT/fonts/dejavu-mono.pf2"

file "$OUT/grub-esp.efi" "$OUT/fonts/dejavu-mono.pf2"
file "$OUT/grub-esp.efi" | grep -q "ARM64" || { echo "grub-esp.efi not ARM64" >&2; exit 1; }

# The board menu each slot carries on its boot partition. Generation is a separate script on
# purpose: it needs no toolchain, so tests/test-grub-fallback.sh produces and checks it on a bare
# host. One config for both slots; slot.env beside it on each boot partition names the kernel.
"$ROOT/boot/gen-grub-cfg.sh" "$BOARDS_TSV" "$OUT/grub.cfg"

echo "[grub] done -> $OUT"
ls -l "$OUT" "$OUT/fonts"
