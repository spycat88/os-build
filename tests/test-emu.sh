#!/usr/bin/env bash
# Offline test for /usr/bin/retroforge-emu — the emulator manager the RetroForge plugin drives.
#
#   tests/test-emu.sh
#
# WHY THIS EXISTS. retroforge-emu puts executables from the internet into the player's home and makes
# them what every ROM card runs. Each rule below is what keeps a bad download from becoming the
# emulator, and none of it shows when the download simply works:
#
#   - the pinned release's asset must still be the one RetroForge tested: GitHub's digest and size must
#     equal the catalog's BEFORE anything is fetched (an upstream that re-uploads under the same tag
#     is refused, not installed);
#   - the downloaded bytes must hash to the catalog's sha256, or nothing changes on disk;
#   - every transfer is https only, redirects included (curl --proto/--proto-redir =https);
#   - `current` flips atomically, the previous AppImage stays (a bad update can be rolled back),
#     older ones go;
#   - stdout is a contract: install prints forward-only `N%` lines and list prints JSON, and nothing
#     else, or the plugin misreads it.
#
# HOW: the shipped rootfs/overlay/usr/bin/retroforge-emu runs with its environment seams (RETROFORGE_CURL,
# RETROFORGE_EMU_DIR, RETROFORGE_CATALOG) pointing into a sandbox; curl is a stub that serves a fake GitHub
# API answer and a fake AppImage, and logs every call. No network.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EMU="$ROOT/rootfs/overlay/usr/bin/retroforge-emu"
[ -f "$EMU" ] || { echo "no retroforge-emu: $EMU" >&2; exit 1; }

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

W="$(mktemp -d)" && [ -d "$W" ] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/srv"

# --- the fake upstream ----------------------------------------------------------------------------
# An AppImage is any bytes here; its sha256 and size go into the catalog and the API answer.
mkasset() {  # mkasset <tag> <content>
  printf '%s' "$2" > "$W/srv/$1.AppImage"
}
sha() { sha256sum "$1" | cut -d' ' -f1; }
size() { stat -c %s "$1"; }

# catalog <tag> [sha] [size]: one emulator, dummy, pinned to <tag>.
catalog() {
  local f="$W/srv/$1.AppImage"
  cat > "$W/catalog.json" <<EOF
{"schema": 1, "emulators": {"dummy": {
  "name": "Dummy", "author": "A. Dummy", "systems": ["psx"], "github": "example/dummy", "tag": "$1",
  "asset": "^Dummy-arm64\\\\.AppImage\$", "sha256": "${2:-$(sha "$f")}", "size": ${3:-$(size "$f")},
  "homepage": "https://example.org/", "licence": {"name": "MIT", "url": "https://example.org/LICENSE"}}}}
EOF
}

# api <tag> [digest-sha] [size] [url]: what api.github.com/repos/example/dummy/releases/tags/<tag> says.
api() {
  local f="$W/srv/$1.AppImage"
  cat > "$W/srv/api-$1.json" <<EOF
{"tag_name": "$1", "assets": [
  {"name": "Dummy-x86_64.AppImage", "size": 1, "digest": "sha256:00", "browser_download_url": "https://github.com/example/dummy/releases/download/$1/Dummy-x86_64.AppImage"},
  {"name": "Dummy-arm64.AppImage", "size": ${3:-$(size "$f")}, "digest": "sha256:${2:-$(sha "$f")}",
   "browser_download_url": "${4:-https://github.com/example/dummy/releases/download/$1/Dummy-arm64.AppImage}"}]}
EOF
}

# The curl stub: logs its argv; an API URL gets its JSON and, with -w, "\n<HTTP status>" after it
# and GitHub's x-ratelimit-remaining / -reset (404 when the file is missing; while $W/srv/ratelimit
# exists 403 with none remaining, reset in 10 min; while $W/srv/forbidden exists 403 with some left),
# as retroforge-emu reads them from -w; a download URL gets the asset of the tag in its path (or $W/srv/override
# when it exists, to serve wrong bytes). Exit 22 on anything else.
#   releases/tags/<tag>       -> $W/srv/api-<tag>.json
#   releases/latest           -> $W/srv/rel-latest.json
#   releases?per_page=30      -> $W/srv/rel-list.json
cat > "$W/bin/curl" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$W/curl.log"
out="" url="" wout=""
while [ \$# -gt 0 ]; do
  case \$1 in
    -o|--output) out=\$2; shift 2 ;;
    -w|--write-out) wout=\$2; shift 2 ;;
    https://*|http://*) url=\$1; shift ;;
    *) shift ;;
  esac
done
api() {  # api <file>: serve it with its status, as curl without --fail does
  local code=200 left=59 reset=\$((\$(date +%s) + 600))
  if [ -f "$W/srv/ratelimit" ]; then code=403 left=0; set -- /dev/null
  elif [ -f "$W/srv/forbidden" ]; then code=403; set -- /dev/null
  elif [ ! -f "\$1" ]; then code=404; set -- /dev/null; fi
  cat "\$1"
  [ -n "\$wout" ] && printf '\n%s %s %s' "\$code" "\$left" "\$reset"
  [ -n "\$wout" ] || [ "\$code" = 200 ] || exit 22
}
case \$url in
  https://api.github.com/repos/example/dummy/releases/tags/*) api "$W/srv/api-\${url##*/}.json" ;;
  https://api.github.com/repos/example/dummy/releases/latest) api "$W/srv/rel-latest.json" ;;
  "https://api.github.com/repos/example/dummy/releases?per_page=30") api "$W/srv/rel-list.json" ;;
  https://github.com/example/dummy/releases/download/*/Dummy-arm64.AppImage)
    tag=\${url%/*}; tag=\${tag##*/}
    src="$W/srv/\$tag.AppImage"; [ -f "$W/srv/override" ] && src="$W/srv/override"
    [ -f "\$src" ] || exit 22
    [ -f "$W/srv/fail-download" ] && exit 56
    cp "\$src" "\${out:?no -o}" ;;
  https://github.com/example/dummy/releases/download/nightly/Dummy-*-arm64.AppImage)
    src="$W/srv/nightly.AppImage"; [ -f "$W/srv/override" ] && src="$W/srv/override"
    [ -f "\$src" ] || exit 22
    cp "\$src" "\${out:?no -o}" ;;
  https://files.example/dummy/*/Dummy-aarch64.AppImage)
    tag=\${url%/*}; tag=\${tag##*/}
    src="$W/srv/\$tag.AppImage"; [ -f "$W/srv/override" ] && src="$W/srv/override"
    [ -f "\$src" ] || exit 22
    cp "\$src" "\${out:?no -o}" ;;
  https://ota.example/apps.json|https://other.example/apps.json)
    host=\${url#https://}; f="$W/srv/\${host%%/*}-apps.json"
    [ -f "\$f" ] || exit 22
    cat "\$f" ;;
  https://data.example/*)
    [ -f "$W/srv/fail-data" ] && exit 22
    cp "$W/srv/data" "\${out:?no -o}" ;;
  *) exit 22 ;;
esac
EOF
chmod +x "$W/bin/curl"

D="$W/emus"
run() {  # run <args...>: sets OUT, ERR, RC
  OUT="$(HOME="$W/home" RETROFORGE_CURL="$W/bin/curl" RETROFORGE_EMU_DIR="$D" RETROFORGE_CATALOG="$W/catalog.json" \
    RETROFORGE_EMU_DATA_DIR="$W/defs" RETROFORGE_RETIRED="$W/retired.json" RETROFORGE_MOUNTS="$W/mounts" PATH="$W/bin:$PATH" \
    RETROFORGE_OTA_URL="${OTA_URL-https://ota.example}" RETROFORGE_OTA_CONFIG="$W/ota.conf" \
    python3 "$EMU" "$@" 2>"$W/err")"
  RC=$?
  ERR="$(cat "$W/err")"
}
reset() { rm -rf "$D" "$W/home" "$W/curl.log" "$W/srv/rel-latest.json" "$W/srv/rel-list.json" "$W/srv/ratelimit" "$W/srv/forbidden" "$W/srv/override" "$W/srv/fail-download" "$W/srv/fail-data" "$W/srv/ota.example-apps.json" "$W/srv/other.example-apps.json" "$W/ota.conf"; mkdir -p "$D" "$W/home"; }
pct_only() {  # every stdout line is N% and they never go down, ending at 100
  awk 'BEGIN{last=-1} !/^[0-9]+%$/ {exit 1} {v=$0+0; if (v < last) exit 1; last=v} END{exit last != 100}' <<<"$OUT"
}

mkasset v1 "dummy build one"
mkasset v2 "dummy build two, longer"
mkasset v3 "dummy build three"

# =================================================================================================
CASE="bad invocations"
reset; catalog v1; api v1
run;                      [ "$RC" = 2 ] && ok "no command: exit 2" || bad "no command exited $RC"
run install;              [ "$RC" = 2 ] && ok "install with no emulator: exit 2" || bad "exited $RC"
run install nosuch;       [ "$RC" = 2 ] && ok "an emulator not in the catalog: exit 2" || bad "exited $RC"
run install ../dummy;     [ "$RC" = 2 ] && ok "a path as the emulator: exit 2" || bad "exited $RC"
run frobnicate dummy;     [ "$RC" = 2 ] && ok "an unknown command: exit 2" || bad "exited $RC"
[ ! -e "$W/curl.log" ] && ok "bad invocations never touch the network" || bad "curl ran for a bad invocation"

# =================================================================================================
CASE="tags"
# pkgforge-dev's AppImage repos (Dolphin) tag releases as <version>@<date>_<id>.
mkasset "2609@2026-10-01_1" "dummy pkgforge-style build"
reset; catalog "2609@2026-10-01_1"; api "2609@2026-10-01_1"
run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = "2609@2026-10-01_1.AppImage" ] \
  && ok "a tag with '@' installs as <tag>.AppImage" || bad "the '@' tag install exited $RC: $ERR"
reset; catalog "v1/../x" "$(sha "$W/srv/v1.AppImage")" "$(size "$W/srv/v1.AppImage")"
run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "a tag with '/' is refused before any download (exit 4)" \
  || bad "a '/' tag exited $RC (curl ran: $([ -e "$W/curl.log" ] && echo yes || echo no))"

# =================================================================================================
CASE="install"
reset; catalog v1; api v1
run install dummy
[ "$RC" = 0 ] && ok "exit 0" || bad "install exited $RC: $ERR"
[ "$(readlink "$D/dummy/current")" = v1.AppImage ] && ok "current -> v1.AppImage (relative link)" || bad "current is '$(readlink "$D/dummy/current")'"
cmp -s "$D/dummy/v1.AppImage" "$W/srv/v1.AppImage" && ok "the AppImage is the served bytes" || bad "installed file differs"
[ -x "$D/dummy/v1.AppImage" ] && ok "the AppImage is executable" || bad "not executable"
pct_only && ok "stdout is only forward N% lines ending at 100%" || bad "stdout was: $(tr '\n' '|' <<<"$OUT")"
[ -z "$(find "$D" -name '*.part')" ] && ok "no .part file left" || bad "a .part file was left"
grep -q 'api.github.com/repos/example/dummy/releases/tags/v1' "$W/curl.log" \
  && ok "looks the pinned tag up in the GitHub API" || bad "no API lookup of the pinned tag"
dl="$(grep 'Dummy-arm64.AppImage' "$W/curl.log")"
grep -q 'Dummy-x86_64' "$W/curl.log" && bad "fetched the asset the pattern does not match" || ok "fetches only the asset the pattern matches"
[[ $dl == *"--proto =https"* && $dl == *"--proto-redir =https"* ]] \
  && ok "the download is https only, redirects included" || bad "download curl lacks --proto/--proto-redir =https: $dl"
api_line="$(grep 'api.github.com' "$W/curl.log" | head -1)"
[[ $api_line == *"--proto =https"* ]] && ok "the API call is https only" || bad "API curl lacks --proto =https"
[[ $dl == *"--fail"* ]] && ok "curl --fail: an HTTP error is not saved as the AppImage" || bad "download curl lacks --fail"
[[ $api_line == *"--retry-all-errors"* && $dl == *"--retry-all-errors"* ]] \
  && ok "both calls retry every transient error (Wi-Fi drops: curl 55 on HW)" || bad "a curl call lacks --retry-all-errors"

CASE="install again (already current)"
rm -f "$W/curl.log"
run install dummy
[ "$RC" = 0 ] && [ "$OUT" = "100%" ] && ok "prints 100% and exits 0" || bad "rc=$RC out=$OUT"
[ ! -e "$W/curl.log" ] && ok "downloads nothing when the pinned tag is installed" || bad "re-downloaded an installed tag"

