#!/usr/bin/env python3
"""Print a short summary of the crash reports that a CI job left behind.

xcodebuild only says "Restarting after unexpected exit, crash, or test
timeout" when the app or the test runner dies, and the result bundle isn't
always reachable. macOS writes simulator crash reports for the app and the
runner to ~/Library/Logs/DiagnosticReports as .ips files: a JSON header line
followed by a JSON body. This prints each matching report's process,
exception and the faulting thread's top frames.
"""
import json
import pathlib
import sys

NAMES = ("Aurora", "XCTRunner", "AuroraUITests-Runner")
MAX_FRAMES = 25


def summarize(path: pathlib.Path) -> str:
    text = path.read_text(errors="replace")
    header_line, _, body_text = text.partition("\n")
    try:
        header = json.loads(header_line)
        body = json.loads(body_text)
    except json.JSONDecodeError:
        return f"== {path.name}\n(unparsed)\n" + text[:3000]
    lines = [f"== {path.name}",
             f"process: {body.get('procName', header.get('app_name'))}  time: {header.get('timestamp')}"]
    exc = body.get("exception") or {}
    lines.append(f"exception: {exc.get('type')} {exc.get('signal', '')} {exc.get('subtype', '')}".rstrip())
    term = body.get("termination") or {}
    if term:
        lines.append(f"termination: {term.get('namespace')} {term.get('code')} {term.get('indicator', '')}".rstrip())
    asi = body.get("asi")
    if asi:
        lines.append(f"asi: {json.dumps(asi)[:600]}")
    images = body.get("usedImages") or []
    threads = body.get("threads") or []
    index = body.get("faultingThread", 0)
    if 0 <= index < len(threads):
        lines.append(f"faulting thread {index}:")
        for frame in threads[index].get("frames", [])[:MAX_FRAMES]:
            at = frame.get("imageIndex", -1)
            image = images[at].get("name", "?") if 0 <= at < len(images) else "?"
            lines.append(f"  {image}  {frame.get('symbol', hex(frame.get('imageOffset', 0)))}")
    return "\n".join(lines)


def main(argv: list) -> int:
    folder = pathlib.Path(argv[1] if len(argv) > 1 else "~/Library/Logs/DiagnosticReports").expanduser()
    reports = sorted(p for p in folder.glob("*.ips") if p.name.startswith(NAMES))
    print(f"{len(reports)} crash report(s) for {', '.join(NAMES)} in {folder}")
    for path in reports:
        print(summarize(path))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
