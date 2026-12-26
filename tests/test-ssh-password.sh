#!/usr/bin/env bash
# Offline test for /usr/lib/retroforge/ssh-password, the root half of Settings > General > Remote
# access > SSH password, and the pieces around it.
#
#   tests/test-ssh-password.sh
#
# Runs on the host with no root and no device: chpasswd is a fake that edits a scratch shadow file
# (hashing without -e, verbatim with -e), through the helper's RETROFORGE_* seams.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVL="$ROOT/rootfs/overlay"
HELPER="$OVL/usr/lib/retroforge/ssh-password"
UNIT="$OVL/usr/lib/systemd/system/retroforge-ssh-password.service"
POLICY="$OVL/usr/share/polkit-1/actions/org.retroforge.policykit.ssh-password.policy"
SSHD_CONF="$OVL/etc/ssh/sshd_config.d/50-retroforge.conf"

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/chpasswd" <<'EOF'
#!/bin/bash
# Fake chpasswd: user:password lines on stdin; -e takes the field as given.
set -eu
encrypted=0
[ "${1:-}" = "-e" ] && encrypted=1
echo "chpasswd $*" >>"$FAKE_DIR/calls"
while IFS= read -r line; do
  user="${line%%:*}"; pass="${line#*:}"
  if [ "$encrypted" = 0 ]; then
    pass="\$y\$fake\$$(printf '%s' "$pass" | sha256sum | cut -c1-16)"
  fi
  grep -q "^$user:" "$FAKE_DIR/shadow" || exit 1
  awk -F: -v OFS=: -v u="$user" -v p="$pass" '$1 == u { $2 = p } { print }' "$FAKE_DIR/shadow" >"$FAKE_DIR/shadow.new"
  mv "$FAKE_DIR/shadow.new" "$FAKE_DIR/shadow"
done
EOF
chmod +x "$TMP/chpasswd"

reset() {
  rm -rf "$TMP/state" "$TMP/calls"
  printf 'root:*:20000::::::\nplayer:!:20000:0:99999:7:::\nnobody:!*:20000::::::\n' >"$TMP/shadow"
}
run() {  # <stdin> <args...>
  local input="$1"; shift
  OUT="$(printf '%s' "$input" | FAKE_DIR="$TMP" \
    RETROFORGE_SSH_PASSWORD_STATE="$TMP/state/ssh-password" RETROFORGE_SHADOW="$TMP/shadow" \
    RETROFORGE_CHPASSWD="$TMP/chpasswd" bash "$HELPER" "$@" 2>&1)"
  RC=$?
}
field() { awk -F: -v u="$1" '$1 == u { print $2 }' "$TMP/shadow"; }

CASE="set"
reset
run $'hunter22\n' set
[ "$RC" = 0 ] && ok "exit 0" || bad "exit $RC: $OUT"
hash="$(field player)"
case "$hash" in \$y\$fake\$*) ok "player has a hash" ;; *) bad "player's field is '$hash'" ;; esac
[ "$(field root)" = "$hash" ] && ok "root has the same hash" || bad "root's field is '$(field root)'"
[ "$(cat "$TMP/state/ssh-password" 2>/dev/null)" = "$hash" ] && ok "the hash is stored" || bad "state file wrong"
[ "$(stat -c %a "$TMP/state/ssh-password" 2>/dev/null)" = 600 ] && ok "the state file is 0600" || bad "state mode $(stat -c %a "$TMP/state/ssh-password")"
[ "$(field nobody)" = '!*' ] && ok "other accounts untouched" || bad "nobody changed"
grep -q hunter22 "$TMP/calls" && bad "the password reached chpasswd's argv" || ok "the password never goes on argv"

CASE="set-crlf-and-no-newline"
reset
run $'hunter22\r\n' set
crlf="$(field player)"
reset
run 'hunter22' set
[ "$RC" = 0 ] && [ "$(field player)" = "$crlf" ] && ok "a CR and a missing newline do not change the password" || bad "rc $RC, '$(field player)' vs '$crlf'"

