#!/usr/bin/env bash
# Offline check for the Sunshine game-stream host service.
#
#   tests/test-sunshine.sh
#
# WHY THIS EXISTS. Sunshine listens on the LAN, injects input and holds a capability, and hosting is
# the user's choice: the Play Together page (OGUI plugin) starts it and stops it. Two ways to break that are silent. A
# preset, an [Install] section or a .wants link added later would start it on every boot, and it
# would look like a feature. And `sunshine --creds` exits 0 even when it could not write the file,
# in which case Sunshine serves a page where anyone who can reach it picks the password.
#
# So this asserts that nothing enables the unit, and drives the REAL credentials helper against a
# stub sunshine, including one that fails the way the real one does.
#
# Runs on the host with no root and no device.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVL="$ROOT/rootfs/overlay"
UNIT="$OVL/usr/lib/systemd/system/retroforge-sunshine.service"
CONF="$OVL/etc/retroforge/sunshine.conf"
APPS="$OVL/usr/share/retroforge/sunshine-apps.json"
CREDS="$OVL/usr/lib/retroforge/sunshine-creds"

PASS=0; FAIL=0
ok()    { printf '  ok   %s\n' "$1"; PASS=$((PASS + 1)); }
bad()   { printf '  FAIL %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { [[ $2 == "$3" ]] && ok "$1" || bad "$1 (want '$3', got '$2')"; }
unitkey() { sed -n "s/^$1=//p" "$UNIT"; }
confkey() { sed -nE "s/^$1 *= *//p" "$CONF"; }

for f in "$UNIT" "$CONF" "$APPS" "$CREDS"; do
    [[ -f $f ]] || { echo "missing: $f" >&2; exit 1; }
done
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "1. never started at boot"
check "the unit has no [Install] section" "$(grep -c '^\[Install\]' "$UNIT")" 0
# Preset patterns are globs, so match them the way systemd does rather than grepping for the name.
enabling=""
while read -r verb pattern _; do
    [[ $verb == enable ]] || continue
    for u in retroforge-sunshine.service app-dev.lizardbyte.app.Sunshine.service sunshine.service; do
        # shellcheck disable=SC2053  # the pattern is meant to glob
        [[ $u == $pattern ]] && enabling+="$pattern "
    done
done < <(cat "$OVL"/usr/lib/systemd/*-preset/*.preset)
check "no preset pattern enables a sunshine unit" "$enabling" ""
check "no .wants/.requires link or alias points at a sunshine unit" \
    "$(find "$OVL" -type l \( -iname '*sunshine*' -o -lname '*[Ss]unshine*' \) | wc -l)" 0
check "no other overlay unit pulls it in" \
    "$(grep -rlE '^(Wants|Requires|BindsTo|Upholds|OnSuccess|OnFailure|Also)=.*sunshine' "$OVL"/usr/lib/systemd "$OVL"/etc/systemd | wc -l)" 0

echo "2. privileges"
check "runs as player" "$(unitkey User)" player
check "ambient capability is CAP_SYS_ADMIN alone" "$(unitkey AmbientCapabilities)" CAP_SYS_ADMIN
check "bounding set is CAP_SYS_ADMIN alone" "$(unitkey CapabilityBoundingSet)" CAP_SYS_ADMIN
check "no new privileges" "$(unitkey NoNewPrivileges)" yes
# What CAP_SYS_ADMIN would open to whoever gets code to run in here, none of which capture or encoding uses.
check "no namespaces" "$(unitkey RestrictNamespaces)" yes
for call in bpf perf_event_open fanotify_init unshare setns @mount @keyring @swap; do
    check "$call is refused" "$(unitkey SystemCallFilter | grep -cE "^~(.* )?$call( |\$)")" 1
done
check "refused with an error, not by killing the host" "$(unitkey SystemCallErrorNumber)" EPERM
# Refusing capset too would take down the capture thread, which raises its own capability.
check "the filter is a list of what is refused" "$(grep -c '^SystemCallFilter=[^~]' "$UNIT")" 0
check "Sunshine may still change its own capabilities" "$(unitkey SystemCallFilter | grep -cE '@privileged|capset')" 0
check "and nothing runs as root but the guest pads' device" \
    "$(grep -E '^Exec[A-Za-z]*=[-:!@]*\+' "$UNIT" | sed -E 's/^Exec[A-Za-z]*=[-:!@]*\+//' | sort | tr '\n' '|')" \
    "/usr/bin/setfacl -m u:player:rw /dev/uhid|/usr/bin/setfacl -x u:player /dev/uhid|"
# The package opens /dev/uhid to the whole session at every boot; only a host needs it, for its guests' pads.
UHID="$OVL/usr/lib/udev/rules.d/71-retroforge-uhid.rules"
check "after the package's rule, and before the one that acts on uaccess" "$(printf '%s\n' 60-sunshine.rules "$(basename "$UHID")" 73-seat-late.rules | sort -c 2>&1)" ""
check "uhid is closed while nobody hosts" "$(grep -E '^[^#]' "$UHID" 2>/dev/null)" 'KERNEL=="uhid", GROUP="root", MODE="0600", TAG-="uaccess"'
check "opened before Sunshine starts, and the start fails if it cannot be" "$(unitkey ExecStartPre | head -1)" "+/usr/bin/setfacl -m u:player:rw /dev/uhid"
check "closed again however Sunshine ends" "$(unitkey ExecStopPost | grep -c '^-+/usr/bin/setfacl -x u:player /dev/uhid$')" 1
# No file capability on the binary either: rootfs/guard-rootfs.sh checks the built tree for that.
check "the VA driver is named" "$(grep -c '^Environment=.*LIBVA_DRIVER_NAME=qcom' "$UNIT")" 1
check "pulse is reachable" "$(grep -c '^Environment=.*XDG_RUNTIME_DIR=/run/user/1000' "$UNIT")" 1
check "state files are private" "$(unitkey UMask)" 0077
check "runtime directory is private" "$(unitkey RuntimeDirectoryMode)" 0700
check "a crash keeps its log across the restart" "$(unitkey RuntimeDirectoryPreserve)" restart

echo "3. what it exposes"
check "web UI answers the device only" "$(confkey origin_web_ui_allowed)" pc
check "a guest cannot type on the host" "$(confkey keyboard)" disabled
check "a guest cannot move the host's pointer" "$(confkey mouse)" disabled
# The controller is the point of hosting a co-op game, so it stays at Sunshine's default, on.
check "a guest's controller is left on" "$(confkey controller)" ""
# Guests stay Xbox Series pads (045e:0b13, the pad the emulators' guest seeds name), even from a client
# whose pad is a DualSense (a RetroForge guest's own pad since 2026-12-17): auto would follow it.
check "every guest's pad is an Xbox Series pad" "$(confkey gamepad)" xseries
check "a client cannot mute the host" "$(confkey keep_host_audio)" enabled
# The option is ours: without the patch Sunshine only logs an unknown key, and the host goes silent.
check "the patch that reads that option is in the package" \
    "$(grep -lE '^\+.*"keep_host_audio"' "$ROOT"/packages/sunshine/patches/*.patch | wc -l)" 1
check "the pin applies that patch" \
    "$(grep -c "^patches:.*$(basename "$(grep -lE '^\+.*"keep_host_audio"' "$ROOT"/packages/sunshine/patches/*.patch)")" "$ROOT/packages/sunshine/source.pin")" 1
# Upstream, a stream belongs to whoever was verified last on ANY connection, so a guest could be streaming under
# another guest's name, where Disconnect misses them.
client_patch="$(grep -lE '^\+.*launch_session->client_cert = client\.cert' "$ROOT"/packages/sunshine/patches/*.patch)"
check "a stream belongs to the guest whose connection asked for it" "$(grep -c . <<<"$client_patch")" 1
check "launch and resume both" "$(grep -cE '^\+.*make_launch_session\(host_audio, args, client_of\(request\)\)' "$client_patch")" 2
check "the pin applies that patch before the one for Quit, which needs it" \
    "$(grep -oE '000[45]-nvhttp-[a-z]+' "$ROOT/packages/sunshine/source.pin" | tr '\n' ' ')" "0004-nvhttp-take 0005-nvhttp-a "
# Upstream, any guest's Quit ends every guest's stream.
quit_patch="$(grep -lE '^\+.*terminate_sessions_by_cert\(client_of\(request\)\.cert\)' "$ROOT"/packages/sunshine/patches/*.patch)"
check "a guest's quit ends that guest's stream first" "$(grep -c . <<<"$quit_patch")" 1
check "and everything only when no stream is left" "$(grep -cE '^\+.*session_count\(\) > 0' "$quit_patch")" 1
check "the pin applies that patch too" "$(grep -c "^patches:.*$(basename "$quit_patch")" "$ROOT/packages/sunshine/source.pin")" 1
# keyboard/mouse = disabled only drop a client's events upstream: the virtual keyboard, the absolute
# mouse (a js node that index-numbering emulators count as a pad), the touchscreen and the pen tablet
# are still plugged in. Ours are not created when the option that feeds them is off.
devices_patch="$(grep -lE '^\+.*if \(!config::input\.mouse\)' "$ROOT"/packages/sunshine/patches/*virtualhid*.patch 2>/dev/null)"
check "a disabled mouse leaves no virtual mouse, touchscreen or pen tablet" "$(grep -cE '^\+.*if \(!config::input\.mouse\)' "$devices_patch")" 2
check "a disabled keyboard leaves no virtual keyboard" "$(grep -cE '^\+.*if \(!config::input\.keyboard\)' "$devices_patch")" 1
check "the pin applies that patch" "$(grep -c "^patches:.*$(basename "${devices_patch:-none}")" "$ROOT/packages/sunshine/source.pin")" 1
# Godot's joypad driver reads a guest's pad too, so its buttons woke the host's screensaver and kept the
# host lit. Both activity watchers skip Sunshine's 045e:0b13 pad (Godot's get_joy_info: decimal strings).
guest_ids='"vendor_id", "") == "1118" and info.get("product_id", "") == "2835"'
check "the host's PowerSaver ignores a guest's gamepad (OGUI 0037)" \
    "$(grep -cF -- "+	return info.get($guest_ids" "$ROOT"/packages/opengamepadui/patches/0037-*.patch)" 1
check "the host's screensaver ignores a guest's gamepad" \
    "$(grep -cF -- "return info.get($guest_ids" "$ROOT/apps/ogui-retroforge-plugin/plugin/screensaver.gd")" 1
check "every patch in the folder is in the pin" \
    "$(for p in "$ROOT"/packages/sunshine/patches/*.patch; do grep -qE "^patches:.*$(basename "$p")( |$)" "$ROOT/packages/sunshine/source.pin" || basename "$p"; done)" ""
check "log level leaves request headers out" "$(confkey min_log_level)" info
check "credentials live in the runtime directory" \
    "$(confkey credentials_file)" "/run/$(unitkey RuntimeDirectory)/credentials.json"
check "pairings stay in the default state file, on /home" "$(confkey file_state)" ""
check "the app list is ours" "$(confkey file_apps)" /usr/share/retroforge/sunshine-apps.json
check "the app list offers the whole session and runs no command" \
    "$(python3 -c 'import json,sys; print([sorted(a) for a in json.load(open(sys.argv[1]))["apps"]], [a["name"] for a in json.load(open(sys.argv[1]))["apps"]])' "$APPS")" \
    "[['image-path', 'name']] ['Desktop']"

echo "4. the unit, the config and the helper agree"
check "the unit starts Sunshine through the name helper" "$(unitkey ExecStart)" "/usr/lib/retroforge/sunshine-start"
check "credentials are made before the port opens" "$(unitkey ExecStartPre | tail -1)" /usr/lib/retroforge/sunshine-creds
[[ -x $CREDS ]] && ok "the helper is executable" || bad "the helper is not executable"

echo "4b. the host's name"
START="$OVL/usr/lib/retroforge/sunshine-start"
[[ -x $START ]] && ok "the helper is executable" || bad "the helper is missing or not executable"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@"\n' >"$TMP/echo-args"; chmod +x "$TMP/echo-args"
named() {  # named <model bytes> [conf line]: what Sunshine is started with
    printf "$1" >"$TMP/model"; printf '%s\n' "${2:-}" >"$TMP/conf"
    env SUNSHINE="$TMP/echo-args" MODEL="$TMP/model" CONF="$TMP/conf" bash "$START" 2>&1 | tr '\n' '|'
}
check "Sunshine is named after the device" "$(named 'KONKR Pocket FIT\0')" "$TMP/conf|sunshine_name=KONKR Pocket FIT|"
check "a name set in the config wins" "$(named 'KONKR Pocket FIT\0' 'sunshine_name = Couch')" "$TMP/conf|"
check "a commented-out name is no name" "$(named 'X\0' '# sunshine_name = Couch')" "$TMP/conf|sunshine_name=X|"
check "no model, no name: Sunshine keeps its own" "$(named '\0')" "$TMP/conf|"
check "a model cannot bring another option or a comment" "$(named 'A\nencoder = x # y\0')" "$TMP/conf|sunshine_name=A encoder x y|"
check "it replaces itself with Sunshine, which must be the main process" "$(grep -cE '^ *exec ' "$START")" 2

echo "5. the credentials helper"
mkdir -p "$TMP/bin"
# Stub sunshine: records its arguments and, unless told to fail, writes the file the way the real
# one does. Failing still exits 0, like the real one.
cat >"$TMP/bin/sunshine" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
echo "stub log: $*"
[[ ${STUB_FAIL:-} ]] && exit 0
printf '{"username":"%s","salt":"s","password":"h"}\n' "$3" >"$RUNTIME_DIRECTORY/credentials.json"
STUB
chmod +x "$TMP/bin/sunshine"
run() {  # run [VAR=value...]: one start in a fresh runtime directory
    rm -rf "$TMP/run"; mkdir -p "$TMP/run"
    env STUB_ARGS="$TMP/args" RUNTIME_DIRECTORY="$TMP/run" SUNSHINE="$TMP/bin/sunshine" "$@" \
        bash "$CREDS" >"$TMP/out" 2>&1
}
run; check "succeeds" "$?" 0
check "passes our config first" "$(sed -n 1p "$TMP/args")" /etc/retroforge/sunshine.conf
check "then --creds" "$(sed -n 2p "$TMP/args")" --creds
PW=$(sed -n 4p "$TMP/args")
check "the saved password is the one set" "$(cat "$TMP/run/webui-password")" "$PW"
check "the password file is 0600" "$(stat -c %a "$TMP/run/webui-password")" 600
[[ ${#PW} -ge 32 && $PW =~ ^[A-Za-z0-9]+$ ]] && ok "32+ shell-safe characters" || bad "weak password: length ${#PW}"
check "the password is not printed" "$(grep -cF -- "$PW" "$TMP/out")" 0
run; check "a new password every start" "$([[ $(sed -n 4p "$TMP/args") != "$PW" ]] && echo new)" new
run STUB_FAIL=1; rc=$?
check "refuses to start when the credentials were not written" "$([[ $rc -ne 0 ]] && echo refused)" refused
env -u RUNTIME_DIRECTORY SUNSHINE="$TMP/bin/sunshine" STUB_ARGS="$TMP/args" bash "$CREDS" >/dev/null 2>&1; rc=$?
check "refuses to start without a runtime directory" "$([[ $rc -ne 0 ]] && echo refused)" refused

echo "6. who may switch hosting on"
# The Play Together page runs as player and starts and stops the unit through systemctl; polkit's
# default for manage-units would ask for a password. Only start and stop, only this unit, only the
# active local wheel session (not an ssh login).
RULE="$OVL/usr/share/polkit-1/rules.d/50-retroforge-sunshine.rules"
if ! command -v node >/dev/null; then
  echo "  skip  no node to evaluate ${RULE#"$ROOT"/}"
else
  verdicts="$(node - "$RULE" <<'JS'
const fs = require("fs");
let rule;
global.polkit = { Result: { YES: "yes", NO: "no" }, addRule: f => { rule = f; } };
eval(fs.readFileSync(process.argv[2], "utf8"));
const ask = (id, unit, verb, active = true, wheel = true, local = true) =>
  rule({ id, lookup: k => ({ unit, verb })[k] }, { active, local, isInGroup: g => g === "wheel" && wheel }) || "pass";
const M = "org.freedesktop.systemd1.manage-units", U = "retroforge-sunshine.service";
console.log([
  ask(M, U, "start"), ask(M, U, "stop"), ask(M, U, "restart"), ask(M, "sshd.service", "start"),
  ask(M, U, "start", false), ask(M, U, "start", true, false), ask(M, U, "start", true, true, false),
  ask("org.freedesktop.systemd1.manage-unit-files", U, "enable"),
].join(" "));
JS
)"
  check "polkit grants start/stop of the host to the active local wheel session, nothing else" \
      "$verdicts" "yes yes pass pass pass pass pass pass"
fi

# A guest's pad stays raw: InputPlumber ignores Sunshine's pads (FIT 2026-11-30: claimed, grab EBUSY,
# left hidden). By name only, and sorted before upstream's 65-generic_gamepad.yaml (first match wins).
IGN="$ROOT/rootfs/overlay/etc/inputplumber/devices.d/10-retroforge-sunshine-ignore.yaml"
if [[ ! -f $IGN ]]; then
  bad "missing: ${IGN#"$ROOT"/}"
else
  ign_ok=1
  grep -qx '    ignore: true' "$IGN" || ign_ok=0
  grep -qx '      name: "Sunshine (libvirtualhid)\*"' "$IGN" || ign_ok=0
  grep -qE '^\s*(vendor_id|product_id):' "$IGN" && ign_ok=0
  [[ $(basename "$IGN") < 65-generic_gamepad.yaml ]] || ign_ok=0
  [[ $ign_ok == 1 ]] && ok "InputPlumber ignores Sunshine's pads by name, before the generic gamepad config" \
    || bad "10-retroforge-sunshine-ignore.yaml: not an ignore by Sunshine's name sorted before 65-"
fi

printf '\n%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
