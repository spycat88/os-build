#!/usr/bin/env bash
# Test for /usr/lib/retroforge/wait-no-game, and fstrim's and retroforge-insights' wait on it.
#
#   tests/test-wait-no-game.sh
#
# WHY THIS EXISTS. Each rule below fails as a stall in the middle of a game: fstrim (seconds of SD-card I/O) and
# the insights run wait while a game runs and start once it ends (no start timeout), at idle CPU and I/O
# priority; a game is a process named `reaper`, never gamescope's `gamescopereaper`. The check reads each
# process name with the shell's own read: a cat per process cost 1.9 s of CPU a look on the MANGMI Air X.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OV="$ROOT/rootfs/overlay"
WAIT="$OV/usr/lib/retroforge/wait-no-game"
FSTRIM="$OV/etc/systemd/system/fstrim.service.d/50-retroforge-after-games.conf"
INSIGHTS="$OV/usr/lib/systemd/system/retroforge-insights.service"
for f in "$WAIT" "$FSTRIM" "$INSIGHTS"; do
  [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done

PASS=0; FAIL=0; SKIP=0; CASE=""
ok()   { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }
skip() { SKIP=$((SKIP+1)); printf '  skip %s -- %s\n' "$CASE" "$1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# ================================================================================================
CASE="script"
[ -x "$WAIT" ] && ok "wait-no-game is executable" || bad "wait-no-game is not executable"
sh -n "$WAIT" && ok "wait-no-game parses as sh" || bad "wait-no-game: sh syntax"
! grep -v '^#' "$WAIT" | grep -qE '(\$\(|`)cat ' && grep -q 'read -r c 2>/dev/null <"$comm" || continue' "$WAIT" \
  && ok "process names read with the shell's own read, no process started per name" || bad "wait-no-game forks per process"

# ================================================================================================
CASE="wait-no-game"
P="$T/proc"
mkproc() { mkdir -p "$P/$1"; printf '%s\n' "$2" >"$P/$1/comm"; }
mkproc 1 systemd; mkproc 40 gamescopereaper; mkproc 41 opengamepad-ui.
out="$(RETROFORGE_PROC="$P" RETROFORGE_WAIT_POLL=0.1 timeout 5 sh "$WAIT")"; rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && ok "no game (gamescope's own gamescopereaper is none): returns at once, says nothing" \
  || bad "no game: rc $rc, said: $out"
mkproc 77 reaper
( sleep 0.6; rm -rf "$P/77" ) &
out="$(RETROFORGE_PROC="$P" RETROFORGE_WAIT_POLL=0.1 timeout 5 sh "$WAIT")"; rc=$?
wait
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q 'a game is running; waiting until it ends' \
  && printf '%s\n' "$out" | grep -q 'no game running any more' && [ "$(printf '%s\n' "$out" | wc -l)" -eq 2 ] \
  && ok "a reaper: waits (said once, not every look) until it is gone, then returns" || bad "a reaper: rc $rc, said: $out"
mkproc 78 reaper
RETROFORGE_PROC="$P" RETROFORGE_WAIT_POLL=0.1 timeout 1 sh "$WAIT" >/dev/null; rc=$?
[ "$rc" = 124 ] && ok "a game that does not end: still waiting after 1 s" || bad "a game that does not end: returned $rc"
rm -rf "$P/78"

CASE="what waits"
grep -qx 'ExecStartPre=/usr/lib/retroforge/wait-no-game' "$FSTRIM" && grep -qx 'TimeoutStartSec=infinity' "$FSTRIM" \
  && grep -qx 'CPUSchedulingPolicy=idle' "$FSTRIM" && grep -qx 'IOSchedulingClass=idle' "$FSTRIM" && grep -qx '\[Service\]' "$FSTRIM" \
  && ok "fstrim: waits for no game, no start timeout, idle CPU and I/O" || bad "fstrim drop-in: $(cat "$FSTRIM")"
pre="$(grep -n '^ExecStartPre=/usr/lib/retroforge/wait-no-game$' "$INSIGHTS" | cut -d: -f1)"
cond="$(grep -n '^ExecCondition=' "$INSIGHTS" | cut -d: -f1)"
run="$(grep -n '^ExecStart=' "$INSIGHTS" | cut -d: -f1)"
[ -n "$pre" ] && [ -n "$cond" ] && [ -n "$run" ] && [ "$cond" -lt "$pre" ] && [ "$pre" -lt "$run" ] \
  && grep -qx 'TimeoutStartSec=infinity' "$INSIGHTS" \
  && ok "retroforge-insights: switched off it does not wait; on, it waits for no game before it runs" \
  || bad "retroforge-insights: ExecCondition $cond, wait $pre, ExecStart $run"

printf '%s: %d passed, %d failed, %d skipped\n' "${0##*/}" "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
