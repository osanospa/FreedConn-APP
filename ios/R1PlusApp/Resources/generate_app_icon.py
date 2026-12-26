#!/usr/bin/env python3
"""Generate the R1-Plus app icon and its Xcode asset metadata."""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 4
ROOT = Path(__file__).resolve().parent
ICON_SET = ROOT / "Assets.xcassets" / "AppIcon.appiconset"
ICON_FILE = ICON_SET / "AppIcon-1024.png"


def scaled_points(points: list[tuple[int, int]]) -> list[tuple[int, int]]:
    return [(x * SCALE, y * SCALE) for x, y in points]


def scaled_box(box: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    return tuple(value * SCALE for value in box)


def generate_icon() -> Image.Image:
    """Draw a flat instrument lens opening into a forward road."""
    image = Image.new("RGB", (SIZE * SCALE, SIZE * SCALE), "#080B0D")
    draw = ImageDraw.Draw(image)

    # Quiet instrument housing. The square field intentionally has no baked mask.
    draw.ellipse(
        scaled_box((160, 116, 864, 820)),
        fill="#101619",
        outline="#263236",
        width=24 * SCALE,
    )

    # Teal lens bezel, split at the base where the road leaves the aperture.
    bezel = scaled_box((213, 169, 811, 767))
    draw.arc(bezel, start=198, end=342, fill="#5F9EA0", width=58 * SCALE)
    draw.arc(bezel, start=18, end=162, fill="#5F9EA0", width=58 * SCALE)

    # Restrained aperture blades form a clear forward-pointing silhouette.
    draw.polygon(
        scaled_points([(512, 248), (658, 334), (618, 493), (512, 438)]),
        fill="#315D5E",
    )
    draw.polygon(
        scaled_points([(658, 334), (646, 502), (512, 594), (512, 438)]),
        fill="#234547",
    )
    draw.polygon(
        scaled_points([(512, 594), (378, 502), (406, 348), (512, 438)]),
        fill="#1B3638",
    )
    draw.polygon(
        scaled_points([(406, 348), (512, 248), (512, 438)]),
        fill="#467879",
    )

    # Dark iris keeps the center readable when iOS presents the icon very small.
    draw.ellipse(scaled_box((443, 369, 581, 507)), fill="#080B0D")
    draw.ellipse(
        scaled_box((463, 389, 561, 487)),
        fill="#132326",
        outline="#78B5B5",
        width=12 * SCALE,
    )

    # Perspective road extends from the recording aperture toward the rider.
    draw.polygon(
        scaled_points([(482, 492), (542, 492), (740, 914), (284, 914)]),
        fill="#162124",
    )
    draw.polygon(
        scaled_points([(482, 492), (504, 492), (402, 914), (326, 914)]),
        fill="#4B8587",
    )
    draw.polygon(
        scaled_points([(520, 492), (542, 492), (698, 914), (622, 914)]),
        fill="#4B8587",
    )
    draw.polygon(
        scaled_points([(507, 548), (517, 548), (525, 626), (499, 626)]),
        fill="#A8C9C9",
    )
    draw.polygon(
        scaled_points([(494, 684), (530, 684), (550, 824), (474, 824)]),
        fill="#A8C9C9",
    )

    return image.resize((SIZE, SIZE), Image.Resampling.LANCZOS)


def main() -> None:
    ICON_SET.mkdir(parents=True, exist_ok=True)
    generate_icon().save(ICON_FILE, format="PNG", compress_level=9)

    contents = {
        "images": [
            {
                "filename": ICON_FILE.name,
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            }
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (ICON_SET / "Contents.json").write_text(
        json.dumps(contents, indent=2) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    main()
