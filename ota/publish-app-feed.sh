#!/usr/bin/env bash
# retroforge app feed publisher: puts apps.json at the root of the OTA bucket, where every device's
# `retroforge-emu updates` reads it (docs/ota.md "App update feed").
#
#   ota/publish-app-feed.sh <apps.json>
#
# Run by .github/workflows/app-feed.yml every night, after `retroforge-emu feed` wrote the file.
# Needs the R2_* variables ota/lib-rclone.sh documents (r2_env).
#
# The feed is a HINT, not a trust boundary: a device that acts on it still resolves the build from
# GitHub itself and checks GitHub's digest before installing anything. So this script's gates are
# about not publishing something USELESS, not something dangerous: it refuses a file that is not a
# schema 1 feed with at least one app, writes it with Cache-Control: no-cache (it changes in place every
# night, like a channel's latest.json), and reads it back through the public URL to catch a cache or
# an R2_PUBLIC_BASE that is not this bucket.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FEED="${1:-}"

log()  { printf '[app-feed] %s\n' "$*" >&2; }
die()  { printf '[app-feed] %s\n' "$*" >&2; exit 1; }

[ -n "$FEED" ] || die "usage: $0 <apps.json>"
[ -f "$FEED" ] || die "no such file: $FEED"

# The same shape retroforge-emu's valid_feed() accepts, plus at least one app: an empty feed would
# tell every device "no update" until the next night.
python3 - "$FEED" <<'PY' || die "$FEED is not a schema 1 app feed with at least one app"
import json, sys
f = json.load(open(sys.argv[1]))
assert f.get("schema") == 1 and isinstance(f.get("generated"), int)
assert isinstance(f.get("apps"), dict) and f["apps"]
for emu, a in f["apps"].items():
    assert isinstance(a, dict) and isinstance(a.get("key"), str) and isinstance(a.get("latest"), str), emu
PY
GENERATED="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["generated"])' "$FEED")"

. "$ROOT/ota/lib-rclone.sh"
r2_env
BASE_URL="${R2_PUBLIC_BASE%/}"
RCLONE="$(rclone_bin)"

log "uploading apps.json ($(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["apps"]))' "$FEED") apps)"
"$RCLONE" copyto --retries 5 \
  --header-upload "Cache-Control: no-cache" --header-upload "Content-Type: application/json" \
  "$FEED" "r2:$R2_BUCKET/apps.json" || die "could not write apps.json; devices keep last night's"

log "reading apps.json back over HTTPS"
served="$(curl -fsS --max-time 30 "$BASE_URL/apps.json" || true)"
[ -n "$served" ] || die "apps.json was written but does not come back from $BASE_URL/apps.json"
got="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("generated"))' "$served" 2>/dev/null || true)"
[ "$got" = "$GENERATED" ] || die "the served apps.json is not the one just written (generated $got, wrote $GENERATED): a cache rule overrides no-cache?"
log "published: $BASE_URL/apps.json"