# =================================================================================================
CASE="refusals"
# Upstream re-uploaded under the same tag: the API's digest no longer matches the catalog.
reset; catalog v1; api v1 "$(sha "$W/srv/v2.AppImage")"
run install dummy
[ "$RC" = 4 ] && ok "API digest != catalog sha256: exit 4" || bad "exited $RC"
! grep -q 'Dummy-arm64.AppImage' "$W/curl.log" && ok "... and nothing is downloaded" || bad "downloaded despite the digest mismatch"
[ ! -e "$D/dummy/current" ] && ok "... and nothing is installed" || bad "installed despite the digest mismatch"
reset; catalog v1; api v1 "" 999
run install dummy
[ "$RC" = 4 ] && ok "API size != catalog size: exit 4" || bad "exited $RC"
# The served bytes are not the tested ones.
reset; catalog v1; api v1; cp "$W/srv/v3.AppImage" "$W/srv/override"
run install dummy
[ "$RC" = 4 ] && ok "downloaded bytes with the wrong sha256: exit 4" || bad "exited $RC"
[ ! -e "$D/dummy/current" ] && [ -z "$(find "$D" -type f)" ] && ok "... nothing installed, the .part is deleted" || bad "left: $(find "$D")"
# The API points the download somewhere that is not https.
reset; catalog v1; api v1 "" "" "http://github.com/example/dummy/releases/download/v1/Dummy-arm64.AppImage"
run install dummy
[ "$RC" = 4 ] && ok "an http:// download URL is refused: exit 4" || bad "exited $RC"
! grep -q 'http://' "$W/curl.log" && ok "... and never fetched" || bad "fetched an http URL"
# Network failures.
reset; catalog v1; rm -f "$W/srv/api-v1.json"
run install dummy
[ "$RC" = 3 ] && ok "the API lookup fails: exit 3" || bad "exited $RC"
reset; catalog v1; api v1; touch "$W/srv/fail-download"
run install dummy
[ "$RC" = 3 ] && ok "the download fails: exit 3" || bad "exited $RC"
[ -z "$(find "$D" -type f)" ] && ok "... and leaves no file" || bad "left: $(find "$D" -type f)"
grep -qv '^[0-9]*%$' <<<"$OUT" && bad "stdout carried an error message: $OUT" || ok "errors go to stderr, stdout stays parseable"

# =================================================================================================
CASE="update"
reset; catalog v1; api v1; run install dummy
catalog v2; api v2; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v2.AppImage ] && ok "a newer pin installs and current -> v2" || bad "rc=$RC current=$(readlink "$D/dummy/current")"
[ -f "$D/dummy/v1.AppImage" ] && ok "the previous AppImage (v1) is kept for a rollback" || bad "v1 was deleted"
catalog v3; api v3; run install dummy
[ "$(readlink "$D/dummy/current")" = v3.AppImage ] && [ -f "$D/dummy/v2.AppImage" ] && [ ! -e "$D/dummy/v1.AppImage" ] \
  && ok "a third version keeps only current (v3) and previous (v2)" || bad "left: $(ls "$D/dummy" | tr '\n' ' ')"
# A failed update leaves the working install alone.
catalog v1; api v1; cp "$W/srv/v2.AppImage" "$W/srv/override"
run install dummy
[ "$RC" = 4 ] && [ "$(readlink "$D/dummy/current")" = v3.AppImage ] && ok "a failed update keeps current on the working version" || bad "rc=$RC current=$(readlink "$D/dummy/current")"

# =================================================================================================
CASE="data files"
# RPCS3 fetches its per-game config database only from its Qt game list, never with --no-gui:
# the catalog's "data" files are fetched after an install or update instead (HW 2026-10-07).
with_data() {  # with_data <json list>: add "data" to the catalog's dummy entry
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["dummy"]["data"]=json.loads(sys.argv[2]); json.dump(c, open(sys.argv[1], "w"))' \
    "$W/catalog.json" "$1"
}
DB='[{"url": "https://data.example/db", "to": ".config/dummy/db.dat"}]'
printf 'database one' > "$W/srv/data"
reset; catalog v1; api v1; with_data "$DB"
run install dummy
[ "$RC" = 0 ] && [ "$(cat "$W/home/.config/dummy/db.dat" 2>/dev/null)" = "database one" ] \
  && ok "an install fetches the catalog's data file into the player's home" || bad "data fetch: rc=$RC $ERR"
pct_only && ok "stdout stays N% lines only" || bad "stdout: $OUT"
grep "data.example/db" "$W/curl.log" | grep -q -- "--proto =https" && ok "data downloads are https only too" || bad "data curl args: $(grep data.example "$W/curl.log")"
[ -z "$(find "$W/home" -name '*.retroforge-part')" ] && ok "no partial file left" || bad "a .retroforge-part was left"
: > "$W/curl.log"; printf 'database two' > "$W/srv/data"
run install dummy
[ "$RC" = 0 ] && ! grep -q data.example "$W/curl.log" && [ "$(cat "$W/home/.config/dummy/db.dat")" = "database one" ] \
  && ok "not fetched again while the pin is already current" || bad "refetched on a no-op install"
catalog v2; api v2; with_data "$DB"; touch "$W/srv/fail-data"
run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = "v2.AppImage" ] && [ "$(cat "$W/home/.config/dummy/db.dat")" = "database one" ] \
  && grep -q "could not fetch ~/.config/dummy/db.dat" <<<"$ERR" \
  && ok "a failed data fetch keeps the previous file, warns, and the update still succeeds" || bad "failed data fetch: rc=$RC $ERR"
rm -f "$W/srv/fail-data"; catalog v3; api v3; with_data "$DB"
run install dummy
[ "$RC" = 0 ] && [ "$(cat "$W/home/.config/dummy/db.dat")" = "database two" ] && ok "an update refreshes it" || bad "update did not refresh: $ERR"
reset; catalog v1; api v1
with_data '[{"url": "http://data.example/db", "to": "a"}, {"url": "https://data.example/db", "to": "../escape"}, {"url": "https://data.example/db", "to": "/abs"}]'
run install dummy
[ "$RC" = 0 ] && [ "$(grep -c "skipping a bad data entry" <<<"$ERR")" = 3 ] && ! grep -q data.example "$W/curl.log" && [ ! -e "$W/escape" ] \
  && ok "plain http, '..' and absolute targets are skipped (never fetched), the install succeeds" || bad "bad entries: rc=$RC $ERR"

# RetroArch's menu icons and fonts: chosen parts of a zip, into a folder, once.
ASSETS='[{"url": "https://data.example/assets.zip", "to": ".config/dummy/assets", "unzip": ["ozone", "COPYING"], "size": 1000}]'
mkzip() {  # mkzip <name=text>...: the served data file is a zip of them
  python3 -c 'import sys,zipfile
z = zipfile.ZipFile(sys.argv[1], "w")
for a in sys.argv[2:]: z.writestr(*a.split("=", 1))' "$W/srv/data" "$@"
}
A="$W/home/.config/dummy/assets"
clean_zip() { [ -z "$(find "$W/home" "$D" -name '*.retroforge-part' -o -name '*.retroforge-new' -o -name .progress)" ]; }
reset; catalog v1; api v1; with_data "$ASSETS"; mkzip ozone/a.png=icon COPYING=licence ozoneX/no=n xmb/big=n
mkdir -p "$A"; echo mine > "$A/mine"
run list; python3 -c 'import json,sys; e=json.loads(sys.argv[1])["emulators"]["dummy"]; sys.exit(e["size"] != int(sys.argv[2]) + 1000 or not e["progress"].endswith("/dummy/.progress"))' "$OUT" "$(size "$W/srv/v1.AppImage")" \
  && ok "list: a zip not fetched yet counts in the size, and names the progress file" || bad "list: $OUT"
run install dummy
[ "$RC" = 0 ] && [ "$(cat "$A/ozone/a.png")" = icon ] && [ "$(cat "$A/COPYING")" = licence ] && [ ! -e "$A/xmb" ] && [ ! -e "$A/ozoneX" ] && [ "$(cat "$A/mine")" = mine ] \
  && ok "a data zip: the listed parts are unpacked, the rest is not, what was there stays" || bad "zip: rc=$RC $(find "$A") $ERR"
pct_only && [ "$(tail -n1 <<<"$OUT")" = "100%" ] && clean_zip && ok "a data zip: N% lines up to 100%, nothing left behind" || bad "stdout: $OUT; $(find "$W/home" "$D")"
grep assets.zip "$W/curl.log" | grep -q -- "--proto =https" && ok "a data zip is https only" || bad "$(cat "$W/curl.log")"
run list; [ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["emulators"]["dummy"]["size"])' "$OUT")" = "$(size "$W/srv/v1.AppImage")" ] \
  && ok "list: once fetched it no longer counts" || bad "list: $OUT"
: > "$W/curl.log"; catalog v2; api v2; with_data "$ASSETS"; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v2.AppImage ] && ! grep -q assets.zip "$W/curl.log" \
  && ok "an update does not fetch it again" || bad "rc=$RC $(cat "$W/curl.log")"
reset; catalog v1; api v1; with_data "$ASSETS"; touch "$W/srv/fail-data"; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v1.AppImage ] && grep -q "could not fetch ~/.config/dummy/assets" <<<"$ERR" && clean_zip \
  && ok "a failed zip fetch warns, the emulator is installed" || bad "rc=$RC $ERR"
rm -f "$W/srv/fail-data"; run install dummy
[ "$RC" = 0 ] && [ "$(cat "$A/ozone/a.png" 2>/dev/null)" = icon ] && ok "the next install fetches it, the emulator being current" || bad "rc=$RC $ERR"
for z in "ozone/../../../../escape=x" "other=x" ; do
  reset; catalog v1; api v1; with_data "$ASSETS"; mkzip ozone/a.png=icon "$z"; [ "$z" = other=x ] && printf 'not a zip' > "$W/srv/data"
  run install dummy
  [ "$RC" = 0 ] && grep -q "could not fetch" <<<"$ERR" && [ ! -e "$A/ozone" ] && [ -z "$(find "$W" -name escape)" ] && clean_zip \
    && ok "a zip with an unsafe member, or no zip at all, unpacks nothing" || bad "$z: rc=$RC $ERR $(find "$A")"
done
reset; catalog v1; api v1; with_data '[{"url": "https://data.example/z", "to": "../x", "unzip": ["."], "size": 9}]'; run install dummy
[ "$RC" = 0 ] && grep -q "skipping a bad data entry" <<<"$ERR" && ! grep -q data.example "$W/curl.log" && ok "a bad zip entry is skipped, never fetched" || bad "rc=$RC $ERR"

# =================================================================================================
CASE="list"
reset; catalog v2; api v2
field() { python3 -c 'import json,sys; e=json.loads(sys.argv[1])["emulators"]["dummy"]; print(json.dumps(e[sys.argv[2]]))' "$OUT" "$1" 2>/dev/null; }
run list
[ "$RC" = 0 ] && python3 -c 'import json,sys; json.loads(sys.argv[1])' "$OUT" 2>/dev/null && ok "prints JSON, exit 0" || bad "rc=$RC out=$OUT"
[ "$(field installed)" = null ] && [ "$(field update)" = false ] && [ "$(field pinned)" = '"v2"' ] \
  && ok "not installed: installed null, pinned v2, no update" || bad "got installed=$(field installed) update=$(field update) pinned=$(field pinned)"
[ "$(field name)" = '"Dummy"' ] && [ "$(field size)" = "$(size "$W/srv/v2.AppImage")" ] && [ "$(field licence)" != null ] \
  && [ "$(field author)" = '"A. Dummy"' ] && [ "$(field homepage)" = '"https://example.org/"' ] \
  && ok "carries name, size, author, homepage and licence for the store screen" || bad "missing store fields"
catalog v1; api v1; run install dummy; catalog v2
run list
[ "$(field installed)" = '"v1"' ] && [ "$(field update)" = true ] && ok "v1 installed, v2 pinned: update true" || bad "got installed=$(field installed) update=$(field update)"
calls_before="$(wc -l < "$W/curl.log")"; run list
[ "$(wc -l < "$W/curl.log")" = "$calls_before" ] && ok "list never touches the network" || bad "list called curl"

# =================================================================================================
CASE="no tested build (nightly)"
# Cemu has no aarch64 release that runs (2.6 predates the AArch64 recompiler): its catalog entry
# follows pkgforge-dev's rolling `nightly` release (user decision 2026-10-07). No sha256 in the
# catalog: GitHub's per-asset digest is required instead and the bytes must match it; the build is
# installed as nightly-<id>, <id> = the asset pattern's capture group (the commit in the file name).
nightly_catalog() {  # nightly_catalog [asset-pattern]
  cat > "$W/catalog.json" <<EOF
{"schema": 1, "emulators": {"dummy": {
  "name": "Dummy", "author": "A. Dummy", "systems": ["psx"], "github": "example/dummy", "tag": "nightly",
  "tag_pattern": "^nightly\$", "asset": "${1:-^Dummy-([0-9a-f]+)-arm64\\\\.AppImage\$}", "size": 1000,
  "homepage": "https://example.org/", "licence": {"name": "MIT", "url": "https://example.org/LICENSE"}}}}
EOF
}
nightly_api() {  # nightly_api <id> <content> [digest]: the nightly release now carries build <id>
  printf '%s' "$2" > "$W/srv/nightly.AppImage"
  local f="$W/srv/nightly.AppImage" digest
  digest="${3-sha256:$(sha "$f")}"
  cat > "$W/srv/api-nightly.json" <<EOF
{"tag_name": "nightly", "assets": [
  {"name": "Dummy-$1-x86_64.AppImage", "size": 1, "digest": "sha256:00", "browser_download_url": "https://github.com/example/dummy/releases/download/nightly/Dummy-$1-x86_64.AppImage"},
  {"name": "Dummy-$1-arm64.AppImage", "size": $(size "$f"), "digest": "$digest",
   "browser_download_url": "https://github.com/example/dummy/releases/download/nightly/Dummy-$1-arm64.AppImage"}]}
EOF
  # The nightly is found in the releases list (GitHub flags it prerelease: not a filter); the
  # repo's /releases/latest is an older stable one that the tag pattern skips.
  python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r.update(prerelease=True, published_at="2026-10-15T00:00:00Z"); json.dump([r], open(sys.argv[2], "w"))' \
    "$W/srv/api-nightly.json" "$W/srv/rel-list.json"
  printf '{"tag_name": "2.6", "published_at": "2026-01-01T00:00:00Z", "assets": []}' > "$W/srv/rel-latest.json"
}
reset; nightly_catalog; nightly_api abc123 "nightly build abc"
run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = nightly-abc123.AppImage ] \
  && ok "installs the current nightly as nightly-<commit>.AppImage" || bad "rc=$RC current=$(readlink "$D/dummy/current") $ERR"
