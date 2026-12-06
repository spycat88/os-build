#!/usr/bin/env bash
# Runs INSIDE a stock x86_64 Arch container (build/xtc/builder.pin), started by build/xtc/build.sh.
# Lays down an x86_64 root from the SAME Valve snapshot the arm64 builder comes from (its x86_64 half:
# $SNAPSHOT/{core,extra}/os/x86_64) and writes it to stdout as a tar, which build.sh imports as the
# image the toolchain is compiled in.
#
# Why not compile in the Arch container directly: then the libraries bundled with the toolchain
# (glibc, libstdc++, gmp, mpfr, isl, and ccache's fmt/hiredis/blake3/xxhash) would be Arch's of some
# other date, and ccache, which comes from the snapshot, may not even load against them. From the
# snapshot's own x86_64 repos, everything is one consistent set, and gcc is built with the same
# gmp/mpfr/isl versions the aarch64 gcc was.
#
# The Arch image only lends its pacman. Valve publishes no signatures for the snapshot (its own
# pacman.conf says SigLevel = Optional), so none are checked here either; what is installed is what
# the snapshot's databases list, at the versions they list.
set -euo pipefail
: "${SNAPSHOT:?}"
log() { printf '[xtc] %s\n' "$*" >&2; }

cat > /tmp/snapshot.conf <<EOF
[options]
Architecture = x86_64
SigLevel = Never
DisableSandbox
[core]
Server = $SNAPSHOT/\$repo/os/\$arch
[extra]
Server = $SNAPSHOT/\$repo/os/\$arch
EOF
# DisableSandbox: pacman's download sandbox needs kernel features a container usually lacks.

R=/xroot
mkdir -p "$R/var/lib/pacman" "$R/var/cache/pacman/pkg" "$R/dev" "$R/proc" "$R/sys" "$R/tmp" "$R/etc"
log "installing the snapshot's x86_64 build environment"
# --noscriptlet: install scriptlets would run chrooted into a root with no /dev or /proc; nothing the
# toolchain build needs comes from one. The alpm hooks still run and may warn for the same reason.
pacman --config /tmp/snapshot.conf -r "$R" --cachedir "$R/var/cache/pacman/pkg" --noconfirm --noscriptlet \
  -Sy base-devel shadow git gmp mpfr libmpc libisl zstd zlib jansson patchelf python flex bison texinfo ccache >&2
rm -rf "$R/var/cache/pacman/pkg"/*
log "exporting the root"
tar -C "$R" --numeric-owner -cf - .
