#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 iOS App 图标 (无第三方依赖: 纯 zlib + struct 写 PNG)。"""
import os, math, struct, zlib

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "AppIcon")
SECTORS = ["#ffb347", "#38bdf8", "#c084fc", "#34d399", "#f472b6", "#fbbf24",
           "#ffb347", "#38bdf8", "#c084fc", "#34d399", "#f472b6", "#fbbf24"]


def hex2rgb(h):
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))


COLORS = [hex2rgb(c) for c in SECTORS]
BG_TOP = (26, 23, 48)      # #1a1730
BG_BOT = (13, 11, 20)      # #0d0b14
RING = (240, 236, 250)


def mix(a, b, t):
    return (a[0] + (b[0] - a[0]) * t,
            a[1] + (b[1] - a[1]) * t,
            a[2] + (b[2] - a[2]) * t)


def sample(x, y, s):
    """返回该采样点颜色 (考虑中心对称的转盘几何)。"""
    cx, cy = 0.5 * s, 0.515 * s
    R = 0.395 * s
    dx, dy = x - cx, y - cy
    r = math.hypot(dx, dy)

    # 背景竖向渐变
    col = mix(BG_TOP, BG_BOT, y / s)

    if r <= R:
        ang = math.atan2(dy, dx)                      # -pi..pi, 0 = 右侧
        steps = len(COLORS)
        seg = (ang + math.pi / 2) % (2 * math.pi)     # 让第一个扇区朝上
        width = 2 * math.pi / steps
        idx = int(seg // width) % steps
        col = COLORS[idx]
        # 扇区分割线
        frac = seg / width - idx
        edge = min(frac, 1 - frac) * width * r
        if edge < 0.006 * s:
            col = mix(col, RING, 0.85)
        # 外圈描边
        if R - r < 0.012 * s:
            col = mix(RING, col, 0.25)
    # 中心轴
    if r <= 0.085 * s:
        col = mix((20, 18, 32), RING, 1.0 if 0.070 * s < r <= 0.078 * s else 0.0)
        if r <= 0.070 * s:
            col = (20, 18, 32)

    # 顶部指针 (白色三角, 指向下)
    px0, px1 = 0.5 * s, 0.5 * s
    ty0, ty1 = 0.075 * s, 0.215 * s
    if ty0 <= y <= ty1:
        half = (y - ty0) / (ty1 - ty0) * 0.085 * s
        if abs(x - px0) <= half:
            col = RING
    return col


def render(size, ss=2):
    n = size * ss
    rows = []
    inv = 1.0 / (ss * ss)
    for py in range(size):
        row = bytearray()
        for px in range(size):
            r = g = b = 0.0
            for sy in range(ss):
                for sx in range(ss):
                    c = sample((px * ss + sx + 0.5) / ss, (py * ss + sy + 0.5) / ss, size)
                    r += c[0]; g += c[1]; b += c[2]
            row += bytes((int(r * inv + 0.5), int(g * inv + 0.5), int(b * inv + 0.5), 255))
        rows.append(bytes(row))
    return rows


def write_png(path, rows, size):
    raw = b"".join(b"\x00" + r for r in rows)

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 9))
           + chunk(b"IEND", b""))
    with open(path, "wb") as f:
        f.write(png)


TARGETS = {
    "AppIcon60x60@2x.png": 120,
    "AppIcon60x60@3x.png": 180,
    "AppIcon40x40@2x.png": 80,
    "AppIcon40x40@3x.png": 120,
    "AppIcon29x29@2x.png": 58,
    "AppIcon29x29@3x.png": 87,
    "AppIcon-1024.png": 1024,
}


def main():
    os.makedirs(OUT, exist_ok=True)
    cache = {}
    for name, size in TARGETS.items():
        if size not in cache:
            ss = 2 if size >= 512 else 4
            if size >= 512:
                ss = 2
            cache[size] = render(size, ss)
            print("rendered %d" % size, flush=True)
        write_png(os.path.join(OUT, name), cache[size], size)
        print("wrote", name, flush=True)


if __name__ == "__main__":
    main()
