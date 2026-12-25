"""Render the pinned provider SVGs into the iOS asset catalog.

Install resvg-py==0.6.0 and Pillow to render. Use --download to fetch missing
SVGs from the pinned theSVG revision. Normal builds use the checked-in PNGs.
"""
import argparse
import base64
import io
import json
from pathlib import Path
from urllib.request import Request, urlopen

import resvg_py
from PIL import Image, ImageChops

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "branding/provider-logos"
ASSETS = ROOT / "src/ios/Assets.xcassets"


def kimi_glyph(image):
    """Extract the light and blue lettering from the black Kimi tile for tinting."""
    red, green, blue, alpha = image.convert("RGBA").split()
    ink = ImageChops.multiply(ImageChops.lighter(ImageChops.lighter(red, green), blue), alpha)
    bounds = ink.getbbox()
    if bounds is None:
        return Image.new("RGBA", (256, 256))
    ink = ink.crop(bounds)
    scale = min(224 / ink.width, 224 / ink.height)
    ink = ink.resize((round(ink.width * scale), round(ink.height * scale)), Image.Resampling.LANCZOS)
    glyph = Image.new("RGBA", (256, 256))
    glyph.paste((0, 0, 0, 255), ((256 - ink.width) // 2, (256 - ink.height) // 2,
                                (256 - ink.width) // 2 + ink.width, (256 - ink.height) // 2 + ink.height), ink)
    return glyph


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--download", action="store_true", help="download missing SVGs")
    args = parser.parse_args()
    manifest = json.loads((SOURCES / "sources.json").read_text(encoding="utf-8"))
    blobs = {}
    if args.download:
        tree_url = ("https://api.github.com/repos/glincker/thesvg/git/trees/"
                    f"{manifest['revision']}?recursive=1")
        with urlopen(Request(tree_url, headers={"User-Agent": "Psyche-brand-assets"}), timeout=30) as response:
            tree = json.load(response)
        blobs = {item["path"]: item["sha"] for item in tree["tree"] if item["type"] == "blob"}
    for brand, spec in manifest["brands"].items():
        source = SOURCES / f"{brand}.svg"
        if args.download and not source.exists():
            sha = blobs[f"public/icons/{spec['source']}"]
            url = f"https://api.github.com/repos/glincker/thesvg/git/blobs/{sha}"
            with urlopen(Request(url, headers={"User-Agent": "Psyche-brand-assets"}), timeout=30) as response:
                blob = json.load(response)
            source.write_text(base64.b64decode(blob["content"]).decode("utf-8"), encoding="utf-8")
        svg = source.read_text(encoding="utf-8").replace("currentColor", "#000000")
        # The image view applies the system foreground color to monochrome marks.
        rendered = resvg_py.svg_to_bytes(svg_string=svg, width=256, height=256)
        image = Image.open(io.BytesIO(rendered)).convert("RGBA")
        canvas = Image.new("RGBA", (256, 256))
        canvas.alpha_composite(image, ((256 - image.width) // 2, (256 - image.height) // 2))
        output = io.BytesIO()
        canvas.save(output, format="PNG")
        folder = ASSETS / f"ProviderBrand-{brand}.imageset"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "mark.png").write_bytes(output.getvalue())
        contents = {"images": [{"filename": "mark.png", "idiom": "universal"}],
                    "info": {"author": "xcode", "version": 1}}
        (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")
        if brand == "kimi":
            glyph_folder = ASSETS / "ProviderBrand-kimiGlyph.imageset"
            glyph_folder.mkdir(parents=True, exist_ok=True)
            kimi_glyph(canvas).save(glyph_folder / "mark.png")
            (glyph_folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
