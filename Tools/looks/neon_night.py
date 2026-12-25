#!/usr/bin/env python3
"""Makes GeopixProCapture/Looks/Neon_Night.cube, Geopix's own look for streets lit by neon and signs.

Not a copy of another look: every step below works on OKLab lightness, chroma and hue, so red, pink,
green and blue signs are treated alike. Needs numpy.

    python3 Tools/looks/neon_night.py GeopixProCapture/Looks/Neon_Night.cube
"""
import sys

import numpy as np

SIZE = 33
TO_LMS = np.array([[.4122214708, .5363325363, .0514459929], [.2119034982, .6806995451, .1073969566],
                   [.0883024619, .2817188376, .6299787005]])
TO_LAB = np.array([[.2104542553, .7936177850, -.0040720468], [1.9779984951, -2.4285922050, .4505937099],
                   [.0259040371, .7827717662, -.8086757660]])


def linear(s):
    return np.where(s <= .04045, s / 12.92, ((s + .055) / 1.055) ** 2.4)


def display(x):
    x = np.clip(x, 0, 1)
    return np.where(x <= .0031308, 12.92 * x, 1.055 * np.maximum(x, 1e-9) ** (1 / 2.4) - .055)


def to_lab(srgb):
    return np.cbrt(linear(srgb) @ TO_LMS.T) @ TO_LAB.T


def to_linear(lab):
    return (lab @ np.linalg.inv(TO_LAB).T) ** 3 @ np.linalg.inv(TO_LMS).T


def step(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def near(hue, centre, width):
    """1 at a hue, 0 from `width` degrees away."""
    d = np.abs((hue - centre + 180) % 360 - 180)
    return np.where(d < width, .5 + .5 * np.cos(np.pi * d / width), 0)


def look(srgb):
    lab = to_lab(srgb)
    light, chroma = lab[..., 0], np.hypot(lab[..., 1], lab[..., 2])
    hue = np.degrees(np.arctan2(lab[..., 2], lab[..., 1])) % 360
    coloured = step(.06, .2, chroma)

    # Deep blacks; the light of a sign keeps its level and the tubes stay white.
    new = light * (1 - .38 * (1 - step(.08, .62, light)) * (1 - .55 * coloured))
    new *= 1 + .05 * coloured * step(.3, .5, light) * (1 - step(.7, .85, light))
    new -= .02 * (1 - step(0, .3, light)) * step(0, .05, light)
    new += .03 * step(.6, .9, light) * (1 - step(.9, 1, light))
    new = np.clip(new, 0, 1)

    skin = near(hue, 55, 28) * step(.03, .06, chroma) * (1 - step(.11, .16, chroma)) \
        * step(.35, .5, light) * (1 - step(.9, .97, light))
    # Pinkish red turns to vermilion, green gets purer, cyan more electric; pink stays pink.
    turn = 9 * near(hue, 22, 75) + 6 * near(hue, 130, 45) + 12 * near(hue, 215, 60)
    gain = 1 + .62 * (1 - .9 * skin) * step(.015, .09, chroma) * (1 - .45 * step(.2, .32, chroma))
    angle = np.radians(hue + turn * step(.02, .12, chroma) * (1 - .9 * skin))
    a, b = chroma * gain * np.cos(angle), chroma * gain * np.sin(angle)

    # Wet asphalt and concrete go teal.
    grey = (1 - step(.02, .10, chroma)) * step(.04, .22, light) * (1 - step(.45, .85, light))
    a, b = a - .032 * grey, b - .026 * grey

    # Too much colour for sRGB: less of it, instead of a clipped channel that shifts the hue.
    def fits(share):
        rgb = to_linear(np.stack([new, a * share, b * share], -1))
        return (rgb.min(-1) > -.004) & (rgb.max(-1) < 1.004)
    low, high = np.zeros_like(new), np.ones_like(new)
    for _ in range(14):
        middle = (low + high) / 2
        ok = fits(middle)
        low, high = np.where(ok, middle, low), np.where(ok, high, middle)
    low = np.where(fits(np.ones_like(new)), 1, low)
    return display(to_linear(np.stack([new, a * low, b * low], -1)))


def smooth(change):
    """No steps between neighbouring colours."""
    for axis in range(3):
        padded = np.concatenate([change.take([0], axis), change, change.take([-1], axis)], axis)
        n = change.shape[axis]
        change = (padded.take(range(n), axis) + 2 * padded.take(range(1, n + 1), axis) + padded.take(range(2, n + 2), axis)) / 4
    return change


def cube():
    line = np.linspace(0, 1, SIZE)
    blue, green, red = np.meshgrid(line, line, line, indexing="ij")
    grid = np.stack([red, green, blue], -1)
    out = np.clip(grid + smooth(look(grid) - grid), 0, 1)
    out[0, 0, 0], out[-1, -1, -1] = 0, 1
    return out


if __name__ == "__main__":
    with open(sys.argv[1], "w") as f:
        f.write(f'TITLE "GeoPix Neon_Night"\nLUT_3D_SIZE {SIZE}\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n')
        for r, g, b in cube().reshape(-1, 3):
            f.write(f"{r:.6f} {g:.6f} {b:.6f}\n")
