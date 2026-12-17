#!/usr/bin/env python3
"""Draws the ROM Manager's artwork for the .play art slots (RUY-1857).

Python with Pillow and numpy; deterministic (no random numbers), so a re-run gives the same
bytes. Run from anywhere:  python docs/design/rom-manager-art/make-art.py

Every colour is a RuyaOS design token (docs/specs/04-design-system.md 3.1, Dreamglass) or a blend of
two of them; the type is Inter from shell/kit/fonts. No new token, typeface or icon set.

Writes next to this file:
  icon.png                  1024x1024 RGBA, full bleed
  logo-en.png logo-tr.png   transparent wordmarks, light colours
  hero.webp                 3840x2160
  cover.webp                1200x1800
  hicolor/<n>x<n>/apps/org.ruyaos.RomManager.png   the icon at 48 to 512 px for the Flatpak
  icon-contact-sheet.png    the icon at 64, 128 and 256 px on the dark glass backdrop
  hero-safe-areas.png       the hero at 1920x1080 with the shell's text-safe areas marked
  screenshots/*.png         from the reviewed shots (see shots.py in this folder)
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = Path(__file__).resolve().parent
FONTS = HERE.parents[2] / "shell" / "kit" / "fonts"

# Dreamglass tokens (04 section 3.1)
NIGHT = (5, 7, 13)        # background
PANEL = (26, 29, 38)      # panel
TEXT = (242, 244, 248)    # text, primaryFill
DIM = (163, 171, 189)     # textDim
INDIGO = (58, 91, 217)    # defaultTint, the Games tile accent ("Ruya indigo")
RED = (217, 72, 58)       # media accent
GREEN = (47, 163, 122)    # store accent
VIOLET = (122, 91, 217)   # settings accent
GREY = (90, 100, 120)     # other accent


def mix(a, b, t):
    return tuple(a[i] * (1 - t) + b[i] * t for i in range(3))


def font(name, size):
    return ImageFont.truetype(str(FONTS / f"Inter-{name}.ttf"), size)


class Canvas:
    """A float RGB canvas; every draw call composites 'over'."""

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.a = np.zeros((h, w, 3), np.float32)

    # ---- fills ----
    def gradient(self, c1, c2, deg):
        """CSS-like linear gradient: 0 deg up, 90 right, 180 down."""
        th = np.radians(deg)
        dx, dy = np.sin(th), -np.cos(th)
        length = abs(self.w * dx) + abs(self.h * dy)
        ys, xs = np.mgrid[0:self.h, 0:self.w].astype(np.float32)
        t = ((xs - self.w / 2) * dx + (ys - self.h / 2) * dy) / length + 0.5
        t = np.clip(t, 0, 1)[..., None]
        self.a[:] = np.array(c1, np.float32) / 255 * (1 - t) + np.array(c2, np.float32) / 255 * t

    def over(self, color, alpha, x0=0, y0=0):
        h, w = alpha.shape
        sx0, sy0 = max(x0, 0), max(y0, 0)
        sx1, sy1 = min(x0 + w, self.w), min(y0 + h, self.h)
        if sx1 <= sx0 or sy1 <= sy0:
            return
        al = alpha[sy0 - y0:sy1 - y0, sx0 - x0:sx1 - x0][..., None]
        col = np.array(color, np.float32) / 255 if np.ndim(color) == 1 else color
        reg = self.a[sy0:sy1, sx0:sx1]
        self.a[sy0:sy1, sx0:sx1] = reg * (1 - al) + col * al

    def blob(self, cx, cy, r, color, alpha):
        """A soft radial glow (the Backdrop blobs)."""
        x0, y0 = int(cx - 2.2 * r), int(cy - 2.2 * r)
        n = int(4.4 * r)
        ys, xs = np.mgrid[0:n, 0:n].astype(np.float32)
        d2 = ((xs + x0 - cx) ** 2 + (ys + y0 - cy) ** 2) / (r * r)
        self.over(color, (alpha * np.exp(-d2 * 1.1)).astype(np.float32), x0, y0)

    # ---- shapes ----
    @staticmethod
    def rr(box, r, pad=0, ss=4):
        """Anti-aliased rounded-rectangle mask over the box grown by pad; returns (x0, y0, array)."""
        x0, y0, x1, y1 = (int(round(v)) for v in box)
        w, h = x1 - x0 + 2 * pad, y1 - y0 + 2 * pad
        im = Image.new("L", (w * ss, h * ss), 0)
        ImageDraw.Draw(im).rounded_rectangle(
            [pad * ss, pad * ss, (pad + x1 - x0) * ss - 1, (pad + y1 - y0) * ss - 1], r * ss, fill=255)
        im = im.resize((w, h), Image.LANCZOS)
        return x0 - pad, y0 - pad, np.asarray(im, np.float32) / 255

    @staticmethod
    def blur(arr, radius):
        im = Image.fromarray((np.clip(arr, 0, 1) * 255).astype(np.uint8))
        return np.asarray(im.filter(ImageFilter.GaussianBlur(radius)), np.float32) / 255

    def shadow(self, box, r, px, strength=0.4, dy=14, blur=26, color=(0, 0, 0)):
        pad = int(blur * px * 3)
        x0, y0, m = self.rr(box, r, pad)
        self.over(color, self.blur(m, blur * px) * strength, x0, y0 + int(dy * px))

    def glass(self, box, r, px, tint=None, tint_a=0.0, fill_a=0.17, shadow=True, shadow_color=(0, 0, 0)):
        """A Dreamglass surface: white fill, sheen, lit rim (04 3.6)."""
        if shadow:
            self.shadow(box, r, px, 0.34, color=shadow_color)
        x0, y0, m = self.rr(box, r)
        h, w = m.shape
        self.over((255, 255, 255), m * fill_a, x0, y0)
        if tint is not None:
            self.over(tint, m * tint_a, x0, y0)
        sheen = np.clip(1 - np.arange(h, dtype=np.float32) / (0.35 * h), 0, 1)[:, None] * 0.07
        self.over((255, 255, 255), m * sheen, x0, y0)
        self._rim(box, r, px, m, x0, y0, 0.12, 0.34)

    def solid(self, box, r, px, color=TEXT, shadow_color=(0, 0, 0)):
        """The primaryFill tile: the one bright thing."""
        self.shadow(box, r, px, 0.5, dy=18, blur=30, color=shadow_color)
        x0, y0, m = self.rr(box, r)
        h, w = m.shape
        top = mix(color, (255, 255, 255), 0.25)
        bot = mix(color, INDIGO, 0.16)
        t = (np.arange(h, dtype=np.float32) / h)[:, None, None]
        col = np.array(top, np.float32) / 255 * (1 - t) + np.array(bot, np.float32) / 255 * t
        col = np.broadcast_to(col, (h, w, 3))
        self.over(col, m, x0, y0)
        self._rim(box, r, px, m, x0, y0, 0.0, 0.5, color=(255, 255, 255))

    def _rim(self, box, r, px, m, x0, y0, dark, lit, color=(255, 255, 255)):
        bw = max(1.0, 2.0 * px)
        bx = (box[0] + bw, box[1] + bw, box[2] - bw, box[3] - bw)
        ix, iy, inner = self.rr(bx, max(r - bw, 1), pad=0)
        full = np.zeros_like(m)
        oy, ox = iy - y0, ix - x0
        full[oy:oy + inner.shape[0], ox:ox + inner.shape[1]] = inner
        ring = np.clip(m - full, 0, 1)
        h, w = m.shape
        ys, xs = np.mgrid[0:h, 0:w].astype(np.float32)
        t = np.clip((xs + ys) / (w + h), 0, 1)   # 0 top-left, 1 bottom-right
        self.over(color, ring * (lit * (1 - t) + dark * t) if dark else ring * lit * (1 - t) * 0.9, x0, y0)

    def stroke(self, pts, width, color, alpha=1.0, ss=4):
        """A polyline with round caps and joins."""
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        pad = int(width) + 2
        x0, y0 = int(min(xs)) - pad, int(min(ys)) - pad
        w, h = int(max(xs)) + pad - x0, int(max(ys)) + pad - y0
        im = Image.new("L", (w * ss, h * ss), 0)
        d = ImageDraw.Draw(im)
        pp = [((x - x0) * ss, (y - y0) * ss) for x, y in pts]
        d.line(pp, fill=255, width=int(width * ss), joint="curve")
        rr = width * ss / 2
        for x, y in pp:
            d.ellipse([x - rr, y - rr, x + rr, y + rr], fill=255)
        im = im.resize((w, h), Image.LANCZOS)
        self.over(color, np.asarray(im, np.float32) / 255 * alpha, x0, y0)

    def text(self, xy, s, fnt, color, alpha=1.0, anchor="la"):
        im = Image.new("L", (self.w, self.h), 0)
        ImageDraw.Draw(im).text(xy, s, font=fnt, fill=255, anchor=anchor)
        self.over(color, np.asarray(im, np.float32) / 255 * alpha)

    def image(self, dither=True):
        a = self.a
        if dither:   # a fixed, tiny ordered dither against 8-bit banding in the big gradients
            ys, xs = np.mgrid[0:self.h, 0:self.w]
            bayer = (((xs & 1) * 2 + (ys & 1) * 3) % 4 - 1.5) / 4 / 255
            a = a + bayer[..., None].astype(np.float32)
        return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8), "RGB")


def import_mark(cv, cx, cy, size, px):
    """The arrow into a tray (down arrow over a base line) in night ink, centred at cx, cy."""
    s = size
    w = s * 0.16
    top, bot = cy - s * 0.34, cy + s * 0.14
    cv.stroke([(cx, top), (cx, bot)], w, NIGHT)
    cv.stroke([(cx - s * 0.25, bot - s * 0.25), (cx, bot), (cx + s * 0.25, bot - s * 0.25)], w, NIGHT)
    cv.stroke([(cx - s * 0.32, cy + s * 0.38), (cx + s * 0.32, cy + s * 0.38)], w, NIGHT)


def mark(cv, x, y, size, px, shadow_color=(0, 0, 0), tile_tint=None):
    """The icon's subject: a 2 x 2 library of glass tiles, one bright tile arriving (bottom right).
    (x, y) is the top-left of the square the mark fills, size its side."""
    gap = size * 0.045
    t = (size - gap) / 2
    r = t * 0.215
    boxes = [(x, y), (x + t + gap, y), (x, y + t + gap), (x + t + gap, y + t + gap)]
    cv.blob(x + t * 1.5 + gap, y + t * 1.5 + gap, t * 0.95, mix(INDIGO, TEXT, 0.35), 0.55)
    tint = tile_tint or mix(INDIGO, TEXT, 0.3)
    for i, (bx, by) in enumerate(boxes[:3]):
        cv.glass((bx, by, bx + t, by + t), r, px, tint=tint, tint_a=0.16, fill_a=0.22, shadow_color=shadow_color)
    bx, by = boxes[3]
    cv.solid((bx, by, bx + t, by + t), r, px, shadow_color=shadow_color)
    import_mark(cv, bx + t / 2, by + t / 2, t * 0.78, px)


def backdrop(cv, tint=INDIGO, strength=1.0):
    """Dreamglass's backdrop: night ground and soft blobs (04 3.5)."""
    w, h = cv.w, cv.h
    cv.gradient(mix(NIGHT, tint, 0.10), NIGHT, 160)
    cv.blob(w * 0.78, h * 0.62, h * 0.5, tint, 0.50 * strength)
    cv.blob(w * 0.92, h * 0.05, h * 0.4, VIOLET, 0.22 * strength)
    cv.blob(w * 0.55, h * 0.98, h * 0.35, GREEN, 0.12 * strength)
    cv.blob(w * 0.08, h * 0.2, h * 0.45, mix(tint, NIGHT, 0.5), 0.35 * strength)


