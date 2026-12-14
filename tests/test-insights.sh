#!/usr/bin/env bash
# Offline check for the device report: the REAL client (rootfs/overlay/usr/bin/retroforge-insights)
# against the REAL server (insights-server/, PHP's built-in web server) on localhost, over a fabricated sysfs.
#
#   tests/test-insights.sh
#
# Asserts: the device ID is scrypt(serial, salt) as documented, and the server stores only its
# HMAC with id_secret (never the device's own ID) and refuses reports without a secret; the ID is derived once per
# board and kept in a 0600 file holding no more than 4 bits of the serial, and derived again when the model, SoC or
# serial changes; it is off with no setting at all (nothing asked yet), only INSIGHTS=on (first boot's page or the
# Settings toggle) lets it run, and nothing else switches it either way; a first report inserts
# and a second updates (report_count, first_seen kept, last_seen moved, version history row per build);
# a dead server costs exactly ATTEMPTS tries and exit 1; the server refuses malformed IDs and never
# stores an IP; the stats page needs its password and then shows the device. Runs on the host with no
# root and no device; needs php-cli with pdo_sqlite (skipped without it).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIENT="$ROOT/rootfs/overlay/usr/bin/retroforge-insights"
SERVER="$ROOT/insights-server"
command -v php >/dev/null && php -m | grep -qi pdo_sqlite || { echo "test-insights: SKIP (php-cli with pdo_sqlite not installed)"; exit 0; }
TMP=$(mktemp -d)
export PYTHONPYCACHEPREFIX="$TMP/pycache"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); }
fail() { FAIL=$((FAIL+1)); echo "FAIL: $1" >&2; }
check() { if eval "$2"; then ok; else fail "$1"; fi; }

# --- fake device -------------------------------------------------------------------------------
F=$TMP/dev
mkdir -p "$F/soc0" "$F/block/sda" "$F/home" "$F/etc"
printf '1234567890\n' >"$F/soc0/serial_number"
echo SM8550 >"$F/soc0/machine"
printf 'AYN Odin 2\0' >"$F/model"
printf 'NAME="RetroForge"\nVERSION_ID=1.2.0\nVERSION="1.2.0 (abc123)"\nBUILD_ID=20261126T000000Z\nVARIANT_ID=unified\n' >"$F/os-release"
printf 'RETROFORGE_MODE=release\nRETROFORGE_GIT=abc123\n' >"$F/retroforge-release"
echo 'root=PARTUUID=x rauc.slot=B quiet' >"$F/cmdline"
printf 'MemTotal:       16000000 kB\n' >"$F/meminfo"
echo '42.5 40.0' >"$F/uptime"
mkdir -p "$F/block/sda/sda5"; touch "$F/block/sda/sda5/partition"; echo 500000000 >"$F/block/sda/size"
ln -s "$F/block/sda/sda5" "$F/block/sda5"
mkdir -p "$F/dev"; touch "$F/dev/sda5"; echo "root=$F/dev/sda5" >"$F/boot"
printf '#!/bin/sh\necho RETROFORGE_DEVICE_ID=ayn-odin-2\necho RETROFORGE_SOC_CLASS=SM8550\n' >"$F/device-env"; chmod +x "$F/device-env"

PORT=$((20000 + RANDOM % 20000))
export RETROFORGE_INSIGHTS_SERIAL=$F/soc0/serial_number RETROFORGE_INSIGHTS_SOCINFO=$F/soc0 \
  RETROFORGE_INSIGHTS_DT_MODEL=$F/model RETROFORGE_INSIGHTS_OS_RELEASE=$F/os-release \
  RETROFORGE_INSIGHTS_RF_RELEASE=$F/retroforge-release RETROFORGE_INSIGHTS_CMDLINE=$F/cmdline \
  RETROFORGE_INSIGHTS_MEMINFO=$F/meminfo RETROFORGE_INSIGHTS_UPTIME=$F/uptime \
  RETROFORGE_INSIGHTS_BOOTINFO=$F/boot RETROFORGE_INSIGHTS_SYSBLOCK=$F/block \
  RETROFORGE_INSIGHTS_DEVICE_ENV=$F/device-env \
  RETROFORGE_INSIGHTS_USER_CONFIG=$F/home/insights.conf RETROFORGE_OTA_CONFIG=$F/etc/ota.conf \
  RETROFORGE_OTA_USER_CONFIG=$F/home/ota.conf RETROFORGE_INSIGHTS_STATE=$F/state.json \
  RETROFORGE_INSIGHTS_ID_CACHE=$F/insights-id.json RETROFORGE_INSIGHTS_BOOT_ID=$F/boot_id \
  RETROFORGE_INSIGHTS_SHELL_SETTINGS=$F/home/settings.cfg \
  RETROFORGE_INSIGHTS_URL=http://127.0.0.1:$PORT/ RETROFORGE_INSIGHTS_INTERVAL=1

