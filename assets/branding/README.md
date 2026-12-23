# Reflect · 映 — Brand Assets

- **English Name**: Reflect
- **Chinese Name**: 映
- **Full Brand**: Reflect · 映
- **Tagline (ZH)**: 所见，即共享。
- **Tagline (EN)**: See what I see.

## Color Specification
- **Background**: `#101010`
- **Primary Foreground**: `#F5F5F5`
- **Secondary Plane**: `#737373`

## Design Principles
- Swiss minimalist planar geometry: two slightly offset, mutually reflecting rounded rectangles separated by crisp negative space.
- Centered, balanced, no letters (`R`), no wireless/play symbols, no gradients, no drop shadows, and no pre-clipped system icon corners.

## Source Files
- `assets/branding/reflect-icon.svg` — Master square icon source (`1024×1024`, opaque `#101010` background).
- `assets/branding/reflect-foreground.svg` — Transparent foreground layer with negative-space mask.
- `assets/branding/reflect-background.svg` — Solid `#101010` background layer.
- `assets/branding/reflect-monochrome.svg` — Single-color layer for Android 13+ Themed Icons.
- `assets/branding/reflect-logo.svg` — Rounded-square SVG for Web favicon / docs.

## Android Adaptive Icon Safe Zone
- Canvas: `108×108 dp`.
- Safe zone: centered `66×66 dp` (`[21, 87]` on both axes).
- The core geometry sits within `[25.3, 82.7]` dp, preserving full visibility across Circle, Squircle, Rounded Square, and OEM masks (Honor, Xiaomi, OPPO, vivo, Samsung, Pixel).

## Regenerating Assets
To update icons, edit the master SVGs in `assets/branding/` and run:

```bash
python3 scripts/generate_brand_assets.py
```

The script requires only Python 3 standard library (no network or paid tools), regenerates all iOS, Android, and Web PNGs, and verifies dimensions and alpha channels.
