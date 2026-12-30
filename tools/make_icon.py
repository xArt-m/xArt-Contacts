"""Generate the monochrome X.Art Contacts adaptive launcher and in-app marks."""
from __future__ import annotations

import os
import sys
from PIL import Image, ImageDraw

SIZE = 1024
WHITE = (255, 255, 255, 255)
BLACK = (0, 0, 0, 255)


def brand_mark(size: int = SIZE, *, background: bool = False) -> Image.Image:
    """High-contrast X/network mark; transparent foreground is adaptive-icon safe."""
    scale = size / SIZE
    canvas = Image.new("RGBA", (size, size), BLACK if background else (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)

    def p(value: float) -> int:
        return round(value * scale)

    # Quiet, recognizable app tile outline; Android supplies the adaptive mask.
    if background:
        draw.rounded_rectangle(
            (p(104), p(104), p(920), p(920)),
            radius=p(204),
            outline=WHITE,
            width=p(22),
        )

    # Four contact endpoints connected as a single X: crisp geometry, no glow or tint.
    center = (p(512), p(512))
    endpoints = [(p(316), p(316)), (p(708), p(316)), (p(316), p(708)), (p(708), p(708))]
    stroke = p(68)
    for end in endpoints:
        draw.line((center, end), fill=WHITE, width=stroke)

    node_radius = p(62)
    for x, y in endpoints:
        draw.ellipse((x - node_radius, y - node_radius, x + node_radius, y + node_radius), fill=WHITE)

    # A compact vertical contact glyph at the hub differentiates this from a generic X.
    hub_w, hub_h = p(96), p(132)
    draw.rounded_rectangle(
        (center[0] - hub_w // 2, center[1] - hub_h // 2,
         center[0] + hub_w // 2, center[1] + hub_h // 2),
        radius=p(34),
        fill=WHITE,
    )
    return canvas


def save(image: Image.Image, path: str, size: int) -> None:
    directory = os.path.dirname(path)
    if directory:
        os.makedirs(directory, exist_ok=True)
    image.resize((size, size), Image.Resampling.LANCZOS).save(path, "PNG", optimize=True)


def main(out: str, res: str) -> None:
    tile = brand_mark(background=True)
    foreground = brand_mark(background=False)
    save(tile, os.path.join(out, "icon_master.png"), 1024)
    save(tile, os.path.join(out, "logo.png"), 512)
    save(foreground, os.path.join(res, "mipmap-xxxhdpi/ic_launcher_foreground.png"), 432)
    save(Image.new("RGBA", (SIZE, SIZE), BLACK), os.path.join(res, "mipmap-xxxhdpi/ic_launcher_background.png"), 432)

    for density, pixels in {
        "mdpi": 48,
        "hdpi": 72,
        "xhdpi": 96,
        "xxhdpi": 144,
        "xxxhdpi": 192,
    }.items():
        save(tile, os.path.join(res, f"mipmap-{density}/ic_launcher.png"), pixels)
        mask = Image.new("L", (SIZE, SIZE), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, SIZE - 1, SIZE - 1), fill=255)
        round_tile = Image.new("RGBA", (SIZE, SIZE), BLACK)
        round_tile.paste(tile, mask=mask)
        save(round_tile, os.path.join(res, f"mipmap-{density}/ic_launcher_round.png"), pixels)
    print("Generated monochrome X.Art Contacts icons.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: make_icon.py <assets/icon> <android/res>")
    main(sys.argv[1], sys.argv[2])
