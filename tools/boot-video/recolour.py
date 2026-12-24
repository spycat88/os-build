#!/usr/bin/env python3
"""Recolour OpenGamepadUI's boot video: its red (239,76,72) becomes another colour.

Reads yuv420p frames (BT.601, limited range, as the Theora decoder gives them) on
stdin and writes yuv420p frames on stdout. The video is the red logo over black,
with white and grey parts. Each pixel is taken as a*red + grey and rebuilt as
a*target + grey, so only the red changes.

The red coverage a comes from luma, which is full resolution. Chroma is only half
resolution: taken from chroma, a red edge over black gets a rim of the red's luma
left over as grey, a light outline the old red hid and a dark colour shows. Where a
2x2 block's mean luma is all accounted for by its chroma, the block is red over
black and a is the luma alone. Where it is not (grey or white is in the block or
next to it), a is the chroma's coverage fitted to luma by a guided filter, and
never more than the luma allows.

How packages/opengamepadui/boot-video-1d2939.ogv was made from upstream v0.47.0's
assets/videos/boot.ogv (1920x1080, 30000/1001 fps, 85 frames):

  ffmpeg -i boot.ogv -fps_mode passthrough -f rawvideo -pix_fmt yuv420p - \\
    | python3 recolour.py 1920 1080 1D2939 \\
    | ffmpeg -f rawvideo -pix_fmt yuv420p -s 1920x1080 -framerate 30000/1001 -i - \\
        -i boot.ogv -map 0:v -map 1:a -c:v libtheora -q:v 8 -c:a copy boot-video-1d2939.ogv

The encoder was FFmpeg 9.0.2's libtheora. Ubuntu 24.04's ffmpeg 6.1 with libtheora
1.1.1 wrote empty packets for five of the 85 frames (each frame held one too long).
"""
import sys

import numpy as np

RADIUS = 3  # guided filter window, (2*RADIUS+1)^2 pixels
EPS = 4.0  # guided filter regulariser, in luma steps squared


def yuv(r: float, g: float, b: float) -> tuple[float, float, float]:
    return (16 + (65.481 * r + 128.553 * g + 24.966 * b) / 255,
            128 + (-37.797 * r - 74.203 * g + 112 * b) / 255,
            128 + (112 * r - 93.786 * g - 18.214 * b) / 255)


def box(x: np.ndarray, r: int) -> np.ndarray:
    k = 2 * r + 1
    p = np.pad(x, ((r + 1, r), (r + 1, r)), mode="edge").cumsum(0).cumsum(1)
    return (p[k:, k:] - p[:-k, k:] - p[k:, :-k] + p[:-k, :-k]) / (k * k)


def up2(x: np.ndarray) -> np.ndarray:
    """Bilinear 2x, chroma sited at the centre of each 2x2 block (as Theora's)."""
    p = np.pad(x, 1, mode="edge")
    rows = np.empty((2 * x.shape[0], x.shape[1] + 2), np.float32)
    rows[0::2] = 0.75 * p[1:-1] + 0.25 * p[:-2]
    rows[1::2] = 0.75 * p[1:-1] + 0.25 * p[2:]
    o = np.empty((rows.shape[0], 2 * x.shape[1]), np.float32)
    o[:, 0::2] = 0.75 * rows[:, 1:-1] + 0.25 * rows[:, :-2]
    o[:, 1::2] = 0.75 * rows[:, 1:-1] + 0.25 * rows[:, 2:]
    return o


def main() -> None:
    w, h, target = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3].lstrip("#")
    yr, ur, vr = yuv(239, 76, 72)
    yt, ut, vt = yuv(*(int(target[i:i + 2], 16) for i in (0, 2, 4)))
    cr = np.array([ur - 128, vr - 128])
    ys, cs = w * h, w * h // 4
    inp, out = sys.stdin.buffer, sys.stdout.buffer
    while True:
        buf = inp.read(ys + 2 * cs)
        if len(buf) < ys + 2 * cs:
            break
        d = np.frombuffer(buf, np.uint8)
        y = d[:ys].reshape(h, w).astype(np.float32)
        u = d[ys:ys + cs].reshape(h // 2, w // 2).astype(np.float32) - 128
        v = d[ys + cs:].reshape(h // 2, w // 2).astype(np.float32) - 128
        ac = np.clip((u * cr[0] + v * cr[1]) / (cr @ cr), 0, 1)  # coverage, from chroma
        lum = (y - 16) / (yr - 16)  # coverage if the rest is black, from luma
        # Guided filter: coverage as a local linear function of luma.
        p = up2(ac)
        ml, mp = box(lum, RADIUS), box(p, RADIUS)
        k = (box(lum * p, RADIUS) - ml * mp) / (box(lum * lum, RADIUS) - ml * ml + EPS / (yr - 16) ** 2)
        guided = np.clip(np.minimum(box(k, RADIUS) * lum + box(mp - k * ml, RADIUS), lum), 0, 1)
        # Blocks (and their neighbours) whose luma is more than their chroma's red: grey is there.
        lh = lum.reshape(h // 2, 2, w // 2, 2).mean(axis=(1, 3))
        gh = np.pad(np.clip((lh - ac - 0.05) / 0.15, 0, 1), 1, mode="edge")
        gh = np.maximum.reduce([gh[i:i + h // 2, j:j + w // 2] for i in range(3) for j in range(3)])
        g = np.repeat(np.repeat(gh, 2, 0), 2, 1)
        a = np.clip((1 - g) * lum + g * guided, 0, 1)
        ah = a.reshape(h // 2, 2, w // 2, 2).mean(axis=(1, 3))
        for plane in (y - a * (yr - yt), ah * (ut - 128) + 128, ah * (vt - 128) + 128):
            out.write(np.clip(plane + 0.5, 0, 255).astype(np.uint8).tobytes())


if __name__ == "__main__":
    main()
