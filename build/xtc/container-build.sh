#!/usr/bin/env bash
# Runs INSIDE the x86_64 build image build/xtc/build.sh made from the snapshot's x86_64 repos
# (build/xtc/bootstrap.sh). Builds x86_64-hosted gcc + binutils targeting aarch64, of the SAME
# versions, sources, patches and configure options as the arm64 builder's own, takes the image's
# ccache (the snapshot's x86_64 build of the builder's version), and lays them out for
# build/xtc/install.sh:
#
#   /out/overlay/<path>   x86_64 executables at the exact paths their aarch64 twins have in the
#                         builder (usr/bin/gcc, usr/lib/gcc/aarch64-unknown-linux-gnu/16/cc1, ...)
#   /out/rt/              the x86_64 runtime they load: ld-linux-x86-64.so.2, libc, libstdc++, gmp ...
#   /out/versions         what they were built from, checked against the builder before use
#
# Every executable uses /opt/rf-xtc/rt/ld-linux-x86-64.so.2 as its interpreter and /opt/rf-xtc/rt as
# its library path, which is where build-overlay.sh mounts /out. That makes them self-contained: they
# run on any x86_64 kernel, inside an arm64 root, without touching its libraries.
#
# Environment (all set by build.sh):
#   TARGET      the builder's gcc -dumpmachine, e.g. aarch64-unknown-linux-gnu
#   GCC_CONF    the builder gcc's "Configured with:" options (gcc -v), configure path removed
#   VERSIONS    the text written to /out/versions
#   JOBS        parallel compile jobs
#   HOST_UID / HOST_GID   who /out is handed back to
# Mounts: /dl (the source packages and the builder root, ro), /out (empty, rw).
set -euo pipefail

: "${TARGET:?}" "${GCC_CONF:?}" "${VERSIONS:?}" "${JOBS:?}" "${HOST_UID:?}" "${HOST_GID:?}"
RT_DIR=/opt/rf-xtc/rt
OUT=/out

log() { printf '[xtc] %s\n' "$*" >&2; }
trap 'chown -R "$HOST_UID:$HOST_GID" "$OUT" 2>/dev/null || true' EXIT

# The arm64 builder's root, as gcc's build sysroot: glibc's headers decide several of gcc's
# configure answers (SSP, IFUNC, the glibc version), and they have to be the builder's.
log "unpacking the arm64 builder root as the build sysroot"
mkdir -p /sysroot
tar -xf /dl/sysroot.tar -C /sysroot --numeric-owner --exclude=./dev --exclude=./proc --exclude=./sys

# --- sources: the snapshot's own source packages, prepared by their own PKGBUILDs ------------------
# A source package holds the PKGBUILD, its local patches and a bare clone of the upstream git
# repository, so `makepkg -o` (download + extract + prepare(), no build) checks out the pinned commit
# and applies Valve's/Arch's patches exactly as the aarch64 build did, with no network. Nothing
# here re-types a patch list, so a snapshot bump brings its own.
useradd -m builder 2>/dev/null || true
mkdir -p /build
for src in /dl/binutils-*.src.tar.gz /dl/gcc-*.src.tar.gz; do
  tar -xzf "$src" -C /build
done
chown -R builder /build
for p in binutils gcc; do
  log "preparing $p sources (makepkg -o)"
  ( cd "/build/$p" && setpriv --reuid=builder --regid=builder --init-groups \
      env HOME=/home/builder USER=builder GIT_COMMITTER_NAME=rf GIT_COMMITTER_EMAIL=rf@localhost \
      GIT_AUTHOR_NAME=rf GIT_AUTHOR_EMAIL=rf@localhost \
      makepkg -odA --holdver --skipinteg --skippgpcheck --noconfirm --noprogressbar )
done
BSRC=/build/binutils/src/binutils-gdb
GSRC=/build/gcc/src/gcc
[ -x "$BSRC/configure" ] || { log "binutils source tree not found at $BSRC"; exit 1; }
[ -x "$GSRC/configure" ] || { log "gcc source tree not found at $GSRC"; exit 1; }

XHOST=x86_64-pc-linux-gnu
# How the toolchain itself is compiled: optimised, no debug info (cc1plus with -g is hundreds of MB,
# and every build container copies it). Not the flags of anything it compiles.
#
# And LINKED to run from /opt/rf-xtc: the bundled dynamic loader as the interpreter, the bundled
# libraries as the search path. Set at link time rather than with patchelf afterwards, because
# patchelf growing the dynamic section of a non-PIE executable (gcc's driver, cc1) leaves it
# crashing at start (tried: patchelf 0.17 and 0.18). DT_RPATH, not RUNPATH: it also covers the
# libraries' own dependencies (libmpc -> libmpfr -> libgmp), which RUNPATH does not.
# The loader link makes /opt/rf-xtc/rt/ld-linux-x86-64.so.2 exist HERE too, so the generator
# programs gcc builds and runs during its own build start.
export CFLAGS=-O2 CXXFLAGS=-O2
export LDFLAGS="-Wl,--disable-new-dtags,-rpath,$RT_DIR -Wl,--dynamic-linker=$RT_DIR/ld-linux-x86-64.so.2"
mkdir -p "$RT_DIR"
ln -sf /usr/lib/ld-linux-x86-64.so.2 "$RT_DIR/ld-linux-x86-64.so.2"

