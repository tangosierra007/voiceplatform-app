#!/usr/bin/env python3
"""Renders the iOS app icon set from the Android launcher mark.

The mark is the vector in ic_launcher_foreground.xml on the launcher
background colour, cropped to Android's visible 72 of 108 dp, so the iPhone
icon matches docs/store/graphics/ic_launcher-playstore-512.png. App Store
icons can't have an alpha channel, so every file is plain RGB.

CallKitIcon is the same mark for the button on iOS's own call screen that
opens the app: 40 points square, white on clear. iOS uses only its alpha
(https://developer.apple.com/documentation/callkit/cxproviderconfiguration/icontemplateimagedata).

Needs rsvg-convert and Pillow. Run from anywhere: tool/ios/render_icons.py
"""
import io
import json
import re
import subprocess
from pathlib import Path

from PIL import Image

root = Path(__file__).resolve().parents[2]
res = root / "android/app/src/main/res"
icons = root / "ios/Runner/Assets.xcassets/AppIcon.appiconset"

mark = re.search(r'pathData="([^"]+)"', (res / "drawable/ic_launcher_foreground.xml").read_text()).group(1)
fill = re.search(r'fillColor="(#[0-9A-Fa-f]{6})"', (res / "drawable/ic_launcher_foreground.xml").read_text()).group(1)
ground = re.search(r">(#[0-9A-Fa-f]{6})<", (res / "values/ic_launcher_background.xml").read_text()).group(1)


def render(px: int) -> Image.Image:
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{px}" height="{px}" viewBox="18 18 72 72">'
        f'<rect width="108" height="108" fill="{ground}"/><path fill="{fill}" d="{mark}"/></svg>'
    )
    png = subprocess.run(["rsvg-convert"], input=svg.encode(), capture_output=True, check=True).stdout
    return Image.open(io.BytesIO(png)).convert("RGB")


done = set()
for image in json.loads((icons / "Contents.json").read_text())["images"]:
    px = round(float(image["size"].split("x")[0]) * int(image["scale"].rstrip("x")))
    if image["filename"] not in done:
        render(px).save(icons / image["filename"], optimize=True)
        done.add(image["filename"])
print(f"{len(done)} icons in {icons.relative_to(root)}")

callkit = root / "ios/Runner/Assets.xcassets/CallKitIcon.imageset"
callkit.mkdir(exist_ok=True)
images = []
for scale in (1, 2, 3):
    px, name = 40 * scale, f"CallKitIcon@{scale}x.png"
    # The mark is 47.6 of 108 wide and centred, so it nearly fills this box.
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{px}" height="{px}" viewBox="28 28 52 52">'
        f'<path fill="#FFFFFF" d="{mark}"/></svg>'
    )
    png = subprocess.run(["rsvg-convert"], input=svg.encode(), capture_output=True, check=True).stdout
    Image.open(io.BytesIO(png)).convert("RGBA").save(callkit / name, optimize=True)
    images.append({"filename": name, "idiom": "universal", "scale": f"{scale}x"})
contents = {
    "images": images,
    "info": {"author": "xcode", "version": 1},
    "properties": {"template-rendering-intent": "template"},
}
(callkit / "Contents.json").write_text(json.dumps(contents, indent=2, separators=(",", " : ")) + "\n")
print(f"{len(images)} images in {callkit.relative_to(root)}")
