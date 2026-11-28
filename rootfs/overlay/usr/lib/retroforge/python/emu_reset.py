# emu_reset — `retroforge-launch --reset <emulator>`: the emulator's own settings back to what RetroForge
# seeds, for a setting changed in the emulator that keeps it from starting (a renderer the GPU driver
# cannot run, crashing at start). The plugin's Apps page runs it (an emulator's Settings > Reset
# settings), never while a game runs.
#
# WHAT GOES: exactly the files the emulator's definition names, and nothing found by looking around.
# A settings folder can hold more than settings (PPSSPP's PSP/SAVEDATA next to PSP/SYSTEM, RPCS3's
# installed firmware under .config/rpcs3), so a folder is only removed when the definition lists it
# in "reset" (below). The files: every seed's destination, every achievements file, every
# system_settings file, and every options.json file ("{system}" paths for each system launch.conf
# gives the emulator). Then the options restore journal (emuopts): it holds the values a game-level
# override replaced, and the next launch would write them into the fresh files. And the seed-board
# record (launch_def), so the fresh seed is judged on this board.
#
#   "reset": [".config/retroarch/config",   in emulator.json: more paths under $HOME, files or
#             ".config/x/SYSTEM/*_x.ini"]   folders, removed whole (RetroArch: every core's options,
#                                           overrides and remaps; the others: their per-game settings).
#                                           At least three components, so no typo can name ~/.config
#                                           or ~/.local/share. A "*" (fnmatch, case-sensitive) only in
#                                           the last component, never alone: it matches FILES in that
#                                           folder (PPSSPP's per-game <GAMEID>_ppsspp.ini sit in
#                                           PSP/SYSTEM, next to PSP/SAVEDATA), never a folder.
#
# WHAT STAYS: saves, states, BIOS and firmware, everything the definition does not name; RetroForge's
# own choices (~/.config/retroforge/emulators/<emulator>.conf: fast cores and the Apps page options,
# applied again at the next launch, and each game's conf); the RetroAchievements sign-in
# (RetroForge's own file, written back at the next launch).
#
# The next launch seeds again (launch_def: a seed is copied when its destination is missing). A
# symlink is removed, never followed. A path that cannot be removed is reported and the others still
# go: exit 5 then, so the plugin says the reset did not finish.
import fnmatch
import os
import shutil

import emuopts
from launch_common import HOME

RESET_MIN_DEPTH = 3  # components of a "reset" path


def reset_entry_ok(path, safe_relative):
    """One "reset" path: relative, normalised, at least RESET_MIN_DEPTH components; a "*" only in the
    last one, which is never "*" alone; no other glob characters."""
    if not (safe_relative(path) and len(path.split("/")) >= RESET_MIN_DEPTH and "{" not in path):
        return False
    *parents, last = path.split("/")
    return (not any(c in p for p in parents for c in "*?[]") and not any(c in last for c in "?[]")
            and last.strip("*") != "")


def _matches(home, pattern):
    """The plain files (or symlinks) in the pattern's folder whose name it matches, as paths under home."""
    folder, name = os.path.split(pattern)
    try:
        entries = sorted(os.listdir(os.path.join(home, folder)))
    except (FileNotFoundError, NotADirectoryError):
        return []
    return [os.path.join(folder, e) for e in entries if fnmatch.fnmatchcase(e, name)
            and (os.path.islink(os.path.join(home, folder, e)) or os.path.isfile(os.path.join(home, folder, e)))]


def targets(definition, options, systems):
    """(files, folders): what a reset removes, as paths relative to $HOME, each once, sorted; a "reset"
    pattern stands for the files it matches now."""
    files = {s["to"] for s in definition["seed"]}
    files.update(e["file"] for e in definition["achievements"])
    for s in definition["system_settings"]:
        files.update(emuopts.expand_path(s["file"], systems))
    if options is not None:
        for f in options["files"].values():
            files.update(emuopts.expand_path(f["path"], systems))
    for pattern in (p for p in definition["reset"] if "*" in p):
        files.update(_matches(HOME, pattern))
    folders = {p for p in definition["reset"] if "*" not in p}
    inside = {p for p in files for d in folders if p == d or p.startswith(d + "/")}  # go with the folder
    return sorted(files - inside), sorted(folders)


def _remove(path, folder_ok):
    """-> True when something was removed. A symlink is unlinked, not followed; a folder only when
    the definition listed it. Raises OSError."""
    if os.path.islink(path) or os.path.isfile(path):
        os.unlink(path)
        return True
    if os.path.isdir(path):
        if not folder_ok:
            raise IsADirectoryError(f"{path} is a folder, not the settings file the definition names")
        shutil.rmtree(path)
        return True
    return False


def reset(emulator, definition, options, systems, state_dir, seed_board_dir, log):
    """Remove the emulator's settings (the header). -> the number of paths that could not be removed."""
    files, folders = targets(definition, options, systems)
    extra = [emuopts.journal_path(state_dir, emulator), os.path.join(seed_board_dir, emulator)]
    failed = 0
    for path, folder_ok in ([(os.path.join(HOME, p), False) for p in files]
                            + [(os.path.join(HOME, p), True) for p in folders]
                            + [(p, False) for p in extra]):
        try:
            if _remove(path, folder_ok):
                log(f"{emulator}: reset: removed {path}")
        except OSError as err:
            log(f"warning: {emulator}: reset: could not remove {path}: {err}")
            failed += 1
    return failed
