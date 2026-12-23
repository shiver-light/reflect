#!/usr/bin/env python3
"""
Unified Brand Asset Generator for Reflect · 映.

Reads master SVG geometry from assets/branding/reflect-icon.svg and generates
all platform PNGs and Android VectorDrawable / mipmap resources offline using
only the Python 3 standard library.
"""

from __future__ import annotations

import json
import math
import os
import shutil
import struct
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND_DIR = ROOT / "assets" / "branding"
MASTER_SVG = BRAND_DIR / "reflect-icon.svg"
LOGO_SVG = BRAND_DIR / "reflect-logo.svg"

IOS_ICONSET = ROOT / "ios" / "ReflectApp" / "Assets.xcassets" / "AppIcon.appiconset"
IOS_ASSETS_ROOT = ROOT / "ios" / "ReflectApp" / "Assets.xcassets"
ANDROID_RES = ROOT / "android" / "app" / "src" / "main" / "res"
WEB_PUBLIC = ROOT / "web" / "public"


def hex_to_rgb(hex_color: str) -> tuple[int, int, int]:
    h = hex_color.strip().lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def parse_master_svg(svg_path: Path) -> dict[str, dict]:
    tree = ET.parse(svg_path)
    root = tree.getroot()
    rects: dict[str, dict] = {}
    for elem in root.iter():
        tag = elem.tag.split("}")[-1]
        if tag == "rect":
            rid = elem.attrib.get("id", "")
            if rid:
                rects[rid] = {
                    "x": float(elem.attrib["x"]),
                    "y": float(elem.attrib["y"]),
                    "w": float(elem.attrib["width"]),
                    "h": float(elem.attrib["height"]),
                    "rx": float(elem.attrib.get("rx", "0")),
                    "fill": hex_to_rgb(elem.attrib["fill"]),
                    "fill_hex": elem.attrib["fill"],
                }
    for req in ("bg", "plane-back", "plane-cutout", "plane-front"):
        if req not in rects:
            raise RuntimeError(f"Missing required <rect id='{req}'> in {svg_path}")
    return rects


def rounded_rect_sdf(px: float, py: float, x: float, y: float, w: float, h: float, r: float) -> float:
    cx = x + w * 0.5
    cy = y + h * 0.5
    hx = w * 0.5 - r
    hy = h * 0.5 - r
    dx = abs(px - cx) - hx
    dy = abs(py - cy) - hy
    ox = max(dx, 0.0)
    oy = max(dy, 0.0)
    return math.hypot(ox, oy) + min(max(dx, dy), 0.0) - r


def write_png(path: Path, width: int, height: int, pixels: bytearray, has_alpha: bool) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    color_type = 6 if has_alpha else 2
    stride = width * (4 if has_alpha else 3)
    raw = bytearray()
    for row in range(height):
        raw.append(0)  # filter type 0
        start = row * stride
        raw.extend(pixels[start : start + stride])

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", crc)

    ihdr = struct.pack("!IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    png_bytes = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), level=9))
        + chunk(b"IEND", b"")
    )
    path.write_bytes(png_bytes)