# ---------------------------------------------------------------- icon
def make_icon():
    S = 1024
    cv = Canvas(S, S)
    cv.gradient(mix(INDIGO, TEXT, 0.20), mix(INDIGO, NIGHT, 0.80), 150)
    cv.blob(S * 0.18, S * 0.12, S * 0.5, mix(INDIGO, TEXT, 0.45), 0.55)
    cv.blob(S * 0.92, S * 0.98, S * 0.55, NIGHT, 0.45)
    # the centre 80 % (102 to 922) holds the subject
    mark(cv, 204, 204, 616, S / 1024, shadow_color=mix(NIGHT, INDIGO, 0.35), tile_tint=mix(INDIGO, TEXT, 0.7))
    return cv.image().convert("RGBA")


def rounded(img, frac=0.14):
    """What the shell does to an icon: round the corners."""
    s = img.width
    ss = 4
    m = Image.new("L", (s * ss, s * ss), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, s * ss - 1, s * ss - 1], s * frac * ss, fill=255)
    out = img.convert("RGBA")
    out.putalpha(m.resize((s, s), Image.LANCZOS))
    return out


# ---------------------------------------------------------------- logo
def make_logo(rom, rest, height=320, max_ratio=3.8):
    f_rom, f_rest = None, None
    size = 190
    while True:
        f_rom, f_rest = font("Bold", size), font("Light", size)
        w_rom = f_rom.getlength(rom + " ")
        w_rest = f_rest.getlength(rest)
        pad = int(height * 0.12)
        w = int(w_rom + w_rest + 2 * pad)
        if w / height <= max_ratio:
            break
        size -= 4
    im = Image.new("L", (w * 4, height * 4), 0)
    rom_img, rest_img = im.copy(), im.copy()
    cy = height * 4 // 2
    ImageDraw.Draw(rom_img).text((pad * 4, cy), rom, font=font("Bold", size * 4), fill=255, anchor="lm")
    ImageDraw.Draw(rest_img).text((int((pad + w_rom) * 4), cy), rest, font=font("Light", size * 4), fill=255, anchor="lm")
    rom_a = np.asarray(rom_img.resize((w, height), Image.LANCZOS), np.float32) / 255
    rest_a = np.asarray(rest_img.resize((w, height), Image.LANCZOS), np.float32) / 255
    col_rom = np.array(mix(INDIGO, TEXT, 0.52), np.float32)    # light enough for dark art
    col_rest = np.array(TEXT, np.float32)
    rgb = (rom_a[..., None] * col_rom + rest_a[..., None] * col_rest) / np.maximum(rom_a + rest_a, 1e-6)[..., None]
    a = np.clip(rom_a + rest_a, 0, 1)
    out = np.dstack([rgb, a * 255]).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


