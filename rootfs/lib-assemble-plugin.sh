#!/usr/bin/env bash
# retroforge read-only root assembler — stages `ogui-plugin`.
#
# SOURCED by rootfs/assemble-rootfs.sh, never executed.
#
# Runs on EVERY build, release included.
#
# Reads the assembler's globals rather than taking arguments -- $stage (the staged tree) and $ROOT
# (repo root).

# STAGE ogui-plugin — the RetroForge OpenGamepadUI plugin (ROM library, Main menu > Apps), copied as
# it is from apps/ogui-retroforge-plugin/plugin/ to /usr/share/retroforge/opengamepadui/plugins/
# retroforge/, read-only. OGUI loads it from there in place (packages/opengamepadui patch 0133),
# never from a copy in the player's home, so after an OS update or a channel switch the plugin is
# always the one the image was built with, whatever its plugin.version says.
plugin_src="$ROOT/apps/ogui-retroforge-plugin/plugin"
plugin_dst="$stage/usr/share/retroforge/opengamepadui/plugins/retroforge"
[ -f "$plugin_src/plugin.json" ] || {
  echo "plugin sources missing: ${plugin_src#"$ROOT"/}/plugin.json" >&2
  exit 1
}
echo "  injecting RetroForge OGUI plugin -> /usr/share/retroforge/opengamepadui/plugins/retroforge/"
rm -rf "$plugin_dst"
install -d -m 0755 "$plugin_dst"
install -m 0644 -t "$plugin_dst" "$plugin_src"/*
unset plugin_src plugin_dst