newboot() { python3 -c 'import uuid; print(uuid.uuid4())' >"$F/boot_id"; }   # the next boot
newboot

# --- payload -----------------------------------------------------------------------------------
want_id=$(python3 -c 'import hashlib; print(hashlib.scrypt(b"1234567890", salt=b"retroforge-insights-device-id-v1", n=1<<16, r=8, p=1, maxmem=1<<27, dklen=10).hex())')
SECRET=0123456789abcdef0123456789abcdef
stored_id=$(php -r 'echo substr(hash_hmac("sha256", $argv[1], $argv[2]), 0, 32);' "$want_id" "$SECRET")
show=$(python3 "$CLIENT" show)
get() { python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1]))' "$1" <<<"$show"; }
check "device_id is salted scrypt"     '[[ $(get device_id) == "$want_id" ]]'
check "device_id is not plain md5"     '[[ $(get device_id) != $(md5sum "$F/soc0/serial_number" | cut -c1-20) ]]'
printf '1234567890' >"$F/soc0/serial_number"; rm -f "$F/insights-id.json"   # derived, not the kept one
check "trailing newline ignored"       '[[ $(python3 "$CLIENT" show | python3 -c "import json,sys; print(json.load(sys.stdin)[\"device_id\"])") == "$want_id" ]]'
printf '1234567890\n' >"$F/soc0/serial_number"
check "soc from socinfo"               '[[ $(get soc) == SM8550 ]]'
check "model from devicetree"          '[[ $(get device_model) == "AYN Odin 2" ]]'
# socinfo names an id it does not know after the devicetree model: that is not a SoC.
echo "AYN Odin 2" >"$F/soc0/machine"; echo 999 >"$F/soc0/soc_id"
check "soc: machine = model -> profile class" '[[ $(python3 "$CLIENT" show | python3 -c "import json,sys; print(json.load(sys.stdin)[\"soc\"])") == SM8550 ]]'
echo SM8550 >"$F/soc0/machine"; rm -f "$F/soc0/soc_id"; python3 "$CLIENT" show >/dev/null
check "install target ufs"             '[[ $(get install_target) == ufs ]]'
check "storage size"                   '[[ $(get storage_gb) == 256 ]]'
check "boot slot"                      '[[ $(get boot_slot) == B ]]'
check "default channel stable"         '[[ $(get ota_channel) == stable ]]'
check "ram"                            '[[ $(get ram_mb) == 15625 ]]'