# --- binutils ------------------------------------------------------------------------------------
# The PKGBUILD's own configure options (they are not recorded in any binary), minus three that only
# change how binutils itself is built or what it links: --enable-pgo-build (a profile-guided build of
# binutils, slower to make and not different in output), --with-debuginfod (objdump/readelf fetching
# debug info over the network) and --enable-shared (one less set of private libraries to bundle).
# tooldir=/usr as the PKGBUILD's make: the unprefixed tools land in usr/bin and the linker scripts in
# usr/lib/ldscripts, where the aarch64 build has them.
mapfile -t BCONF < <(sed -n '/^build()/,/^}/p' /build/binutils/PKGBUILD \
  | grep -oE -- '--[a-zA-Z0-9-]+(=[^[:space:]\\]+)?' \
  | grep -vE -- '^--(enable-pgo-build|with-debuginfod|enable-shared|disable-shared|prefix|host|build|target|with-sysroot)(=|$)')
log "binutils options: ${BCONF[*]}"
mkdir -p /build/binutils-x && cd /build/binutils-x
"$BSRC/configure" --build=$XHOST --host=$XHOST --target="$TARGET" --prefix=/usr \
  --with-sysroot=/ --disable-shared --without-debuginfod "${BCONF[@]}"
make -O -j"$JOBS" tooldir=/usr
make DESTDIR=/build/binutils-dest tooldir=/usr install

# gcc's configure looks for the target's assembler and linker as <target>-as/-ld on PATH. A
# directory of ONLY the prefixed names: the unprefixed ones are aarch64 tools and would be picked up
# by the host compiler building gcc itself.
mkdir -p /build/xbin
for f in /build/binutils-dest/usr/bin/"$TARGET"-*; do ln -sf "$f" /build/xbin/; done
export PATH="/build/xbin:$PATH"

# --- gcc -----------------------------------------------------------------------------------------
# The builder gcc's own configure options, with the language list cut to what a cross compile of our
# packages uses (C, C++ and LTO; gfortran/gdc/gccgo stay emulated if a package ever wants them),
# bootstrap off (meaningless for a cross compiler), and:
#   --with-sysroot=/               the arm64 container's root IS the target system
#   --with-native-system-header-dir=/usr/include
# and, after configure, gcc/Makefile's C++ header directory set to the native compiler's spelling,
# $(libsubdir)/../../../../include/c++/<major>. A cross gcc otherwise looks in
# <prefix>/<target>/include/c++, and --with-gxx-include-dir cannot say it: with --with-sysroot=/ it
# strips the leading slash and the path comes out RELATIVE (usr/include/c++/16, found only from /).
# Same directory spelt the same way is what keeps preprocessed text, debug info and ccache keys
# identical to the aarch64 gcc's (checked: byte-identical objects and binaries, LTO included).
# Only the compiler proper is built (all-gcc + the LTO plugin + c++tools). The target libraries
# (libgcc, libstdc++, crt*.o) are the builder's own, found at the same paths the aarch64 gcc uses.
read -r -a GCONF_ALL <<<"$GCC_CONF"
GCONF=()
for o in "${GCONF_ALL[@]}"; do
  case "$o" in
    --enable-languages=*|--enable-bootstrap|--disable-bootstrap|--with-build-config=*) ;;
    --host=*|--build=*|--target=*|--with-sysroot=*|--with-build-sysroot=*) ;;
    --with-native-system-header-dir=*|--with-gxx-include-dir=*) ;;
    *) GCONF+=("$o") ;;
  esac
done
major="$(cut -d. -f1 "$GSRC/gcc/BASE-VER")"
log "gcc options: ${GCONF[*]}"
mkdir -p /build/gcc-x && cd /build/gcc-x
"$GSRC/configure" --build=$XHOST --host=$XHOST --target="$TARGET" "${GCONF[@]}" \
  --enable-languages=c,c++,lto --disable-bootstrap \
  --with-sysroot=/ --with-build-sysroot=/sysroot --with-native-system-header-dir=/usr/include
make configure-gcc
sed -i -e 's#^gcc_gxx_include_dir = .*#gcc_gxx_include_dir = $(libsubdir)/$(libsubdir_to_prefix)include/c++/$(version)#' \
       -e 's#^gcc_gxx_include_dir_add_sysroot = .*#gcc_gxx_include_dir_add_sysroot = 0#' gcc/Makefile
grep -qx 'gcc_gxx_include_dir_add_sysroot = 0' gcc/Makefile || { log "could not set gcc's C++ header directory"; exit 1; }
make -O -j"$JOBS" all-gcc all-lto-plugin all-c++tools
make DESTDIR=/build/gcc-dest install-gcc install-lto-plugin install-c++tools

# --- lay out /out/overlay --------------------------------------------------------------------------
log "assembling the overlay"
rm -rf "${OUT:?}/overlay" "$OUT/rt"
mkdir -p "$OUT/overlay/usr/bin" "$OUT/overlay/usr/lib/bfd-plugins" "$OUT/rt"
put() { install -D -m0755 "$1" "$OUT/overlay/$2"; }

