"""Builds the Moli brand mark and every launcher / store icon from the user's
supplied M logo.

Input : assets/brand/moli_logo_original.png  (supplied original, white
        background, cobalt M; JPEG-encoded despite the .png name)
Output: assets/brand/moli_mark.png  + Android / iOS / Windows / Web icons

Requires Pillow and numpy. No network access.
"""

from __future__ import annotations

import json
import pathlib

import numpy as np
from PIL import Image, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "assets" / "brand" / "moli_logo_original.png"
BRAND = ROOT / "assets" / "brand"

COBALT = (11, 106, 226)
PAPER = (255, 255, 255)  # pure-white icon background
INK = (17, 17, 16)


def build_mark() -> Image.Image:
    """Extract the hand-drawn M from its white JPEG background as clean alpha."""
    src = Image.open(SOURCE).convert("RGB")
    arr = np.asarray(src).astype(np.float32)

    # JPEG background is almost pure white; the logo is strongly blue, so the
    # red channel gives a clean anti-aliased coverage mask.
    alpha = np.clip((255.0 - arr[:, :, 0]) / (255.0 - COBALT[0]), 0.0, 1.0)
    alpha[alpha < 0.035] = 0.0
    alpha = np.clip((alpha - 0.02) / 0.94, 0.0, 1.0)

    mask = Image.fromarray(np.uint8(np.round(alpha * 255)), mode="L")
    # Very light median blur cleans JPEG mosquito noise along the fringe.
    mask = mask.filter(ImageFilter.MedianFilter(3))
    bbox = mask.point(lambda p: 255 if p > 16 else 0).getbbox()
    if bbox is None:
        raise SystemExit("Could not find the M logo in the source image")
    pad = 22
    x0, y0, x1, y1 = bbox
    crop = mask.crop(
        (max(0, x0 - pad), max(0, y0 - pad), min(mask.width, x1 + pad), min(mask.height, y1 + pad))
    )
    # Normalise to a generous 1200 px wide master mark.
    target_w = 1200
    target_h = round(crop.height * target_w / crop.width)
    crop = crop.resize((target_w, target_h), Image.Resampling.LANCZOS)
    mark = Image.new("RGBA", (target_w, target_h), COBALT + (0,))
    mark.putalpha(crop)
    return mark


def make_icon(mark: Image.Image, logo_ratio: float = 0.62, background=PAPER) -> Image.Image:
    """Square, opaque launcher icon with the M optically centred."""
    size = 1024
    icon = Image.new("RGB", (size, size), background)
    logo_w = round(size * logo_ratio)
    logo_h = round(mark.height * logo_w / mark.width)
    resized = mark.resize((logo_w, logo_h), Image.Resampling.LANCZOS)
    # Optical centre: raise the wide M a hair so it feels balanced in a circle.
    x = (size - logo_w) // 2
    y = (size - logo_h) // 2 - round(size * 0.012)
    icon.paste(resized, (x, y), resized)
    return icon


def make_adaptive_foreground(mark: Image.Image, size: int) -> Image.Image:
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    # 0.52 keeps the wide M inside the adaptive-icon circular safe zone
    # (half-diagonal ~33dp of the 36dp safe radius) under circle/squircle masks.
    logo_w = round(size * 0.52)
    logo_h = round(mark.height * logo_w / mark.width)
    resized = mark.resize((logo_w, logo_h), Image.Resampling.LANCZOS)
    canvas.paste(resized, ((size - logo_w) // 2, (size - logo_h) // 2), resized)
    return canvas


def main() -> None:
    BRAND.mkdir(parents=True, exist_ok=True)
    mark = build_mark()
    mark.save(BRAND / "moli_mark.png", optimize=True)
    master = make_icon(mark)
    master.save(BRAND / "moli_app_icon_1024.png", optimize=True)
    # Store a white-background marketing preview without any alpha channel.
    preview = Image.new("RGB", (1280, 720), PAPER)
    big = make_icon(mark, 0.70)
    big_small = big.resize((400, 400), Image.Resampling.LANCZOS)
    # Soft circular mask only for the preview, like a launcher on a home screen.
    mask = Image.new("L", (400, 400), 0)
    from PIL import ImageDraw
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 399, 399), radius=92, fill=255)
    preview.paste(big_small, (90, 160), mask)
    preview.save(ROOT / "design" / "moli_icon_preview.png", optimize=True)

    # --- Android legacy launcher icons + adaptive foregrounds ----------------
    android = ROOT / "android" / "app" / "src" / "main" / "res"
    legacy = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    foreground = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
    for density, pixels in legacy.items():
        folder = android / f"mipmap-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        master.resize((pixels, pixels), Image.Resampling.LANCZOS).save(
            folder / "ic_launcher.png", optimize=True
        )
        make_adaptive_foreground(mark, foreground[density]).save(
            folder / "ic_launcher_foreground.png", optimize=True
        )

    # --- iOS AppIcon set (all sizes listed in Contents.json) -----------------
    ios = ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    contents = json.loads((ios / "Contents.json").read_text(encoding="utf-8"))
    written: set[str] = set()
    for entry in contents.get("images", []):
        filename = entry.get("filename")
        if not filename:
            continue
        size = float(entry["size"].split("x")[0])
        scale = float(entry["scale"].rstrip("x"))
        pixels = round(size * scale)
        # Apple rejects icons with an alpha channel.
        master.resize((pixels, pixels), Image.Resampling.LANCZOS).convert("RGB").save(
            ios / filename, optimize=True
        )
        written.add(filename)
    print(f"iOS icons written: {len(written)}")

    # --- Windows .ico (multi-resolution) -------------------------------------
    ico = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
    master.save(
        ico,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )

    # --- Web favicon + manifest icons ----------------------------------------
    web = ROOT / "web"
    master.resize((64, 64), Image.Resampling.LANCZOS).save(web / "favicon.png", optimize=True)
    for pixels in (192, 512):
        master.resize((pixels, pixels), Image.Resampling.LANCZOS).save(
            web / "icons" / f"Icon-{pixels}.png", optimize=True
        )
        # Maskable icons carry extra safe-zone padding.
        make_icon(mark, 0.52).resize((pixels, pixels), Image.Resampling.LANCZOS).save(
            web / "icons" / f"Icon-maskable-{pixels}.png", optimize=True
        )
    print(f"brand mark: {mark.width}x{mark.height}; icon set generated")


if __name__ == "__main__":
    main()
