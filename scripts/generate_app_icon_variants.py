#!/usr/bin/env python3
"""Package the Soulo Home Screen artwork and native tinted layers offline.

The default and dark artwork live in SouloGlass.icon/Assets. Replace those
square PNGs to update the artwork, then regenerate the configuration and
preview. Edit docs/design/assets/soulo-ring-vector.svg for the tinted layers.
"""
import json
from pathlib import Path
import xml.etree.ElementTree as ET
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "docs/design/assets/soulo-ring-vector.svg"
ICONS = ROOT / "Soulo/Resources/AppIcons"
DEFAULT_PREVIEW = ROOT / "Soulo/Assets.xcassets/CustomizationAppIcon.imageset/Soulo.jpg"
DEFAULT_RING_SCALE = 1.30


def main():
    svg = ET.parse(SOURCE).getroot()
    assert svg.attrib["viewBox"] == "0 0 1024 1024"
    assert not any(node.tag.rsplit("}", 1)[-1] in {"image", "filter"} for node in svg.iter()), "Keep the artwork vector-only and free of baked blur"
    assert not any("stroke" in node.attrib for node in svg.iter()), "Outline highlight strokes: native SVG import may fill open stroke contours"
    folder = ICONS / "SouloGlass.icon"
    (folder / "Assets").mkdir(parents=True, exist_ok=True)
    assets = folder / "Assets"
    for filename in ("Soulo-Default.png", "Soulo-Dark.png"):
        with Image.open(assets / filename) as artwork:
            assert artwork.mode == "RGB" and artwork.size == (1024, 1024), filename
            if filename == "Soulo-Default.png":
                width, height = artwork.size
                scaled = artwork.resize((round(width * DEFAULT_RING_SCALE), round(height * DEFAULT_RING_SCALE)),
                                        Image.Resampling.LANCZOS)
                left, top = (scaled.width - width) // 2, (scaled.height - height) // 2
                scaled.crop((left, top, left + width, top + height)).save(DEFAULT_PREVIEW, quality=95, subsampling=0)

    # Mono uses the identical vector contours with a brighter luminance range.
    # Override the image, not its fill: a fill override also fills open strokes.
    mono = SOURCE.read_text()
    palette = {
        "#D7B77E": "#DADADA", "#F3E4BA": "#FAFAFA",
        "#CBAB70": "#CCCCCC", "#F7EAC7": "#FFFFFF",
        "#D6B77D": "#E5E5E5", "#FFF3D4": "#FFFFFF",
        "#E7C991": "#E4E4E4", "#F8E9C2": "#FAFAFA",
        "#D5B37A": "#DADADA", "#FFF3CF": "#FFFFFF",
        "#FFF4D5": "#FFFFFF", "#FFF2CC": "#FFFFFF",
        "#B9945B": "#A0A0A0", "#BC9A62": "#A5A5A5",
        "#FFF0C7": "#FFFFFF", "#C6A168": "#B0B0B0"
    }
    for color, gray in palette.items():
        mono = mono.replace(color, gray)
    # Keep the cutout ribbons separate from the narrow highlights. Never
    # override SVG fill in Mono: doing so fills open highlight paths as well.
    ET.register_namespace("", "http://www.w3.org/2000/svg")
    for name, content in [("Gold", SOURCE.read_text()), ("Mono", mono)]:
        tree = ET.fromstring(content)
        group = tree.find("{http://www.w3.org/2000/svg}g")
        for part in ["Ribbons", "Details"]:
            selected = [node for node in group if node.attrib.get("data-layer") == part.lower()]
            assert selected, f"Missing {part} vector layer"
            result = ET.fromstring(content)
            target = result.find("{http://www.w3.org/2000/svg}g")
            target.clear()
            target.set("transform", group.attrib["transform"])
            target.extend(selected)
            (assets / f"Soulo-{part}-{name}.svg").write_text(ET.tostring(result, encoding="unicode") + "\n")
    # Remove only this generator's obsolete raster, never other artwork.
    for obsolete in ["Soulo-Ring.png", "Soulo-Ring.svg", "Soulo-Ring-Mono.svg", "Soulo-Original.png"]:
        (assets / obsolete).unlink(missing_ok=True)
    vector_visibility = [
        {"value": True}, {"appearance": "dark", "value": True},
        {"appearance": "tinted", "value": False}
    ]

    def artwork_group(name, filename, visible_in_dark):
        layer = {"image-name": filename, "name": name, "glass": False}
        if filename == "Soulo-Default.png":
            layer["position"] = {"scale": DEFAULT_RING_SCALE, "translation-in-points": [0, 0]}
        return {
            "name": name,
            "layers": [layer],
            "hidden-specializations": [
                {"value": visible_in_dark},
                {"appearance": "dark", "value": not visible_in_dark},
                {"appearance": "tinted", "value": True}
            ],
            "shadow": {"kind": "none", "opacity": 0}, "specular": False,
            "blur-material": 0, "translucency": {"enabled": False, "value": 0}
        }

    def vector_layer(part, glass):
        return {
            "image-name-specializations": [
                {"value": f"Soulo-{part}-Gold.svg"},
                {"appearance": "tinted", "value": f"Soulo-{part}-Mono.svg"}
            ], "name": part, "glass": glass
        }

    doc = {
        "fill": {"solid": "extended-srgb:1.00000,1.00000,1.00000,1.00000"},
        "fill-specializations": [{"appearance": "dark", "value": {
            "linear-gradient": ["srgb:0.13,0.12,0.10,1", "srgb:0.035,0.03,0.025,1"]
        }}],
        "groups": [
            artwork_group("Soulo · Light", "Soulo-Default.png", False),
            artwork_group("Soulo · Dark", "Soulo-Dark.png", True),
            {
                "name": "Vector ribbons · Tinted",
                "layers": [vector_layer("Ribbons", True)],
                "hidden-specializations": vector_visibility,
                "specular": True, "blur-material": 0,
                "shadow": {"kind": "neutral", "opacity": 0.12},
                "translucency": {"enabled": True, "value": 0.08}
            },
            {
                "name": "Vector details · Tinted",
                "layers": [vector_layer("Details", False)],
                "hidden-specializations": vector_visibility,
                "specular": False, "blur-material": 0,
                "shadow": {"kind": "none", "opacity": 0},
                "translucency": {"enabled": False, "value": 0}
            }
        ],
        "supported-platforms": {"squares": "shared"}
    }
    (folder / "icon.json").write_text(json.dumps(doc, indent=2) + "\n")
    print("Packaged the light and dark artwork and preserved the native tinted layers")


if __name__ == "__main__":
    main()
