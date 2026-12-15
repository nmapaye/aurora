#!/usr/bin/env python3
"""Fail if the App Store icon has an alpha channel.

App Store Connect rejects an upload whose App Store icon (the asset
catalog's universal 1024x1024 image without an appearance) is transparent
or has an alpha channel at all (ITMS-90717). Dark and tinted variants may
keep alpha; iOS supplies their backdrop.
"""
import json
from pathlib import Path
import struct
import sys

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
ALPHA_COLOR_TYPES = {4: "grayscale with alpha", 6: "RGBA"}


def png_alpha_problem(data):
    if not data.startswith(PNG_SIGNATURE) or data[12:16] != b"IHDR":
        return "is not a PNG"
    width, height, _depth, color_type = struct.unpack(">IIBB", data[16:26])
    if (width, height) != (1024, 1024):
        return f"is {width}x{height}, expected 1024x1024"
    if color_type in ALPHA_COLOR_TYPES:
        return f"has an alpha channel ({ALPHA_COLOR_TYPES[color_type]})"
    if b"tRNS" in data:
        return "has a transparency chunk"
    return None


def failures(iconset):
    try:
        contents = json.loads((iconset / "Contents.json").read_text())
    except (OSError, ValueError) as error:
        return [f"{iconset}: could not read Contents.json ({error})"]
    primary = [image for image in contents.get("images", [])
               if image.get("size") == "1024x1024" and not image.get("appearances")
               and image.get("idiom") in ("universal", "ios-marketing")]
    if len(primary) != 1 or "filename" not in primary[0]:
        return [f"{iconset}: expected exactly one 1024x1024 App Store icon without an appearance"]
    path = iconset / primary[0]["filename"]
    try:
        problem = png_alpha_problem(path.read_bytes())
    except OSError as error:
        return [f"{path}: could not read ({error})"]
    return [f"{path}: {problem}"] if problem else []


def main(argv):
    iconset = Path(argv[1] if len(argv) > 1 else "Aurora/Assets.xcassets/AppIcon.appiconset")
    errors = failures(iconset)
    for error in errors:
        print(f"::error::{error}")
    if not errors:
        print(f"{iconset}: App Store icon is opaque RGB")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
