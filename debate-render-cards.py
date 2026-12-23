#!/usr/bin/env python3
"""Procedural Pillow RGBA graphics renderer for ai-debates.

Subcommands:
  portrait      <face_png> <size_px> <accent_hex> <name> <subtitle> <side:left|right> <mode:active|dimmed> <out_png>
  reaction      <kind> <size_px> <accent_hex> <out_png>
  speedlines    <width> <height> <color_hex> <out_png>
  stamp         <text> <width> <height> <color_hex> <out_png>
  momentum-bar  <width> <height> <p1_name> <p1_hex> <p2_name> <p2_hex> <balance_0_to_100> <round_badge> <out_png>
  vs-card       <width> <height> <topic> <p1_face> <p1_name> <p1_class> <p1_hex> <p2_face> <p2_name> <p2_class> <p2_hex> <out_png>
  audience-card <width> <height> <asker_label> <question_text> <target_name> <accent_hex> <out_png>
  scoreboard    <width> <height> <scores_json> <p1_name> <p1_hex> <p2_name> <p2_hex> <reveal_step> <out_png>
  outro-card    <width> <height> <title_text> <cta_text> <accent_hex> <out_png>
  scrim         <width> <height> <out_png>
"""
import json
import math
import os
import random
import subprocess
import sys

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont, ImageOps

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
FACELESS_DIR = os.environ.get("FACELESS_DIR", "/home/ulisses/git/faceless-yt")
FACELESS_CARDS_PY = os.environ.get(
    "FACELESS_CARDS_PY", os.path.join(FACELESS_DIR, "animated-render-cards.py")
)