cmp -s "$D/dummy/nightly-abc123.AppImage" "$W/srv/nightly.AppImage" && ok "the AppImage is the served bytes" || bad "installed file differs"
pct_only && ok "stdout is only forward N% lines ending at 100%" || bad "stdout was: $(tr '\n' '|' <<<"$OUT")"
: > "$W/curl.log"; run install dummy
[ "$RC" = 0 ] && [ "$OUT" = "100%" ] && grep -q 'api.github.com' "$W/curl.log" && ! grep -q 'download/nightly/' "$W/curl.log" \
  && grep -q "already the latest" <<<"$ERR" \
  && ok "same build again: asks GitHub, downloads nothing, says it is already the latest" || bad "rc=$RC out=$OUT $ERR"
nightly_api def456 "nightly build def, newer"
run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = nightly-def456.AppImage ] && [ -f "$D/dummy/nightly-abc123.AppImage" ] \
  && ok "a newer nightly installs, the previous one is kept for a rollback" || bad "rc=$RC left: $(ls "$D/dummy" | tr '\n' ' ')"
run list
[ "$(field tested)" = null ] && [ "$(field follows_latest)" = true ] && [ "$(field installed)" = '"nightly-def456"' ] && [ "$(field update)" = false ] \
  && ok "list: no tested build, follows latest, installed nightly-<commit>, update unknown offline (false)" \
  || bad "got tested=$(field tested) follows=$(field follows_latest) installed=$(field installed) update=$(field update)"
# Refusals: no digest to check against, bytes that do not match it.
reset; nightly_catalog; nightly_api abc123 "nightly build abc" ""
run install dummy
[ "$RC" = 4 ] && ! grep -q 'download/nightly/' "$W/curl.log" && [ ! -e "$D/dummy/current" ] \
  && ok "no GitHub digest: exit 4, nothing downloaded" || bad "rc=$RC $ERR"
reset; nightly_catalog; nightly_api abc123 "nightly build abc"; printf 'tampered' > "$W/srv/override"
run install dummy
[ "$RC" = 4 ] && [ -z "$(find "$D" -type f)" ] && ok "bytes that do not hash to GitHub's digest: exit 4, nothing left" || bad "rc=$RC left: $(find "$D" -type f)"
# No capture group: the build is named by its digest.
reset; nightly_catalog '^Dummy-[0-9a-f]+-arm64\\.AppImage$'; nightly_api abc123 "nightly build abc"
run install dummy
want="nightly-$(sha "$W/srv/nightly.AppImage" | cut -c1-12).AppImage"
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = "$want" ] && ok "no capture group: named nightly-<sha256 prefix>" || bad "current=$(readlink "$D/dummy/current") want $want: $ERR"
# A pinned-only entry stays pinned: a sha256 is still required without a tag_pattern.
reset; nightly_catalog; python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); del c["emulators"]["dummy"]["tag_pattern"]; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
nightly_api abc123 "nightly build abc"; run install dummy
[ "$RC" = 4 ] && [ ! -e "$D/dummy/current" ] && ok "no tag_pattern and no sha256: refused (exit 4)" || bad "rc=$RC $ERR"

# =================================================================================================
CASE="unpacked archive"
# PortMaster is a zip, not an AppImage: unpacked into ~/roms/ports/PortMaster (its own default
# through the image's /roms link), version read from its own file, and it updates itself after the
# first install (user decision 2026-10-11). An archive must not be able to write outside its folder.
mkzip() {  # mkzip <name> <version> [extra python lines run with z open]
  python3 - "$W/srv/$1.zip" "$2" "${3:-}" <<'PY'
import sys, zipfile
path, ver, extra = sys.argv[1:4]
def add(z, name, data, mode):
    i = zipfile.ZipInfo(name); i.external_attr = mode << 16; i.create_system = 3
    z.writestr(i, data)
with zipfile.ZipFile(path, "w") as z:
    add(z, "Tool/", b"", 0o40755)
    add(z, "Tool/version", ver + "\n", 0o100644)
    add(z, "Tool/Tool.sh", "#!/bin/sh\necho tool\n", 0o100755)
    add(z, "Tool/lib/data.txt", "data", 0o100644)
    add(z, "Tool/setuid", "x", 0o104755)
    exec(extra)
PY
}
zip_catalog() {  # zip_catalog <name> [self_update true|false]
  local f="$W/srv/$1.zip"
  cat > "$W/catalog.json" <<EOF
{"schema": 1, "emulators": {"tool": {
  "name": "Tool", "author": "A. Tool", "systems": ["ports"], "github": "example/dummy", "tag": "$1",
  "asset": "^Tool\\\\.zip\$", "sha256": "$(sha "$f")", "size": $(size "$f"),
  "unpack": {"to": "roms/ports/Tool", "version": "version"}, "self_update": ${2:-true},
  "homepage": "https://example.org/", "licence": {"name": "MIT", "url": "https://example.org/LICENSE"}}}}
EOF
  cat > "$W/srv/api-$1.json" <<EOF
{"tag_name": "$1", "assets": [{"name": "Tool.zip", "size": $(size "$f"), "digest": "sha256:$(sha "$f")",
   "browser_download_url": "https://github.com/example/dummy/releases/download/$1/Tool.zip"}]}
EOF
}
# The curl stub serves <tag>.zip for .../download/<tag>/Tool.zip.
sed -i 's|^  \*) exit 22 ;;$|  https://github.com/example/dummy/releases/download/*/Tool.zip)\n    tag=${url%/*}; tag=${tag##*/}; cp "'"$W"'/srv/$tag.zip" "${out:?no -o}" ;;\n  *) exit 22 ;;|' "$W/bin/curl"
T="$W/home/roms/ports/Tool"
tfield() { python3 -c 'import json,sys; e=json.loads(sys.argv[1])["emulators"]["tool"]; print(json.dumps(e[sys.argv[2]]))' "$OUT" "$1" 2>/dev/null; }

mkzip 2026.1 2026.1
reset; zip_catalog 2026.1
run install tool
[ "$RC" = 0 ] && [ -f "$T/Tool.sh" ] && [ "$(cat "$T/lib/data.txt")" = data ] \
  && ok "unpacks the archive's top folder into ~/roms/ports/Tool" || bad "rc=$RC $ERR; got: $(find "$W/home" | tr '\n' ' ')"
[ -x "$T/Tool.sh" ] && [ ! -x "$T/lib/data.txt" ] && ok "keeps the archive's executable bits" || bad "modes: $(stat -c '%n %a' "$T/Tool.sh" "$T/lib/data.txt")"
[ "$(stat -c %a "$T/setuid" 2>/dev/null)" = 755 ] && ok "never carries a setuid bit over" || bad "setuid file mode $(stat -c %a "$T/setuid" 2>/dev/null)"
pct_only && ok "stdout is only forward N% lines ending at 100%" || bad "stdout was: $(tr '\n' '|' <<<"$OUT")"
[ -z "$(find "$W/home" "$D" -name '*.part' -o -name '*retroforge-new*')" ] && ok "no download or staging folder left" || bad "left: $(find "$W/home" "$D" -name '*.part' -o -name '*retroforge-new*')"
[ ! -e "$D/tool/current" ] && [ -z "$(find "$D" -name '*.AppImage')" ] && ok "no AppImage layout for an archive" || bad "AppImage layout created"
run list
[ "$(tfield installed)" = '"2026.1"' ] && [ "$(tfield update)" = false ] && [ "$(tfield self_update)" = true ] \
  && ok "list: installed = the archive's own version file, self_update, no update offered" \
  || bad "got installed=$(tfield installed) update=$(tfield update) self_update=$(tfield self_update)"

CASE="unpacked archive: it updates itself"
# PortMaster rewrote its own version file: RetroForge must neither offer nor force a downgrade/update.
printf '2026.9\n' > "$T/version"; mkdir -p "$T/libs"; printf 'runtime' > "$T/libs/godot.squashfs"
mkzip 2026.2 2026.2; zip_catalog 2026.2; : > "$W/curl.log"
run list
[ "$(tfield installed)" = '"2026.9"' ] && [ "$(tfield update)" = false ] && ok "a self-updated version is reported, no update offered" || bad "installed=$(tfield installed) update=$(tfield update)"
run install tool
[ "$RC" = 0 ] && [ "$OUT" = "100%" ] && ! grep -q 'Tool.zip' "$W/curl.log" && [ "$(cat "$T/version")" = 2026.9 ] \
  && ok "install on a self-updating install downloads nothing and changes nothing" || bad "rc=$RC out=$OUT version=$(cat "$T/version")"

CASE="unpacked archive: pinned (no self-update)"
reset; mkzip 2026.1 2026.1; zip_catalog 2026.1 false; run install tool
mkdir -p "$T/libs"; printf 'runtime' > "$T/libs/godot.squashfs"
mkzip 2026.2 2026.2; zip_catalog 2026.2 false
run list
[ "$(tfield update)" = true ] && ok "a newer pin offers an update" || bad "update=$(tfield update)"
run install tool
[ "$RC" = 0 ] && [ "$(cat "$T/version")" = 2026.2 ] && [ -f "$T/libs/godot.squashfs" ] \
  && ok "the update unpacks over the folder and keeps what the tool added (runtimes)" || bad "rc=$RC version=$(cat "$T/version" 2>/dev/null) $ERR"