# binutils: every program the aarch64 package has, under both its plain name (the tooldir copies)
# and the <target>- name (what a cross gcc-ar/collect2 looks for on PATH).
for t in addr2line ar as c++filt dwp elfedit gprof ld ld.bfd ld.gold nm objcopy objdump ranlib \
         readelf size strings strip; do
  [ -f "/build/binutils-dest/usr/bin/$TARGET-$t" ] || { log "binutils did not build $t, skipping it"; continue; }
  put "/build/binutils-dest/usr/bin/$TARGET-$t" "usr/bin/$t"
  put "/build/binutils-dest/usr/bin/$TARGET-$t" "usr/bin/$TARGET-$t"
done
for p in /build/binutils-dest/usr/lib/bfd-plugins/*.so; do
  [ -f "$p" ] && put "$p" "usr/lib/bfd-plugins/${p##*/}"
done

# gcc: the drivers under every name the aarch64 package installs them as, and the programs under
# libexec (usr/lib/gcc/<target>/<major>/).
G=/build/gcc-dest/usr/bin
for n in gcc "$TARGET-gcc" "$TARGET-gcc-$major"; do put "$G/$TARGET-gcc" "usr/bin/$n"; done
for n in g++ c++ "$TARGET-g++" "$TARGET-c++"; do put "$G/$TARGET-g++" "usr/bin/$n"; done
put "$G/$TARGET-cpp" usr/bin/cpp
for t in ar nm ranlib; do
  put "$G/$TARGET-gcc-$t" "usr/bin/gcc-$t"
  put "$G/$TARGET-gcc-$t" "usr/bin/$TARGET-gcc-$t"
done
LX="usr/lib/gcc/$TARGET/$major"
for t in cc1 cc1plus collect2 lto1 lto-wrapper g++-mapper-server liblto_plugin.so; do
  [ -f "/build/gcc-dest/$LX/$t" ] || { log "gcc did not install $LX/$t"; exit 1; }
  put "/build/gcc-dest/$LX/$t" "$LX/$t"
done

put /usr/bin/ccache usr/bin/ccache

# --- bundle the runtime ----------------------------------------------------------------------------
# ccache is the one program not linked here: the package's binary gets the same interpreter and
# search path with patchelf, which is safe on it (a PIE executable; see LDFLAGS above for gcc's).
patchelf --set-interpreter "$RT_DIR/ld-linux-x86-64.so.2" --force-rpath --set-rpath "$RT_DIR" \
  "$OUT/overlay/usr/bin/ccache"

# Every shared library any of them loads, from this container, plus the dynamic loader itself.
log "bundling the x86_64 runtime"
mapfile -t ELVES < <(find "$OUT/overlay" -type f)
for e in "${ELVES[@]}"; do
  ldd "$e" 2>/dev/null | awk '/=> \//{print $3}'
done | sort -u | while read -r lib; do
  cp -L "$lib" "$OUT/rt/${lib##*/}"
done
rm -f "$RT_DIR/ld-linux-x86-64.so.2"
cp -L /usr/lib/ld-linux-x86-64.so.2 "$OUT/rt/ld-linux-x86-64.so.2"
# fakeroot. makepkg runs package() and its strip under fakeroot, which LD_PRELOADs libfakeroot.so
# into every program. The builder's is aarch64, so the x86_64 strip, ld and friends could not load
# it ("ERROR: ld.so: object 'libfakeroot.so' from LD_PRELOAD cannot be preloaded") and ran outside
# fakeroot, where an owner a PKGBUILD set can be lost. The snapshot's x86_64 build of the same
# fakeroot sits here, found first through the programs' DT_RPATH, and talks to the builder's faked
# (LP64 on both sides, so the messages have one layout). Checked: no errors, and an owner chowned
# under fakeroot survives the x86_64 strip.
cp -L /usr/lib/libfakeroot/libfakeroot.so "$OUT/rt/libfakeroot.so"

# Every executable must ask for the bundled loader; anything else would not start in the arm64 root.
for e in "${ELVES[@]}"; do
  interp="$(patchelf --print-interpreter "$e" 2>/dev/null || true)"
  case "${e##*/}" in *.so) continue ;; esac
  [ "$interp" = "$RT_DIR/ld-linux-x86-64.so.2" ] || { log "${e#"$OUT"/overlay/} has interpreter '$interp'"; exit 1; }
done
# And run, from where build-overlay.sh mounts them.
mkdir -p /opt/rf-xtc && rmdir "$RT_DIR" 2>/dev/null || true
ln -sfn "$OUT/rt" "$RT_DIR"
"$OUT/overlay/usr/bin/gcc" --version | head -1 >&2
"$OUT/overlay/usr/bin/ld" --version | head -1 >&2
"$OUT/overlay/usr/bin/ccache" --version | head -1 >&2

printf '%s\n' "$VERSIONS" > "$OUT/versions"
chmod -R a+rX "$OUT"
du -sh "$OUT/overlay" "$OUT/rt" >&2
log "done"