# ---------------------------------------------------------------- cover
def make_cover():
    W, H = 1200, 1800
    cv = Canvas(W, H)
    backdrop(cv)
    px = W / 1920 * 1.6
    # faint library shelves behind the mark: rows of blank glass cards, lowered
    cw, ch, g = 168, 252, 30
    for row, y in enumerate((120, 1330)):
        n = 7
        x = -90 + row * 70
        for i in range(n):
            tint = (INDIGO, VIOLET, GREEN, RED, GREY, INDIGO)[(i + row * 2) % 6]
            cv.glass((x, y, x + cw, y + ch), 26, px * 0.7, tint=tint, tint_a=0.12, fill_a=0.08, shadow=False)
            x += cw + g
    cv.blob(W / 2, H * 0.47, 520, INDIGO, 0.45)
    mark(cv, 200, 440, 800, 1.2)
    return cv.image()


# ---------------------------------------------------------------- hero
HERO_SAFE = dict(left=1 / 3, bottom=1 / 4)   # play-packages.md "Composing the hero"


def make_hero():
    W, H = 3840, 2160
    cv = Canvas(W, H)
    backdrop(cv)
    px = 2.0
    cv.blob(2800, 1050, 1150, INDIGO, 0.22)
    # the subject: two shelves of blank library cards in the right two thirds, above the bottom quarter
    cw, ch, g = 330, 495, 44
    accents = [INDIGO, VIOLET, GREEN, RED, GREY, INDIGO, VIOLET, GREEN]
    shelves = [(1480, 310, 6, 0), (1370, 1030, 6, 1)]   # x of the first card, y of the cards, count, shelf no.
    for sx, sy, n, k in shelves:
        # shelf header: a glass pill (the system's name sits there in the app)
        cv.glass((sx, sy - 108, sx + 320 + k * 90, sy - 56), 26, px, fill_a=0.14, shadow=False)
        cv.glass((sx + 14, sy - 94, sx + 14 + 26, sy - 70), 13, px, tint=accents[k], tint_a=0.95, fill_a=0.1, shadow=False)
        for i in range(n):
            x = sx + i * (cw + g)
            a = accents[(i + 3 * k) % len(accents)]
            if (k, i) in ((0, 3), (1, 2)):
                continue
            cv.glass((x, sy, x + cw, sy + ch), 32, px, tint=a, tint_a=0.18, fill_a=0.13)
            # a quiet foot on every card: where the title sits
            cv.glass((x + 30, sy + ch - 82, x + cw - 100, sy + ch - 58), 12, px, fill_a=0.22, shadow=False)
            cv.glass((x + 30, sy + ch - 44, x + cw - 170, sy + ch - 26), 9, px, fill_a=0.13, shadow=False)
    # the focal object: the bright tile arriving on the first shelf
    fx, fy = 1480 + 3 * (cw + g) - 14, 310 - 28
    fw, fh = cw + 28, ch + 56
    cv.blob(fx + fw / 2, fy + fh / 2, 560, mix(INDIGO, TEXT, 0.3), 0.5)
    cv.solid((fx, fy, fx + fw, fy + fh), 46, px)
    import_mark(cv, fx + fw / 2, fy + fh / 2 - 36, 250, px)
    # one glass card on the second shelf, lifted: the library being sorted
    lx, ly = 1370 + 2 * (cw + g), 1030
    cv.glass((lx - 14, ly - 28, lx + cw + 14, ly + ch + 28), 36, px, tint=INDIGO, tint_a=0.32, fill_a=0.21)
    return cv.image()


