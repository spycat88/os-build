# emu_icon — an emulator's own icon, for OpenGamepadUI's loading screen: a game with no art of its
# own shows the icon of the emulator it runs in (OGUI patch 0043 asks the ROM library, which reads it
# here). Every AppImage carries its app icon at its root as .DirIcon (the AppImage spec): a link, or a
# chain of links, to a PNG or an SVG inside the image (ARMSX2 2.9: two links to a 512 px PNG; RPCS3:
# one link to an SVG). Never anything else in the image: ARMSX2's AppBanner.svg is PCSX2's wordmark.
#
# Copied out once per build into <EMU_DIR>/<emulator>/icon.png or icon.svg, with icon.tag naming the
# build it came from (written also when the build has no usable icon, so it is not looked for again):
# by retroforge-emu after an install or a rollback, which mounts the AppImage for it, and by
# retroforge-launch from the mount it makes for every run, for builds installed before this existed.
# Only for the formats that are mounted AppImages: a plain binary (hakuX) or an unpacked folder
# (PortMaster) has none, and running one with --appimage-mount would start it.
import json
import os

MOUNTED = ("appimage", "appimage-sharun")
NAMES = {"png": "icon.png", "svg": "icon.svg"}
STAMP = "icon.tag"
ICON_MAX = 1 << 20  # bytes: a 512 px PNG is ~100 KB


def tag_of(d):
    """The build `current` points at (<tag>.AppImage), or None."""
    current = os.path.join(d, "current")
    target = os.readlink(current) if os.path.islink(current) else ""
    return target[: -len(".AppImage")] if target.endswith(".AppImage") else None


def stale(d, tag):
    """Whether the icon in `d` is not (yet) the one of build `tag`."""
    try:
        with open(os.path.join(d, STAMP)) as f:
            return f.read(256).strip() != tag
    except OSError:
        return True


def kind(data):
    """"png" or "svg" from the file's bytes, else None."""
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    head = data[:4096].lstrip(b"\xef\xbb\xbf \t\r\n")
    if head.startswith((b"<?xml", b"<svg", b"<!--")) and b"<svg" in head:
        return "svg"
    return None


def write(path, data):
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, path)


def copy(root, d, tag, log):
    """Copy the mounted image's (`root`) .DirIcon into `d` for build `tag`. Never raises."""
    try:
        if not stale(d, tag):
            return
        real_root = os.path.realpath(root)
        src = os.path.realpath(os.path.join(root, ".DirIcon"))
        data, found = b"", None
        # Links resolved inside the mount only: a link out of it is no icon of this image.
        if src.startswith(real_root + os.sep) and os.path.isfile(src) and os.path.getsize(src) <= ICON_MAX:
            with open(src, "rb") as f:
                data = f.read(ICON_MAX + 1)
            found = kind(data)
        for k, name in NAMES.items():
            if k != found and os.path.lexists(os.path.join(d, name)):
                os.unlink(os.path.join(d, name))
        if found:
            write(os.path.join(d, NAMES[found]), data)
        else:
            log(f"{os.path.basename(d)} {tag}: no PNG or SVG .DirIcon")
        write(os.path.join(d, STAMP), f"{tag}\n".encode())
    except OSError as err:
        log(f"{os.path.basename(d)}: cannot copy its icon: {err}")


def refresh(root, d, log):
    """copy() for the build `current` points at, when its icon is not there yet. Never raises."""
    try:
        tag = tag_of(d)
    except OSError:
        return
    if tag is not None and stale(d, tag):
        copy(root, d, tag, log)


def from_image(emulator, d, data_dir, log):
    """Mount <d>/current (when the emulator's definition in `data_dir` says it is an AppImage) and
    copy its icon. Never raises: an install never fails over its icon."""
    try:
        tag = tag_of(d)
        if tag is None or not stale(d, tag):
            return
        with open(os.path.join(data_dir, emulator, "emulator.json")) as f:
            fmt = json.load(f).get("format")
    except (OSError, ValueError, AttributeError):
        return
    if fmt not in MOUNTED:
        return
    try:
        from launch_formats import AppImage

        class Mount(AppImage):
            # Never sweep: a game running from this AppImage holds a mount of it.
            def sweep_stale(self):
                pass

        mount = Mount(emulator, os.path.join(d, "current"))
        try:
            copy(mount.prepare(), d, tag, log)
        finally:
            mount.release()
    except Exception as err:  # launch_common.Exit, OSError: the mount did not come up
        log(f"{emulator}: no icon, the AppImage did not mount: {err}")
