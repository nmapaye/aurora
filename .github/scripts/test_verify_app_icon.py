import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_app_icon  # noqa: E402


def png(color_type, size=1024):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    header = struct.pack(">IIBBBBB", size, size, 8, color_type, 0, 0, 0)
    return verify_app_icon.PNG_SIGNATURE + chunk(b"IHDR", header) + chunk(b"IEND", b"")


class VerifyAppIconTests(unittest.TestCase):
    def iconset(self, primary_bytes):
        folder = Path(tempfile.mkdtemp()) / "AppIcon.appiconset"
        folder.mkdir()
        (folder / "light.png").write_bytes(primary_bytes)
        (folder / "dark.png").write_bytes(png(6))
        (folder / "Contents.json").write_text(json.dumps({"images": [
            {"filename": "light.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
            {"filename": "dark.png", "idiom": "universal", "platform": "ios", "size": "1024x1024",
             "appearances": [{"appearance": "luminosity", "value": "dark"}]},
        ]}))
        return folder

    def test_rgb_primary_passes_even_when_dark_variant_has_alpha(self):
        self.assertEqual(verify_app_icon.failures(self.iconset(png(2))), [])

    def test_rgba_primary_fails(self):
        errors = verify_app_icon.failures(self.iconset(png(6)))
        self.assertEqual(len(errors), 1)
        self.assertIn("alpha channel", errors[0])

    def test_wrong_size_fails(self):
        self.assertIn("expected 1024x1024", verify_app_icon.failures(self.iconset(png(2, 512)))[0])

    def test_repository_icon_passes(self):
        root = Path(__file__).resolve().parents[2]
        self.assertEqual(verify_app_icon.failures(root / "Aurora/Assets.xcassets/AppIcon.appiconset"), [])


if __name__ == "__main__":
    unittest.main()
