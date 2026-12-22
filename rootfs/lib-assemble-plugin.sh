#!/usr/bin/env bash
# retroforge read-only root assembler — stages `ogui-plugin`.
#
# SOURCED by rootfs/assemble-rootfs.sh, never executed.
#
# Runs on EVERY build, release included.
#
# Reads the assembler's globals rather than taking arguments -- $stage (the staged tree), $ROOT
# (repo root), $OUT (build outputs).

# STAGE ogui-plugin — the RetroForge OpenGamepadUI plugin (ROM library, Main menu > Apps), read-only
# in the image at /usr/share/retroforge/opengamepadui/plugins/retroforge.zip. OGUI mounts it from there
# in place (packages/opengamepadui patch 0133), never from a copy in the player's home, so after an OS
# update or a channel switch the plugin is always the one the image was built with, whatever its
# plugin.version says.
#
# Built by `make plugin` (a $(ROOTFS) prerequisite). Missing means a stale invocation bypassed make;
# fail rather than assemble an image whose library has no ROM tabs.
plugin_zip="$OUT/plugins/retroforge.zip"
[ -s "$plugin_zip" ] || {
  echo "plugin payload missing: ${plugin_zip#"$ROOT"/} (run: make plugin)" >&2
  exit 1
}
echo "  injecting RetroForge OGUI plugin -> /usr/share/retroforge/opengamepadui/plugins/retroforge.zip"
install -D -m 0644 "$plugin_zip" "$stage/usr/share/retroforge/opengamepadui/plugins/retroforge.zip"
unset plugin_zip
