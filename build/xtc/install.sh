#!/usr/bin/env bash
# Runs INSIDE an arm64 overlay build container (packages/build-overlay.sh), as root, after the build
# dependencies are installed and before makepkg. Swaps the builder's aarch64 gcc, binutils and ccache
# for the x86_64-hosted ones build/xtc/build.sh made, mounted at /opt/rf-xtc.
#
# Same versions, same configure options, same paths: only the machine code of the compiler changes,
# not the code it produces. Everything else in the build (bash, make, meson, python, cmake ...) stays
# the builder's own aarch64 programs under qemu. Compiling, assembling, linking, LTO and makepkg's
# strip are what moves to the host CPU, and they are most of an emulated build's time.
#
# Exit status: 0 swapped in and smoke-tested. Anything else: the builder is left exactly as it was
# (every replaced file is restored), so the caller carries on with the emulated toolchain.
set -uo pipefail

X=/opt/rf-xtc
BACKUP=/var/tmp/rf-xtc-native
log() { printf '[xtc] %s\n' "$*" >&2; }

[ -f "$X/versions" ] && [ -d "$X/overlay" ] || { log "no toolchain mounted at $X"; exit 2; }

# The toolchain must be the builder's own versions, or "same compiler, different CPU" stops being
# true. build.sh keys the toolchain on them, so a mismatch means a builder that moved under it.
want_gcc="$(sed -n 's/^gcc=//p' "$X/versions")"
want_bin="$(sed -n 's/^binutils=//p' "$X/versions")"
want_cc="$(sed -n 's/^ccache=//p' "$X/versions")"
have_gcc="$(pacman -Q gcc 2>/dev/null | cut -d' ' -f2)"
have_bin="$(pacman -Q binutils 2>/dev/null | cut -d' ' -f2)"
if [ "$have_gcc" != "$want_gcc" ] || [ "$have_bin" != "$want_bin" ]; then
  log "toolchain is gcc $want_gcc / binutils $want_bin, builder has gcc $have_gcc / binutils $have_bin"
  exit 3
fi
with_ccache=0
if [ -e /usr/bin/ccache ]; then
  have_cc="$(pacman -Q ccache 2>/dev/null | cut -d' ' -f2)"
  if [ "$have_cc" = "$want_cc" ]; then
    with_ccache=1
  else
    log "toolchain ccache is $want_cc, builder has $have_cc: keeping the builder's (emulated) ccache"
  fi
fi

# Can this machine run them at all (an x86_64 kernel)? Asked before anything is replaced.
"$X/overlay/usr/bin/gcc" -dumpversion >/dev/null 2>&1 \
  || { log "the x86_64 toolchain does not run here (not an x86_64 host?)"; exit 4; }

mapfile -t FILES < <(cd "$X/overlay" && find . -type f | sed 's#^\./##' | sort)
INSTALLED=()
restore() {
  local f
  for f in "${INSTALLED[@]}"; do
    if [ -e "$BACKUP/$f" ] || [ -L "$BACKUP/$f" ]; then
      cp -a --remove-destination "$BACKUP/$f" "/$f"
    else
      rm -f "/$f"
    fi
  done
}

rm -rf "$BACKUP"; mkdir -p "$BACKUP"
for f in "${FILES[@]}"; do
  [ "$f" = usr/bin/ccache ] && [ "$with_ccache" = 0 ] && continue
  if [ -e "/$f" ] || [ -L "/$f" ]; then
    mkdir -p "$BACKUP/$(dirname "$f")"
    cp -a "/$f" "$BACKUP/$f"
  fi
  mkdir -p "/$(dirname "$f")"
  # --remove-destination: several of the aarch64 names are hard links to one file (gcc and
  # aarch64-unknown-linux-gnu-gcc) or symlinks (bfd-plugins/liblto_plugin.so). Writing through them
  # would change the other names too, and a symlink could point anywhere.
  INSTALLED+=("$f")
  cp --remove-destination "$X/overlay/$f" "/$f"
done

# Smoke test: C and C++, compiled, assembled and linked (with LTO, through the plugin), and the
# result run under qemu. Any failure puts the aarch64 tools back.
t="$(mktemp -d)"
cat > "$t/a.c" <<'EOF'
#include <stdio.h>
int f(int x);
int main(void) { printf("%d\n", f(41)); return 0; }
EOF
printf 'extern "C" int f(int x) { return x + 1; }\n' > "$t/b.cc"
if ( cd "$t" && gcc -O2 -flto -c a.c && g++ -O2 -flto -c b.cc && gcc-ar rcs libb.a b.o \
       && g++ -O2 -flto=2 a.o libb.a -o t && [ "$(./t)" = 42 ] ) >"$t/log" 2>&1; then
  rm -rf "$t"
  log "x86_64 gcc $want_gcc, binutils $want_bin$([ "$with_ccache" = 1 ] && echo ", ccache $want_cc") in place"
  exit 0
fi
log "smoke test failed, putting the aarch64 toolchain back:"
sed 's/^/[xtc]   /' "$t/log" >&2
rm -rf "$t"
restore
exit 5
