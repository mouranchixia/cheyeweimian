#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 iOS App 图标（需要 Pillow）。运行：python scripts/make_icons.py"""
import os
from PIL import Image, ImageDraw, ImageFont

BASE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(BASE, "..", "AppIcon")

TARGETS = {
    "AppIcon60x60@2x.png": 120,
    "AppIcon60x60@3x.png": 180,
    "AppIcon40x40@2x.png": 80,
    "AppIcon40x40@3x.png": 120,
    "AppIcon29x29@2x.png": 58,
    "AppIcon29x29@3x.png": 87,
    "AppIcon-1024.png": 1024,
}


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def load_font(size):
    candidates = [
        r"C:\Windows\Fonts\msyhbd.ttc",
        r"C:\Windows\Fonts\msyh.ttc",
        r"C:\Windows\Fonts\simhei.ttf",
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/STHeiti Medium.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
        "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    ]
    for path in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                continue
    return ImageFont.load_default()


def make_base(size=1024):
    top = (11, 61, 72)
    bottom = (20, 108, 112)
    img = Image.new("RGB", (size, size), top)
    pixels = img.load()
    for y in range(size):
        col = lerp(top, bottom, y / max(1, size - 1))
        for x in range(size):
            pixels[x, y] = col

    draw = ImageDraw.Draw(img, "RGBA")

    # 右上角的柔光圆
    draw.ellipse(
        (int(size * 0.56), int(-size * 0.12), int(size * 1.10), int(size * 0.42)),
        fill=(255, 255, 255, 26),
    )
    # 底部深色波浪，增加层次
    draw.ellipse(
        (int(-size * 0.25), int(size * 0.72), int(size * 0.85), int(size * 1.35)),
        fill=(4, 38, 50, 110),
    )

    # 白色答题卡
    card = (int(size * 0.17), int(size * 0.18), int(size * 0.83), int(size * 0.82))
    radius = int(size * 0.085)
    shadow = (card[0] + int(size * 0.015), card[1] + int(size * 0.025),
              card[2] + int(size * 0.015), card[3] + int(size * 0.025))
    draw.rounded_rectangle(shadow, radius=radius, fill=(0, 0, 0, 55))
    draw.rounded_rectangle(card, radius=radius, fill=(247, 251, 250, 255))

    # 卡片顶部色条
    bar = (card[0], card[1], card[2], card[1] + int(size * 0.085))
    draw.rounded_rectangle(bar, radius=radius, fill=(45, 166, 160, 255))
    draw.rectangle(
        (card[0], card[1] + int(size * 0.05), card[2], card[1] + int(size * 0.085)),
        fill=(45, 166, 160, 255),
    )

    # 答
    font = load_font(int(size * 0.43))
    text = "答"
    bbox = draw.textbbox((0, 0), text, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    tx = (size - tw) / 2 - bbox[0]
    ty = int(size * 0.43) - th / 2 - bbox[1] + int(size * 0.03)
    draw.text((tx, ty), text, font=font, fill=(15, 72, 80, 255))

    # 右下角对勾徽章
    cx, cy = int(size * 0.74), int(size * 0.75)
    r = int(size * 0.125)
    draw.ellipse((cx - r, cy - r, cx + r, cy + r), fill=(245, 158, 11, 255))
    draw.ellipse((cx - r + 9, cy - r + 9, cx + r - 9, cy + r - 9),
                 outline=(255, 255, 255, 210), width=max(3, size // 150))
    check_w = max(8, size // 42)
    draw.line(
        [(cx - int(r * 0.48), cy + int(r * 0.02)),
         (cx - int(r * 0.08), cy + int(r * 0.43)),
         (cx + int(r * 0.52), cy - int(r * 0.40))],
        fill=(255, 255, 255, 255), width=check_w, joint="curve",
    )
    return img


def main():
    os.makedirs(OUT, exist_ok=True)
    base = make_base(1024)
    for name, size in TARGETS.items():
        img = base.resize((size, size), Image.LANCZOS)
        img.save(os.path.join(OUT, name), "PNG")
        print("wrote", name, size)


if __name__ == "__main__":
    main()
