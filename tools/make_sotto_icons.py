"""Generate sleek custom Obsidian Crystal Gem icons for Windows (.ico) and Android (mipmaps)."""
import io
import math
import struct
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent


def render_obsidian_icon(size: int = 512) -> Image.Image:
    s = size * 2  # 2x supersampling for razor-sharp anti-aliasing
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # Rounded squircle dark volcanic obsidian background
    pad = int(s * 0.04)
    rad = int(s * 0.23)
    draw.rounded_rectangle([pad, pad, s - pad, s - pad], radius=rad, fill=(11, 14, 22, 255))

    # Subtle radial violet-indigo glow behind crystal
    glow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    cx, cy = s // 2, int(s * 0.48)
    for r, alpha in [(int(s * 0.36), 40), (int(s * 0.28), 65), (int(s * 0.19), 90)]:
        gd.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(124, 92, 255, alpha))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=int(s * 0.055)))
    # Mask glow to squircle
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).rounded_rectangle([pad, pad, s - pad, s - pad], radius=rad, fill=255)
    img.paste(glow, (0, 0), mask)

    draw = ImageDraw.Draw(img)

    # Subtle metallic obsidian rim border
    draw.rounded_rectangle(
        [pad + 2, pad + 2, s - pad - 2, s - pad - 2],
        radius=rad,
        outline=(139, 114, 255, 85),
        width=max(2, int(s * 0.012)),
    )

    # Obsidian crystal facets (faceted hexagonal/octahedral gem)
    top = (s * 0.50, s * 0.13)
    ul = (s * 0.24, s * 0.36)
    ur = (s * 0.76, s * 0.36)
    ll = (s * 0.28, s * 0.69)
    lr = (s * 0.72, s * 0.69)
    bot = (s * 0.50, s * 0.88)
    mid_top = (s * 0.50, s * 0.43)
    mid_bot = (s * 0.50, s * 0.65)
    inner_l = (s * 0.37, s * 0.52)
    inner_r = (s * 0.63, s * 0.52)

    # Facets with rich dark obsidian + indigo silk specular highlights
    draw.polygon([top, ul, inner_l, mid_top], fill=(167, 139, 250, 255))       # bright violet silk facet
    draw.polygon([top, mid_top, inner_r, ur], fill=(99, 102, 241, 255))        # cool indigo facet
    draw.polygon([ul, ll, inner_l], fill=(49, 46, 129, 255))                   # deep obsidian left
    draw.polygon([ur, inner_r, lr], fill=(30, 27, 75, 255))                    # deep obsidian right
    draw.polygon([mid_top, inner_r, mid_bot, inner_l], fill=(196, 181, 253, 255))  # bright core crystal
    draw.polygon([inner_l, mid_bot, bot, ll], fill=(67, 56, 202, 255))         # lower left sheen
    draw.polygon([inner_r, lr, bot, mid_bot], fill=(23, 21, 56, 255))          # lower right shadow

    # Crisp specular edge lines
    edge_w = max(2, int(s * 0.008))
    draw.line([top, mid_top, inner_l, ul, top], fill=(237, 233, 254, 180), width=edge_w)
    draw.line([top, ur, inner_r, mid_top], fill=(199, 210, 254, 130), width=edge_w)
    draw.line([inner_l, mid_bot, inner_r], fill=(245, 243, 255, 190), width=edge_w)
    draw.line([mid_bot, bot], fill=(167, 139, 250, 140), width=edge_w)

    return img.resize((size, size), Image.LANCZOS)


def save_ico(master: Image.Image, path: Path):
    sizes = [16, 24, 32, 48, 64, 128, 256]
    pngs = []
    for sz in sizes:
        buf = io.BytesIO()
        master.resize((sz, sz), Image.LANCZOS).save(buf, format="PNG")
        pngs.append((sz, buf.getvalue()))
    header = struct.pack("<HHH", 0, 1, len(pngs))
    entries = []
    off = 6 + 16 * len(pngs)
    for sz, data in pngs:
        b = 0 if sz >= 256 else sz
        entries.append(struct.pack("<BBBBHHII", b, b, 0, 0, 1, 32, len(data), off))
        off += len(data)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(header + b"".join(entries) + b"".join(d for _, d in pngs))


def main():
    master = render_obsidian_icon(512)
    ico_path = ROOT / "windows" / "obsidian.ico"
    save_ico(master, ico_path)
    png_path = ROOT / "tools" / "obsidian-logo.png"
    master.save(png_path)

    mipmaps = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    res_dir = ROOT / "android" / "app" / "src" / "main" / "res"
    for folder, sz in mipmaps.items():
        d = res_dir / folder
        d.mkdir(parents=True, exist_ok=True)
        resized = master.resize((sz, sz), Image.LANCZOS)
        resized.save(d / "ic_launcher.png")
        resized.save(d / "ic_launcher_round.png")
    print(f"Generated Obsidian icons: {ico_path} ({ico_path.stat().st_size} B) + 5 Android mipmaps")


if __name__ == "__main__":
    main()