CASE="set-refusals"
for input in "" $'short\n' $'tab\tpassword\n'; do
  reset
  run "$input" set
  [ "$RC" = 3 ] && [ "$(field player)" = '!' ] && [ "$(field root)" = '*' ] && [ ! -e "$TMP/state/ssh-password" ] \
    && ok "refused $(printf '%q' "$input") with 3, nothing changed" || bad "$(printf '%q' "$input"): rc $RC, player '$(field player)'"
done

CASE="clear"
reset
run $'hunter22\n' set
run '' clear
[ "$RC" = 0 ] && ok "exit 0" || bad "exit $RC: $OUT"
[ "$(field player)" = '!' ] && [ "$(field root)" = '!' ] && ok "both accounts locked" || bad "player '$(field player)' root '$(field root)'"
[ ! -e "$TMP/state/ssh-password" ] && ok "the stored hash is gone" || bad "state file left"

CASE="apply"
reset
run '' apply
[ "$RC" = 0 ] && [ ! -e "$TMP/calls" ] && ok "nothing set: a no-op" || bad "rc $RC, calls: $(cat "$TMP/calls" 2>/dev/null)"
run $'hunter22\n' set
hash="$(field player)"
reset  # a new slot: the image's own shadow
mkdir -p "$TMP/state" && printf '%s\n' "$hash" >"$TMP/state/ssh-password"
run '' apply
[ "$RC" = 0 ] && [ "$(field player)" = "$hash" ] && [ "$(field root)" = "$hash" ] \
  && ok "the stored hash goes back on both" || bad "rc $RC: $OUT"
rm -f "$TMP/calls"
run '' apply
[ "$RC" = 0 ] && [ ! -e "$TMP/calls" ] && ok "already applied: chpasswd not run" || bad "re-ran chpasswd"
reset; mkdir -p "$TMP/state" && printf 'not-a-hash:x\n' >"$TMP/state/ssh-password"
run '' apply
[ "$RC" = 1 ] && [ "$(field player)" = '!' ] && ok "a broken state file changes nothing" || bad "rc $RC, player '$(field player)'"

CASE="usage"
reset
run ""; [ "$RC" = 2 ] && ok "no argument: 2" || bad "rc $RC"
run '' bogus; [ "$RC" = 2 ] && ok "unknown verb: 2" || bad "rc $RC"

CASE="wiring"
[ -x "$HELPER" ] && ok "the helper is executable" || bad "$HELPER is not executable"
grep -q 'exec.path">/usr/lib/retroforge/ssh-password<' "$POLICY" && grep -q '<allow_any>no<' "$POLICY" \
  && grep -q '<allow_inactive>no<' "$POLICY" && ok "pkexec action: active local session only" || bad "policy"
grep -q '^ExecStart=/usr/lib/retroforge/ssh-password apply$' "$UNIT" && grep -q '^Before=sshd.service' "$UNIT" \
  && ok "the boot unit applies before sshd" || bad "unit"
[ "$(readlink "$OVL/etc/systemd/system/multi-user.target.wants/retroforge-ssh-password.service")" = /usr/lib/systemd/system/retroforge-ssh-password.service ] \
  && grep -q '^enable retroforge-ssh-password.service$' "$OVL/usr/lib/systemd/system-preset/60-retroforge-ssh-password.preset" \
  && ok "enabled by preset and link" || bad "not enabled"
grep -q '^PasswordAuthentication yes$' "$SSHD_CONF" && grep -q '^PermitRootLogin yes$' "$SSHD_CONF" \
  && ok "sshd takes the password for player and root" || bad "sshd drop-in"
grep -q 'upper/shadow"' "$OVL/usr/lib/retroforge/install/lib-slotwrite.sh" \
  && ok "seed_var drops the overlay's shadow" || bad "lib-slotwrite.sh keeps upper/shadow"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
