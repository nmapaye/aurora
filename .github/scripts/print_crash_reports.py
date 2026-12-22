#!/usr/bin/env python3
"""Print a short summary of the crash reports that a CI job left behind.

xcodebuild only says "Restarting after unexpected exit, crash, or test
timeout" when the app or the test runner dies, and the result bundle isn't
always reachable. macOS writes simulator crash reports for the app and the
runner to ~/Library/Logs/DiagnosticReports as .ips files: a JSON header line
followed by a JSON body. This prints each matching report's process,
exception and the faulting thread's top frames.

The simulator itself can also stop mid-run: the next step then reports
"device is not booted". Reports from the simulator's own services are
printed too, and with --udid the CoreSimulator log lines about that device
or a shutdown, so a run that loses its simulator says why.
"""
import json
import pathlib
import re
import sys

NAMES = ("Aurora", "XCTRunner", "AuroraUITests-Runner",
         # The simulator's own services; one of these dying stops the device.
         "launchd_sim", "CoreSimulatorService", "SimulatorTrampoline", "SpringBoard",
         "backboardd", "Simulator", "com.apple.CoreSimulator")
SIM_LOG = "~/Library/Logs/CoreSimulator/CoreSimulator.log"
SIM_EVENTS = re.compile(r"shut ?down|shutting down|terminat|crash|died|exited|watchdog|jetsam|not booted", re.I)
MAX_SIM_LINES = 60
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


def simulator_events(log: pathlib.Path, udid: str) -> list:
    """CoreSimulator log lines about the device or a shutdown, newest last."""
    if not log.exists():
        return [f"{log}: not found"]
    lines = log.read_text(errors="replace").splitlines()
    picked = [line for line in lines if (udid and udid in line) or SIM_EVENTS.search(line)]
    return picked[-MAX_SIM_LINES:]


def main(argv: list) -> int:
    args = list(argv[1:])
    udid = ""
    if "--udid" in args:
        at = args.index("--udid")
        udid = args[at + 1] if at + 1 < len(args) else ""
        del args[at:at + 2]
    folder = pathlib.Path(args[0] if args else "~/Library/Logs/DiagnosticReports").expanduser()
    reports = sorted(p for p in folder.glob("*.ips") if p.name.startswith(NAMES))
    print(f"{len(reports)} crash report(s) for {', '.join(NAMES)} in {folder}")
    for path in reports:
        print(summarize(path))
    if udid:
        log = pathlib.Path(args[1] if len(args) > 1 else SIM_LOG).expanduser()
        events = simulator_events(log, udid)
        print(f"== CoreSimulator log: {len(events)} line(s) about {udid} or a shutdown")
        for line in events:
            print(line[:400])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