CASE="unpacked archive: refusals"
refused() {  # refused <what> <zip-name> <extra python>
  mkzip "$2" "$2" "$3"; reset; zip_catalog "$2"
  run install tool
  if [ "$RC" = 4 ] && [ ! -e "$T" ] && [ -z "$(find "$W/home" -mindepth 1 -not -path "$W/home/roms" -not -path "$W/home/roms/ports")" ]; then
    ok "$1: exit 4, nothing installed or left"
  else
    bad "$1: rc=$RC left: $(find "$W/home" -mindepth 1 | tr '\n' ' ') $ERR"
  fi
}
refused "a '..' member" 3.1 'add(z, "Tool/../../escape", "x", 0o100644)'
refused "an absolute member" 3.2 'add(z, "/tmp/abs-escape", "x", 0o100644)'
refused "a symlink member" 3.3 'add(z, "Tool/link", "/etc/passwd", 0o120777)'
refused "a second top-level folder" 3.4 'add(z, "Other/file", "x", 0o100644)'
refused "a version file that is not the pinned tag" 3.5 'add(z, "Tool/version", "9.9\n", 0o100644)'
[ ! -e "$W/escape" ] && [ ! -e /tmp/abs-escape ] && ok "no member was written outside the folder" || bad "an archive member escaped"
mkzip 3.6 3.6; reset; zip_catalog 3.6
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["tool"]["unpack"]["to"]="../outside"; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
run install tool
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "an unpack target outside the home is refused before any download" || bad "rc=$RC"
# Targets whose Delete would take the home or every emulator with it (security review 2026-10-11).
for to in . emulators/.. ""; do
  zip_catalog 3.6
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["tool"]["unpack"]["to"]=sys.argv[2]; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json" "$to"
  rm -f "$W/curl.log"; run install tool
  [ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "unpack target '$to' (the home itself) is refused" || bad "target '$to': rc=$RC"
done
reset; zip_catalog 3.6; mkdir -p "$W/home/roms/ports"
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["tool"]["unpack"]["to"]="emus-parent"; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
OUT="$(HOME="$W/home" RETROFORGE_CURL="$W/bin/curl" RETROFORGE_EMU_DIR="$W/home/emus-parent/emulators" RETROFORGE_CATALOG="$W/catalog.json" python3 "$EMU" install tool 2>&1)"; RC=$?
[ "$RC" = 4 ] && ok "an unpack target that holds the emulators folder is refused" || bad "target above ~/emulators: rc=$RC"
# A symlinked target is never unpacked through, and a stale staging symlink does not block installs.
mkzip 3.7 3.7; reset; zip_catalog 3.7; mkdir -p "$W/home/roms/ports" "$W/elsewhere"; ln -s "$W/elsewhere" "$T"
run install tool
[ "$RC" = 5 ] && [ -z "$(ls -A "$W/elsewhere")" ] && ok "a symlinked target folder is refused, nothing written through it" || bad "symlinked target: rc=$RC, wrote: $(ls -A "$W/elsewhere")"
reset; zip_catalog 3.7; mkdir -p "$W/home/roms/ports"; ln -s /nonexistent "$W/home/roms/ports/.Tool.retroforge-new"
run install tool
[ "$RC" = 0 ] && [ -f "$T/Tool.sh" ] && ok "a stale staging symlink is cleared, the install goes on" || bad "stale staging symlink: rc=$RC $ERR"
refused "an archive of absolute paths only" 3.8 'z.filelist[:] = []; z.NameToInfo.clear(); add(z, "/abs/version", "3.8\n", 0o100644)'

CASE="unpacked archive: a folder inside it (RGSX)"
# RGSX_full_latest.zip: ports/RGSX/ beside ports/images/ and windows/, the version only in config.py
# (app_version = "2.7.2.0" for the tag v2.7.2.0), and its launcher RGSX.sh stored 0644.
mkzip_sub() {  # mkzip_sub <tag> <app_version> [extra python lines run with z open]
  python3 - "$W/srv/$1.zip" "$2" "${3:-}" <<'PY'
import sys, zipfile
path, ver, extra = sys.argv[1:4]
def add(z, name, data, mode):
    i = zipfile.ZipInfo(name); i.external_attr = mode << 16; i.create_system = 3
    z.writestr(i, data)
with zipfile.ZipFile(path, "w") as z:
    add(z, "ports/", b"", 0o40755)
    add(z, "ports/images/Tool.png", "png", 0o100644)
    add(z, "ports/Tool/", b"", 0o40755)
    add(z, "ports/Tool/config.py", f'import os\n\napp_version = "{ver}"\n', 0o100644)
    add(z, "ports/Tool/Tool.sh", "#!/bin/sh\necho tool\n", 0o100644)
    add(z, "ports/Tool/lib/data.txt", "data", 0o100644)
    add(z, "windows/Tool.bat", "x", 0o100644)
    exec(extra)
PY
}
sub_catalog() {  # sub_catalog <tag>: zip_catalog with RGSX's unpack keys
  zip_catalog "$1"
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["tool"]["unpack"] = {"to": "roms/ports/Tool", "from": "ports/Tool", "version": "config.py", "version_pattern": "^app_version = \"([0-9]+(?:\\.[0-9]+)+)\"$", "version_prefix": "v", "executable": ["Tool.sh"]}; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
}
mkzip_sub v2.0.1 2.0.1; reset; sub_catalog v2.0.1
run install tool
[ "$RC" = 0 ] && [ -f "$T/lib/data.txt" ] && [ ! -e "$T/images" ] && [ ! -e "$T/Tool" ] \
  && [ -z "$(find "$W/home" -name 'Tool.png' -o -name 'Tool.bat')" ] \
  && ok "unpacks only the from folder (ports/Tool), the rest of the archive skipped" || bad "rc=$RC $ERR; got: $(find "$W/home" | tr '\n' ' ')"
[ -x "$T/Tool.sh" ] && [ ! -x "$T/lib/data.txt" ] && ok "the executable list makes Tool.sh 0755, nothing else" || bad "modes: $(stat -c '%n %a' "$T/Tool.sh" "$T/lib/data.txt" 2>&1)"
run list
[ "$(tfield installed)" = '"v2.0.1"' ] && ok "installed = version_prefix + the version_pattern's group (v2.0.1 from config.py)" || bad "installed=$(tfield installed)"
# The tool updates itself by writing its own config.py: the new version is reported.
sed -i 's/^app_version = .*/app_version = "2.0.5"/' "$T/config.py"
run list
[ "$(tfield installed)" = '"v2.0.5"' ] && ok "a self-updated config.py is reported (v2.0.5)" || bad "installed=$(tfield installed)"
sub_refused() {  # sub_refused <what> <tag> <app_version> <extra python>
  mkzip_sub "$2" "$3" "$4"; reset; sub_catalog "$2"
  run install tool
  if [ "$RC" = 4 ] && [ ! -e "$T" ]; then ok "$1: exit 4, nothing installed"; else bad "$1: rc=$RC $ERR"; fi
}
sub_refused "a config.py whose version is not the tag" v2.0.2 2.0.9 ''
sub_refused "a config.py with no version line the pattern matches" v2.0.3 unknown ''
sub_refused "no file to make executable" v2.0.4 2.0.4 'z.filelist[:] = [i for i in z.filelist if not i.filename.endswith("Tool.sh")]'
sub_refused "a '..' member inside the from folder" v2.0.6 2.0.6 'add(z, "ports/Tool/../../escape", "x", 0o100644)'
mkzip_sub v2.0.7 2.0.7; reset; sub_catalog v2.0.7
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["tool"]["unpack"]["from"]="ports/Missing"; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
run install tool
[ "$RC" = 4 ] && [ ! -e "$T" ] && ok "a from folder the archive does not have: exit 4" || bad "rc=$RC $ERR"
for bad_unpack in '{"from": "../x"}' '{"version_pattern": "no group"}' '{"version_pattern": "("}' \
                  '{"version_prefix": "v"}' '{"executable": ["../x"]}' '{"executable": "Tool.sh"}' '{"other": 1}'; do
  reset; sub_catalog v2.0.7
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); u=c["emulators"]["tool"]["unpack"]; extra=json.loads(sys.argv[2])
if "version_prefix" in extra and len(extra) == 1: u.pop("version_pattern")
u.update(extra); json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json" "$bad_unpack"
  rm -f "$W/curl.log"; run install tool
  [ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "bad unpack $bad_unpack is refused before any download" || bad "unpack $bad_unpack: rc=$RC"
done
reset; mkzip_sub v2.0.8 2.0.8; sub_catalog v2.0.8; run install tool
run remove tool
[ "$RC" = 0 ] && [ ! -e "$T" ] && ok "remove deletes the unpacked from folder" || bad "rc=$RC left: $(ls "$T" 2>&1)"

CASE="unpacked archive: tar"
# Valve's Steam Link is a tar.gz: its Qt libraries are symlinks inside the folder, which stay; one
# that is absolute or leads out of the folder is refused, as are hard links. (The stub serves the
# tarball under the zip's name: the format comes from the bytes, not the name.)
mktar() {  # mktar <tag> <version> [extra python lines run with t open]
  python3 - "$W/srv/$1.zip" "$2" "${3:-}" <<'PY'
import io, sys, tarfile
path, ver, extra = sys.argv[1:4]
def add(t, name, data=b"", mode=0o644, kind=tarfile.REGTYPE, link=""):
    i = tarfile.TarInfo(name); i.type = kind; i.mode = mode; i.linkname = link
    if isinstance(data, str): data = data.encode()
    i.size = len(data) if kind == tarfile.REGTYPE else 0
    t.addfile(i, io.BytesIO(data) if kind == tarfile.REGTYPE else None)
with tarfile.open(path, "w:gz") as t:
    add(t, "Tool", kind=tarfile.DIRTYPE, mode=0o700)
    add(t, "Tool/version", ver + "\n", 0o600)
    add(t, "Tool/bin/shell", "#!/bin/sh\necho tool\n", 0o700)
    add(t, "Tool/lib/libQt.so.5.14.1", "qt", 0o700)
    add(t, "Tool/lib/libQt.so.5", kind=tarfile.SYMTYPE, link="libQt.so.5.14.1")
    add(t, "Tool/bin/qt", kind=tarfile.SYMTYPE, link="../lib/libQt.so.5")
    exec(extra)
PY
}
mktar 4.1 4.1; reset; zip_catalog 4.1 false
run install tool
[ "$RC" = 0 ] && [ -x "$T/bin/shell" ] && [ "$(readlink "$T/lib/libQt.so.5")" = libQt.so.5.14.1 ] && [ "$(cat "$T/bin/qt")" = qt ] \
  && ok "a tar.gz unpacks, its symlinks inside the folder kept" || bad "rc=$RC $ERR; got: $(find "$T" 2>/dev/null | tr '\n' ' ')"
[ "$(stat -c %a "$T/bin/shell")" = 755 ] && [ "$(stat -c %a "$T/version")" = 644 ] && [ "$(stat -c %a "$T")" = 755 ] \
  && ok "modes: 0755 for what was executable, 0644 otherwise, folders 0755" || bad "modes: $(stat -c '%n %a' "$T" "$T/bin/shell" "$T/version")"
mktar 4.2 4.2; zip_catalog 4.2 false
run install tool
[ "$RC" = 0 ] && [ "$(cat "$T/version")" = 4.2 ] && [ "$(readlink "$T/lib/libQt.so.5")" = libQt.so.5.14.1 ] \
  && ok "an update unpacks over the folder, its symlinks replaced" || bad "rc=$RC version=$(cat "$T/version" 2>/dev/null) $ERR"
trefused() {  # trefused <what> <tag> <extra python>
  mktar "$2" "$2" "$3"; reset; zip_catalog "$2"
  run install tool
  if [ "$RC" = 4 ] && [ ! -e "$T" ]; then ok "$1: exit 4, nothing installed"; else bad "$1: rc=$RC $ERR"; fi
}
trefused "a tar symlink to an absolute path" 4.3 'add(t, "Tool/abs", kind=tarfile.SYMTYPE, link="/etc/passwd")'
trefused "a tar symlink out of the folder" 4.4 'add(t, "Tool/bin/up", kind=tarfile.SYMTYPE, link="../../escape")'
trefused "a tar hard link" 4.5 'add(t, "Tool/hard", kind=tarfile.LNKTYPE, link="Tool/version")'
trefused "a tar device" 4.6 'add(t, "Tool/dev", kind=tarfile.CHRTYPE)'
trefused "a tar '..' member" 4.7 'add(t, "Tool/../escape", "x")'
trefused "a tar with a second top folder" 4.8 'add(t, "Other/file", "x")'

CASE="unpacked archive: remove"
reset; mkzip 2026.1 2026.1; zip_catalog 2026.1; run install tool
mkdir -p "$W/home/roms/ports/agame"; touch "$W/home/roms/ports/Agame.sh"
run remove tool
[ "$RC" = 0 ] && [ ! -e "$T" ] && [ ! -e "$D/tool" ] && ok "removes the unpacked folder" || bad "rc=$RC left: $(ls "$T" 2>&1)"
[ -d "$W/home/roms/ports/agame" ] && [ -f "$W/home/roms/ports/Agame.sh" ] && ok "leaves the ports beside it alone" || bad "touched the ports"
# A folder retroforge-emu did not unpack (no marker) is never deleted, whatever the catalog says.
mkdir -p "$T"; touch "$T/players-own"
run remove tool
[ -f "$T/players-own" ] && ok "a folder without retroforge-emu's marker is left alone" || bad "deleted a folder retroforge-emu did not install"

# =================================================================================================
CASE="one file out of a tarball (extract)"
# DSperate ships a tarball holding its binary: the download is verified as the tarball, then the one
# member the catalog's "extract" regex matches becomes <tag>.AppImage (format "binary").
mktar() {  # mktar <tag> [extra python lines run with t open]; MKTAR_MODE: w:gz (default), w:xz, ...
  python3 - "$W/srv/$1.AppImage" "$1" "${2:-}" "${MKTAR_MODE:-w:gz}" <<'PY'
import io, sys, tarfile
path, tag, extra, mode = sys.argv[1:5]
def add(t, name, data, mode=0o755):
    i = tarfile.TarInfo(name); i.size = len(data); i.mode = mode
    t.addfile(i, io.BytesIO(data))
with tarfile.open(path, mode) as t:
    add(t, f"tool-{tag}-linux/README.md", b"readme", 0o644)
    add(t, f"tool-{tag}-linux/tool", f"tool binary {tag}".encode(), 0o644)
    add(t, f"tool-{tag}-linux/tool-headless", b"headless")
    exec(extra)
PY
}
extract_catalog() {  # extract_catalog <tag> [regex]
  catalog "$1"; api "$1"
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["dummy"]["extract"]=sys.argv[2]; json.dump(c, open(sys.argv[1], "w"))' \
    "$W/catalog.json" "${2:-^tool-v[0-9.]+-linux/tool\$}"
}
reset; mktar v7.1; extract_catalog v7.1; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v7.1.AppImage ] && [ "$(cat "$D/dummy/v7.1.AppImage")" = "tool binary v7.1" ] \
  && ok "the matching member becomes v7.1.AppImage and current points at it" || bad "rc=$RC $ERR; got: $(ls -a "$D/dummy" | tr '\n' ' ')"
[ "$(stat -c %a "$D/dummy/v7.1.AppImage" 2>/dev/null)" = 755 ] && ok "it is 0755 whatever the archive said (0644 there)" || bad "mode $(stat -c %a "$D/dummy/v7.1.AppImage" 2>/dev/null)"
[ -z "$(find "$D" -name '.*' -type f)" ] && ok "no .part or .extract file left" || bad "left: $(find "$D" -name '.*' -type f)"
mktar v7.2; extract_catalog v7.2; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v7.2.AppImage ] && [ -f "$D/dummy/v7.1.AppImage" ] \
  && ok "an update keeps the previous build" || bad "rc=$RC $ERR"
run rollback dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v7.1.AppImage ] && ok "rollback goes back to the previous build" || bad "rc=$RC $ERR"
# Ymir ships a tar.xz whose binary sits at the archive's top level, beside its README and licences.
reset; MKTAR_MODE=w:xz mktar v7.9 'add(t, "ymir-sdl3", b"top-level binary")'; extract_catalog v7.9 '^ymir-sdl3$'; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v7.9.AppImage ] && [ "$(cat "$D/dummy/v7.9.AppImage")" = "top-level binary" ] \
  && ok "an xz tarball's top-level member (Ymir) becomes v7.9.AppImage" || bad "xz top-level: rc=$RC $ERR"