def render_icon(rects: dict[str, dict], size: int, *, round_bg: bool = False) -> tuple[bytearray, bool]:
    """
    Rasterizes the master SVG geometry at `size x size` with 4x4 supersampling.
    Returns (pixel_bytes, has_alpha).
    """
    bg = rects["bg"]
    back = rects["plane-back"]
    cutout = rects["plane-cutout"]
    front = rects["plane-front"]

    scale = 1024.0 / size
    ss = 4
    inv_ss = 1.0 / ss
    inv_samples = 1.0 / (ss * ss)
    has_alpha = round_bg
    out = bytearray(size * size * (4 if has_alpha else 3))

    bg_r, bg_g, bg_b = bg["fill"]
    bk_r, bk_g, bk_b = back["fill"]
    fr_r, fr_g, fr_b = front["fill"]

    idx = 0
    edge_band = scale * 1.25
    for py in range(size):
        cy = (py + 0.5) * scale
        for px in range(size):
            cx = (px + 0.5) * scale

            # Fast path for interior / exterior pixels away from shape edges
            d_bg_c = rounded_rect_sdf(cx, cy, 0.0, 0.0, 1024.0, 1024.0, 224.0) if round_bg else -100.0
            d_front_c = rounded_rect_sdf(cx, cy, front["x"], front["y"], front["w"], front["h"], front["rx"])
            d_cut_c = rounded_rect_sdf(cx, cy, cutout["x"], cutout["y"], cutout["w"], cutout["h"], cutout["rx"])
            d_back_c = rounded_rect_sdf(cx, cy, back["x"], back["y"], back["w"], back["h"], back["rx"])

            near_edge = (
                (round_bg and abs(d_bg_c) < edge_band)
                or abs(d_front_c) < edge_band
                or abs(d_cut_c) < edge_band
                or abs(d_back_c) < edge_band
            )

            if not near_edge:
                if round_bg and d_bg_c > 0.0:
                    out[idx] = 0
                    out[idx + 1] = 0
                    out[idx + 2] = 0
                    out[idx + 3] = 0
                    idx += 4
                else:
                    if d_front_c <= 0.0:
                        cr, cg, cb = fr_r, fr_g, fr_b
                    elif d_back_c <= 0.0 and d_cut_c > 0.0:
                        cr, cg, cb = bk_r, bk_g, bk_b
                    else:
                        cr, cg, cb = bg_r, bg_g, bg_b
                    out[idx] = cr
                    out[idx + 1] = cg
                    out[idx + 2] = cb
                    if has_alpha:
                        out[idx + 3] = 255
                        idx += 4
                    else:
                        idx += 3
                continue

            r_acc = 0.0
            g_acc = 0.0
            b_acc = 0.0
            a_acc = 0.0
            for sy in range(ss):
                uy = (py + (sy + 0.5) * inv_ss) * scale
                for sx in range(ss):
                    ux = (px + (sx + 0.5) * inv_ss) * scale

                    if round_bg:
                        d_bg = rounded_rect_sdf(ux, uy, 0.0, 0.0, 1024.0, 1024.0, 224.0)
                        if d_bg > 0.0:
                            continue

                    d_front = rounded_rect_sdf(ux, uy, front["x"], front["y"], front["w"], front["h"], front["rx"])
                    if d_front <= 0.0:
                        cr, cg, cb = fr_r, fr_g, fr_b
                    else:
                        d_cut = rounded_rect_sdf(ux, uy, cutout["x"], cutout["y"], cutout["w"], cutout["h"], cutout["rx"])
                        d_back = rounded_rect_sdf(ux, uy, back["x"], back["y"], back["w"], back["h"], back["rx"])
                        if d_back <= 0.0 and d_cut > 0.0:
                            cr, cg, cb = bk_r, bk_g, bk_b
                        else:
                            cr, cg, cb = bg_r, bg_g, bg_b

                    r_acc += cr
                    g_acc += cg
                    b_acc += cb
                    a_acc += 255.0

            if has_alpha:
                alpha = int(round(a_acc * inv_samples))
                if alpha > 0:
                    out[idx] = min(255, int(round(r_acc / (a_acc / 255.0))))
                    out[idx + 1] = min(255, int(round(g_acc / (a_acc / 255.0))))
                    out[idx + 2] = min(255, int(round(b_acc / (a_acc / 255.0))))
                out[idx + 3] = alpha
                idx += 4
            else:
                out[idx] = int(round(r_acc * inv_samples))
                out[idx + 1] = int(round(g_acc * inv_samples))
                out[idx + 2] = int(round(b_acc * inv_samples))
                idx += 3

    return out, has_alpha


def verify_png(path: Path, expected_size: int, expected_alpha: bool) -> None:
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Invalid PNG signature: {path}"
    w, h, bit_depth, color_type = struct.unpack("!IIBB", data[16:26])
    assert w == expected_size and h == expected_size, f"{path}: expected {expected_size}x{expected_size}, got {w}x{h}"
    assert bit_depth == 8, f"{path}: unexpected bit depth {bit_depth}"
    if expected_alpha:
        assert color_type == 6, f"{path}: expected RGBA (color_type=6), got {color_type}"
    else:
        assert color_type == 2, f"{path}: expected opaque RGB (color_type=2), got {color_type}"


def write_android_vectors(rects: dict[str, dict]) -> None:
    """
    Writes 108x108 dp VectorDrawables for ic_launcher_foreground.xml and ic_launcher_monochrome.xml
    directly derived from the 1024x1024 SVG coordinates (scale = 108 / 1024).
    """
    s = 108.0 / 1024.0
    back = rects["plane-back"]
    cut = rects["plane-cutout"]
    front = rects["plane-front"]

    bx, by, bw, bh, br = back["x"] * s, back["y"] * s, back["w"] * s, back["h"] * s, back["rx"] * s
    cx, cy, cr = cut["x"] * s, cut["y"] * s, cut["rx"] * s
    fx, fy, fw, fh, fr = front["x"] * s, front["y"] * s, front["w"] * s, front["h"] * s, front["rx"] * s

    # Notched back rounded rectangle (top-left, top-right, bottom-left rounded; cutout notch at bottom-right)
    back_path = (
        f"M {bx + br:.2f},{by:.2f} "
        f"L {bx + bw - br:.2f},{by:.2f} "
        f"A {br:.2f},{br:.2f} 0 0 1 {bx + bw:.2f},{by + br:.2f} "
        f"L {bx + bw:.2f},{cy:.2f} "
        f"L {cx + cr:.2f},{cy:.2f} "
        f"A {cr:.2f},{cr:.2f} 0 0 0 {cx:.2f},{cy + cr:.2f} "
        f"L {cx:.2f},{by + bh:.2f} "
        f"L {bx + br:.2f},{by + bh:.2f} "
        f"A {br:.2f},{br:.2f} 0 0 1 {bx:.2f},{by + bh - br:.2f} "
        f"L {bx:.2f},{by + br:.2f} "
        f"A {br:.2f},{br:.2f} 0 0 1 {bx + br:.2f},{by:.2f} Z"
    )

    front_path = (
        f"M {fx + fr:.2f},{fy:.2f} "
        f"L {fx + fw - fr:.2f},{fy:.2f} "
        f"A {fr:.2f},{fr:.2f} 0 0 1 {fx + fw:.2f},{fy + fr:.2f} "
        f"L {fx + fw:.2f},{fy + fh - fr:.2f} "
        f"A {fr:.2f},{fr:.2f} 0 0 1 {fx + fw - fr:.2f},{fy + fh:.2f} "
        f"L {fx + fr:.2f},{fy + fh:.2f} "
        f"A {fr:.2f},{fr:.2f} 0 0 1 {fx:.2f},{fy + fh - fr:.2f} "
        f"L {fx:.2f},{fy + fr:.2f} "
        f"A {fr:.2f},{fr:.2f} 0 0 1 {fx + fr:.2f},{fy:.2f} Z"
    )

    fg_xml = f"""<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="{back['fill_hex']}"
        android:pathData="{back_path}" />
    <path
        android:fillColor="{front['fill_hex']}"
        android:pathData="{front_path}" />
</vector>
"""

    mono_xml = f"""<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#000000"
        android:fillAlpha="0.45"
        android:pathData="{back_path}" />
    <path
        android:fillColor="#000000"
        android:pathData="{front_path}" />
</vector>
"""

    (ANDROID_RES / "drawable").mkdir(parents=True, exist_ok=True)
    (ANDROID_RES / "drawable" / "ic_launcher_foreground.xml").write_text(fg_xml, encoding="utf-8")
    (ANDROID_RES / "drawable" / "ic_launcher_monochrome.xml").write_text(mono_xml, encoding="utf-8")


