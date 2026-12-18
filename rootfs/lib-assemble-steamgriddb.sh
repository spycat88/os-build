#!/usr/bin/env bash
# retroforge read-only root assembler — stages `steamgriddb-key`.
#
# SOURCED by rootfs/assemble-rootfs.sh, never executed.
#
# Runs on EVERY build, release included.
#
# Reads the assembler's globals rather than taking arguments -- $stage (the staged tree) -- and the
# environment make forwards: RETROFORGE_SGDB_KEY (dev.env.local on a host, a repository secret of the
# same name in CI; never in the repo).

# STAGE steamgriddb-key — RetroForge's SteamGridDB API key. The Steam cards ask SteamGridDB for the
# hero and logo of a game Valve has none for (steam_apps.gd fetch_sgdb; Fable Anniversary, user
# decision 2026-12-18). The plugin runs as the player, so the file is world-readable, as the
# ScreenScraper login is (lib-assemble-scraper.sh). A player's own key in
# ~/.config/retroforge/steamgriddb.key wins over it. Without one the image has none, those games
# keep Valve's store backdrop and their name, and the build says so rather than failing.
sgdb_key="/usr/share/retroforge/steamgriddb/key"
if [ -n "${RETROFORGE_SGDB_KEY:-}" ]; then
  case "$RETROFORGE_SGDB_KEY" in
    *[!A-Za-z0-9]*) echo "RETROFORGE_SGDB_KEY holds more than letters and digits" >&2; exit 1 ;;
  esac
  echo "  injecting the SteamGridDB API key -> $sgdb_key"
  install -d -m 0755 "$stage${sgdb_key%/*}"
  ( umask 022; printf '%s\n' "$RETROFORGE_SGDB_KEY" >"$stage$sgdb_key" )
else
  echo "  [WARN] no SteamGridDB API key (RETROFORGE_SGDB_KEY):"
  echo "  [WARN] Steam games Valve has no hero or logo for get none from SteamGridDB."
  rm -f "$stage$sgdb_key"
fi
unset sgdb_key