xrefused() {  # xrefused <what> <tag> <extra python> [regex]
  reset; mktar "$2" "$3"; extract_catalog "$2" "${4:-}"; run install dummy
  [ "$RC" = 4 ] && [ ! -e "$D/dummy/current" ] && [ -z "$(find "$D" -name '*.AppImage*')" ] \
    && ok "$1: refused (exit 4), nothing installed" || bad "$1: rc=$RC $ERR; left: $(ls -a "$D/dummy" 2>&1 | tr '\n' ' ')"
}
xrefused "no member matches" v7.3 "" '^nothing$'
xrefused "two members match" v7.4 "" '^tool-v[0-9.]+-linux/tool.*$'
xrefused "the member is a symlink" v7.5 '
i = tarfile.TarInfo("tool-v7.5-linux/tool-link"); i.type = tarfile.SYMTYPE; i.linkname = "/etc/passwd"; t.addfile(i)' '^tool-v[0-9.]+-linux/tool-link$'
reset; printf 'not a tarball' > "$W/srv/v7.6.AppImage"; extract_catalog v7.6; run install dummy
[ "$RC" = 4 ] && [ ! -e "$D/dummy/current" ] && ok "bytes that are not a tar archive: refused (exit 4)" || bad "rc=$RC $ERR"
reset; mktar v7.7; extract_catalog v7.7 '^tool-[('; run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "a bad regex is refused before any download" || bad "rc=$RC"
reset; mktar v7.8; extract_catalog v7.8
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["emulators"]["dummy"]["unpack"]={"to":"x","version":"v"}; json.dump(c, open(sys.argv[1], "w"))' "$W/catalog.json"
run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "extract with unpack is refused before any download" || bad "rc=$RC"

CASE="direct url"
# Eden is not on GitHub: the catalog's "url" is the file, its sha256 and size the only check.
url_catalog() {  # url_catalog <tag> [url] [extra json fields]
  catalog "$1"
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); e=c["emulators"]["dummy"]; [e.pop(k) for k in ("github","asset")]; e["url"]=sys.argv[2]; e.update(json.loads(sys.argv[3])); json.dump(c, open(sys.argv[1], "w"))' \
    "$W/catalog.json" "${2:-https://files.example/dummy/$1/Dummy-aarch64.AppImage}" "${3:-{\}}"
}
reset; url_catalog v1; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v1.AppImage ] && cmp -s "$D/dummy/v1.AppImage" "$W/srv/v1.AppImage" \
  && ok "installs the file at the url as <tag>.AppImage" || bad "rc=$RC $ERR"
! grep -q 'api.github.com' "$W/curl.log" && ok "asks no GitHub API" || bad "called the GitHub API"
dl="$(grep 'files.example' "$W/curl.log")"
[[ $dl == *"--proto =https"* && $dl == *"--proto-redir =https"* && $dl == *"--fail"* ]] \
  && ok "the download is https only, redirects included, --fail" || bad "download curl: $dl"
pct_only && ok "stdout is only forward N% lines ending at 100%" || bad "stdout was: $(tr '\n' '|' <<<"$OUT")"
run check dummy
python3 -c 'import json,sys; a=json.loads(sys.argv[1])["emulators"]["dummy"]; sys.exit(a != {"latest": "v1", "error": None})' "$OUT" \
  && ok "check answers the pin" || bad "check said: $OUT"
url_catalog v2; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = v2.AppImage ] && [ -f "$D/dummy/v1.AppImage" ] \
  && ok "a new pin updates, the previous build kept for rollback" || bad "rc=$RC $ERR"
reset; url_catalog v1; cp "$W/srv/v3.AppImage" "$W/srv/override"; run install dummy
[ "$RC" = 4 ] && [ ! -e "$D/dummy/current" ] && [ -z "$(find "$D" -type f)" ] \
  && ok "bytes that are not the pinned sha256: refused (exit 4), nothing left" || bad "rc=$RC $ERR"
reset; url_catalog v1 "http://files.example/dummy/v1/Dummy-aarch64.AppImage"; run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "an http:// url is refused before any download" || bad "rc=$RC"
reset; url_catalog v1 "" '{"tag_pattern": "^v[0-9]+$"}'; run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "a url with a tag_pattern (nothing to ask for a newer build) is refused" || bad "rc=$RC"
reset; url_catalog v1 "" '{"github": "example/dummy"}'; run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "a url beside a github source is refused" || bad "rc=$RC"

CASE="latest"
# An entry with "tag_pattern" installs upstream's newest qualifying release, not the pin (plan
# emulator-latest D1-D4); the pin stays as the tested build.
# releases <latest-spec|-> <spec>...: what GitHub answers for /releases/latest (- = 404) and for the
# list (in the order given). <spec> = <tag>:<MM-DD>[:flag,...], flags draft, pre, nodigest,
# noasset, twoassets. The asset is $REL_ASSET (Dummy-arm64.AppImage), served from $W/srv/<tag>.<ext>.
releases() {
  REL_ASSET="${REL_ASSET:-Dummy-arm64.AppImage}" python3 - "$W/srv" "$@" <<'PY'
import hashlib, json, os, sys
srv, latest, specs = sys.argv[1], sys.argv[2], sys.argv[3:]
name = os.environ["REL_ASSET"]
def rel(spec):
    tag, day, *rest = spec.split(":")
    flags = set(rest[0].split(",")) if rest else set()
    f = os.path.join(srv, tag + (".zip" if name.endswith(".zip") else ".AppImage"))
    data = open(f, "rb").read() if os.path.exists(f) else b"x"
    a = {"name": name, "size": len(data),
         "browser_download_url": f"https://github.com/example/dummy/releases/download/{tag}/{name}"}
    if "nodigest" not in flags:
        a["digest"] = "sha256:" + hashlib.sha256(data).hexdigest()
    assets = [] if "noasset" in flags else [a, dict(a)] if "twoassets" in flags else [a]
    return {"tag_name": tag, "draft": "draft" in flags, "prerelease": "pre" in flags,
            "published_at": f"2026-{day}T00:00:00Z", "assets": assets}
json.dump([rel(s) for s in specs], open(os.path.join(srv, "rel-list.json"), "w"))
lp = os.path.join(srv, "rel-latest.json")
if latest == "-":
    if os.path.exists(lp):
        os.unlink(lp)
else:
    json.dump(rel(latest), open(lp, "w"))
PY
}
set_field() {  # set_field <emulator> <key> <json|DELETE>: edit the catalog's entry
  python3 -c 'import json,sys; p,emu,k,v=sys.argv[1:]; c=json.load(open(p)); e=c["emulators"][emu]
if v == "DELETE": e.pop(k, None)
else: e[k] = json.loads(v)
json.dump(c, open(p, "w"))' "$W/catalog.json" "$@"
}
latest_catalog() { catalog v1; set_field dummy tag_pattern '"^v[0-9]+$"'; }
current() { readlink "$D/dummy/current"; }
mkasset latest "rolling build"

reset; latest_catalog; releases "v1:01-01" "v1:01-01" "v3:03-01" "v2:02-01"
run install dummy
[ "$RC" = 0 ] && [ "$(current)" = v3.AppImage ] && ok "installs the newest release by date (v3), not the pin (v1)" || bad "rc=$RC current=$(current) $ERR"
cmp -s "$D/dummy/v3.AppImage" "$W/srv/v3.AppImage" && pct_only && ok "the served bytes, stdout N% lines only" || bad "bytes or stdout: $OUT"
grep -q 'releases/latest' "$W/curl.log" && grep -q 'releases?per_page=30' "$W/curl.log" \
  && ok "asks both /releases/latest and the releases list" || bad "API calls: $(grep api.github "$W/curl.log")"
grep 'api.github.com' "$W/curl.log" | grep -v -- '--proto =https' | grep -q . && bad "an API call is not https only" || ok "every API call is https only"
run list
[ "$(field tested)" = '"v1"' ] && [ "$(field installed)" = '"v3"' ] && [ "$(field follows_latest)" = true ] && [ "$(field update)" = false ] \
  && ok "list: tested v1, installed v3, follows_latest, no offline update" \
  || bad "tested=$(field tested) installed=$(field installed) follows=$(field follows_latest) update=$(field update)"
: > "$W/curl.log"; run install dummy
[ "$RC" = 0 ] && [ "$OUT" = "100%" ] && ! grep -q 'download/' "$W/curl.log" && grep -q "already the latest" <<<"$ERR" \
  && ok "the newest already installed: downloads nothing, says so" || bad "rc=$RC out=$OUT $ERR"

newest() {  # newest <want-tag> <what> <releases args...>: a fresh install picks <want-tag>
  local want=$1 what=$2; shift 2
  reset; latest_catalog; releases "$@"; run install dummy
  [ "$RC" = 0 ] && [ "$(current)" = "$want.AppImage" ] && ok "$what" || bad "$what: rc=$RC current=$(current) $ERR"
}
newest v3 "the newest only in /releases/latest (RPCS3's list is sorted by tag name)" "v3:03-01" "v1:01-01" "v2:02-01"
newest v2 "no /releases/latest (404): the list alone" - "v2:02-01" "v1:01-01"
newest v2 "a draft is skipped" - "v3:03-01:draft" "v2:02-01"
newest v3 "a prerelease is NOT skipped: the tag pattern decides (Cemu's nightlies)" - "v3:03-01:pre" "v2:02-01"
newest v2 "a tag the pattern does not match is skipped (a rolling 'latest')" "latest:04-01" "latest:04-01" "v2:02-01"
newest v2 "a release without a matching asset is skipped" - "v3:03-01:noasset" "v2:02-01"
newest v2 "a release with two matching assets is skipped" - "v3:03-01:twoassets" "v2:02-01"
reset; latest_catalog; releases - "v3:03-01:noasset" "latest:04-01"; run install dummy
[ "$RC" = 4 ] && ! grep -q 'download/' "$W/curl.log" && [ ! -e "$D/dummy/current" ] \
  && ok "no release qualifies: exit 4, nothing downloaded" || bad "rc=$RC $ERR"
reset; latest_catalog; releases - "v3:03-01:nodigest" "v2:02-01"; run install dummy
[ "$RC" = 4 ] && ! grep -q 'download/' "$W/curl.log" && [ ! -e "$D/dummy/current" ] \
  && ok "the newest has no GitHub digest: exit 4, no fallback to an older one" || bad "rc=$RC current=$(current) $ERR"
reset; latest_catalog; releases - "v3:03-01"; cp "$W/srv/v1.AppImage" "$W/srv/override"; run install dummy
[ "$RC" = 4 ] && [ -z "$(find "$D" -type f)" ] && ok "bytes that do not hash to GitHub's digest: exit 4, nothing left" || bad "rc=$RC left: $(find "$D" -type f)"
reset; latest_catalog; releases - "v3:03-01"; touch "$W/srv/ratelimit"; run install dummy
[ "$RC" = 6 ] && grep -Eq "try again in (9|10) min" <<<"$ERR" \
  && ok "GitHub's rate limit used up (403, none remaining): exit 6, not a network fault, says when" || bad "rc=$RC $ERR"
reset; latest_catalog; releases - "v3:03-01"; touch "$W/srv/forbidden"; run install dummy
[ "$RC" = 3 ] && ok "a 403 with requests remaining is not the rate limit: exit 3" || bad "rc=$RC $ERR"
reset; latest_catalog; set_field dummy tag_pattern '"(["'; run install dummy
[ "$RC" = 4 ] && [ ! -e "$W/curl.log" ] && ok "a bad tag_pattern is refused before any network" || bad "rc=$RC"

# =================================================================================================
CASE="install --tested"
reset; latest_catalog; api v1; releases - "v3:03-01"; run install dummy
run install dummy --tested
[ "$RC" = 0 ] && [ "$(current)" = v1.AppImage ] && [ -f "$D/dummy/v3.AppImage" ] \
  && ok "installs the pin over a newer build, which is kept as previous" || bad "rc=$RC current=$(current) $ERR"
grep -q 'releases/tags/v1' "$W/curl.log" && ok "through the pinned tag's lookup (digest + size == catalog)" || bad "no pinned lookup"
run list
[ "$(field installed)" = '"v1"' ] && [ "$(field previous)" = '"v3"' ] && ok "list: installed v1, previous v3" || bad "installed=$(field installed) previous=$(field previous)"
: > "$W/curl.log"; run install dummy --tested
[ "$RC" = 0 ] && [ "$OUT" = "100%" ] && [ ! -s "$W/curl.log" ] && ok "the pin already installed: nothing asked, nothing downloaded" || bad "rc=$RC out=$OUT"
reset; nightly_catalog; run install dummy --tested
[ "$RC" = 2 ] && [ ! -e "$W/curl.log" ] && ok "an entry with no tested build (nightly): exit 2, no network" || bad "rc=$RC"
reset; latest_catalog; run install --tested;  [ "$RC" = 2 ] && ok "--tested with no emulator: exit 2" || bad "rc=$RC"
run install dummy --newest;                   [ "$RC" = 2 ] && ok "an unknown flag: exit 2" || bad "rc=$RC"

