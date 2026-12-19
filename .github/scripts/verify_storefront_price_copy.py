"""Reject fixed currency amounts in Aurora's native app source and copy."""

import argparse
from pathlib import Path
import re

COPY_EXTENSIONS = {".swift", ".xcstrings", ".strings", ".stringsdict", ".plist", ".storyboard", ".xib"}
# A lightweight string scan, not a Swift parser. It also sees some Swift
# interpolation expressions, so exclude bare shorthand arguments below.
SWIFT_TOKENS = re.compile(
    r'//[^\n]*|/\*.*?\*/|(?P<hash>\#*)(?P<quote>"""|")'
    r'(?P<copy>(?:\\.|(?!\2\1).)*?)(?P=quote)(?P=hash)',
    re.DOTALL,
)
SYMBOL = r"(?:US\$|CA\$|C\$|AU\$|A\$|NZ\$|HK\$|SG\$|NT\$|R\$|\$|€|£|¥|￥|₹|₩|₫|₱|฿|₺|₽|₴|₪)"
CODE = r"(?:USD|CAD|AUD|NZD|EUR|GBP|JPY|CNY|INR|KRW|CHF|SEK|NOK|DKK|PLN|BRL|MXN|HKD|SGD|TWD|IDR|VND|PHP|THB)"
AMOUNT = r"[0-9]+(?:[.,\u00a0\u202f ][0-9]+)*"
PRICE = re.compile(
    rf"(?<!\w)(?:{SYMBOL}[\t \u00a0\u202f]*{AMOUNT}|{CODE}[\t \u00a0\u202f]*{AMOUNT})"
    rf"|(?<![\w$]){AMOUNT}(?:[\t \u00a0\u202f]*{SYMBOL}(?![0-9])|[\t \u00a0\u202f]+{CODE}\b)"
)


def paths(root):
    for path in sorted(root.rglob("*")):
        if path.is_file() and path.suffix in COPY_EXTENSIONS:
            yield path


def read_copy(path):
    data = path.read_bytes()
    encoding = "utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
    return data.decode(encoding)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("roots", type=Path, nargs="+")
    args = parser.parse_args()
    failed = False
    for root in args.roots:
        files = list(paths(root))
        if not files:
            print(f"{root}: no native source or localization files found")
            failed = True
        for path in files:
            try:
                source = read_copy(path)
            except (OSError, UnicodeError) as error:
                print(f"{path}: could not audit copy ({error})")
                failed = True
                continue
            if path.suffix == ".xcstrings":
                # JSON can encode a currency symbol as a Unicode escape.
                source = re.sub(
                    r"(?<!\\)\\u([0-9a-fA-F]{4})",
                    lambda m: chr(int(m[1], 16)) if re.fullmatch(SYMBOL, chr(int(m[1], 16))) else m[0],
                    source,
                )
            hits = {}
            if path.suffix == ".swift":
                tokens = list(SWIFT_TOKENS.finditer(source))
                comments = [(t.start(), t.end()) for t in tokens if t["copy"] is None]
                # Scan unambiguous currency amounts even inside nested
                # interpolation strings, which the tokenizer can't fully parse.
                for match in PRICE.finditer(source):
                    if not re.fullmatch(r"\$[0-9](?:\.[0-9])?", match[0]) and not any(
                        start <= match.start() < end for start, end in comments
                    ):
                        hits[match.start()] = match[0]
                for token in tokens:
                    copy = token["copy"]
                    if copy is not None:
                        for match in PRICE.finditer(copy):
                            # Bare single-digit amounts can look like $0/$1 or
                            # $0.1 tuple-member syntax. Only accept standalone literals.
                            if copy == match[0] and re.fullmatch(r"\$[0-9](?:\.[0-9])?", match[0]):
                                hits[token.start("copy") + match.start()] = match[0]
            else:
                hits = {match.start(): match[0] for match in PRICE.finditer(source)}
            for offset, price in sorted(hits.items()):
                line = source.count("\n", 0, offset) + 1
                print(f"{path}:{line}: fixed storefront price {price!r}; use the store-provided display price")
                failed = True
    if not failed:
        print("No fixed storefront prices found in native app copy.")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
