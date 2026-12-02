#!/usr/bin/env python3
"""Render the alternate Home Screen icons from the original artwork."""

import json
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
ORIGINALS = ROOT / "docs/design/assets/alternate-app-icons"
CATALOG = ROOT / "Soulo/Assets.xcassets"

# Xcode's single-size icon slot embeds a separate 1024 px raster for each
# device family. The alternate icons use device slots, while SouloGlass
# supplies the full-resolution App Store icon.
DEVICE_SLOTS = {
    "iphone": {20: (2, 3), 29: (2, 3), 40: (2, 3), 60: (2, 3)},
    "ipad": {20: (1, 2), 29: (1, 2), 40: (1, 2), 76: (1, 2), 83.5: (2,)},
}


def generate_icon(original: Path) -> None:
    icon_set = CATALOG / f"{original.stem}.appiconset"
    icon_set.mkdir(exist_ok=True)
    entries = []
    rendered_sizes = set()
    with Image.open(original) as source:
        icon = source.convert("RGB")
        profile = source.info.get("icc_profile")
        for device, sizes in DEVICE_SLOTS.items():
            for points, scales in sizes.items():
                for scale in scales:
                    pixels = int(points * scale)
                    filename = f"{pixels}.png"
                    if pixels not in rendered_sizes:
                        icon.resize((pixels, pixels), Image.Resampling.LANCZOS).save(
                            icon_set / filename, optimize=True, icc_profile=profile
                        )
                        rendered_sizes.add(pixels)
                    entries.append({
                        "filename": filename,
                        "idiom": device,
                        "scale": f"{scale}x",
                        "size": f"{points:g}x{points:g}",
                    })
    manifest = {"images": entries, "info": {"author": "xcode", "version": 1}}
    (icon_set / "Contents.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    originals = sorted(ORIGINALS.glob("*.png"))
    if not originals:
        raise SystemExit(f"No original alternate icons in {ORIGINALS}")
    for original in originals:
        generate_icon(original)


if __name__ == "__main__":
    main()