# =================================================================================================
CASE="icon"
# After an install or a rollback, an emulator whose definition says it is an AppImage is mounted once and
# the file its .DirIcon links to is copied beside `current` for OGUI's loading screen (emu_icon.py). Any
# other download is never run with --appimage-mount: hakuX's is a plain binary, which would start.
# The fake AppImage serves $W/trees/<tag> as its mount, adds it to the stand-in mount table, and serves
# until SIGHUP, as the type-2 runtime does.
cat > "$W/bin/fusermount3" <<EOF
#!/bin/bash
m="\${!#}"; awk -v m="\$m" '\$2 != m' "$W/mounts" > "$W/mounts.new" && mv "$W/mounts.new" "$W/mounts"
EOF
chmod +x "$W/bin/fusermount3"
mktree() {  # mktree <tag> png|svg|none|outside: what <tag>'s AppImage holds once mounted
  local t="$W/trees/$1"; rm -rf "$t"; mkdir -p "$t/usr/share/icons"
  case $2 in
    png) printf '\x89PNG\r\n\x1a\n%s' "$1" > "$t/usr/share/icons/dummy.png"
         ln -s usr/share/icons/dummy.png "$t/dummy.png"; ln -s dummy.png "$t/.DirIcon" ;;
    svg) printf '<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"/>\n' > "$t/usr/share/icons/dummy.svg"
         ln -s usr/share/icons/dummy.svg "$t/.DirIcon" ;;
    outside) ln -s /etc/hostname "$t/.DirIcon" ;;
  esac
}
mkappimage() {  # mkappimage <tag> <icon>: a fake AppImage of that tag, served and pinned
  mktree "$1" "$2"
  cat > "$W/srv/$1.AppImage" <<EOF
#!/bin/bash
if [ "\${1-}" != "--appimage-mount" ]; then echo "exec $1" >> "$W/appimage.log"; exit 1; fi
mnt="$W/mnt.\$\$"; cp -a "$W/trees/$1" "\$mnt"
echo "fake \$mnt fuse.fake ro 0 0" >> "$W/mounts"; echo "mount $1" >> "$W/appimage.log"
trap 'rm -rf "\$mnt"; echo "unmount $1" >> "$W/appimage.log"; exit 0' HUP
echo "\$mnt"
while :; do sleep 0.05; done
EOF
  catalog "$1"; api "$1"
}
# A released runtime runs its HUP trap as retroforge-emu exits: wait for it, or a late "unmount" lands in
# the next case's log.
unmounted() { [ ! -f "$W/appimage.log" ] || [ "$(grep -c '^mount' "$W/appimage.log")" = "$(grep -c '^unmount' "$W/appimage.log")" ]; }
settle() { for _ in $(seq 60); do unmounted && return; sleep 0.05; done; }
icon_reset() { settle; reset; rm -f "$W/appimage.log"; : > "$W/mounts"; mkdir -p "$W/defs/dummy"; printf '{"format": "%s"}\n' "${1:-appimage}" > "$W/defs/dummy/emulator.json"; }
mounts_released() { settle; [ ! -s "$W/mounts" ] && [ -z "$(find "$W" -maxdepth 1 -name 'mnt.*')" ] && unmounted; }
icon_reset; mkappimage i1 png; run install dummy
[ "$RC" = 0 ] && pct_only && cmp -s "$D/dummy/icon.png" "$W/trees/i1/usr/share/icons/dummy.png" && [ "$(cat "$D/dummy/icon.tag")" = i1 ] \
  && ok "install: the PNG .DirIcon links to (two links) is copied as icon.png, icon.tag names the build" || bad "rc=$RC out=$OUT err=$ERR $(ls -A "$D/dummy" | tr '\n' ' ')"
[ "$(grep -c '^mount i1' "$W/appimage.log")" = 1 ] && mounts_released && ok "... mounted once, and released" || bad "log: $(tr '\n' ' ' < "$W/appimage.log") mounts: $(cat "$W/mounts")"
: > "$W/appimage.log"; run install dummy
[ "$RC" = 0 ] && [ ! -s "$W/appimage.log" ] && ok "the build already installed: not mounted again" || bad "rc=$RC log=$(cat "$W/appimage.log")"
mkappimage i2 svg; run install dummy
[ "$RC" = 0 ] && [ -f "$D/dummy/icon.svg" ] && [ ! -e "$D/dummy/icon.png" ] && [ "$(cat "$D/dummy/icon.tag")" = i2 ] \
  && ok "an update with an SVG icon: icon.svg, the old icon.png gone" || bad "rc=$RC $(ls -A "$D/dummy" | tr '\n' ' ')"
run rollback dummy
[ "$RC" = 0 ] && [ -z "$OUT" ] && cmp -s "$D/dummy/icon.png" "$W/trees/i1/usr/share/icons/dummy.png" && [ ! -e "$D/dummy/icon.svg" ] \
  && [ "$(cat "$D/dummy/icon.tag")" = i1 ] && mounts_released && ok "rollback: the previous build's icon is back, nothing on stdout" || bad "rc=$RC out=$OUT $(ls -A "$D/dummy" | tr '\n' ' ')"
icon_reset; mkappimage i3 outside; run install dummy
[ "$RC" = 0 ] && [ ! -e "$D/dummy/icon.png" ] && [ ! -e "$D/dummy/icon.svg" ] && [ "$(cat "$D/dummy/icon.tag")" = i3 ] && grep -q "no PNG or SVG" <<<"$ERR" \
  && ok "a .DirIcon linking out of the mount: no icon, and the build is not looked at again" || bad "rc=$RC err=$ERR $(ls -A "$D/dummy" | tr '\n' ' ')"
icon_reset; mkappimage i4 none; run install dummy
[ "$RC" = 0 ] && [ ! -e "$D/dummy/icon.png" ] && [ "$(cat "$D/dummy/icon.tag")" = i4 ] && mounts_released && ok "no .DirIcon: no icon, the install still succeeds" || bad "rc=$RC err=$ERR"
icon_reset binary; mkappimage i5 png; run install dummy
[ "$RC" = 0 ] && [ ! -e "$W/appimage.log" ] && [ ! -e "$D/dummy/icon.tag" ] && ok "a binary download (hakuX): never run, no icon" || bad "rc=$RC log=$(cat "$W/appimage.log" 2>&1)"
icon_reset; rm -f "$W/defs/dummy/emulator.json"; mkappimage i6 png; run install dummy
[ "$RC" = 0 ] && [ ! -e "$W/appimage.log" ] && ok "no definition: never run" || bad "rc=$RC"
icon_reset; mkappimage i7 png; printf '#!/bin/bash\nexit 1\n' > "$W/srv/i7.AppImage"; catalog i7; api i7; run install dummy
[ "$RC" = 0 ] && [ "$(readlink "$D/dummy/current")" = i7.AppImage ] && [ ! -e "$D/dummy/icon.tag" ] && grep -q "did not mount" <<<"$ERR" \
  && ok "an AppImage that does not mount: installed all the same, no icon (the next launch tries)" || bad "rc=$RC err=$ERR"
icon_reset; mkappimage i8 png; run install dummy; run remove dummy
[ ! -e "$D/dummy" ] && ok "remove takes the icon with the emulator's folder" || bad "left: $(ls -A "$D/dummy" 2>&1)"
settle; rm -rf "$W/defs"  # the cases below install plain bytes: no definition, never run

# =================================================================================================
CASE="rollback"
reset; latest_catalog; releases - "v2:02-01"; run install dummy
run rollback dummy
[ "$RC" = 2 ] && [ "$(current)" = v2.AppImage ] && ok "nothing to go back to (first install): exit 2, current unchanged" || bad "rc=$RC current=$(current)"
releases - "v3:03-01" "v2:02-01"; run install dummy
: > "$W/curl.log"; run rollback dummy
[ "$RC" = 0 ] && [ "$(current)" = v2.AppImage ] && [ -f "$D/dummy/v3.AppImage" ] && ok "back to v2, v3 kept" || bad "rc=$RC current=$(current) $ERR"
[ ! -s "$W/curl.log" ] && [ -z "$OUT" ] && ok "offline, nothing on stdout" || bad "curl ran or stdout: $OUT"
run list
[ "$(field installed)" = '"v2"' ] && [ "$(field previous)" = '"v3"' ] && ok "list: installed v2, previous v3" || bad "installed=$(field installed) previous=$(field previous)"
run rollback dummy
[ "$RC" = 0 ] && [ "$(current)" = v3.AppImage ] && [ -f "$D/dummy/v2.AppImage" ] && ok "a second rollback toggles back to v3" || bad "rc=$RC current=$(current)"
reset; latest_catalog; run rollback dummy
[ "$RC" = 2 ] && [ ! -e "$D/dummy" ] && ok "not installed: exit 2, creates nothing" || bad "rc=$RC"
run rollback ../dummy; [ "$RC" = 2 ] && ok "a path as the emulator: exit 2" || bad "rc=$RC"
reset; mkzip 2026.1 2026.1; zip_catalog 2026.1; run install tool; run rollback tool
[ "$RC" = 2 ] && [ -f "$T/Tool.sh" ] && ok "an unpacked folder has no rollback: exit 2, left alone" || bad "rc=$RC"

# =================================================================================================
CASE="check"
cfield() { python3 -c 'import json,sys; e=json.loads(sys.argv[1])["emulators"]["dummy"]; print(json.dumps(e[sys.argv[2]]))' "$OUT" "$1" 2>/dev/null; }
calls() { grep -c 'api.github.com' "$W/curl.log" 2>/dev/null || true; }
reset; latest_catalog; releases "v1:01-01" "v1:01-01" "v3:03-01" "v2:02-01"
run check
[ "$RC" = 0 ] && [ "$(cfield latest)" = '"v3"' ] && [ "$(cfield error)" = null ] && ok "JSON: latest v3, no error" || bad "rc=$RC out=$OUT $ERR"
[ -f "$W/home/.cache/retroforge/emu-check.json" ] && ! grep -q 'download/' "$W/curl.log" && ok "cached, nothing downloaded" || bad "no cache, or a download"
: > "$W/curl.log"; run check dummy
[ "$(cfield latest)" = '"v3"' ] && [ "$(calls)" = 0 ] && ok "within the hour: answered from the cache, no GitHub call" || bad "latest=$(cfield latest) calls=$(calls)"
run check dummy --refresh
[ "$(calls)" -gt 0 ] && ok "--refresh asks GitHub again" || bad "--refresh used the cache"
python3 -c 'import json,sys,time; p=sys.argv[1]; c=json.load(open(p)); c["dummy"]["at"]=time.time()-4000; json.dump(c, open(p,"w"))' "$W/home/.cache/retroforge/emu-check.json"
: > "$W/curl.log"; run check
[ "$(calls)" -gt 0 ] && [ "$(cfield latest)" = '"v3"' ] && ok "an answer older than an hour is asked again" || bad "stale cache used"
: > "$W/curl.log"; set_field dummy tag_pattern '"^v[12]$"'; run check
[ "$(calls)" -gt 0 ] && [ "$(cfield latest)" = '"v2"' ] && ok "a catalog (OTA) with another tag_pattern is asked again" || bad "latest=$(cfield latest) calls=$(calls)"
reset; latest_catalog; releases - "v3:03-01"; run install dummy
: > "$W/curl.log"; run check
[ "$(cfield latest)" = '"v3"' ] && [ "$(calls)" = 0 ] && ok "an install leaves its answer in the cache" || bad "latest=$(cfield latest) calls=$(calls)"
reset; latest_catalog; run check
[ "$RC" = 0 ] && [ "$(cfield latest)" = null ] && [ "$(cfield error)" != null ] && ok "GitHub fails: latest null, the error reported, exit 0" || bad "rc=$RC out=$OUT"
releases - "v3:03-01"; : > "$W/curl.log"; run check
[ "$(calls)" -gt 0 ] && [ "$(cfield latest)" = '"v3"' ] && ok "a failure is not cached: the next check asks again" || bad "latest=$(cfield latest) calls=$(calls)"
reset; latest_catalog; releases - "v3:03-01"; touch "$W/srv/ratelimit"; run check
[ "$(cfield latest)" = null ] && grep -q "try again in" <<<"$(cfield error)" && ok "rate limited: reported as the error, never as a version" || bad "out=$OUT"
reset; catalog v2; run check
[ "$(cfield latest)" = '"v2"' ] && [ ! -e "$W/curl.log" ] && ok "a pinned-only entry: its pin, no network" || bad "out=$OUT"
run check nosuch; [ "$RC" = 2 ] && ok "an emulator not in the catalog: exit 2" || bad "rc=$RC"
run check dummy --tested; [ "$RC" = 2 ] && ok "an unknown flag: exit 2" || bad "rc=$RC"

# =================================================================================================
CASE="unpacked archive: latest first install"
# PortMaster (D6): the first install takes upstream's newest, then PortMaster updates itself.
reset; mkzip 2026.1 2026.1; mkzip 2026.4 2026.4; zip_catalog 2026.1; set_field tool tag_pattern '"^2026\\.[0-9]+$"'
REL_ASSET=Tool.zip releases - "2026.4:04-01" "2026.1:01-01"
run install tool
[ "$RC" = 0 ] && [ "$(cat "$T/version")" = 2026.4 ] && ok "the first install unpacks the newest release (2026.4), not the pin" || bad "rc=$RC version=$(cat "$T/version" 2>/dev/null) $ERR"
: > "$W/curl.log"; run install tool
[ "$RC" = 0 ] && [ ! -s "$W/curl.log" ] && ok "installed: it updates itself, retroforge-emu asks nothing" || bad "rc=$RC"
reset; mkzip 2026.5 2026.1; zip_catalog 2026.1; set_field tool tag_pattern '"^2026\\.[0-9]+$"'
REL_ASSET=Tool.zip releases - "2026.5:05-01"
run install tool
[ "$RC" = 4 ] && [ ! -e "$T" ] && ok "an archive whose version file is not the tag being installed: exit 4" || bad "rc=$RC"

