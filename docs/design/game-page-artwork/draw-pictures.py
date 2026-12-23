"""Draws the made-up games' pictures of the canvas "RuyaOS Game Page Artwork" (RUY-2141). Original work, no sources.

usage: python -I draw-pictures.py <out-folder> <folder with Inter-Bold.ttf> [snap]
"""
import math
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT, FONTS = sys.argv[1], sys.argv[2]
ONLY = sys.argv[3] if len(sys.argv) > 3 else ""  # "snap": only the pixel picture


def rgb(h):
    return np.array([int(h[i:i + 2], 16) for i in (1, 3, 5)], float)


def sky(w, h, stops):
    t = np.linspace(0, 1, h)
    xs = [s[0] for s in stops]
    cols = np.array([rgb(s[1]) for s in stops])
    g = np.stack([np.interp(t, xs, cols[:, i]) for i in range(3)], 1)
    return np.repeat(g[:, None, :], w, 1)


def glow(a, cx, cy, r, col, k=1.0):
    h, w = a.shape[:2]
    y, x = np.mgrid[0:h, 0:w]
    d = np.hypot(x - cx, y - cy) / r
    m = np.clip(1 - d, 0, 1) ** 2 * k
    return a + (rgb(col) - a) * m[..., None]


def disc(a, cx, cy, r, light, dark, lx=-0.4, ly=-0.5):
    h, w = a.shape[:2]
    y, x = np.mgrid[0:h, 0:w]
    dx, dy = (x - cx) / r, (y - cy) / r
    d = np.hypot(dx, dy)
    m = np.clip((1 - d) * r, 0, 1)
    s = np.clip(0.55 - (dx * -lx + dy * -ly) * 0.75, 0, 1)
    band = 0.06 * np.sin((dy * 9 + dx * 2) * 2.2)
    c = rgb(dark) + (rgb(light) - rgb(dark)) * np.clip(s + band, 0, 1)[..., None]
    return a + (c - a) * m[..., None]


def noise(w, seed, octaves, rough=0.5):
    r = np.random.default_rng(seed)
    x = np.arange(w)
    v = np.zeros(w)
    amp = 1.0
    for f in octaves:
        p = r.uniform(-1, 1, f + 3)
        v += amp * np.interp(x / w * f, np.arange(f + 3), p)
        amp *= rough
    return v


def ridge(a, base, amp, seed, top, bottom, octaves=(4, 9, 20, 46, 110), depth=None):
    h, w = a.shape[:2]
    line = base + amp * noise(w, seed, octaves)
    y = np.arange(h)[:, None]
    m = np.clip(y - line[None, :], 0, 1)
    d = np.clip((y - line[None, :]) / (depth or h * 0.4), 0, 1)
    c = rgb(top) + (rgb(bottom) - rgb(top)) * d[..., None]
    return a + (c - a) * m[..., None], line


def draw(a, fn, blur=0):
    im = Image.fromarray(np.clip(a, 0, 255).astype("uint8")).convert("RGBA")
    big = Image.new("RGBA", (im.width * 2, im.height * 2), (0, 0, 0, 0))
    fn(ImageDraw.Draw(big))
    lay = big.resize(im.size, Image.LANCZOS)
    if blur:
        lay = lay.filter(ImageFilter.GaussianBlur(blur))
    return np.array(Image.alpha_composite(im, lay).convert("RGB"), float)


def stars(a, n, seed, ymax):
    r = np.random.default_rng(seed)
    h, w = a.shape[:2]

    def f(d):
        for _ in range(n):
            x, y, s = r.uniform(0, 2 * w), r.uniform(0, 2 * h * ymax), r.choice([1, 1, 2, 3])
            d.ellipse([x - s, y - s, x + s, y + s], fill=(255, 255, 255, int(r.uniform(70, 230))))
    return draw(a, f)