# --- the device ID is derived once per board ---------------------------------------------------
C=$F/insights-id.json
id_now() { python3 "$CLIENT" show | python3 -c 'import json,sys; print(json.load(sys.stdin)["device_id"])'; }
check "ID kept after the first derivation" '[[ -f $C ]]'
check "ID file is root's alone (0600)" '[[ $(stat -c %a "$C") == 600 ]]'
check "ID file holds the ID"           'grep -q "$want_id" "$C"'
h() { printf 1234567890 | "$1" | cut -c1-16; }
check "ID file holds no serial, nor a full hash of it" '! grep -q -e 1234567890 -e "$(h sha256sum)" -e "$(h md5sum)" -e "$(h sha1sum)" "$C"'
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["id"]="ab"*10; json.dump(d,open(sys.argv[1],"w"))' "$C"
check "kept ID is used, not derived again" '[[ $(id_now) == abababababababababab ]]'
printf 'AYN Odin 3\0' >"$F/model"
check "another model: derived again"   '[[ $(id_now) == "$want_id" ]]'
printf 'AYN Odin 2\0' >"$F/model"; id_now >/dev/null
echo SM8650 >"$F/soc0/machine"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["id"]="ab"*10; json.dump(d,open(sys.argv[1],"w"))' "$C"
check "another SoC: derived again"     '[[ $(id_now) == "$want_id" ]]'
echo SM8550 >"$F/soc0/machine"; id_now >/dev/null
# A serial whose 4-bit check differs, on the same model and SoC: a card moved to a twin board.
other=$(python3 -c '
import hashlib
c = lambda s: hashlib.sha256(b"retroforge-insights-id-cache-v1" + s).digest()[0] >> 4
n = 1234567891
while c(str(n).encode()) == c(b"1234567890"): n += 1
print(n)')
want_other=$(python3 -c 'import hashlib,sys; print(hashlib.scrypt(sys.argv[1].encode(), salt=b"retroforge-insights-device-id-v1", n=1<<16, r=8, p=1, maxmem=1<<27, dklen=10).hex())' "$other")
printf '%s\n' "$other" >"$F/soc0/serial_number"
check "another serial: derived again"  '[[ $(id_now) == "$want_other" ]]'
printf '1234567890\n' >"$F/soc0/serial_number"
echo 'not json' >"$C"
check "a broken ID file: derived again" '[[ $(id_now) == "$want_id" ]]'
check "  ... and written back"         'grep -q "$want_id" "$C"'

# --- on unless turned off; no answer waits for first boot to finish ---------------------------
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "no answer, first boot not finished: off (condition fails)" '[[ $rc == 1 ]]'
out=$(python3 "$CLIENT" run 2>&1); rc=$?
check "no answer, first boot not finished: exits 0" '[[ $rc == 0 ]]'
check "no answer, first boot not finished: no attempt" '! grep -q attempt <<<"$out"'
# OGUI's settings.cfg (Godot ConfigFile) as first boot leaves it, with first_boot under [general].
printf '[general]\n\nlocale="en"\nfirst_boot=true\n' >"$F/home/settings.cfg"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "no answer, first_boot=true: off" '[[ $rc == 1 ]]'
printf '[network]\n\nfirst_boot=false\n' >"$F/home/settings.cfg"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "no answer, first_boot=false in another section: off" '[[ $rc == 1 ]]'
printf '[general]\n\nlocale="en"\nfirst_boot=false\n\n[display]\n\nscale=1.1\n' >"$F/home/settings.cfg"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "no answer, first boot finished: on (condition passes)" '[[ $rc == 0 ]]'
echo INSIGHTS=off >"$F/home/insights.conf"   # what first boot's "Don't send" and the Settings toggle write for off
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "turned off: condition fails"    '[[ $rc == 1 ]]'
out=$(python3 "$CLIENT" run 2>&1); rc=$?
check "turned off: exits 0"            '[[ $rc == 0 ]]'
check "turned off: no attempt"         '! grep -q attempt <<<"$out"'
echo INSIGHTS=bogus >"$F/home/insights.conf"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "any other value: off"           '[[ $rc == 1 ]]'
echo INSIGHTS= >"$F/home/insights.conf"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "empty value = no answer: on once first boot finished" '[[ $rc == 0 ]]'
rm "$F/home/settings.cfg"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "empty value, first boot not finished: off" '[[ $rc == 1 ]]'
# What first boot's Finished page writes with its toggle on (OGUI 0088, finished_menu.gd), comment line included.
printf '# First boot > Finished, changed in Settings > Developer. INSIGHTS=off stops the report.\nINSIGHTS=on\n' >"$F/home/insights.conf"
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "turned on at first boot: condition passes" '[[ $rc == 0 ]]'
echo INSIGHTS=on >"$F/home/insights.conf"    # ... and the Settings toggle; on for the rest
python3 "$CLIENT" enabled 2>/dev/null; rc=$?
check "turned on: condition passes"    '[[ $rc == 0 ]]'

# --- the Settings row ------------------------------------------------------------------------
ROW=$(sed -n 's/^\t_toggle.description = "\(.*\)"$/\1/p' "$ROOT/apps/ogui-retroforge-plugin/plugin/insights_setting.gd")
check "the Settings row points at the public stats" 'grep -qF "https://insights.retroforge.org" <<<"$ROW"'

# --- dead server: 3 tries then exit 1 ----------------------------------------------------------
out=$(python3 "$CLIENT" run 2>&1); rc=$?
check "dead server exits 1"            '[[ $rc == 1 ]]'
check "dead server tried 3 times"      '[[ $(grep -c "failed" <<<"$out") == 3 ]]'

# --- live server -------------------------------------------------------------------------------
DB=$TMP/www/data/insights.db
cp -a "$SERVER" "$TMP/www"
cat >"$TMP/www/config.php" <<PHPEOF
<?php return ['db' => '$DB', 'geoip_db' => '', 'trust_proxy' => false, 'stats_password' => 's3cret', 'stats_public' => false, 'id_secret' => '$SECRET'];
PHPEOF
php -d opcache.enable=0 -S 127.0.0.1:$PORT -t "$TMP/www" >"$TMP/server.log" 2>&1 &
SPID=$!; trap 'kill $SPID 2>/dev/null; rm -rf "$TMP"' EXIT
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/report.php" >/dev/null && break; sleep 0.1; done

python3 "$CLIENT" run 2>"$TMP/c1"; rc=$?
check "first report exits 0"           '[[ $rc == 0 ]]'
check "first report is created"        'grep -q "HTTP 201" "$TMP/c1"'
q() { python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()[0])' "$DB" "$1"; }
first=$(q "select first_seen from devices")
python3 "$CLIENT" run 2>"$TMP/c1b"; rc=$?
check "same boot again: nothing sent"  '[[ $(q "select report_count from devices") == 1 ]] && grep -q "already reported this boot" "$TMP/c1b"'
check "same boot again: exits 0"       '[[ $rc == 0 ]]'
sleep 1.1
sed -i 's/VERSION_ID=1.2.0/VERSION_ID=1.3.0/; s/BUILD_ID=.*/BUILD_ID=20261201T000000Z/' "$F/os-release"
newboot; python3 "$CLIENT" run 2>"$TMP/c2"
check "second report is an update"     'grep -q "HTTP 200" "$TMP/c2"'
check "one device row"                 '[[ $(q "select count(*) from devices") == 1 ]]'
check "report_count 2"                 '[[ $(q "select report_count from devices") == 2 ]]'
check "first_seen kept"                '[[ $(q "select first_seen from devices") == "$first" ]]'
check "last_seen moved"                '[[ $(q "select last_seen > first_seen from devices") == 1 ]]'
check "version updated"                '[[ $(q "select os_version_id from devices") == 1.3.0 ]]'
check "first version kept"             '[[ $(q "select first_version_id from devices") == 1.2.0 ]]'
check "two builds in history"          '[[ $(q "select count(*) from device_builds") == 2 ]]'
check "no IP in database"              '! strings "$DB" | grep -q 127.0.0.1'

# --- the player's answer is the only switch ---------------------------------------------------
n() { q "select report_count from devices"; }
before=$(n)
rm "$F/home/insights.conf"; newboot; python3 "$CLIENT" run 2>/dev/null; rc=$?
check "never answered, first boot not finished: nothing sent" '[[ $(n) == $before ]]'
printf '[general]\nfirst_boot=false\n' >"$F/home/settings.cfg"
python3 "$CLIENT" run 2>/dev/null; rc=$?
check "never answered, first boot finished: sent" '[[ $(n) == $((before+1)) ]]'
before=$(n); newboot
RETROFORGE_INSIGHTS=off python3 "$CLIENT" run 2>/dev/null
check "never answered: env cannot switch off" '[[ $(n) == $((before+1)) ]]'
before=$(n); newboot
echo INSIGHTS=off >"$F/home/insights.conf"; python3 "$CLIENT" run 2>/dev/null; rc=$?
check "toggle off: nothing sent"       '[[ $(n) == $before ]]'
check "toggle off: exits 0"            '[[ $rc == 0 ]]'
RETROFORGE_INSIGHTS=on python3 "$CLIENT" run 2>/dev/null
check "toggle off: env cannot force on" '[[ $(n) == $before ]]'
echo INSIGHTS=on >"$F/home/insights.conf"
newboot; RETROFORGE_INSIGHTS=off python3 "$CLIENT" run 2>/dev/null
check "toggle on: env cannot switch off" '[[ $(n) == $((before+1)) ]]'
newboot; echo 'root=x retroforge.insights=0' >"$F/cmdline"; python3 "$CLIENT" run 2>/dev/null
check "toggle on: cmdline cannot switch off" '[[ $(n) == $((before+2)) ]]'
echo 'root=x' >"$F/cmdline"
check "no enable/disable command"      '! python3 "$CLIENT" disable 2>/dev/null'

# --- server validation -------------------------------------------------------------------------
post() { curl -s -o /dev/null -w '%{http_code}' -A retroforge-insights/1 -H 'Content-Type: application/json' -d "$1" "http://127.0.0.1:$PORT/"; }
check "bad id refused"                 '[[ $(post "{\"schema\":1,\"device_id\":\"ZZ\"}") == 400 ]]'
check "unknown schema refused"         '[[ $(post "{\"schema\":9,\"device_id\":\"0123456789abcdef0123\"}") == 400 ]]'
check "GET refused"                    '[[ $(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:$PORT/report.php) == 405 ]]'
check "report.php still answers"       '[[ $(curl -s -o /dev/null -w "%{http_code}" -d "{\"schema\":1,\"device_id\":\"ffffffffffffffffffff\"}" http://127.0.0.1:$PORT/report.php) == 201 ]]'
# An older client's SoC that is the board's model: the profile's class, or nothing new stored.
post '{"schema":1,"device_id":"abababababababababab","soc":"Anbernic RG 47G1","device_model":"Anbernic RG 47G1","device_profile":"anbernic-rg47g1"}' >/dev/null
check "server: soc = model -> profile class" '[[ $(q "select soc from devices where device_model = '"'Anbernic RG 47G1'"'") == SM4450 ]]'
post '{"schema":1,"device_id":"cdcdcdcdcdcdcdcdcdcd","soc":"SM8550","device_model":"Some Board","device_profile":"some-board"}' >/dev/null
post '{"schema":1,"device_id":"cdcdcdcdcdcdcdcdcdcd","soc":"Some Board","device_model":"Some Board","device_profile":"some-board"}' >/dev/null
check "server: soc = model, unknown profile -> kept" '[[ $(q "select soc from devices where device_model = '"'Some Board'"'") == SM8550 ]]'
python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("update devices set soc = device_model where device_profile = ?", ("anbernic-rg47g1",)); c.commit()' "$DB"
post '{"schema":1,"device_id":"efefefefefefefefefef"}' >/dev/null   # any request applies schema.sql
check "schema: stored soc = model fixed" '[[ $(q "select soc from devices where device_model = '"'Anbernic RG 47G1'"'") == SM4450 ]]'
before=$(n)
curl -s -o /dev/null -d "{\"schema\":1,\"device_id\":\"$want_id\"}" "http://127.0.0.1:$PORT/"
check "root: other user agent stores nothing" '[[ $(n) == $before ]]'
post "{\"schema\":1,\"device_id\":\"eeeeeeeeeeeeeeeeeeee\",\"storage_gb\":238,\"ram_mb\":11447}" >/dev/null
S=http://127.0.0.1:$PORT/; J=$TMP/cookies
check "stats asks for the password"    'curl -fs "$S" | grep -q "type=\"password\""'
check "stats: no data without it"      '! curl -fs "$S" | grep -q "AYN Odin 2"'
check "stats: wrong password refused"  'curl -fs -d password=nope "$S" | grep -q "Wrong password"'
curl -fs -c "$J" -b "$J" -d password=s3cret "$S" -o /dev/null
page=$(curl -fs -c "$J" -b "$J" "${S}?days=7")
check "stats: signed in shows model"   'grep -q "AYN Odin 2" <<<"$page"'
check "stats: shows the stored device" 'grep -q "$stored_id" <<<"$page"'
n_stored=$(q "select count(*) from devices where device_id = '$stored_id'")
check "stored ID is the keyed one"     '[[ $n_stored == 1 ]]'
check "device's own ID never stored"   '! strings "$DB" | grep -q "$want_id"'
sed -i "s/'id_secret' => '$SECRET'/'id_secret' => ''/" "$TMP/www/config.php"
check "no id_secret: reports refused"  '[[ $(post "{\"schema\":1,\"device_id\":\"$want_id\"}") == 503 ]]'
check "stats: memory shown as sold (15625 MB -> 16 GB)" 'grep -q ">16 GB<" <<<"$page" && ! grep -q ">15 GB<" <<<"$page"'
check "stats: disk shown as sold (238 -> 256 GB)" 'grep -q ">256 GB<" <<<"$page" && ! grep -q ">238 GB<" <<<"$page"'
check "stats: memory 11447 MB -> 12 GB"  'grep -q ">12 GB<" <<<"$page" && ! grep -q ">11 GB<" <<<"$page"'
check "stats: active-per-day chart"    'grep -q "<rect" <<<"$page"'
check "stats: no PHP warnings"         '! grep -qiE "warning|notice|deprecated|fatal" <<<"$page"'

echo "test-insights: $PASS passed, $FAIL failed"
[[ $FAIL == 0 ]]