# =================================================================================================
CASE="remove"
reset; catalog v1; api v1; run install dummy
catalog v2; api v2; run install dummy
run remove dummy
[ "$RC" = 0 ] && [ ! -e "$D/dummy" ] && ok "removes the emulator's folder (every version)" || bad "rc=$RC left: $(ls "$D/dummy" 2>&1)"
run remove dummy
[ "$RC" = 0 ] && ok "removing what is not installed is not an error" || bad "exited $RC"
mkdir -p "$D/other"; touch "$D/other/keep"
run remove dummy
[ -f "$D/other/keep" ] && ok "other emulators are left alone" || bad "touched another emulator"

# =================================================================================================
# Remove levels (plan emulator-cleanup D2): --clean and --everything follow the definition's
# footprint (emu_footprint). The kinds nest (data inside settings, cache inside data: the deepest
# entry decides), a login link is unlinked and never followed, a link that is a real folder is kept
# at every level, empty vendor folders go, and ~/saves, ~/states, ~/bios are never touched.
CASE="remove levels"
H="$W/home"
footprint() {  # footprint <json>: the dummy's definition, holding only a footprint
  mkdir -p "$W/defs/dummy"
  printf '{"format": "appimage", "binary": "usr/bin/dummy", "args": ["{rom}"], "footprint": %s}\n' "$1" > "$W/defs/dummy/emulator.json"
}
FP='{"settings": [".config/dummy", ".local/share/Vendor/Dummy"],
     "cache": [".cache/dummy", {"path": "bios/Dummy/cache", "board": "gpu"}, ".local/share/Vendor/Dummy/hdd/cache"],
     "data": [".config/dummy/savestates", ".local/share/Vendor/Dummy/hdd"],
     "links": [{"at": ".config/dummy/SAVEDATA", "to": "saves/psx"}, {"at": ".config/dummy/STATES", "to": "states/psx"}]}'
home_tree() {
  reset; catalog v1; api v1; run install dummy
  mkdir -p "$H/.config/dummy/savestates" "$H/.config/dummy/STATES" "$H/.cache/dummy" "$H/bios/Dummy/cache" \
    "$H/.local/share/Vendor/Dummy/hdd/cache" "$H/saves/psx" "$H/states/psx" \
    "$H/.config/retroforge/emulators" "$H/.local/state/retroforge/restore" "$H/.config/retroforge/seed-board" "$H/.cache/retroforge"
  echo s > "$H/.config/dummy/x.ini"; echo st > "$H/.config/dummy/savestates/1.st"
  echo real > "$H/.config/dummy/STATES/old.st"; ln -s "$H/saves/psx" "$H/.config/dummy/SAVEDATA"
  echo c > "$H/.cache/dummy/c"; echo g > "$H/bios/Dummy/cache/g"; echo b > "$H/bios/scph1001.bin"
  echo hc > "$H/.local/share/Vendor/Dummy/hdd/cache/x"; echo cdrive > "$H/.local/share/Vendor/Dummy/hdd/c.img"
  echo log > "$H/.local/share/Vendor/Dummy/dummy.log"; echo save > "$H/saves/psx/game.srm"
  echo CPUS=big > "$H/.config/retroforge/emulators/dummy.conf"; echo '{}' > "$H/.local/state/retroforge/restore/dummy.json"
  echo single > "$H/.config/retroforge/seed-board/dummy"; echo other > "$H/.config/retroforge/emulators/other.conf"
  echo '{"dummy": {"latest": "v9"}, "other": {"latest": "v1"}}' > "$H/.cache/retroforge/emu-check.json"
}
gone() { local p; for p; do [ -e "$H/$p" ] || [ -L "$H/$p" ] && { echo "$p"; return 1; }; done; return 0; }
there() { local p; for p; do [ -e "$H/$p" ] || { echo "$p"; return 1; }; done; return 0; }
SHARED=(saves/psx/game.srm states/psx bios/scph1001.bin .config/retroforge/emulators/other.conf)

footprint "$FP"; home_tree
before="$(cd "$H" && find . | sort)"
run remove dummy --everything --dry-run
[ "$RC" = 0 ] && [ "$(cd "$H" && find . | sort)" = "$before" ] && [ -e "$D/dummy/current" ] \
  && ok "--dry-run changes nothing" || bad "rc=$RC err=$ERR"
python3 - "$OUT" <<'PY' && ok "--dry-run: JSON with each entry's kind and size, the real STATES folder named in a warning" || bad "$OUT"
import json, sys
r = json.loads(sys.argv[1])
kinds = {e["path"]: e["kind"] for e in r["entries"]}
assert r["level"] == "everything" and r["bytes"] == sum(e["bytes"] for e in r["entries"]) > 0
assert kinds[".config/dummy/savestates"] == "data" and kinds[".local/share/Vendor/Dummy/hdd/cache"] == "cache"
assert kinds[".config/dummy/SAVEDATA"] == "links"
files = {e["path"]: e["files"] for e in r["entries"]}
assert files[".config/dummy/SAVEDATA"] == 0 and files[".config/dummy/savestates"] == 1 and files[".cache/dummy"] == 1
assert ".config/dummy/STATES" not in kinds and any("STATES" in w for w in r["warnings"])
assert ".config/retroforge/emulators/dummy.conf" in kinds and any(e["kind"] == "download" for e in r["entries"])
assert not any(p.startswith(("saves", "states")) or p == "bios" for p in kinds)
PY
run remove dummy --clean --dry-run
python3 -c 'import json,sys; r=json.loads(sys.argv[1]); assert not any(e["kind"] == "data" for e in r["entries"])' "$OUT" \
  && ok "--clean --dry-run lists no data" || bad "$OUT"

run remove dummy --clean
miss="$(gone .config/dummy/x.ini .config/dummy/SAVEDATA .cache/dummy bios/Dummy/cache .local/share/Vendor/Dummy/hdd/cache \
  .local/share/Vendor/Dummy/dummy.log .config/retroforge/emulators/dummy.conf .local/state/retroforge/restore/dummy.json \
  .config/retroforge/seed-board/dummy)"
[ "$RC" = 0 ] && [ -z "$miss" ] && [ ! -e "$D/dummy" ] && ok "--clean: the download, settings, caches (one inside the data), links, RetroForge's own files" || bad "rc=$RC left: $miss err=$ERR"
kept="$(there .config/dummy/savestates/1.st .config/dummy/STATES/old.st .local/share/Vendor/Dummy/hdd/c.img "${SHARED[@]}")"
[ -z "$kept" ] && ok "--clean keeps the data inside the settings folder, the real STATES folder and the shared layout" || bad "removed: $kept"
grep -q STATES <<<"$ERR" && ok "--clean warns about the link that is a real folder" || bad "err=$ERR"
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); assert "dummy" not in c and "other" in c' "$H/.cache/retroforge/emu-check.json" \
  && ok "--clean drops the emulator's check cache entry, keeps the others" || bad "$(cat "$H/.cache/retroforge/emu-check.json")"

footprint "$FP"; home_tree
run remove dummy --everything
miss="$(gone .config/dummy/savestates .local/share/Vendor .cache/dummy bios/Dummy)"
[ "$RC" = 0 ] && [ -z "$miss" ] && ok "--everything: the data too; empty vendor and bios/<emulator> folders go" || bad "rc=$RC left: $miss"
kept="$(there .config/dummy/STATES/old.st .local/share .config bios "${SHARED[@]}")"
[ -z "$kept" ] && ok "--everything still keeps the real STATES folder (and its parent), the XDG roots and the shared layout" || bad "removed: $kept"

footprint "$FP"; home_tree; rm "$H/.config/dummy/SAVEDATA"; mkdir "$H/.config/dummy/SAVEDATA"; echo mine > "$H/.config/dummy/SAVEDATA/s.bin"
run remove dummy --everything
[ -f "$H/.config/dummy/SAVEDATA/s.bin" ] && ok "a SAVEDATA left as a real folder (the emulator ran before the link) is kept" || bad "removed"

FPK="${FP%\}}, \"keep\": [\".local/share/Vendor/Dummy/hdd/eeprom.bin\"]}"
footprint "$FPK"; home_tree; echo key > "$H/.local/share/Vendor/Dummy/hdd/eeprom.bin"
run remove dummy --everything --dry-run
python3 -c 'import json,sys; r=json.loads(sys.argv[1]); assert not any("eeprom" in e["path"] for e in r["entries"])' "$OUT" \
  && ok "--dry-run does not list a keep entry" || bad "$OUT"
run remove dummy --everything
[ "$RC" = 0 ] && [ -f "$H/.local/share/Vendor/Dummy/hdd/eeprom.bin" ] && gone .local/share/Vendor/Dummy/hdd/c.img .config/dummy/savestates >/dev/null \
  && ok "--everything: a keep entry stays inside the removed data folder, the rest goes" || bad "rc=$RC"

footprint "$FP"; home_tree; mkdir -p "$W/elsewhere/savestates"; echo x > "$W/elsewhere/savestates/a"; echo x > "$W/elsewhere/b"
rm -rf "$H/.config/dummy"; ln -s "$W/elsewhere" "$H/.config/dummy"
run remove dummy --clean
[ "$RC" = 0 ] && [ ! -L "$H/.config/dummy" ] && [ -f "$W/elsewhere/b" ] && [ -f "$W/elsewhere/savestates/a" ] \
  && ok "a footprint folder that is a symlink is unlinked, never followed" || bad "rc=$RC"
rm -rf "$W/elsewhere"

for b in '{"settings": [".config"]}' '{"settings": [".local/share"]}' '{"data": ["saves/psx"]}' '{"data": ["bios/Other/x"]}' \
         '{"settings": [".config/retroforge/x"]}' '{"settings": [".config/../x"]}' '{"settings": [".config/x*"]}' \
         '{"settings": ["/home/player/.config/x"]}' '{"settings": [".ssh/x"]}' '{"other": []}' \
         '{"settings": [".config/x"], "data": [".config/x"]}' '{"cache": [{"path": ".cache/x", "board": "npu"}]}'; do
  footprint "$b"; home_tree
  run remove dummy --everything
  [ "$RC" = 2 ] && [ -e "$D/dummy/current" ] && there "${SHARED[@]}" >/dev/null && ok "refused, nothing removed: $b" || bad "rc=$RC for $b"
done
rm -f "$W/defs/dummy/emulator.json"; home_tree
run remove dummy --clean
[ "$RC" = 2 ] && [ -e "$D/dummy/current" ] && ok "no definition: --clean refused (exit 2), the download stays" || bad "rc=$RC"
for args in "--clean --everything" "--force" "--dry-run --dry-run x"; do
  run remove dummy $args
  [ "$RC" = 2 ] && ok "remove dummy $args: exit 2" || bad "rc=$RC"
done
rm -rf "$W/defs/dummy"

# =================================================================================================
# Retired emulators (plan emulator-cleanup D3): no definition, their footprint in the retired list.
# `leftovers` names those that left files a remove can take; remove uses the same footprint; what they
# left in the shared layout ("shared") is reported and never removed.
CASE="retired emulators"
cat > "$W/retired.json" <<'EOF'
{"schema": 1, "emulators": {"oldemu": {"name": "Old Emu", "retired": "2026-11-01", "replaced_by": ["dummy"],
  "footprint": {"settings": [".config/oldemu"], "data": [".local/share/oldemu"],
                "links": [{"at": ".config/oldemu/Save Data", "to": "saves/psx"}]},
  "shared": ["saves/psx/OldEmu"]}}}
EOF
reset; mkdir -p "$H/.config/oldemu" "$H/saves/psx"; ln -s "$H/saves/psx" "$H/.config/oldemu/Save Data"
run leftovers
[ "$RC" = 0 ] && [ "$OUT" = '{"leftovers": {}}' ] && ok "an emptied folder and a login link are no leftover" || bad "rc=$RC out=$OUT"
mkdir -p "$H/saves/psx/OldEmu"; echo pak > "$H/saves/psx/OldEmu/pak"
run leftovers
[ "$OUT" = '{"leftovers": {}}' ] && ok "what only the shared layout holds is no leftover row (no level removes it)" || bad "out=$OUT"
echo cfg > "$H/.config/oldemu/old.cfg"; mkdir -p "$H/.local/share/oldemu" "$D/oldemu"; echo st > "$H/.local/share/oldemu/1.st"
echo bin > "$D/oldemu/1.AppImage"; echo x > "$H/saves/psx/game.srm"
run leftovers
python3 - "$OUT" <<'PY' && ok "leftovers: name, what remove --everything frees (download included), the shared folder named" || bad "$OUT"
import json, sys
r = json.loads(sys.argv[1])["leftovers"]["oldemu"]
assert r["name"] == "Old Emu" and r["replaced_by"] == ["dummy"] and r["files"] == 3 and r["bytes"] > 0
assert [e["path"] for e in r["shared"]] == ["saves/psx/OldEmu"] and r["shared"][0]["files"] == 1
PY
run remove oldemu --everything --dry-run
python3 -c 'import json,sys; r=json.loads(sys.argv[1]); assert [e["path"] for e in r["shared"]] == ["saves/psx/OldEmu"]; assert any(e["kind"] == "data" for e in r["entries"])' "$OUT" \
  && ok "the dry run uses the retired footprint and reports the shared folder" || bad "$OUT"
