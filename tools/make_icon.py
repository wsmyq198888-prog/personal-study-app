#!/usr/bin/env python3
"""Generate the PersonalStudyApp iOS app icon (1024x1024, opaque PNG).

Design: deep blue -> violet diagonal gradient (matches AppTheme accent
0x3F6BE0 and subject violet 0x7A5BC7), soft pastel glow blobs like the
in-app frosted-glass background, a white open book in the center and a
golden four-point spark rising above it. Drawn at 4x and downscaled.
"""
import math
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

S = 4  # supersample factor
SIZE = 1024 * S


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size, c1, c2, c3):
    """Diagonal gradient c1 (top-left) -> c2 (mid) -> c3 (bottom-right)."""
    small = 256
    img = Image.new("RGB", (small, small))
    px = img.load()
    for y in range(small):
        for x in range(small):
            t = (x + y) / (2 * (small - 1))
            px[x, y] = lerp(c1, c2, t * 2) if t < 0.5 else lerp(c2, c3, (t - 0.5) * 2)
    return img.resize((size, size), Image.BICUBIC)


def glow_blob(base, cx, cy, r, color, alpha):
    layer = Image.new("RGBA", base.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=color + (alpha,))
    layer = layer.filter(ImageFilter.GaussianBlur(r * 0.55))
    base.alpha_composite(layer)


def bezier(p0, p1, p2, p3, n=48):
    pts = []
    for i in range(n + 1):
        t = i / n
        mt = 1 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * p1[0] + 3 * mt * t**2 * p2[0] + t**3 * p3[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * p1[1] + 3 * mt * t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts


def spark_points(cx, cy, r_out, r_in):
    pts = []
    for i in range(8):
        ang = math.pi / 2 + i * math.pi / 4
        r = r_out if i % 2 == 0 else r_in
        pts.append((cx + r * math.cos(ang), cy - r * math.sin(ang)))
    return pts


def main(out_path):
    u = S  # one design unit (1024 grid) in pixels
    img = gradient(SIZE, (0x1D, 0x35, 0x9E), (0x3F, 0x6B, 0xE0), (0x6E, 0x4F, 0xC4)).convert("RGBA")

    # Pastel glow blobs echoing Theme.swift background (blue/peach/mint/lavender)
    glow_blob(img, 210 * u, 190 * u, 330 * u, (0x7F, 0xB6, 0xFF), 90)
    glow_blob(img, 840 * u, 250 * u, 300 * u, (0xFF, 0xC9, 0xA3), 55)
    glow_blob(img, 860 * u, 830 * u, 320 * u, (0xC3, 0xB2, 0xF2), 80)
    glow_blob(img, 170 * u, 860 * u, 280 * u, (0x9F, 0xE6, 0xC8), 45)

    d = ImageDraw.Draw(img, "RGBA")

    # --- Open book -------------------------------------------------------
    # Geometry on the 1024 grid. Spine center x=512.
    cx = 512
    top_y = 430          # top edge of pages at spine
    side_top_y = 372     # top corners lifted
    bot_y = 742          # bottom edge at spine
    side_bot_y = 684     # bottom corners
    half_w = 292         # half width of the open book
    lx, rx = cx - half_w, cx + half_w

    # Soft shadow under the book
    shadow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.ellipse([(cx - 300) * u, 700 * u, (cx + 300) * u, 800 * u], fill=(10, 18, 60, 110))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(28 * u)))
    d = ImageDraw.Draw(img, "RGBA")

    def page(side):
        """side=-1 left page, +1 right page. Returns polygon points."""
        sx = cx + side * half_w
        pts = []
        # top edge: spine -> outer corner (gentle rise)
        pts += bezier((cx * u, top_y * u), ((cx + side * 130) * u, (top_y - 34) * u),
                      ((sx - side * 120) * u, (side_top_y + 6) * u), (sx * u, side_top_y * u))
        # outer edge down
        pts += bezier((sx * u, side_top_y * u), ((sx + side * 6) * u, 520 * u),
                      ((sx + side * 6) * u, 600 * u), (sx * u, side_bot_y * u))
        # bottom edge: outer corner -> spine (sagging curve)
        pts += bezier((sx * u, side_bot_y * u), ((sx - side * 120) * u, (side_bot_y + 44) * u),
                      ((cx + side * 130) * u, (bot_y - 6) * u), (cx * u, bot_y * u))
        # spine edge up (slight inward bow)
        pts += bezier((cx * u, bot_y * u), ((cx + side * 10) * u, 600 * u),
                      ((cx + side * 10) * u, 520 * u), (cx * u, top_y * u))
        return pts

    # Cover peeking below/behind pages (deeper violet-blue)
    cover_off = 26
    for side in (-1, 1):
        pts = [(x, y + cover_off * u) for x, y in page(side)]
        d.polygon(pts, fill=(0x2A, 0x3F, 0xB8, 255))

    # Pages: left slightly shaded, right bright white
    d.polygon(page(-1), fill=(0xE8, 0xEE, 0xFC, 255))
    d.polygon(page(1), fill=(0xFF, 0xFF, 0xFF, 255))

    # Spine shading line
    spine = bezier((cx * u, (top_y + 6) * u), ((cx + 4) * u, 540 * u),
                   ((cx + 4) * u, 640 * u), (cx * u, (bot_y - 4) * u))
    d.line(spine, fill=(0xB9, 0xC8, 0xEC, 255), width=7 * u)

    # Text lines on pages (soft blue-grey rounded bars)
    line_color = (0xA9, 0xBC, 0xE8, 255)
    for side in (-1, 1):
        for i, (yy, frac) in enumerate([(478, 0.78), (540, 0.88), (602, 0.66)]):
            inner = cx + side * 52
            outer = cx + side * (52 + (half_w - 104) * frac)
            x0, x1 = min(inner, outer), max(inner, outer)
            sag = 16  # follow page curve downward toward spine
            pts = bezier((x0 * u, (yy + (sag if side > 0 else 0)) * u),
                         ((x0 + (x1 - x0) * 0.33) * u, (yy - 8) * u),
                         ((x0 + (x1 - x0) * 0.66) * u, (yy - 8) * u),
                         (x1 * u, (yy + (0 if side > 0 else sag)) * u), n=24)
            d.line(pts, fill=line_color, width=17 * u)
            for px_, py_ in (pts[0], pts[-1]):
                r = 8.5 * u
                d.ellipse([px_ - r, py_ - r, px_ + r, py_ + r], fill=line_color)

    # --- Golden spark rising above the book ------------------------------
    spark_cx, spark_cy = 512 * u, 258 * u
    glow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([spark_cx - 120 * u, spark_cy - 120 * u,
                spark_cx + 120 * u, spark_cy + 120 * u], fill=(0xFF, 0xC9, 0x5C, 120))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(45 * u)))
    d = ImageDraw.Draw(img, "RGBA")
    d.polygon(spark_points(spark_cx, spark_cy, 104 * u, 30 * u),
              fill=(0xFF, 0xD2, 0x6B, 255))
    # small companion sparks
    d.polygon(spark_points(688 * u, 330 * u, 40 * u, 12 * u), fill=(0xFF, 0xE3, 0xA1, 235))
    d.polygon(spark_points(348 * u, 322 * u, 30 * u, 9 * u), fill=(0xFF, 0xE3, 0xA1, 210))

    final = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    final.save(out_path, "PNG")
    print(f"wrote {out_path} {final.size} mode={final.mode}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "icon-1024.png")