def meteor(a, x, y, length, wdt=5, ang=2.5, col=(255, 236, 200)):
    def f(d):
        n = 60
        for i in range(n):
            t = i / n
            px, py = 2 * (x + math.cos(ang) * -length * t), 2 * (y + math.sin(ang) * -length * t)
            s = wdt * (1 - t)
            d.ellipse([px - s, py - s, px + s, py + s], fill=col + (int(235 * (1 - t) ** 1.6),))
    return draw(glow(a, x, y, 60, "#fff2d0", 0.8), f)


def lettering(a, lines, y, size, fill=(255, 255, 255), track=0):
    font = ImageFont.truetype(os.path.join(FONTS, "Inter-Bold.ttf"), size * 2)
    w = a.shape[1]

    def f(d, c):
        yy = y * 2
        for ln in lines:
            tw = d.textlength(ln, font=font)
            d.text(((2 * w - tw) / 2, yy), ln, font=font, fill=c)
            yy += size * 2 * 1.02
    a = draw(a, lambda d: f(d, (0, 0, 0, 150)), 10)
    return draw(a, lambda d: f(d, fill + (255,)))


def grain(a, seed=1, k=2.2):
    r = np.random.default_rng(seed)
    return a + r.normal(0, k, a.shape[:2])[..., None]