def hero_safe_overlay(hero):
    im = hero.resize((1920, 1080), Image.LANCZOS).convert("RGBA")
    ov = Image.new("RGBA", im.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    W, H = im.size
    d.rectangle([0, 0, W // 3, H], fill=(5, 7, 13, 150))                  # title block and scrim
    d.rectangle([0, H * 3 // 4, W, H], fill=(5, 7, 13, 150))              # the row of cards
    d.rectangle([W // 3, 0, W - 1, H * 3 // 4], outline=(76, 195, 138, 255), width=4)   # keep zone
    f = font("SemiBold", 30)
    d.text((W // 3 // 2, H // 2 - 20), "Title block and scrim\ncover the left third", font=f, fill=(242, 244, 248, 255), anchor="mm", align="center")
    d.text((W // 2, H * 7 // 8), "The row of cards covers the bottom quarter", font=f, fill=(242, 244, 248, 255), anchor="mm")
    d.text((W // 3 + 24, 20), "Keep the subject here: right two thirds, upper three quarters", font=f, fill=(76, 195, 138, 255), anchor="la")
    return Image.alpha_composite(im, ov).convert("RGB")


# ---------------------------------------------------------------- icon contact sheet
def make_contact_sheet(icon):
    W, H = 1500, 560
    cv = Canvas(W, H)
    backdrop(cv, strength=0.9)
    cv.glass((40, 40, W - 40, H - 40), 32, 1.0, fill_a=0.12)
    for side, cx in ((64, 330), (128, 750), (256, 1170)):
        y = 100 + (256 - side) // 2
        arr = np.asarray(rounded(icon.resize((side, side), Image.LANCZOS)), np.float32) / 255
        cv.over(arr[..., :3], arr[..., 3], cx - side // 2, y)
        cv.text((cx, 100 + 256 + 50), f"{side} px", font("SemiBold", 28), TEXT, anchor="mm")
    cv.text((W / 2, 478), "Actual pixels on the Dreamglass backdrop and a glass pane. The shell rounds the corners (14 % here).",
            font("Regular", 24), TEXT, anchor="mm")
    return cv.image()


def make_hicolor(icon):
    """The icon at the sizes a Flatpak installs it (share/icons/hicolor/<n>x<n>/apps/<app id>.png)."""
    for n in (48, 64, 128, 256, 512):
        d = HERE / "hicolor" / f"{n}x{n}" / "apps"
        d.mkdir(parents=True, exist_ok=True)
        icon.resize((n, n), Image.LANCZOS).save(d / "org.ruyaos.RomManager.png", optimize=True)


def _paste(cv, im, x, y, radius=0):
    """Paste an RGBA or RGB image (optionally with rounded corners) on the canvas."""
    im = im.convert("RGBA")
    arr = np.asarray(im, np.float32) / 255
    alpha = arr[..., 3]
    if radius:
        _, _, m = Canvas.rr((0, 0, im.width, im.height), radius)
        alpha = alpha * m
    cv.over(arr[..., :3], alpha, int(x), int(y))


def make_usage_sheet(icon, hero, cover, logo):
    """Where the art shows: Apps, a Home card, the Library grid and the launch splash (a placement preview
    drawn from the finished files; the real shell shots are the builder follow-on's)."""
    W, H = 1920, 1240
    cv = Canvas(W, H)
    backdrop(cv, strength=1.0)
    label = font("SemiBold", 28)
    small = font("Regular", 24)
    # launch splash: the hero with the heroScrim (night 75 % to 0 over 75 % of the width) and the logo
    sx, sy, sw, sh = 60, 100, 1100, 619
    cv.text((sx, sy - 18), "Launch splash: hero, scrim and logo", label, TEXT, anchor="ld")
    hero_s = hero.resize((sw, sh), Image.LANCZOS).convert("RGB")
    t = np.clip(1 - np.arange(sw, dtype=np.float32) / (0.75 * sw), 0, 1) * 0.75
    harr = np.asarray(hero_s, np.float32) / 255
    harr = harr * (1 - t[None, :, None]) + (np.array(NIGHT, np.float32) / 255) * t[None, :, None]
    _paste(cv, Image.fromarray((harr * 255 + 0.5).astype(np.uint8), "RGB"), sx, sy, 18)
    lw = 300
    lg = logo.resize((lw, int(logo.height * lw / logo.width)), Image.LANCZOS)
    _paste(cv, lg, sx + (sw // 3 - lw) // 2 + 20, sy + sh // 2 - lg.height // 2)
    # Apps: three tiles in a glass pane, ours focused
    ax, ay, aw, ah = 1230, 100, 630, 300
    cv.text((ax, ay - 18), "Apps", label, TEXT, anchor="ld")
    cv.glass((ax, ay, ax + aw, ay + ah), 28, 1.0, fill_a=0.10)
    for i in range(3):
        x = ax + 45 + i * 195
        y = ay + 55
        if i == 1:
            cv.shadow((x, y, x + 150, y + 150), 24, 1.0, 0.45, dy=12, blur=20)
            ring_o = Canvas.rr((x - 9, y - 9, x + 159, y + 159), 31)
            ring_i = Canvas.rr((x - 5, y - 5, x + 155, y + 155), 28)
            ring = ring_o[2].copy()
            ring[4:4 + ring_i[2].shape[0], 4:4 + ring_i[2].shape[1]] -= ring_i[2]
            cv.over((255, 255, 255), np.clip(ring, 0, 1), ring_o[0], ring_o[1])
            _paste(cv, rounded(icon.resize((150, 150), Image.LANCZOS)), x, y)
            cv.text((x + 75, y + 195), "ROM Manager", small, TEXT, anchor="mm")
        else:
            cv.glass((x, y, x + 150, y + 150), 24, 1.0, fill_a=0.12, shadow=False)
            cv.glass((x + 25, y + 172, x + 125, y + 186), 7, 1.0, fill_a=0.18, shadow=False)
    # Home: the 16:9 card
    hx, hy, hw, hh = 1230, 470, 400, 225
    cv.text((hx, hy - 18), "Home card (16:9)", label, TEXT, anchor="ld")
    cv.shadow((hx, hy, hx + hw, hy + hh), 18, 1.0, 0.45, dy=14, blur=24)
    card = hero.resize((hw, hh), Image.LANCZOS).convert("RGB")
    carr = np.asarray(card, np.float32) / 255
    fade = np.clip((np.arange(hh, dtype=np.float32) / hh - 0.55) / 0.45, 0, 1) * 0.85
    carr = carr * (1 - fade[:, None, None]) + (np.array(NIGHT, np.float32) / 255) * fade[:, None, None]
    _paste(cv, Image.fromarray((carr * 255 + 0.5).astype(np.uint8), "RGB"), hx, hy, 18)
    cv.text((hx + 24, hy + hh - 38), "ROM Manager", font("SemiBold", 30), TEXT, anchor="lm")
    # Library grid: the cover among blank cards
    gx, gy = 60, 830
    cv.text((gx, gy - 18), "Library grid", label, TEXT, anchor="ld")
    cw, ch, gap = 200, 300, 36
    for i in range(7):
        x = gx + i * (cw + gap)
        if i == 2:
            cv.shadow((x, gy, x + cw, gy + ch), 18, 1.0, 0.45, dy=12, blur=22)
            _paste(cv, cover.resize((cw, ch), Image.LANCZOS), x, gy, 18)
            cv.text((x + 10, gy + ch + 34), "ROM Manager", small, TEXT, anchor="lm")
        else:
            tint = (INDIGO, VIOLET, GREEN, RED, GREY, INDIGO, VIOLET)[i]
            cv.glass((x, gy, x + cw, gy + ch), 18, 1.0, tint=tint, tint_a=0.16, fill_a=0.10)
            cv.glass((x + 12, gy + ch + 22, x + cw - 60, gy + ch + 36), 7, 1.0, fill_a=0.18, shadow=False)
    cv.text((60, 1210), "A placement preview drawn from the finished files; the other tiles are blank stand-ins, not the shell's own shots.",
            font("Regular", 22), TEXT, anchor="ls")
    return cv.image()


# The app's real screens, from the reviewed shots (dev.ps1 shots -App rom-manager). Only shots that show no console
# maker's name and no third-party brand: the Systems tab with games and the running import show "PlayStation",
# "Super Nintendo", game titles and a drive label, so they wait for a neutral fixture (RUY-1857 follow-on).
SHOTS = [
    ("rommanager-first-run-en-1080.png", "01-systems.png",
     "Your library by system. Plug in a USB drive to add your game files.",
     "Kitaplığınız sisteme göre. Oyun dosyalarınızı eklemek için bir USB sürücü takın."),
    ("rommanager-import-drive-en-1080.png", "02-import.png",
     "Import from USB. You choose what to copy.",
     "USB’den içe aktarın. Neyin kopyalanacağını siz seçersiniz."),
    ("rommanager-settings-on-en-1080.png", "03-settings.png",
     "Settings: artwork lookup by game name, and the space your library uses.",
     "Ayarlar: oyun adına göre görsel arama ve kitaplığınızın kapladığı yer."),
]


def make_screenshots(src):
    """Copy the reviewed shots (any size, 16:9) to 1920 x 1080 PNG and write the captions."""
    import json
    d = HERE / "screenshots"
    d.mkdir(exist_ok=True)
    captions = []
    for name, out, en, tr in SHOTS:
        im = Image.open(Path(src) / name).convert("RGB")
        assert im.width * 9 == im.height * 16, name
        im.resize((1920, 1080), Image.LANCZOS).save(d / out, optimize=True)
        captions.append({"file": out, "source": name, "en": en, "tr": tr})
        assert len(en) <= 100 and len(tr) <= 100, out
    with open(d / "captions.json", "w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(captions, ensure_ascii=False, indent=1) + "\n")


def main():
    import sys
    out = HERE
    if "--shots" in sys.argv:
        make_screenshots(sys.argv[sys.argv.index("--shots") + 1])
        return
    icon = make_icon()
    icon.save(out / "icon.png", optimize=True)
    make_hicolor(icon)
    make_logo("ROM", "Manager").save(out / "logo-en.png", optimize=True)
    make_logo("ROM", "Yöneticisi").save(out / "logo-tr.png", optimize=True)
    hero = make_hero()
    hero.save(out / "hero.webp", quality=92, method=6)
    make_cover().save(out / "cover.webp", quality=92, method=6)
    make_contact_sheet(icon).save(out / "icon-contact-sheet.png", optimize=True)
    make_usage_sheet(icon, hero, Image.open(out / "cover.webp"), Image.open(out / "logo-en.png")).save(
        out / "usage-contact-sheet.png", optimize=True)
    hero_safe_overlay(hero).save(out / "hero-safe-areas.png", optimize=True)
    print("ok")


if __name__ == "__main__":
    main()