def main() -> None:
    rects = parse_master_svg(MASTER_SVG)

    outputs: list[tuple[Path, int, bool, bool]] = [
        # (path, size, round_bg, expect_alpha)
        (BRAND_DIR / "reflect-icon-1024.png", 1024, False, False),
        (BRAND_DIR / "google-play-512.png", 512, False, False),
        # iOS App Store & Universal Icon (strictly opaque RGB, no alpha)
        (IOS_ICONSET / "AppIcon-1024.png", 1024, False, False),
        # Android legacy mipmaps
        (ANDROID_RES / "mipmap-mdpi" / "ic_launcher.png", 48, False, False),
        (ANDROID_RES / "mipmap-hdpi" / "ic_launcher.png", 72, False, False),
        (ANDROID_RES / "mipmap-xhdpi" / "ic_launcher.png", 96, False, False),
        (ANDROID_RES / "mipmap-xxhdpi" / "ic_launcher.png", 144, False, False),
        (ANDROID_RES / "mipmap-xxxhdpi" / "ic_launcher.png", 192, False, False),
        (ANDROID_RES / "mipmap-mdpi" / "ic_launcher_round.png", 48, True, True),
        (ANDROID_RES / "mipmap-hdpi" / "ic_launcher_round.png", 72, True, True),
        (ANDROID_RES / "mipmap-xhdpi" / "ic_launcher_round.png", 96, True, True),
        (ANDROID_RES / "mipmap-xxhdpi" / "ic_launcher_round.png", 144, True, True),
        (ANDROID_RES / "mipmap-xxxhdpi" / "ic_launcher_round.png", 192, True, True),
        # Web icons
        (WEB_PUBLIC / "favicon-16x16.png", 16, True, True),
        (WEB_PUBLIC / "favicon-32x32.png", 32, True, True),
        (WEB_PUBLIC / "apple-touch-icon.png", 180, False, False),
        (WEB_PUBLIC / "icon-192.png", 192, True, True),
        (WEB_PUBLIC / "icon-512.png", 512, True, True),
    ]

    cache: dict[tuple[int, bool], tuple[bytearray, bool]] = {}
    for out_path, size, round_bg, expect_alpha in outputs:
        key = (size, round_bg)
        if key not in cache:
            cache[key] = render_icon(rects, size, round_bg=round_bg)
        pixels, has_alpha = cache[key]
        write_png(out_path, size, size, pixels, has_alpha=has_alpha)
        verify_png(out_path, size, expected_alpha=expect_alpha)

    # iOS Asset Catalog metadata
    IOS_ASSETS_ROOT.mkdir(parents=True, exist_ok=True)
    (IOS_ASSETS_ROOT / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )
    (IOS_ICONSET / "Contents.json").write_text(
        json.dumps(
            {
                "images": [
                    {
                        "filename": "AppIcon-1024.png",
                        "idiom": "universal",
                        "platform": "ios",
                        "size": "1024x1024",
                    }
                ],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )

    # Android Adaptive Icon XMLs
    write_android_vectors(rects)

    # Web SVG favicon
    WEB_PUBLIC.mkdir(parents=True, exist_ok=True)
    shutil.copy2(LOGO_SVG, WEB_PUBLIC / "favicon.svg")

    print(f"Generated and verified {len(outputs)} PNG assets + Android vectors + iOS AppIcon + Web favicon.svg")


if __name__ == "__main__":
    main()