def save(a, name, q=84):
    im = Image.fromarray(np.clip(a, 0, 255).astype("uint8"))
    im.save(os.path.join(OUT, name + ".webp"), quality=q, method=6)
    print(name, im.size, os.path.getsize(os.path.join(OUT, name + ".webp")) // 1024, "KB")


def walker(a, x, foot, s, col=(8, 10, 26), lamp=True):
    """A cloaked figure with a lantern, `s` high."""
    def f(d):
        p = lambda u, v: (2 * (x + u * s), 2 * (foot - v * s))
        d.polygon([p(-.17, 0), p(-.13, .5), p(-.06, .78), p(.06, .78), p(.13, .5), p(.2, 0)], fill=col + (255,))
        d.ellipse([*p(-.09, 1.0), *p(.09, .76)], fill=col + (255,))
        d.polygon([p(-.11, .86), p(0, 1.09), p(.1, .82)], fill=col + (255,))
        d.line([p(.08, .6), p(.33, .52)], fill=col + (255,), width=max(2, int(s * .09)))
        d.line([p(-.2, 0), p(-.28, .95)], fill=col + (255,), width=max(2, int(s * .05)))
    a = draw(a, f)
    if lamp:
        a = glow(a, x + .35 * s, foot - .43 * s, s * 1.5, "#ffb45a", .55)
        a = draw(a, lambda d: d.ellipse([2 * (x + .28 * s), 2 * (foot - .5 * s), 2 * (x + .42 * s), 2 * (foot - .36 * s)], fill=(255, 240, 200, 255)))
    return a


def starfall(w, h, wide=True, pal=0, seed=0):
    P = [("#0c1033", "#3b2a78", "#c4568c", "#ffb27a"), ("#041c2e", "#0f4c63", "#3fa09a", "#f3dfa0"),
         ("#1b0b2b", "#5a1d5e", "#d2503f", "#ffc36b"), ("#0a1424", "#1d3358", "#5d78b0", "#dfe6ff")][pal]
    a = sky(w, h, [(0, P[0]), (.38, P[1]), (.62, P[2]), (.75, P[3]), (1, P[3])])
    a = stars(a, 420 if wide else 260, 3 + seed, .55)
    px, py, pr = (w * .72, h * .30, h * .20) if wide else (w * .62, h * .40, w * .27)
    a = glow(a, px, py, pr * 2.6, P[2], .55)
    a = disc(a, px, py, pr, "#ffd9b0", P[1])

    def ring(d):
        for i, al in ((0, 200), (9, 120), (20, 70)):
            rx, ry = (pr * 1.75 + i) * 2, (pr * .34 + i * .3) * 2
            d.arc([2 * px - rx, 2 * py - ry, 2 * px + rx, 2 * py + ry], -28, 208, fill=(255, 226, 196, al), width=7)
    a = draw(a, ring)
    for i, (mx, my, ml) in enumerate([(.42, .2, .24), (.55, .11, .14), (.9, .14, .18), (.33, .33, .12)]):
        a = meteor(a, w * mx, h * my, w * ml * (1 if wide else 1.5), 6 - i)
    g = 1.0 if wide else .8
    a, _ = ridge(a, h * .66, h * .07 * g, 11 + seed, P[2], P[3], depth=h * .2)
    a, _ = ridge(a, h * .73, h * .07 * g, 23 + seed, P[1], P[2], depth=h * .25)
    a, _ = ridge(a, h * .82, h * .055 * g, 37 + seed, "#171a46", P[1], depth=h * .35)
    a, ln = ridge(a, h * .91, h * .035 * g, 51 + seed, "#080a1c", "#05060f", octaves=(3, 7, 18, 60))
    fx = w * (.66 if wide else .36)
    a = walker(a, fx, ln[int(fx)] + 6, h * (.17 if wide else .15))
    return a


def harbor(w, h, wide=True):
    a = sky(w, h, [(0, "#a9d8f5"), (.35, "#dff1fb"), (.56, "#fffaf0"), (.561, "#bfe3ea"), (1, "#5fb2c4")])
    sx, sy = (w * .56, h * .28) if wide else (w * .35, h * .36)
    a = glow(a, sx, sy, h * .5, "#fffdf0", .95)
    a = glow(a, sx, sy, h * .1, "#ffffff", 1)
    r = np.random.default_rng(5)

    def clouds(d):
        for _ in range(9 if wide else 5):
            cx, cy = r.uniform(0, 2 * w), r.uniform(.08, .42) * 2 * h
            for _ in range(11):
                q = r.uniform(.03, .07) * 2 * h
                ox, oy = cx + r.normal(0, .1) * h * 2, cy + r.normal(0, .012) * h * 2
                d.ellipse([ox - q * 1.6, oy - q * .55, ox + q * 1.6, oy + q * .55], fill=(255, 255, 255, 120))
    a = draw(a, clouds, 7)
    a, _ = ridge(a, h * .55, h * .018, 8, "#a9cbd6", "#a9cbd6", octaves=(5, 11, 30), depth=h)
    m = np.zeros(a.shape[:2])
    m[int(h * .575):] = 1
    sea = sky(w, h, [(0, "#9fd6e0"), (.57, "#a5dbe3"), (.75, "#5cb3c6"), (1, "#2f8aa6")])
    a = a * (1 - m[..., None]) + sea * m[..., None]

    def glints(d):
        for _ in range(520):
            y = r.uniform(.585, 1)
            x = sx / w + r.normal(0, .05 + (y - .57) * .5)
            q = (y - .5) * 60
            d.line([2 * (x * w - q), 2 * y * h, 2 * (x * w + q), 2 * y * h], fill=(255, 255, 255, 120), width=int(2 + (y - .57) * 9))
    a = draw(a, glints)

    def boats(d):
        for bx, by, s in ([(.47, .63, .06), (.63, .605, .035), (.37, .60, .028)] if wide else [(.3, .66, .07), (.55, .61, .035)]):
            X, Y, S = 2 * bx * w, 2 * by * h, 2 * s * h
            d.polygon([(X, Y - S * 1.7), (X, Y - S * .12), (X + S * .8, Y - S * .12)], fill=(255, 255, 255, 255))
            d.polygon([(X - S * .06, Y - S * 1.5), (X - S * .06, Y - S * .12), (X - S * .5, Y - S * .12)], fill=(240, 106, 84, 255))
            d.polygon([(X - S * .7, Y), (X + S * .9, Y), (X + S * .6, Y + S * .24), (X - S * .5, Y + S * .24)], fill=(38, 62, 88, 255))
    a = draw(a, boats)
    lx, lb = (w * .82, h * .60) if wide else (w * .72, h * .62)

    def cliff(d):
        pts = [(lx - .16 * h, lb + .12 * h), (lx - .12 * h, lb + .03 * h), (lx - .05 * h, lb), (lx + .1 * h, lb - .01 * h), (lx + .24 * h, lb - .05 * h),
               (w + 10, lb - .09 * h), (w + 10, h + 10), (lx - .3 * h, h + 10), (lx - .24 * h, lb + .24 * h)]
        d.polygon([(2 * x, 2 * y) for x, y in pts], fill=(92, 138, 96, 255))
        q = [(x - .01 * h, y + .035 * h) for x, y in pts]
        d.polygon([(2 * x, 2 * y) for x, y in q], fill=(140, 118, 98, 255))
        q = [(x + .05 * h, y + .10 * h) for x, y in pts]
        d.polygon([(2 * x, 2 * y) for x, y in q], fill=(108, 88, 78, 255))
        s = .40 * h
        def T(u, v):
            return (2 * (lx + u * s), 2 * (lb + .01 * h - v * s))
        d.polygon([T(-.13, 0), T(-.08, .8), T(.08, .8), T(.13, 0)], fill=(252, 250, 246, 255))
        for i in range(3):
            v0, v1 = .1 + i * .27, .23 + i * .27
            k0, k1 = .13 - .05 * v0 / .8, .13 - .05 * v1 / .8
            d.polygon([T(-k0, v0), T(-k1, v1), T(k1, v1), T(k0, v0)], fill=(226, 78, 62, 255))
        d.rectangle([*T(-.11, .84), *T(.11, .8)], fill=(40, 52, 70, 255))
        d.rectangle([*T(-.065, .96), *T(.065, .84)], fill=(255, 236, 150, 255))
        d.polygon([T(-.09, .96), T(0, 1.08), T(.09, .96)], fill=(226, 78, 62, 255))
        d.rectangle([*T(.2, .2), *T(.55, 0)], fill=(250, 246, 238, 255))
        d.polygon([T(.16, .2), T(.375, .36), T(.59, .2)], fill=(214, 92, 70, 255))
    a = draw(a, cliff)
    return a


def lumen(w, h, wide=True):
    a = sky(w, h, [(0, "#020b12"), (.5, "#06303a"), (1, "#021016")])
    cx, cy = (w * .68, h * .5) if wide else (w * .5, h * .5)
    a = glow(a, cx, cy, h * .75, "#1ec8b0", .75)
    a = glow(a, cx, cy, h * .28, "#d8fff0", .8)
    r = np.random.default_rng(9)

    def crystals(d):
        for _ in range(46 if wide else 26):
            x = r.uniform(0, 1) * w * 2
            near = abs(x / 2 - cx) / w
            up = r.random() < .45
            y = (r.uniform(.0, .16) if up else r.uniform(.8, 1.0)) * h * 2
            s = r.uniform(.05, .17) * h * 2 * (1.15 - near)
            lean = r.uniform(-.35, .35) * s
            dy = s if up else -s
            c = [(64, 224, 200), (120, 160, 255), (190, 120, 255)][r.integers(3)]
            wd = s * .16
            d.polygon([(x - wd, y), (x + lean - wd * .5, y + dy * .8), (x + lean, y + dy), (x + lean + wd * .5, y + dy * .8), (x + wd, y)], fill=c + (205,))
            d.polygon([(x - wd * .1, y), (x + lean, y + dy), (x + lean + wd * .5, y + dy * .8), (x + wd, y)], fill=(255, 255, 255, 50))
    a = draw(a, crystals, 5)
    a = draw(a, crystals)
    top, _ = ridge(np.zeros_like(a), h * .86, h * .08, 77, "#ffffff", "#ffffff")
    m = top[..., :1] / 255
    a = a * (1 - m) + sky(w, h, [(0, "#04161c"), (.85, "#04161c"), (1, "#01070a")]) * m
    top, _ = ridge(np.zeros_like(a), h * .86, h * .09, 78, "#ffffff", "#ffffff")
    m = top[::-1, :, :1] / 255
    a = a * (1 - m) + sky(w, h, [(0, "#01070a"), (1, "#04161c")]) * m
    return walker(a, cx - h * .1, h * .9, h * .16, (1, 8, 12))


def tin(w, h):
    a = sky(w, h, [(0, "#7a1f1a"), (.45, "#e2632b"), (.7, "#ffc25a"), (1, "#ffe6a8")])
    a = glow(a, w * .5, h * .55, w * .8, "#fff0b8", .8)
    a, _ = ridge(a, h * .72, h * .02, 4, "#a8402c", "#6e2620", octaves=(12, 24), depth=h * .3)

    def f(d):
        c = lambda u, v: (2 * w * u, 2 * h * v)
        for i in range(6):
            x = .04 + i * .17
            d.rectangle([*c(x, .60 - (i % 3) * .04), *c(x + .10, .80)], fill=(120, 44, 34, 255))
        d.rounded_rectangle([*c(.31, .50), *c(.69, .80)], 40, fill=(58, 74, 92, 255))
        d.rounded_rectangle([*c(.35, .53), *c(.65, .66)], 26, fill=(94, 116, 138, 255))
        d.rounded_rectangle([*c(.35, .345), *c(.65, .49)], 60, fill=(76, 96, 118, 255))
        for ex in (.43, .57):
            d.ellipse([2 * w * ex - 40, 2 * h * .415 - 40, 2 * w * ex + 40, 2 * h * .415 + 40], fill=(255, 232, 150, 255))
        d.line([c(.5, .345), c(.5, .30)], fill=(58, 74, 92, 255), width=12)
        d.ellipse([2 * w * .5 - 18, 2 * h * .295 - 18, 2 * w * .5 + 18, 2 * h * .295 + 18], fill=(230, 60, 50, 255))
        for s in (-1, 1):
            d.line([c(.5 + s * .2, .55), c(.5 + s * .31, .68)], fill=(58, 74, 92, 255), width=44)
            d.ellipse([2 * w * (.5 + s * .31) - 34, 2 * h * .69 - 34, 2 * w * (.5 + s * .31) + 34, 2 * h * .69 + 34], fill=(94, 116, 138, 255))
            d.rectangle([*c(.5 + s * .09 - .05, .80), *c(.5 + s * .09 + .05, .87)], fill=(44, 56, 72, 255))
        d.rectangle([*c(0, .86), *c(1, 1)], fill=(52, 26, 26, 255))
        for i in range(10):
            d.rectangle([*c(i * .1, .86), *c(i * .1 + .008, 1)], fill=(86, 44, 36, 255))
    return draw(a, f)


def moss_snap():
    """A 256 x 224 frame of a made-up 16-bit platform game."""
    w, h = 256, 224
    im = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(im)
    for i, c in enumerate(["#1c3c78", "#28549a", "#3a74b8", "#5a98cc", "#86bcdc", "#b4dce8"]):
        d.rectangle([0, i * 24, w, i * 24 + 24], fill=c)
    d.rectangle([0, 140, w, h], fill="#b4dce8")
    r = np.random.default_rng(2)
    for x in range(-20, w, 34):
        t = 84 + int(r.integers(0, 22))
        d.polygon([(x, 170), (x + 26, t), (x + 52, 170)], fill="#4a7c8c")
        d.polygon([(x + 26, t), (x + 32, t + 12), (x + 20, t + 12)], fill="#e8f4f4")
    for x in range(-10, w, 22):
        t = 120 + int(r.integers(0, 14))
        d.rectangle([x + 9, t + 20, x + 13, 190], fill="#3c2c1c")
        for k in range(3):
            d.polygon([(x - 2 + k * 2, t + 26 - k * 10), (x + 11, t - k * 9 - 6), (x + 24 - k * 2, t + 26 - k * 10)], fill=["#1c5434", "#28683c", "#38804a"][k])

    def ground(x0, x1, y):
        for x in range(x0, x1, 16):
            d.rectangle([x, y, x + 15, h], fill="#7c4c24")
            for yy in range(y + 8, h, 16):
                d.rectangle([x + 2, yy + 2, x + 6, yy + 4], fill="#a06c38")
                d.rectangle([x + 9, yy + 8, x + 13, yy + 10], fill="#5c3418")
            d.rectangle([x, y, x + 15, y + 5], fill="#58b83c")
            d.rectangle([x, y, x + 15, y + 1], fill="#a4e468")
            for t in (2, 7, 12):
                d.rectangle([x + t, y + 6, x + t + 2, y + 8], fill="#58b83c")
    ground(0, 112, 176)
    ground(144, 256, 176)
    ground(176, 240, 128)
    for i, x in enumerate((120, 130, 140)):
        d.ellipse([x, 140 - i * 6, x + 7, 149 - i * 6], fill="#f8d030", outline="#a86808")
    x, y = 74, 148
    d.rectangle([x + 4, y, x + 15, y + 9], fill="#f0b888")
    d.rectangle([x + 2, y - 3, x + 16, y + 2], fill="#e8e0c8")
    d.rectangle([x + 15, y + 1, x + 20, y + 3], fill="#b8a888")
    d.rectangle([x + 12, y + 4, x + 13, y + 6], fill="#201818")
    d.rectangle([x + 3, y + 10, x + 15, y + 20], fill="#c86428")
    d.rectangle([x, y + 11, x + 3, y + 17], fill="#f0b888")
    d.rectangle([x + 15, y + 11, x + 19, y + 14], fill="#f0b888")
    d.rectangle([x + 2, y + 21, x + 7, y + 27], fill="#583018")
    d.rectangle([x + 11, y + 21, x + 17, y + 27], fill="#583018")
    x, y = 200, 112
    d.ellipse([x, y, x + 20, y + 18], fill="#8c3cb0")
    d.rectangle([x + 4, y + 5, x + 7, y + 9], fill="#ffffff")
    d.rectangle([x + 12, y + 5, x + 15, y + 9], fill="#ffffff")
    return im


def moss_cover(w, h):
    a = sky(w, h, [(0, "#1d5a8c"), (.5, "#8fd0d8"), (.7, "#eaf6d8"), (1, "#eaf6d8")])
    a = glow(a, w * .7, h * .36, w * .6, "#fffbe0", .9)
    a, _ = ridge(a, h * .56, h * .07, 3, "#5f9ea0", "#9fd0b8")
    a, _ = ridge(a, h * .68, h * .06, 6, "#2f7a4c", "#7fc060")
    a, ln = ridge(a, h * .82, h * .05, 9, "#1c5230", "#0d2c1c", octaves=(3, 8, 40, 120))
    fx = int(w * .4)
    return walker(a, fx, ln[fx] + 8, h * .26, (150, 34, 26), False)


os.makedirs(OUT, exist_ok=True)
if ONLY != "snap":
    save(grain(starfall(1920, 1080)), "starfall-wide")
    save(grain(lettering(starfall(600, 900, False), ["STARFALL", "DRIFT"], 60, 96)), "starfall-cover")
    for i, (p, s) in enumerate(((1, 40), (2, 80), (3, 120), (0, 160))):
        save(grain(starfall(960, 540, True, p, s)), "starfall-shot%d" % (i + 1), 78)
    save(grain(harbor(1920, 1080)), "harbor-wide")
    save(grain(lettering(harbor(600, 900, False), ["HARBOR", "LIGHTS"], 52, 104, (24, 58, 92))), "harbor-cover")
    save(grain(lumen(1920, 1080)), "lumen-wide")
    save(grain(lettering(lumen(600, 900, False), ["LUMEN", "CAVES"], 70, 108, (222, 255, 244))), "lumen-cover")
    save(grain(lettering(tin(600, 900), ["TIN", "HARBOR"], 40, 116, (255, 240, 200))), "tin-cover")
    save(grain(lettering(moss_cover(600, 900), ["MOSS", "RUN"], 44, 140, (255, 248, 220))), "moss-cover")
snap = moss_snap()
snap.save(os.path.join(OUT, "moss-snap.png"), optimize=True)
