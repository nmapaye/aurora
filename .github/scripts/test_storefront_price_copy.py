import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

SCRIPT = Path(__file__).with_name("verify_storefront_price_copy.py")


class StorefrontPriceCopyTests(unittest.TestCase):
    def check_copy(self, filename, copy, encoding="utf-8"):
        with TemporaryDirectory() as directory:
            (Path(directory) / filename).write_text(copy, encoding=encoding)
            return subprocess.run(
                [sys.executable, str(SCRIPT), directory], capture_output=True, text=True
            )

    def test_catches_hardcoded_us_and_international_swift_prices(self):
        for price in ("$9.99", "US$9.99", "USD 9.99", "9,99 €", "£10", "JPY 1,500", "$9", "USD9.99"):
            with self.subTest(price=price):
                result = self.check_copy("Paywall.swift", f'// heading\nText("{price}")\n')
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(f"Paywall.swift:2: fixed storefront price {price!r}", result.stdout)

    def test_accepts_dynamic_price_and_non_price_copy(self):
        result = self.check_copy(
            "Settings.swift",
            'let labels = products.map { $0.displayPrice }\n'
            'Text("Upgrade for \\(product.displayPrice)")\n'
            'Text("Price unavailable • 9.99 mg • version 4.99")\n'
            '// Do not ship a fixed $9.99\n',
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_catches_static_price_inside_swift_interpolation(self):
        result = self.check_copy(
            "Paywall.swift", r'Text("\(plan == .pro ? "Buy for $9.99" : "Unavailable")")'
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("$9.99", result.stdout)

    def test_catches_escaped_currency_in_string_catalog(self):
        result = self.check_copy("Localizable.xcstrings", r'{"price":"\u00249.99"}')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("$9.99", result.stdout)

    def test_catches_raw_and_multiline_swift_copy(self):
        result = self.check_copy("Paywall.swift", 'Text(#"Buy for $9.99"#)\nText("""\n€9,99\n""")\n')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Paywall.swift:1:", result.stdout)
        self.assertIn("Paywall.swift:3:", result.stdout)

    def test_catches_localized_fixed_price(self):
        result = self.check_copy("Localizable.strings", '"purchase" = "9,99 €";', encoding="utf-16")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Localizable.strings:1:", result.stdout)

    def test_does_not_require_price_in_localized_template(self):
        result = self.check_copy("Localizable.xcstrings", '{"sourceLanguage":"en","strings":{"Upgrade for %@":{}}}')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_empty_scope_fails_closed(self):
        with TemporaryDirectory() as directory:
            result = subprocess.run([sys.executable, str(SCRIPT), directory], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("no native source", result.stdout)