FONT_CANDIDATES = {
    "impact": [
        "/usr/share/fonts/truetype/msttcorefonts/Impact.ttf",
        "/usr/share/fonts/truetype/lato/Lato-Black.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    ],
    "black": [
        "/usr/share/fonts/truetype/lato/Lato-Black.ttf",
        "/usr/share/fonts/truetype/lato/Lato-Heavy.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    ],
    "bold": [
        "/usr/share/fonts/truetype/lato/Lato-Bold.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    ],
    "regular": [
        "/usr/share/fonts/truetype/lato/Lato-Regular.ttf",
        "/usr/share/fonts/truetype/lato/Lato-Medium.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ],
}


def load_font(weight, size):
    for path in FONT_CANDIDATES.get(weight, FONT_CANDIDATES["regular"]):
        if os.path.isfile(path):
            return ImageFont.truetype(path, max(10, int(size)))
    return ImageFont.load_default()


def hex_rgba(h, alpha=255):
    h = (h or "#f0c75e").strip().lstrip("#")
    if len(h) == 6:
        try:
            return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), alpha
        except ValueError:
            pass
    return 240, 199, 94, alpha


def contrast_fg(rgba):
    r, g, b = rgba[:3]
    lum = 0.299 * r + 0.587 * g + 0.114 * b
    return (14, 16, 22, 255) if lum > 145 else (250, 252, 255, 255)


def wrap_lines(text, width_px, font, max_lines=None):
    lines, cur = [], ""
    for word in str(text).split():
        cand = f"{cur} {word}".strip()
        if cur and font.getlength(cand) > width_px:
            lines.append(cur)
            cur = word
        else:
            cur = cand
    if cur:
        lines.append(cur)
    if max_lines and len(lines) > max_lines:
        lines = lines[:max_lines]
        last = lines[-1]
        while last and font.getlength(last + "...") > width_px:
            last = last[:-1].rstrip()
        lines[-1] = (last + "...") if last else "..."
    return lines


def fit_lines(text, width_px, height_px, max_font, min_font, weight="bold", line_height=1.22, max_lines=None):
    size = int(max_font)
    while True:
        font = load_font(weight, size)
        lines = wrap_lines(text, width_px, font, max_lines=max_lines)
        if (len(lines) * size * line_height <= height_px) or size <= min_font:
            return font, size, lines
        size -= 2


def four_point_star(cx, cy, r_outer, r_inner, angle_deg=0):
    pts = []
    rad0 = math.radians(angle_deg)
    for i in range(8):
        ang = rad0 + i * (math.pi / 4.0)
        r = r_outer if i % 2 == 0 else r_inner
        pts.append((cx + math.cos(ang) * r, cy + math.sin(ang) * r))
    return pts


def make_face_card(face_png, size, side="left", dimmed=False, radius=None):
    if radius is None:
        radius = max(16, size // 10)
    if face_png and os.path.isfile(face_png):
        img = Image.open(face_png).convert("RGBA")
        if side == "right":
            img = ImageOps.mirror(img)
        img = ImageOps.fit(img, (size, size), method=Image.Resampling.LANCZOS)
    else:
        img = Image.new("RGBA", (size, size), (42, 48, 60, 255))

    if dimmed:
        img = ImageEnhance.Brightness(img).enhance(0.50)
        img = ImageEnhance.Color(img).enhance(0.38)
        veil = Image.new("RGBA", (size, size), (10, 14, 24, 92))
        img = Image.alpha_composite(img, veil)

    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out, radius


def cmd_portrait(face_png, size_s, accent_hex, name, subtitle, side, mode, out_png):
    size = int(size_s)
    active = mode.lower() != "dimmed"
    accent = hex_rgba(accent_hex, 255 if active else 115)
    glow_color = hex_rgba(accent_hex, 130) if active else (0, 0, 0, 0)

    pad = max(22, size // 11)
    plate_h = max(62, round(size * 0.22))
    gap = max(10, round(size * 0.032))
    cw = size + pad * 2
    ch = size + pad * 2 + gap + plate_h

    canvas = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))

    # Outer glow (active) or drop shadow
    shadow = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
    sdraw = ImageDraw.Draw(shadow)
    radius = max(18, size // 10)
    sdraw.rounded_rectangle(
        (pad - 2, pad + 6, pad + size + 1, pad + size + 7),
        radius=radius + 2,
        fill=(0, 0, 0, 195 if active else 145),
    )
    if active:
        sdraw.rounded_rectangle(
            (pad - 6, pad - 6, pad + size + 5, pad + size + 5),
            radius=radius + 6,
            fill=glow_color,
        )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=max(8, pad // 2)))
    canvas.alpha_composite(shadow)

    # Face card
    face_card, _ = make_face_card(face_png, size, side=side, dimmed=not active, radius=radius)
    canvas.alpha_composite(face_card, (pad, pad))

    draw = ImageDraw.Draw(canvas)
    border_w = max(4, size // 58) if active else max(2, size // 95)
    draw.rounded_rectangle(
        (pad - border_w // 2, pad - border_w // 2, pad + size + border_w // 2, pad + size + border_w // 2),
        radius=radius + 2,
        outline=accent,
        width=border_w,
    )

    # Small side indicator pill on top corner of active speaker
    if active:
        tag_txt = "SPEAKING"
        tfont = load_font("black", max(11, round(size * 0.044)))
        tb = draw.textbbox((0, 0), tag_txt, font=tfont)
        tw = (tb[2] - tb[0]) + 18
        th = (tb[3] - tb[1]) + 10
        tx = pad + 12 if side == "left" else pad + size - tw - 12
        ty = pad + 12
        draw.rounded_rectangle((tx, ty, tx + tw, ty + th), radius=th // 2, fill=accent)
        draw.text(
            (tx + (tw - (tb[2] - tb[0])) // 2 - tb[0], ty + (th - (tb[3] - tb[1])) // 2 - tb[1]),
            tag_txt,
            font=tfont,
            fill=contrast_fg(accent),
        )

    # Nameplate badge below portrait
    py0 = pad + size + gap
    plate_fill = (12, 16, 24, 232 if active else 178)
    plate_outline = accent if active else (255, 255, 255, 38)
    draw.rounded_rectangle(
        (pad, py0, pad + size, py0 + plate_h),
        radius=max(12, plate_h // 4),
        fill=plate_fill,
        outline=plate_outline,
        width=2 if active else 1,
    )
    # Accent stripe
    stripe_w = max(5, size // 55)
    if side == "left":
        draw.rounded_rectangle((pad, py0, pad + stripe_w + 3, py0 + plate_h), radius=4, fill=accent)
    else:
        draw.rounded_rectangle((pad + size - stripe_w - 3, py0, pad + size, py0 + plate_h), radius=4, fill=accent)

    inner_w = size - 28
    nfont, nsz, nlines = fit_lines(name.strip().upper(), inner_w, plate_h * 0.56, max(16, round(plate_h * 0.36)), 12, "black", 1.05, 1)
    sfont, ssz, slines = fit_lines(subtitle.strip(), inner_w, plate_h * 0.36, max(11, round(plate_h * 0.22)), 10, "bold", 1.05, 1)

    n_txt = nlines[0] if nlines else name.upper()
    s_txt = slines[0] if slines else subtitle
    nb = draw.textbbox((0, 0), n_txt, font=nfont)
    sb = draw.textbbox((0, 0), s_txt, font=sfont)

    nh = nb[3] - nb[1]
    sh = sb[3] - sb[1] if s_txt else 0
    total_h = nh + (sh + 4 if sh else 0)
    ty = py0 + (plate_h - total_h) // 2

    nx = pad + (size - (nb[2] - nb[0])) // 2 - nb[0]
    draw.text((nx, ty - nb[1]), n_txt, font=nfont, fill=(248, 250, 252, 255 if active else 165))
    if s_txt:
        sx = pad + (size - (sb[2] - sb[0])) // 2 - sb[0]
        scol = hex_rgba(accent_hex, 255 if active else 130)
        draw.text((sx, ty + nh + 4 - sb[1]), s_txt, font=sfont, fill=scol)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_reaction(kind, size_s, accent_hex, out_png):
    kind = kind.strip().lower()
    size = int(size_s)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)
    outline = (16, 12, 18, 255)
    stroke = max(3, size // 28)

    if kind == "anger_vein":
        # Classic 4-curve anime popping cross-vein (💢)
        cx, cy = size * 0.5, size * 0.5
        r_off = size * 0.23
        arc_r = size * 0.20
        for dx, dy, st, en in [
            (-r_off, -r_off, 0, 90),
            (r_off, -r_off, 90, 180),
            (r_off, r_off, 180, 270),
            (-r_off, r_off, 270, 360),
        ]:
            box = (cx + dx - arc_r, cy + dy - arc_r, cx + dx + arc_r, cy + dy + arc_r)
            draw.arc(box, start=st, end=en, fill=outline, width=max(11, size // 6))
            draw.arc(box, start=st, end=en, fill=(242, 34, 52, 255), width=max(7, size // 10))
            draw.arc(box, start=st + 12, end=en - 12, fill=(255, 200, 205, 235), width=max(2, size // 32))

    elif kind == "sweat_drop":
        # Glossy anime sweat drop (💧)
        cx = size * 0.5
        top_y = size * 0.10
        bot_y = size * 0.88
        w = size * 0.28
        pts = [
            (cx, top_y),
            (cx + w * 0.82, size * 0.48),
            (cx + w, size * 0.66),
            (cx + w * 0.68, bot_y - size * 0.05),
            (cx, bot_y),
            (cx - w * 0.68, bot_y - size * 0.05),
            (cx - w, size * 0.66),
            (cx - w * 0.82, size * 0.48),
        ]
        draw.polygon(pts, fill=(64, 196, 255, 248), outline=outline)
        for i in range(len(pts)):
            draw.line((pts[i], pts[(i + 1) % len(pts)]), fill=outline, width=stroke)
        # Inner lighter blue lower reflection + white specular dot
        draw.ellipse((cx - w * 0.45, size * 0.48, cx - w * 0.08, size * 0.72), fill=(225, 250, 255, 245))
        draw.ellipse((cx - w * 0.12, size * 0.72, cx + w * 0.45, size * 0.81), fill=(170, 235, 255, 180))

    elif kind == "sparkle":
        # Cluster of 3 golden 4-point anime sparkles
        specs = [
            (size * 0.45, size * 0.48, size * 0.36, size * 0.085, 8, (255, 224, 72, 255)),
            (size * 0.76, size * 0.26, size * 0.18, size * 0.045, -14, (255, 246, 175, 255)),
            (size * 0.24, size * 0.74, size * 0.15, size * 0.038, 22, (255, 200, 55, 255)),
        ]
        for cx, cy, ro, ri, ang, fill_c in specs:
            pts = four_point_star(cx, cy, ro, ri, ang)
            draw.polygon(pts, fill=fill_c, outline=outline)
            draw.line(pts + [pts[0]], fill=outline, width=max(2, stroke - 1))

    elif kind == "smug_glint":
        # Sharp diagonal lens glint flare
        cx, cy = size * 0.5, size * 0.5
        pts_big = four_point_star(cx, cy, size * 0.46, size * 0.075, -18)
        draw.polygon(pts_big, fill=(255, 235, 120, 255), outline=outline)
        draw.line(pts_big + [pts_big[0]], fill=outline, width=max(2, stroke - 1))
        pts_in = four_point_star(cx, cy, size * 0.28, size * 0.045, -18)
        draw.polygon(pts_in, fill=(255, 255, 255, 255))

    elif kind == "shock":
        # Jagged yellow comic burst with bold ?!
        cx, cy = size * 0.5, size * 0.5
        pts = []
        spikes = 14
        for i in range(spikes * 2):
            ang = i * math.pi / spikes
            r = size * (0.46 if i % 2 == 0 else 0.29)
            pts.append((cx + math.cos(ang) * r, cy + math.sin(ang) * r))
        draw.polygon(pts, fill=(255, 214, 48, 255), outline=outline)
        draw.line(pts + [pts[0]], fill=outline, width=stroke)
        font = load_font("impact", int(size * 0.44))
        txt = "?!"
        tb = draw.textbbox((0, 0), txt, font=font)
        draw.text(
            (cx - (tb[2] - tb[0]) / 2 - tb[0], cy - (tb[3] - tb[1]) / 2 - tb[1] - size * 0.02),
            txt,
            font=font,
            fill=(230, 32, 48, 255),
            stroke_width=max(2, size // 32),
            stroke_fill=outline,
        )

    elif kind == "laugh_burst":
        # Comic "HA! HA!" burst
        font1 = load_font("impact", int(size * 0.36))
        font2 = load_font("impact", int(size * 0.28))
        draw.text(
            (size * 0.08, size * 0.14), "HA!", font=font1,
            fill=(255, 232, 66, 255), stroke_width=max(4, stroke + 1), stroke_fill=outline,
        )
        draw.text(
            (size * 0.36, size * 0.50), "HA!", font=font2,
            fill=(255, 130, 56, 255), stroke_width=max(3, stroke), stroke_fill=outline,
        )
        canvas = canvas.rotate(10, resample=Image.Resampling.BICUBIC)

    elif kind == "gloom_lines":
        # Vertical indigo-blue anime dread lines fading downward
        w, h = size, int(size * 0.9)
        canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        gdraw = ImageDraw.Draw(canvas)
        rng = random.Random(42)
        num_lines = 11
        for i in range(num_lines):
            x = int((i + 0.5) * w / num_lines + rng.randint(-3, 3))
            lw = rng.randint(max(3, w // 34), max(5, w // 20))
            max_l = int(h * rng.uniform(0.55, 0.95))
            for y in range(max_l):
                t = 1.0 - (y / max_l)
                alpha = int(215 * (t ** 1.1))
                gdraw.line((x - lw // 2, y, x + lw // 2, y), fill=(52, 78, 168, alpha))

    elif kind == "whisper_hush":
        # Soft purple comic cloud with "shhh..."
        draw.rounded_rectangle(
            (size * 0.08, size * 0.24, size * 0.92, size * 0.72),
            radius=size * 0.20,
            fill=(74, 42, 128, 238),
            outline=(232, 210, 255, 255),
            width=max(3, stroke - 1),
        )
        font = load_font("bold", int(size * 0.22))
        txt = "shhh..."
        tb = draw.textbbox((0, 0), txt, font=font)
        draw.text(
            ((size - (tb[2] - tb[0])) / 2 - tb[0], (size * 0.96 - (tb[3] - tb[1])) / 2 - tb[1]),
            txt,
            font=font,
            fill=(250, 240, 255, 255),
        )

    else:
        # "question" default comic mark
        font = load_font("impact", int(size * 0.68))
        txt = "?"
        tb = draw.textbbox((0, 0), txt, font=font)
        draw.text(
            ((size - (tb[2] - tb[0])) / 2 - tb[0], (size - (tb[3] - tb[1])) / 2 - tb[1] - size * 0.04),
            txt,
            font=font,
            fill=hex_rgba(accent_hex, 255),
            stroke_width=max(4, stroke + 2),
            stroke_fill=outline,
        )

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_speedlines(width_s, height_s, color_hex, out_png):
    w, h = int(width_s), int(height_s)
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)
    col = hex_rgba(color_hex, 195)
    col_hi = (255, 255, 255, 165)

    cx, cy = w / 2.0, h / 2.0
    max_r = math.hypot(cx, cy) * 1.15
    rng = random.Random(hash(color_hex) & 0xFFFF)

    num_rays = 72
    for i in range(num_rays):
        ang = (2.0 * math.pi * i) / num_rays + rng.uniform(-0.025, 0.025)
        inner_r = max_r * rng.uniform(0.46, 0.68)
        half_ang = rng.uniform(0.006, 0.022)
        p0 = (cx + math.cos(ang) * inner_r, cy + math.sin(ang) * inner_r)
        p1 = (cx + math.cos(ang - half_ang) * max_r, cy + math.sin(ang - half_ang) * max_r)
        p2 = (cx + math.cos(ang + half_ang) * max_r, cy + math.sin(ang + half_ang) * max_r)
        draw.polygon([p0, p1, p2], fill=col_hi if i % 5 == 0 else col)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_stamp(text, width_s, height_s, color_hex, out_png):
    w, h = int(width_s), int(height_s)
    label = text.strip().upper()
    accent = hex_rgba(color_hex, 255)
    outline = (12, 10, 14, 255)

    box_w = max(380, round(w * 0.42))
    box_h = max(170, round(h * 0.21))
    canvas = Image.new("RGBA", (box_w, box_h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)

    cx, cy = box_w / 2.0, box_h / 2.0
    spikes = 16
    burst_pts = []
    for i in range(spikes * 2):
        ang = (i * math.pi) / spikes
        rx = box_w * (0.47 if i % 2 == 0 else 0.37)
        ry = box_h * (0.45 if i % 2 == 0 else 0.32)
        burst_pts.append((cx + math.cos(ang) * rx, cy + math.sin(ang) * ry))

    # Drop shadow
    shadow = Image.new("RGBA", (box_w, box_h), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).polygon([(x, y + 6) for x, y in burst_pts], fill=(0, 0, 0, 190))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=6))
    canvas.alpha_composite(shadow)

    # Outer spiky comic badge
    draw.polygon(burst_pts, fill=accent, outline=outline)
    draw.line(burst_pts + [burst_pts[0]], fill=outline, width=max(5, box_h // 24))

    # Bold tilted Impact lettering
    max_fs = int(box_h * 0.42)
    font, fsz, lines = fit_lines(label, box_w * 0.68, box_h * 0.62, max_fs, 22, "impact", 1.0, 1)
    disp = lines[0] if lines else label
    tb = draw.textbbox((0, 0), disp, font=font)
    tx = cx - (tb[2] - tb[0]) / 2 - tb[0]
    ty = cy - (tb[3] - tb[1]) / 2 - tb[1]
    draw.text(
        (tx, ty), disp, font=font,
        fill=(255, 252, 232, 255),
        stroke_width=max(5, fsz // 10),
        stroke_fill=outline,
    )

    canvas = canvas.rotate(7, resample=Image.Resampling.BICUBIC, expand=True)
    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_momentum_bar(width_s, height_s, p1_name, p1_hex, p2_name, p2_hex, balance_s, round_badge, out_png):
    w, h = int(width_s), int(height_s)
    balance = max(8.0, min(92.0, float(balance_s)))
    c1 = hex_rgba(p1_hex, 255)
    c2 = hex_rgba(p2_hex, 255)

    bar_w = round(w * 0.50)
    bar_h = max(16, round(h * 0.017))
    pad_x = 18
    pad_y = 12
    round_h = max(24, round(h * 0.025))
    panel_w = bar_w + pad_x * 2
    panel_h = pad_y * 2 + round_h + 10 + bar_h + 6

    canvas = Image.new("RGBA", (panel_w + 16, panel_h + 16), (0, 0, 0, 0))
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (8, 12, 8 + panel_w, 12 + panel_h), radius=16, fill=(0, 0, 0, 155)
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=6))
    canvas.alpha_composite(shadow)

    draw = ImageDraw.Draw(canvas)
    ox, oy = 8, 8
    draw.rounded_rectangle(
        (ox, oy, ox + panel_w, oy + panel_h),
        radius=16,
        fill=(12, 16, 24, 212),
        outline=(255, 255, 255, 42),
        width=2,
    )

    nfont = load_font("black", max(13, round(h * 0.017)))
    rfont = load_font("black", max(12, round(h * 0.015)))

    # Left name (p1)
    p1_lbl = p1_name.strip().upper()[:16]
    b1 = draw.textbbox((0, 0), p1_lbl, font=nfont)
    draw.text((ox + pad_x, oy + pad_y + (round_h - (b1[3] - b1[1])) // 2 - b1[1]), p1_lbl, font=nfont, fill=c1)

    # Right name (p2)
    p2_lbl = p2_name.strip().upper()[:16]
    b2 = draw.textbbox((0, 0), p2_lbl, font=nfont)
    draw.text((ox + panel_w - pad_x - (b2[2] - b2[0]), oy + pad_y + (round_h - (b2[3] - b2[1])) // 2 - b2[1]), p2_lbl, font=nfont, fill=c2)

    # Center round pill
    rb_txt = round_badge.strip().upper()
    rb = draw.textbbox((0, 0), rb_txt, font=rfont)
    rw = (rb[2] - rb[0]) + 26
    rx = ox + (panel_w - rw) // 2
    ry = oy + pad_y
    draw.rounded_rectangle((rx, ry, rx + rw, ry + round_h), radius=round_h // 2, fill=(240, 199, 94, 240))
    draw.text((rx + (rw - (rb[2] - rb[0])) // 2 - rb[0], ry + (round_h - (rb[3] - rb[1])) // 2 - rb[1]), rb_txt, font=rfont, fill=(14, 16, 22, 255))

    # Tug-of-war meter
    bx0 = ox + pad_x
    by0 = oy + pad_y + round_h + 10
    split_x = int(bx0 + bar_w * (balance / 100.0))
    draw.rounded_rectangle((bx0, by0, bx0 + bar_w, by0 + bar_h), radius=bar_h // 2, fill=c2)
    draw.rounded_rectangle((bx0, by0, split_x + bar_h // 2, by0 + bar_h), radius=bar_h // 2, fill=c1)
    # Trim overlap cleanly with sharp vertical divider spark
    draw.rectangle((split_x - 3, by0 - 4, split_x + 3, by0 + bar_h + 4), fill=(255, 252, 235, 255))

    # Subtle 50% tick
    mid_x = bx0 + bar_w // 2
    draw.line((mid_x, by0 - 2, mid_x, by0 + bar_h + 2), fill=(255, 255, 255, 110), width=1)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_vs_card(width_s, height_s, topic, p1_face, p1_name, p1_class, p1_hex, p2_face, p2_name, p2_class, p2_hex, out_png):
    w, h = int(width_s), int(height_s)
    c1 = hex_rgba(p1_hex, 255)
    c2 = hex_rgba(p2_hex, 255)
    gold = (240, 199, 94, 255)

    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)

    # Diagonal dramatic split backdrop (nearly opaque so stage portraits don't ghost behind)
    draw.polygon([(0, 0), (w * 0.54, 0), (w * 0.44, h), (0, h)], fill=(12, 22, 42, 246))
    draw.polygon([(w * 0.54, 0), (w, 0), (w, h), (w * 0.44, h)], fill=(42, 16, 20, 246))
    draw.line((w * 0.54, 0, w * 0.44, h), fill=gold, width=max(5, w // 260))

    # Portraits facing each other
    psize = min(round(h * 0.36), round(w * 0.22))
    py = round(h * 0.31)
    p1_card, r1 = make_face_card(p1_face, psize, side="left", dimmed=False)
    p2_card, r2 = make_face_card(p2_face, psize, side="right", dimmed=False)

    p1x = round(w * 0.14)
    p2x = round(w * 0.86) - psize
    canvas.alpha_composite(p1_card, (p1x, py))
    canvas.alpha_composite(p2_card, (p2x, py))

    draw.rounded_rectangle((p1x - 4, py - 4, p1x + psize + 4, py + psize + 4), radius=r1 + 4, outline=c1, width=6)
    draw.rounded_rectangle((p2x - 4, py - 4, p2x + psize + 4, py + psize + 4), radius=r2 + 4, outline=c2, width=6)

    # Fighter labels below portraits
    nfont = load_font("black", max(22, round(h * 0.036)))
    sfont = load_font("bold", max(14, round(h * 0.022)))
    for px, name, cls, col in [
        (p1x, p1_name, p1_class, c1),
        (p2x, p2_name, p2_class, c2),
    ]:
        nb = draw.textbbox((0, 0), name.upper(), font=nfont)
        draw.text((px + (psize - (nb[2] - nb[0])) // 2 - nb[0], py + psize + 18 - nb[1]), name.upper(), font=nfont, fill=(255, 255, 255, 255))
        clines = wrap_lines(cls, psize + 60, sfont, max_lines=1)
        ct = clines[0] if clines else cls
        sb = draw.textbbox((0, 0), ct, font=sfont)
        draw.text((px + (psize - (sb[2] - sb[0])) // 2 - sb[0], py + psize + 26 + (nb[3] - nb[1]) - sb[1]), ct, font=sfont, fill=col)

    # Center VS starburst emblem
    cx, cy = w // 2, py + psize // 2
    vs_r = round(h * 0.115)
    pts = []
    for i in range(24):
        ang = i * math.pi / 12.0
        r = vs_r * (1.15 if i % 2 == 0 else 0.80)
        pts.append((cx + math.cos(ang) * r, cy + math.sin(ang) * r))
    draw.polygon(pts, fill=gold, outline=(12, 12, 16, 255))
    draw.line(pts + [pts[0]], fill=(12, 12, 16, 255), width=6)
    vs_font = load_font("impact", round(h * 0.10))
    vb = draw.textbbox((0, 0), "VS", font=vs_font)
    draw.text(
        (cx - (vb[2] - vb[0]) // 2 - vb[0], cy - (vb[3] - vb[1]) // 2 - vb[1] - 2),
        "VS", font=vs_font, fill=(255, 255, 255, 255), stroke_width=6, stroke_fill=(12, 12, 16, 255),
    )

    # Top topic banner
    badge_font = load_font("black", max(14, round(h * 0.021)))
    badge = "AI DEBATE"
    bb = draw.textbbox((0, 0), badge, font=badge_font)
    bw = (bb[2] - bb[0]) + 34
    bh = (bb[3] - bb[1]) + 16
    bx = (w - bw) // 2
    by = round(h * 0.07)
    draw.rounded_rectangle((bx, by, bx + bw, by + bh), radius=bh // 2, fill=gold)
    draw.text((bx + (bw - (bb[2] - bb[0])) // 2 - bb[0], by + (bh - (bb[3] - bb[1])) // 2 - bb[1]), badge, font=badge_font, fill=(14, 16, 22, 255))

    tfont, tsz, tlines = fit_lines(topic.strip().upper(), round(w * 0.80), round(h * 0.15), round(h * 0.056), 24, "black", 1.12, 2)
    ty = by + bh + 16
    for ln in tlines:
        tb = draw.textbbox((0, 0), ln, font=tfont)
        draw.text(
            ((w - (tb[2] - tb[0])) // 2 - tb[0], ty),
            ln, font=tfont, fill=(255, 255, 255, 255), stroke_width=4, stroke_fill=(10, 12, 18, 255),
        )
        ty += round(tsz * 1.12)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_audience_card(width_s, height_s, asker_label, question_text, target_name, accent_hex, out_png):
    w, h = int(width_s), int(height_s)
    accent = hex_rgba(accent_hex, 255)
    card_w = round(w * 0.44)
    pad_x = 28
    pad_y = 22
    inner_w = card_w - pad_x * 2

    lfont = load_font("black", max(14, round(h * 0.020)))
    qfont, qsz, qlines = fit_lines(question_text.strip(), inner_w, round(h * 0.24), max(22, round(h * 0.032)), 16, "bold", 1.28, 5)
    tfont = load_font("bold", max(13, round(h * 0.019)))

    card_h = pad_y * 2 + 34 + 14 + len(qlines) * round(qsz * 1.28) + 16 + 26
    canvas = Image.new("RGBA", (card_w + 30, card_h + 30), (0, 0, 0, 0))
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((15, 21, 15 + card_w, 21 + card_h), radius=20, fill=(0, 0, 0, 185))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=9))
    canvas.alpha_composite(shadow)

    draw = ImageDraw.Draw(canvas)
    ox, oy = 15, 15
    draw.rounded_rectangle(
        (ox, oy, ox + card_w, oy + card_h),
        radius=20,
        fill=(14, 18, 26, 232),
        outline=accent,
        width=3,
    )
    # Header badge
    lbl = (asker_label.strip() or "AUDIENCE Q&A").upper()
    lb = draw.textbbox((0, 0), lbl, font=lfont)
    lw = (lb[2] - lb[0]) + 28
    draw.rounded_rectangle((ox + pad_x, oy + pad_y, ox + pad_x + lw, oy + pad_y + 34), radius=17, fill=accent)
    draw.text((ox + pad_x + 14 - lb[0], oy + pad_y + (34 - (lb[3] - lb[1])) // 2 - lb[1]), lbl, font=lfont, fill=contrast_fg(accent))

    y = oy + pad_y + 34 + 14
    for ln in qlines:
        draw.text((ox + pad_x, y), ln, font=qfont, fill=(248, 250, 252, 255))
        y += round(qsz * 1.28)

    y += 12
    draw.text((ox + pad_x, y), f"TO: {target_name.upper()}", font=tfont, fill=accent)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def cmd_scoreboard(width_s, height_s, scores_json_path, p1_name, p1_hex, p2_name, p2_hex, reveal_step_s, out_png):
    w, h = int(width_s), int(height_s)
    c1 = hex_rgba(p1_hex, 255)
    c2 = hex_rgba(p2_hex, 255)
    gold = (240, 199, 94, 255)

    with open(scores_json_path, encoding="utf-8") as f:
        data = json.load(f)

    criteria = data.get("criteria", [])
    winner_key = str(data.get("winner", "")).lower()
    show_winner = reveal_step_s.strip().lower() == "winner"
    reveal_count = len(criteria) if show_winner else max(0, min(len(criteria), int(reveal_step_s)))

    card_w = round(w * 0.48)
    row_h = max(72, round(h * 0.088))
    header_h = 84
    footer_h = 92 if show_winner else 64
    card_h = header_h + max(1, len(criteria)) * row_h + footer_h + 24

    canvas = Image.new("RGBA", (card_w + 36, card_h + 36), (0, 0, 0, 0))
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((18, 24, 18 + card_w, 24 + card_h), radius=22, fill=(0, 0, 0, 200))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=10))
    canvas.alpha_composite(shadow)

    draw = ImageDraw.Draw(canvas)
    ox, oy = 18, 18
    draw.rounded_rectangle(
        (ox, oy, ox + card_w, oy + card_h),
        radius=22,
        fill=(12, 16, 24, 238),
        outline=gold,
        width=3,
    )

    hfont = load_font("black", max(20, round(h * 0.028)))
    nfont = load_font("black", max(14, round(h * 0.019)))
    cfont = load_font("bold", max(14, round(h * 0.020)))
    sfont = load_font("black", max(16, round(h * 0.022)))

    title = "JUDGE SCORECARD"
    tb = draw.textbbox((0, 0), title, font=hfont)
    draw.text((ox + (card_w - (tb[2] - tb[0])) // 2 - tb[0], oy + 18 - tb[1]), title, font=hfont, fill=gold)

    # Side headers
    draw.text((ox + 28, oy + 54), p1_name.upper()[:18], font=nfont, fill=c1)
    p2u = p2_name.upper()[:18]
    b2 = draw.textbbox((0, 0), p2u, font=nfont)
    draw.text((ox + card_w - 28 - (b2[2] - b2[0]), oy + 54), p2u, font=nfont, fill=c2)

    bar_total_w = (card_w - 104) // 2
    mid_x = ox + card_w // 2
    p1_total = 0
    p2_total = 0

    for idx, crit in enumerate(criteria):
        ry = oy + header_h + idx * row_h
        cname = str(crit.get("name", f"Metric {idx + 1}")).upper()
        s1 = float(crit.get("p1_score", 0))
        s2 = float(crit.get("p2_score", 0))
        revealed = idx < reveal_count
        if revealed:
            p1_total += s1
            p2_total += s2

        cb = draw.textbbox((0, 0), cname, font=cfont)
        draw.text((mid_x - (cb[2] - cb[0]) // 2 - cb[0], ry + 8 - cb[1]), cname, font=cfont, fill=(235, 240, 248, 255 if revealed else 90))

        by = ry + 38
        bh = 18
        # Left bar (grows leftward from center-gap)
        left_end = mid_x - 24
        left_start = left_end - bar_total_w
        draw.rounded_rectangle((left_start, by, left_end, by + bh), radius=bh // 2, fill=(255, 255, 255, 26))
        if revealed:
            fill_w = max(8, int(bar_total_w * max(0.0, min(1.0, s1 / 10.0))))
            draw.rounded_rectangle((left_end - fill_w, by, left_end, by + bh), radius=bh // 2, fill=c1)
            st1 = f"{int(s1) if s1.is_integer() else s1}"
            draw.text((left_start, by - 22), st1, font=sfont, fill=c1)

        # Right bar (grows rightward from center+gap)
        right_start = mid_x + 24
        right_end = right_start + bar_total_w
        draw.rounded_rectangle((right_start, by, right_end, by + bh), radius=bh // 2, fill=(255, 255, 255, 26))
        if revealed:
            fill_w = max(8, int(bar_total_w * max(0.0, min(1.0, s2 / 10.0))))
            draw.rounded_rectangle((right_start, by, right_start + fill_w, by + bh), radius=bh // 2, fill=c2)
            st2 = f"{int(s2) if s2.is_integer() else s2}"
            sb2 = draw.textbbox((0, 0), st2, font=sfont)
            draw.text((right_end - (sb2[2] - sb2[0]), by - 22), st2, font=sfont, fill=c2)

    # Totals row
    fy = oy + header_h + max(1, len(criteria)) * row_h + 12
    draw.line((ox + 28, fy, ox + card_w - 28, fy), fill=(255, 255, 255, 45), width=2)
    t1_txt = f"TOTAL: {int(p1_total) if float(p1_total).is_integer() else p1_total}"
    t2_txt = f"TOTAL: {int(p2_total) if float(p2_total).is_integer() else p2_total}"
    draw.text((ox + 28, fy + 14), t1_txt, font=sfont, fill=c1)
    tb2 = draw.textbbox((0, 0), t2_txt, font=sfont)
    draw.text((ox + card_w - 28 - (tb2[2] - tb2[0]), fy + 14), t2_txt, font=sfont, fill=c2)

    if show_winner:
        win_name = p1_name if winner_key == "positive" else p2_name
        win_col = c1 if winner_key == "positive" else c2
        banner = f"WINNER: {win_name.upper()}"
        wfont = load_font("impact", max(22, round(h * 0.032)))
        wb = draw.textbbox((0, 0), banner, font=wfont)
        bw = (wb[2] - wb[0]) + 44
        bh = (wb[3] - wb[1]) + 18
        bx = mid_x - bw // 2
        by = oy + card_h - bh - 14
        draw.rounded_rectangle((bx, by, bx + bw, by + bh), radius=14, fill=gold, outline=win_col, width=4)
        draw.text((bx + (bw - (wb[2] - wb[0])) // 2 - wb[0], by + (bh - (wb[3] - wb[1])) // 2 - wb[1]), banner, font=wfont, fill=(14, 16, 22, 255))

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    canvas.save(out_png)


def delegate_faceless(subcmd, args):
    subprocess.check_call([sys.executable, FACELESS_CARDS_PY, subcmd, *args])


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    cmd = sys.argv[1]
    args = sys.argv[2:]
    if cmd == "portrait":
        cmd_portrait(*args)
    elif cmd == "reaction":
        cmd_reaction(*args)
    elif cmd == "speedlines":
        cmd_speedlines(*args)
    elif cmd == "stamp":
        cmd_stamp(*args)
    elif cmd == "momentum-bar":
        cmd_momentum_bar(*args)
    elif cmd == "vs-card":
        cmd_vs_card(*args)
    elif cmd == "audience-card":
        cmd_audience_card(*args)
    elif cmd == "scoreboard":
        cmd_scoreboard(*args)
    elif cmd == "outro-card":
        delegate_faceless("outro-card", args)
    elif cmd == "scrim":
        delegate_faceless("scrim", args)
    else:
        raise SystemExit(f"Unknown subcommand: {cmd}")


if __name__ == "__main__":
    main()