run remove oldemu --clean
[ "$RC" = 0 ] && [ ! -e "$H/.config/oldemu" ] && [ ! -e "$D/oldemu" ] && [ -f "$H/.local/share/oldemu/1.st" ] \
  && ok "remove --clean of a retired emulator: download and settings go, its data stays" || bad "rc=$RC err=$ERR"
run remove oldemu --everything
[ "$RC" = 0 ] && [ ! -e "$H/.local/share/oldemu" ] && [ -f "$H/saves/psx/OldEmu/pak" ] && [ -f "$H/saves/psx/game.srm" ] \
  && ok "remove --everything: the data too; the shared folder and saves are never removed" || bad "rc=$RC"
run leftovers
[ "$OUT" = '{"leftovers": {}}' ] && ok "nothing left to remove: no leftover" || bad "out=$OUT"
run remove gone --clean
[ "$RC" = 2 ] && ok "an emulator neither a definition nor the retired list knows: --clean refused" || bad "rc=$RC"
echo '{"schema": 1, "emulators": {"oldemu": {"name": "Old", "footprint": {}, "shared": ["home/x"]}}}' > "$W/retired.json"
run leftovers; rc1=$RC; run remove oldemu --clean
[ "$rc1" = 5 ] && [ "$RC" = 2 ] && ok "a shared path outside the shared layout: the list is refused" || bad "rc=$rc1/$RC"
echo '{"schema": 1, "emulators": {"oldemu": {"name": "Old", "footprint": {"settings": ["saves/psx"]}}}}' > "$W/retired.json"
run leftovers
[ "$RC" = 5 ] && ok "a retired footprint under the same rules as a definition's" || bad "rc=$RC"
rm -f "$W/retired.json"
run leftovers
[ "$RC" = 0 ] && [ "$OUT" = '{"leftovers": {}}' ] && ok "no retired list: no leftovers" || bad "rc=$RC out=$OUT"

# Empty data: --clean also takes a data folder that holds only empty folders, and the settings folder
# it was keeping; a data folder with a file or a symlink in it stays whole.
CASE="empty data"
footprint '{"settings": [".config/arq"], "data": [".config/arq/system", ".local/share/arq", ".local/share/full", ".local/share/linked"]}'
reset
mkdir -p "$H/.config/arq/system/a/b" "$H/.local/share/arq/x" "$H/.local/share/full/y" "$H/.local/share/linked"
echo s > "$H/.config/arq/frontend.cfg"; echo k > "$H/.local/share/full/y/1.srm"; ln -s /nowhere "$H/.local/share/linked/l"
run remove dummy --clean
[ "$RC" = 0 ] && [ ! -e "$H/.config/arq" ] && [ ! -e "$H/.local/share/arq" ] && [ -d "$H/.local/share" ] \
  && ok "empty data folders go, the settings folder holding one with them, never the root" || bad "rc=$RC err=$ERR $(cd "$H" && find . | sort | tr '\n' ' ')"
[ -f "$H/.local/share/full/y/1.srm" ] && [ -L "$H/.local/share/linked/l" ] \
  && ok "a data folder with a file or a symlink stays whole" || bad "$(cd "$H" && find . | sort | tr '\n' ' ')"
grep -q 'removed ~/.config/arq/system (data, empty)' <<<"$ERR" && ok "it says so" || bad "err=$ERR"
reset; mkdir -p "$H/.config/arq/system" "$H/.local/share/arq"
run remove dummy
[ -d "$H/.config/arq/system" ] && [ -d "$H/.local/share/arq" ] && ok "the download level leaves them" || bad "gone at download level"
rm -rf "$W/defs/dummy"

# Left behind: a catalog emulator with nothing installed whose footprint still holds files (a Delete
# that kept its settings) is a leftover too, "in_catalog": true, until it is downloaded again.
CASE="left behind"
footprint '{"settings": [".config/dummy"], "data": [".local/share/dummy"]}'
reset; catalog v1; api v1
mkdir -p "$H/.config/dummy" "$H/.local/share/dummy"
run leftovers
[ "$RC" = 0 ] && [ "$OUT" = '{"leftovers": {}}' ] && ok "not installed, only emptied folders: no leftover" || bad "rc=$RC out=$OUT"
run install dummy; echo s > "$H/.config/dummy/x.ini"; echo st > "$H/.local/share/dummy/1.st"
run leftovers
[ "$OUT" = '{"leftovers": {}}' ] && ok "installed: never a leftover" || bad "out=$OUT"
run remove dummy
run leftovers
python3 - "$OUT" <<'PY' && ok "Delete that kept its files: a leftover, in the catalog, its settings and data counted" || bad "$OUT"
import json, sys
r = json.loads(sys.argv[1])["leftovers"]["dummy"]
assert r["name"] == "Dummy" and r["in_catalog"] is True and r["retired"] is None and r["replaced_by"] == []
assert r["files"] == 2 and r["bytes"] > 0 and r["shared"] == []
PY
run remove dummy --clean
[ "$RC" = 0 ] && [ ! -e "$H/.config/dummy" ] && [ -f "$H/.local/share/dummy/1.st" ] \
  && ok "remove --clean with nothing installed: settings go, data stays" || bad "rc=$RC err=$ERR"
run leftovers
python3 -c 'import json,sys; assert json.loads(sys.argv[1])["leftovers"]["dummy"]["files"] == 1' "$OUT" \
  && ok "its data alone still makes it a leftover" || bad "$OUT"
run install dummy; run leftovers
[ "$OUT" = '{"leftovers": {}}' ] && ok "downloaded again: off the list" || bad "out=$OUT"
rm -rf "$W/defs/dummy"

# =================================================================================================
CASE="app feed"
# The nightly feed (APP FEED in retroforge-emu): `feed` resolves every app that follows upstream, and
# `updates` compares a device's installed builds against the published copy, one request in all.
FEEDF="$W/srv/ota.example-apps.json"
ufield() { python3 -c 'import json,sys; u=json.loads(sys.argv[1]); print(json.dumps(u["feed"] if sys.argv[2] == "feed" else u["updates"].get("dummy", {}).get(sys.argv[2])))' "$OUT" "$1" 2>/dev/null; }
nupdates() { python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["updates"]))' "$OUT" 2>/dev/null; }
publish() {  # publish <latest> [generated-offset-s] [key-json]: write the served feed for dummy
  python3 - "$FEEDF" "$W/catalog.json" "$1" "${2:-0}" "${3:-}" <<'PY'
import json, sys, time
path, cat, latest, off, key = sys.argv[1:]
e = json.load(open(cat))["emulators"]["dummy"]
key = key or json.dumps([e.get("github"), e.get("tag_pattern"), e.get("asset")])
json.dump({"schema": 1, "generated": int(time.time()) + int(off), "git": "abc1234",
           "apps": {"dummy": {"key": key, "latest": latest}}, "errors": {}}, open(path, "w"))
PY
}

reset; latest_catalog; releases "v1:01-01" "v1:01-01" "v3:03-01" "v2:02-01"
run feed
python3 - "$OUT" <<'PY' && ok "feed: schema 1, dummy's newest v3 with its catalog key, no errors" || bad "rc=$RC out=$OUT $ERR"
import json, sys
f = json.loads(sys.argv[1])
assert f["schema"] == 1 and isinstance(f["generated"], int) and f["errors"] == {}
assert f["apps"]["dummy"] == {"key": json.dumps(["example/dummy", "^v[0-9]+$", "^Dummy-arm64\\.AppImage$"]), "latest": "v3"}
PY
printf '%s' "$OUT" > "$W/prev.json"
reset; latest_catalog; run feed
[ "$RC" = 3 ] && [ -z "$OUT" ] && ok "feed: nothing resolves: exit 3, nothing printed to publish" || bad "rc=$RC out=$OUT"
run feed --previous "$W/prev.json"
[ "$RC" = 0 ] && python3 -c 'import json,sys; f=json.loads(sys.argv[1]); assert f["apps"]["dummy"]["latest"] == "v3" and "kept" in f["errors"]["dummy"]' "$OUT" \
  && ok "feed --previous: a failed app keeps last night's answer, and says so" || bad "rc=$RC out=$OUT"
set_field dummy tag_pattern '"^v[12]$"'; run feed --previous "$W/prev.json"
[ "$RC" = 3 ] && ok "feed --previous: not when the catalog key moved" || bad "rc=$RC out=$OUT"
reset; catalog v2; run feed
[ "$RC" = 3 ] && [ ! -e "$W/curl.log" ] && ok "feed: a pinned-only app is not in it (nothing to ask)" || bad "rc=$RC"

reset; latest_catalog; releases - "v2:02-01"; run install dummy
touch -h -d '-2 hours' "$D/dummy/current"
publish v3; : > "$W/curl.log"; run updates
[ "$RC" = 0 ] && [ "$(ufield installed)" = '"v2"' ] && [ "$(ufield latest)" = '"v3"' ] && [ "$(ufield feed)" = '"fresh"' ] \
  && ok "updates: installed v2, the feed says v3: listed" || bad "rc=$RC out=$OUT $ERR"
[ "$(grep -c . "$W/curl.log")" = 1 ] && grep -q 'https://ota.example/apps.json' "$W/curl.log" && ! grep -q api.github "$W/curl.log" \
  && ok "one request, to the feed; GitHub is never asked" || bad "calls: $(cat "$W/curl.log")"
grep -q -- '--proto =https' "$W/curl.log" && ok "the feed is fetched https only" || bad "not https only"
run list
[ "$(field newest)" = '"v3"' ] && ok "list: newest v3 from the kept feed, offline" || bad "newest=$(field newest)"
[ ! -e "$W/home/.local/share/retroforge" ] && ok "updates keeps no announced state: the shell decides what to post" || bad "state written"
publish v4; run updates
[ "$(ufield latest)" = '"v4"' ] && ok "a newer version in the feed is listed" || bad "out=$OUT"
rm -f "$FEEDF"; run updates
[ "$RC" = 0 ] && [ "$(ufield latest)" = '"v4"' ] && [ "$(ufield feed)" = '"cached"' ] && ok "feed unreachable: the kept copy answers" || bad "rc=$RC out=$OUT"
rm -f "$W/home/.cache/retroforge/app-feed.json"; run updates
[ "$RC" = 0 ] && [ "$OUT" = '{"feed": null, "updates": {}}' ] && ok "no feed at all: no update, exit 0" || bad "rc=$RC out=$OUT"
publish v3 0 '["example/dummy", "^v[12]$", "x"]'; run updates
[ "$OUT" = '{"feed": "fresh", "updates": {}}' ] && ok "an answer for another catalog key (another OTA) is ignored" || bad "out=$OUT"
publish v2; run updates
[ "$OUT" = '{"feed": "fresh", "updates": {}}' ] && ok "the feed names the installed build: nothing listed" || bad "out=$OUT"
publish 'v3/../x'; run updates
[ "$OUT" = '{"feed": "fresh", "updates": {}}' ] && ok "an unsafe tag in the feed is ignored" || bad "out=$OUT"
publish v1 -3600; run updates
[ "$(ufield latest)" = '"v1"' ] && ok "installed before the feed was generated: the feed's other tag is offered" || bad "out=$OUT"
touch -h "$D/dummy/current"; run updates
n="$(nupdates)"; run list
[ "$n" = 0 ] && [ "$(field newest)" = null ] \
  && ok "installed AFTER the feed was generated: its other tag is older, not offered (updates and list)" || bad "n=$n newest=$(field newest)"
printf '{"schema": 2, "apps": {}}' > "$FEEDF"; run updates
[ "$RC" = 0 ] && [ "$(ufield feed)" != '"fresh"' ] && ok "a feed that is not schema 1 is refused" || bad "out=$OUT"
echo 'OTA_URL=https://other.example' > "$W/ota.conf"; publish v9 60; mv "$FEEDF" "$W/srv/other.example-apps.json"
: > "$W/curl.log"; OTA_URL=""; run updates; OTA_URL=https://ota.example
grep -q 'https://other.example/apps.json' "$W/curl.log" && [ "$(ufield latest)" = '"v9"' ] \
  && ok "the host follows OTA_URL in /etc/retroforge/ota.conf" || bad "out=$OUT calls: $(cat "$W/curl.log")"
reset; latest_catalog; publish v3; run updates
[ "$OUT" = '{"feed": "fresh", "updates": {}}' ] && ok "nothing installed: nothing listed" || bad "out=$OUT"
reset; catalog v1; api v1; run install dummy; catalog v2; run updates
[ "$(ufield installed)" = '"v1"' ] && [ "$(ufield latest)" = '"v2"' ] && ok "a pinned-only app whose pin an OTA moved: listed with no feed" || bad "out=$OUT"
run updates --announce; [ "$RC" = 2 ] && ok "updates: any flag is exit 2" || bad "rc=$RC"
run feed --previous; [ "$RC" = 2 ] && ok "feed --previous without a file is exit 2" || bad "rc=$RC"


echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
