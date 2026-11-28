"""Render two-tone outlined YouTube thumbnail typography onto a zoomed AoE2 frame."""

import argparse
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

DEFAULT_FONTS = [
    r"C:\Windows\Fonts\impact.ttf",
    r"C:\Windows\Fonts\ariblk.ttf",
    r"C:\Windows\Fonts\seguibl.ttf",
    r"C:\Windows\Fonts\arialbd.ttf",
]


def resolve_font(font_path: str | None, size: int) -> ImageFont.FreeTypeFont:
    """Load the requested font or the first available bold Windows system font."""
    candidates = [font_path] if font_path else DEFAULT_FONTS
    for candidate in candidates:
        if candidate and Path(candidate).exists():
            return ImageFont.truetype(candidate, size=size)
    raise FileNotFoundError(f"No suitable TrueType font found in: {candidates}")


def measure_text(
    draw: ImageDraw.ImageDraw, text: str, font: ImageFont.FreeTypeFont, stroke_width: int
) -> tuple[int, int, int, int]:
    """Return bounding box (left, top, right, bottom) including stroke."""
    return draw.textbbox((0, 0), text, font=font, stroke_width=stroke_width)


def fit_font_size(
    draw: ImageDraw.ImageDraw,
    lines: list[str],
    font_path: str | None,
    target_size: int,
    max_width: int,
    stroke_width: int,
) -> ImageFont.FreeTypeFont:
    """Shrink font size if needed so every line fits comfortably within max_width."""
    size = target_size
    min_size = max(48, int(target_size * 0.55))
    while size >= min_size:
        font = resolve_font(font_path, size)
        widest = max(
            (measure_text(draw, line, font, stroke_width)[2] - measure_text(draw, line, font, stroke_width)[0])
            for line in lines
        )
        if widest <= max_width:
            return font
        size -= 4
    return resolve_font(font_path, min_size)


def render_thumbnail(
    input_path: Path,
    output_path: Path,
    top_text: str,
    bottom_text: str,
    top_color: str,
    bottom_color: str,
    position: str,
    font_size: int | None,
    font_path: str | None,
    margin: int | None,
    stroke_width: int | None,
    shadow_offset: int | None,
    custom_xy: tuple[int, int] | None,
) -> None:
    """Render two-tone outlined text with drop shadow onto input_path and save to output_path."""
    with Image.open(input_path) as img:
        base = img.convert("RGBA")

    w, h = base.size
    scale = h / 1440.0
    target_font_size = font_size if font_size is not None else max(72, int(round(150 * scale)))
    pad = margin if margin is not None else max(28, int(round(56 * scale)))
    stroke = stroke_width if stroke_width is not None else max(4, int(round(10 * scale)))
    shadow = shadow_offset if shadow_offset is not None else max(2, int(round(5 * scale)))
    line_gap = max(10, int(round(20 * scale)))

    lines = [(top_text, top_color)]
    if bottom_text:
        lines.append((bottom_text, bottom_color))

    overlay = Image.new("RGBA", base.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    font = fit_font_size(draw, [t for t, _ in lines], font_path, target_font_size, w - 2 * pad, stroke)

    metrics = []
    total_h = 0
    max_line_w = 0
    for idx, (text, color) in enumerate(lines):
        l, t, r, b = measure_text(draw, text, font, stroke)
        lw = r - l
        lh = b - t
        metrics.append((text, color, l, t, lw, lh))
        max_line_w = max(max_line_w, lw)
        total_h += lh + (line_gap if idx > 0 else 0)

    if custom_xy is not None:
        block_x, block_y = custom_xy
        horiz = "left"
    else:
        vert, horiz = position.split("-", 1)
        if horiz == "center":
            block_x = (w - max_line_w) // 2
        elif horiz == "left":
            block_x = pad
        else:
            block_x = w - pad - max_line_w

        if vert == "top":
            block_y = pad
        else:
            block_y = h - pad - total_h

    cur_y = block_y
    for text, color, l, t, lw, lh in metrics:
        if horiz == "center":
            x = (w - lw) // 2 - l
        elif horiz == "left":
            x = block_x - l
        else:
            x = block_x + (max_line_w - lw) - l
        y = cur_y - t

        # Drop shadow then outlined foreground text
        draw.text(
            (x + shadow, y + shadow),
            text,
            font=font,
            fill=(0, 0, 0, 230),
            stroke_width=stroke,
            stroke_fill=(0, 0, 0, 230),
        )
        draw.text(
            (x, y),
            text,
            font=font,
            fill=color,
            stroke_width=stroke,
            stroke_fill=(0, 0, 0, 255),
        )
        cur_y += lh + line_gap

    out = Image.alpha_composite(base, overlay).convert("RGB")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    out.save(output_path, format="PNG")
    print(f"Rendered thumbnail saved: {output_path} ({w}x{h}, position={position})")


def main() -> None:
    parser = argparse.ArgumentParser(description="Render two-tone AoE2 YouTube thumbnail text.")
    parser.add_argument("--input", required=True, help="Path to zoomed base PNG")
    parser.add_argument("--output", help="Output PNG path (defaults to overwriting --input)")
    parser.add_argument("--top", required=True, help="Top line text")
    parser.add_argument("--bottom", default="", help="Bottom line text")
    parser.add_argument("--top-color", default="#FFFFFF", help="Top line hex color (default #FFFFFF)")
    parser.add_argument("--bottom-color", default="#FFD700", help="Bottom line hex color (default #FFD700)")
    parser.add_argument(
        "--position",
        default="top-center",
        choices=["top-center", "top-left", "top-right", "bottom-center", "bottom-left", "bottom-right"],
        help="Negative-space anchor position",
    )
    parser.add_argument("--xy", help="Optional explicit top-left block coordinates 'X,Y' (overrides --position)")
    parser.add_argument("--font-size", type=int, help="Font size override (default ~150 at 1440p)")
    parser.add_argument("--font", help="Explicit .ttf font path (defaults to Impact / Arial Black)")
    parser.add_argument("--margin", type=int, help="Edge padding in pixels")
    parser.add_argument("--stroke-width", type=int, help="Outline thickness in pixels")
    parser.add_argument("--shadow-offset", type=int, help="Drop shadow offset in pixels")
    args = parser.parse_args()

    custom_xy = None
    if args.xy:
        px, py = args.xy.split(",", 1)
        custom_xy = (int(px.strip()), int(py.strip()))

    in_path = Path(args.input)
    out_path = Path(args.output) if args.output else in_path
    render_thumbnail(
        input_path=in_path,
        output_path=out_path,
        top_text=args.top,
        bottom_text=args.bottom,
        top_color=args.top_color,
        bottom_color=args.bottom_color,
        position=args.position,
        font_size=args.font_size,
        font_path=args.font,
        margin=args.margin,
        stroke_width=args.stroke_width,
        shadow_offset=args.shadow_offset,
        custom_xy=custom_xy,
    )


if __name__ == "__main__":
    main()
