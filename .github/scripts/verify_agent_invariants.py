#!/usr/bin/env python3
"""Verify statically testable agent-instruction invariants (Python 3 stdlib only).

Enforces non-duplicative invariants backed by agents.md, CLAUDE.md,
PRODUCT.md, design.md, and docs/native-assistant.md without duplicating
scripts/verify-privacy-manifest.py, scripts/check-design-tokens.py, or
.github/scripts/verify_beta_scope.py.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def strip_swift_comments(text: str) -> str:
    """Blank Swift `//` and nested `/* ... */` comments, preserving lines and string literals."""
    out: list[str] = []
    i, n = 0, len(text)
    stack: list[list] = [["code", 0]]

    def blank(segment: str) -> None:
        out.extend("\n" if ch == "\n" else " " for ch in segment)

    while i < n:
        top = stack[-1]
        ch = text[i]
        if top[0] == "code":
            if text.startswith("//", i):
                j = text.find("\n", i)
                j = n if j < 0 else j
                out.append(" " * (j - i))
                i = j
                continue
            if text.startswith("/*", i):
                depth, j = 1, i + 2
                while j < n and depth:
                    if text.startswith("/*", j):
                        depth, j = depth + 1, j + 2
                    elif text.startswith("*/", j):
                        depth, j = depth - 1, j + 2
                    else:
                        j += 1
                blank(text[i:j])
                i = j
                continue
            m = re.match(r'(#*)("""|")', text[i:])
            if m and (m.group(1) or ch == '"'):
                hashes, quote = m.group(1), m.group(2)
                stack.append(["str", quote, hashes])
                out.append(m.group(0))
                i += len(m.group(0))
                continue
            if ch == "(" and len(stack) > 1:
                top[1] += 1
            elif ch == ")" and len(stack) > 1:
                if top[1] == 0:
                    stack.pop()
                    out.append(ch)
                    i += 1
                    continue
                top[1] -= 1
            out.append(ch)
            i += 1
            continue

        _, quote, hashes = top
        close = quote + hashes
        if text.startswith(close, i):
            stack.pop()
            out.append(close)
            i += len(close)
            continue
        esc = "\\" + hashes
        if text.startswith(esc + "(", i):
            out.append(esc + "(")
            i += len(esc) + 1
            stack.append(["code", 0])
            continue
        if text.startswith(esc, i) and i + len(esc) < n:
            seg = text[i:i + len(esc) + 1]
            out.append(seg)
            i += len(seg)
            continue
        if ch == "\n" and quote == '"':
            stack.pop()
        out.append(ch)
        i += 1
    return "".join(out)


def _norm_nums(values: list[str] | tuple[str, ...]) -> tuple[float, ...]:
    return tuple(float(v) for v in values)


def _parse_svg_path_numbers(d: str) -> tuple[float, ...] | None:
    m = re.fullmatch(
        r"\s*M\s*([0-9.]+)[,\s]+([0-9.]+)\s*"
        r"C\s*([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)\s*"
        r"C\s*([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)[,\s]+([0-9.]+)\s*",
        d,
    )
    return _norm_nums(m.groups()) if m else None


def check_wave_mark_sync(swift_text: str, icons_js_text: str, svg_text: str) -> list[str]:
    """Check wave path, stroke width, and dot parity across Swift, icon script, and SVG."""
    errors: list[str] = []

    # 1. Swift AuroraMark
    swift_clean = strip_swift_comments(swift_text)
    mark_match = re.search(r"\bstruct\s+AuroraMark\s*:\s*View\s*\{(.*?)\n\}", swift_clean, flags=re.S)
    swift_geo: tuple[tuple[float, ...], float, tuple[float, float, float]] | None = None
    if not mark_match:
        errors.append("Aurora/App/AuroraApp.swift: missing struct AuroraMark: View")
    else:
        body = mark_match.group(1)
        move_m = re.search(r"wave\.move\s*\(\s*to:\s*CGPoint\s*\(\s*x:\s*([0-9.]+)\s*,\s*y:\s*([0-9.]+)\s*\)\s*\)", body)
        curves = re.findall(
            r"wave\.addCurve\s*\(\s*to:\s*CGPoint\s*\(\s*x:\s*([0-9.]+)\s*,\s*y:\s*([0-9.]+)\s*\)\s*,\s*"
            r"control1:\s*CGPoint\s*\(\s*x:\s*([0-9.]+)\s*,\s*y:\s*([0-9.]+)\s*\)\s*,\s*"
            r"control2:\s*CGPoint\s*\(\s*x:\s*([0-9.]+)\s*,\s*y:\s*([0-9.]+)\s*\)\s*\)",
            body,
        )
        stroke_m = re.search(r"lineWidth:\s*([0-9.]+)\s*\*\s*scale", body)
        dot_m = re.search(
            r"CGRect\s*\(\s*x:\s*([0-9.]+)\s*,\s*y:\s*([0-9.]+)\s*,\s*width:\s*([0-9.]+)\s*,\s*height:\s*([0-9.]+)\s*\)",
            body,
        )
        if not move_m or len(curves) != 2 or not stroke_m or not dot_m:
            errors.append("Aurora/App/AuroraApp.swift: could not parse AuroraMark wave/stroke/dot geometry")
        else:
            x0, y0 = _norm_nums(move_m.groups())
            (e1x, e1y, c1x, c1y, c2x, c2y) = _norm_nums(curves[0])
            (e2x, e2y, c3x, c3y, c4x, c4y) = _norm_nums(curves[1])
            dx, dy, dw, dh = _norm_nums(dot_m.groups())
            if dw != dh:
                errors.append(f"Aurora/App/AuroraApp.swift: AuroraMark dot rect must be circular (width={dw}, height={dh})")
            else:
                r = dw / 2.0
                swift_geo = (
                    (x0, y0, c1x, c1y, c2x, c2y, e1x, e1y, c3x, c3y, c4x, c4y, e2x, e2y),
                    float(stroke_m.group(1)),
                    (dx + r, dy + r, r),
                )

    # 2. scripts/make-icons.mjs
    js_wave_m = re.search(r"const\s+WAVE\s*=\s*['\"]([^'\"]+)['\"]", icons_js_text)
    js_stroke_m = re.search(r"const\s+WAVE_STROKE\s*=\s*([0-9.]+)", icons_js_text)
    js_dot_m = re.search(
        r"const\s+DOT\s*=\s*\{\s*cx:\s*([0-9.]+)\s*,\s*cy:\s*([0-9.]+)\s*,\s*r:\s*([0-9.]+)\s*\}",
        icons_js_text,
    )
    js_geo: tuple[tuple[float, ...], float, tuple[float, float, float]] | None = None
    if not js_wave_m or not js_stroke_m or not js_dot_m:
        errors.append("scripts/make-icons.mjs: could not parse WAVE, WAVE_STROKE, or DOT")
    else:
        js_pts = _parse_svg_path_numbers(js_wave_m.group(1))
        if js_pts is None:
            errors.append("scripts/make-icons.mjs: unexpected WAVE path syntax")
        else:
            js_geo = (js_pts, float(js_stroke_m.group(1)), _norm_nums(js_dot_m.groups()))  # type: ignore[arg-type]

    # 3. website/public/aurora-mark.svg
    svg_path_m = re.search(r"<path\b([^>]*)>", svg_text)
    svg_circle_m = re.search(r"<circle\b([^>]*)>", svg_text)
    svg_geo: tuple[tuple[float, ...], float, tuple[float, float, float]] | None = None
    if not svg_path_m or not svg_circle_m:
        errors.append("website/public/aurora-mark.svg: missing <path> or <circle>")
    else:
        p_attrs = svg_path_m.group(1)
        c_attrs = svg_circle_m.group(1)
        d_m = re.search(r'\bd="([^"]+)"', p_attrs)
        sw_m = re.search(r'\bstroke-width="([0-9.]+)"', p_attrs)
        cx_m = re.search(r'\bcx="([0-9.]+)"', c_attrs)
        cy_m = re.search(r'\bcy="([0-9.]+)"', c_attrs)
        r_m = re.search(r'\br="([0-9.]+)"', c_attrs)
        if not (d_m and sw_m and cx_m and cy_m and r_m):
            errors.append("website/public/aurora-mark.svg: could not parse path d/stroke-width or circle cx/cy/r")
        else:
            svg_pts = _parse_svg_path_numbers(d_m.group(1))
            if svg_pts is None:
                errors.append("website/public/aurora-mark.svg: unexpected <path> d syntax")
            else:
                svg_geo = (svg_pts, float(sw_m.group(1)), (float(cx_m.group(1)), float(cy_m.group(1)), float(r_m.group(1))))

    if swift_geo and js_geo and svg_geo:
        for label, idx in (("wave path", 0), ("stroke width", 1), ("dot geometry", 2)):
            if swift_geo[idx] != js_geo[idx] or swift_geo[idx] != svg_geo[idx]:
                errors.append(
                    f"wave mark {label} mismatch across AuroraMark {swift_geo[idx]}, "
                    f"make-icons.mjs {js_geo[idx]}, aurora-mark.svg {svg_geo[idx]}"
                )
    return errors


def check_project_plist_and_entitlements(
    pbxproj_text: str,
    entitlements_bytes: bytes,
    device_plist_bytes: bytes,
    sim_plist_bytes: bytes,
) -> list[str]:
    """Check pbxproj resource exclusions, Info.plist selection, encryption key separation, and entitlements."""
    errors: list[str] = []

    excluded_items: set[str] = set()
    for block in re.findall(r"membershipExceptions\s*=\s*\((.*?)\);", pbxproj_text, flags=re.S):
        for token in re.findall(r'"([^"]+)"|([A-Za-z0-9_.\-]+)', block):
            val = token[0] or token[1]
            if val:
                excluded_items.add(val)
    for req in ("Aurora.entitlements", "Info.plist", "Info-Simulator.plist"):
        if req not in excluded_items:
            errors.append(f"Aurora.xcodeproj/project.pbxproj: {req} missing from membershipExceptions")

    configs: list[tuple[str, str]] = []
    for m in re.finditer(r"/\* (\w+) \*/ = \{\s*isa = XCBuildConfiguration;(.*?)\n\t\t\};", pbxproj_text, flags=re.S):
        body = m.group(2)
        if re.search(r"PRODUCT_BUNDLE_IDENTIFIER = com\.nmapaye\.aurora;", body):
            configs.append((m.group(1), body))
    if not configs:
        errors.append("Aurora.xcodeproj/project.pbxproj: no build configuration found for com.nmapaye.aurora")
    for cfg_name, body in configs:
        dev_m = re.search(r'(?:^|\s)"?INFOPLIST_FILE"?\s*=\s*"?([^";]+)"?;', body)
        sim_m = re.search(r'(?:^|\s)"?INFOPLIST_FILE\[sdk=iphonesimulator\*\]"?\s*=\s*"?([^";]+)"?;', body)
        if not dev_m or dev_m.group(1).strip() != "Aurora/Info.plist":
            errors.append(f"project.pbxproj ({cfg_name}): INFOPLIST_FILE must be Aurora/Info.plist")
        if not sim_m or sim_m.group(1).strip() != "Aurora/Info-Simulator.plist":
            errors.append(f"project.pbxproj ({cfg_name}): INFOPLIST_FILE[sdk=iphonesimulator*] must be Aurora/Info-Simulator.plist")

    for label, raw in (("Aurora/Info.plist", device_plist_bytes), ("Aurora/Info-Simulator.plist", sim_plist_bytes)):
        try:
            plist = plistlib.loads(raw)
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{label}: invalid plist ({exc})")
            continue
        if not isinstance(plist, dict):
            errors.append(f"{label}: top level is not a dictionary")
            continue
        if "ITSAppUsesNonExemptEncryption" in plist:
            errors.append(f"{label}: ITSAppUsesNonExemptEncryption must live in project.pbxproj build settings, not Info.plist")

    try:
        ent = plistlib.loads(entitlements_bytes)
    except Exception as exc:  # noqa: BLE001
        errors.append(f"Aurora/Aurora.entitlements: invalid plist ({exc})")
        return errors
    if not isinstance(ent, dict):
        errors.append("Aurora/Aurora.entitlements: top level is not a dictionary")
        return errors
    if ent.get("com.apple.developer.healthkit") is not True:
        errors.append("Aurora/Aurora.entitlements: com.apple.developer.healthkit must be true")
    if ent.get("com.apple.developer.healthkit.background-delivery") is not True:
        errors.append("Aurora/Aurora.entitlements: com.apple.developer.healthkit.background-delivery must be true")
    if "aps-environment" in ent:
        errors.append("Aurora/Aurora.entitlements: unexpected aps-environment entitlement")
    return errors


def _strip_outer_parens(expr: str) -> str:
    s = expr.strip()
    while s.startswith("(") and s.endswith(")"):
        depth = 0
        balanced = True
        for i, ch in enumerate(s):
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0 and i < len(s) - 1:
                    balanced = False
                    break
        if balanced and depth == 0:
            s = s[1:-1].strip()
        else:
            break
    return s


def _active_tokens(stack: list[tuple[list[str], str]], token: str) -> bool:
    for _, expr in stack:
        if expr.startswith("ELSE_OF("):
            continue
        parts = [_strip_outer_parens(p) for p in expr.split("&&")]
        if token in parts:
            return True
    return False


def check_local_ai_and_dictation_boundaries(swift_files: dict[str, str]) -> list[str]:
    """Check simulator-only Ollama, on-device speech recognition, and absence of cloud AI/analytics/key fields."""
    errors: list[str] = []
    banned_import_re = re.compile(
        r"^\s*import\s+(OpenAI|Anthropic|GoogleGenerativeAI|Firebase\w*|Mixpanel|Amplitude|PostHog|Segment|Sentry|Crashlytics|Datadog\w*|AppsFlyer\w*|Adjust)\b"
    )
    key_field_re = re.compile(
        r'\b(?:TextField|SecureField)\s*\([^"\n]*"[^"\n]*\b(?:api\s*key|openai|anthropic|claude\s+key|gemini\s+key)\b[^"\n]*"',
        re.I,
    )
    ollama_re = re.compile(r"127\.0\.0\.1|\blocalhost\b|\b11434\b")
    ollama_ui_re = re.compile(r"\b(?:Toggle|TextField)\s*\([^\n]*\b(?:useMacModel|macModel)\b")

    for path in sorted(swift_files):
        raw = swift_files[path]
        clean = strip_swift_comments(raw)
        is_app = path.startswith("Aurora/")
        stack: list[tuple[list[str], str]] = []

        for lineno, line in enumerate(clean.splitlines(), 1):
            s = line.strip()
            if s.startswith("#if "):
                expr = s[4:].strip()
                stack.append(([expr], expr))
                continue
            if s.startswith("#elseif "):
                expr = s[8:].strip()
                if stack:
                    seen, _ = stack[-1]
                    seen.append(expr)
                    stack[-1] = (seen, expr)
                continue
            if s == "#else" or s.startswith("#else "):
                if stack:
                    seen, _ = stack[-1]
                    stack[-1] = (seen, "ELSE_OF(" + " || ".join(seen) + ")")
                continue
            if s == "#endif" or s.startswith("#endif "):
                if stack:
                    stack.pop()
                continue

            if m := banned_import_re.search(line):
                errors.append(f"{path}:{lineno}: disallowed cloud AI or analytics import '{m.group(1)}'")

            if not is_app:
                continue

            if ollama_re.search(line) and not _active_tokens(stack, "targetEnvironment(simulator)"):
                errors.append(f"{path}:{lineno}: loopback Ollama endpoint must be guarded by #if targetEnvironment(simulator)")

            if ollama_ui_re.search(line) and not (
                _active_tokens(stack, "DEBUG") and _active_tokens(stack, "targetEnvironment(simulator)")
            ):
                errors.append(f"{path}:{lineno}: Ollama developer UI must be guarded by both #if DEBUG and #if targetEnvironment(simulator)")

            if m := key_field_re.search(line):
                errors.append(f"{path}:{lineno}: disallowed AI API-key input field")

        if is_app and re.search(r"\bSFSpeech(?:AudioBuffer|URL)RecognitionRequest\b", clean):
            if not re.search(r"\.requiresOnDeviceRecognition\s*=\s*true\b", clean):
                errors.append(f"{path}: SFSpeech recognition request must set requiresOnDeviceRecognition = true")
            if re.search(r"\.requiresOnDeviceRecognition\s*=\s*false\b", clean):
                errors.append(f"{path}: SFSpeech recognition request must never set requiresOnDeviceRecognition = false")
            if "supportsOnDeviceRecognition" not in clean:
                errors.append(f"{path}: SFSpeech recognition must check supportsOnDeviceRecognition")

    return errors


def check_save_policy_locked_confirm(aurora_swift_files: dict[str, str]) -> list[str]:
    """Ensure SavePolicy stays locked to default confirm with no exposed setting or .instant override."""
    errors: list[str] = []
    binding_re = re.compile(r"\$[\w.]*savePolicySetting\b")
    assign_re = re.compile(r"\bsavePolicySetting(?:\s*:\s*[^=\n]+)?\s*=\s*(?:SavePolicy\.Setting\.)?\.?instant\b")
    call_re = re.compile(r"\bSavePolicy\.[A-Za-z_]\w*\([^)\n]*\bsetting:\s*(?:SavePolicy\.Setting\.)?\.?instant\b")

    for path in sorted(aurora_swift_files):
        clean = strip_swift_comments(aurora_swift_files[path])
        for lineno, line in enumerate(clean.splitlines(), 1):
            if binding_re.search(line):
                errors.append(f"{path}:{lineno}: savePolicySetting must not be bound in UI")
            if assign_re.search(line):
                errors.append(f"{path}:{lineno}: savePolicySetting must not be set to .instant")
            if call_re.search(line):
                errors.append(f"{path}:{lineno}: SavePolicy must not be called with literal .instant in app code")
    return errors


def check_no_automatic_agent_hooks(repo_files: dict[str, str]) -> list[str]:
    """Ensure no automatic agent or git hooks are committed to the repository."""
    errors: list[str] = []
    settings_re = re.compile(r"^\.(?:claude|gemini|agents)/settings[^/]*\.json$")
    for path in sorted(repo_files):
        if path.startswith((".husky/", ".githooks/")):
            errors.append(f"{path}: automatic git hook directory is disallowed")
            continue
        if settings_re.match(path):
            try:
                data = json.loads(repo_files[path])
            except Exception as exc:  # noqa: BLE001
                errors.append(f"{path}: invalid agent settings JSON ({exc})")
                continue
            if isinstance(data, dict) and data.get("hooks"):
                errors.append(f"{path}: automatic agent hooks are disallowed")
    return errors


def check_healthkit_isolation(aurora_swift_files: dict[str, str]) -> list[str]:
    """Enforce HealthKit store isolation, write scope, source-owned deletion, and launch observers."""
    errors: list[str] = []
    hk_service_path = "Aurora/Services/HealthKitService.swift"
    app_delegate_path = "Aurora/App/AppDelegate.swift"

    for path in sorted(aurora_swift_files):
        clean = strip_swift_comments(aurora_swift_files[path])
        if "HKHealthStore" in clean and path != hk_service_path:
            errors.append(f"{path}: HKHealthStore must live only in {hk_service_path}")
        if path != hk_service_path and re.search(r"\b(?:store|healthStore)\.(?:deleteObjects|delete)\s*\(", clean):
            errors.append(f"{path}: HealthKit deletion must live only in {hk_service_path}")

    hk_text = strip_swift_comments(aurora_swift_files.get(hk_service_path, ""))
    if not hk_text:
        errors.append(f"{hk_service_path}: missing file")
    else:
        if not re.search(r"write\.isSubset\s*\(\s*of:\s*\[\s*\.caffeine\s*\]\s*\)", hk_text):
            errors.append(f"{hk_service_path}: requestAuthorization must enforce write.isSubset(of: [.caffeine])")
        if "HKQuery.predicateForObjects(from: HKSource.default())" not in hk_text:
            errors.append(f"{hk_service_path}: own-sample queries/deletions must filter by HKSource.default()")
        if "HKMetadataKeySyncIdentifier" not in hk_text:
            errors.append(f"{hk_service_path}: own-sample queries/deletions must filter by HKMetadataKeySyncIdentifier")
        del_m = re.search(r"\bfunc\s+deleteOwnCaffeine\b.*?^\s*\}", hk_text, flags=re.S | re.M)
        if not del_m or "ownPredicate" not in del_m.group(0):
            errors.append(f"{hk_service_path}: deleteOwnCaffeine must delete via ownPredicate")

    delegate_text = strip_swift_comments(aurora_swift_files.get(app_delegate_path, ""))
    if not delegate_text:
        errors.append(f"{app_delegate_path}: missing file")
    else:
        launch_m = re.search(r"\bfunc\s+application\s*\(.*?didFinishLaunchingWithOptions.*?\n\s*\}", delegate_text, flags=re.S)
        if not launch_m or "startObservers()" not in launch_m.group(0):
            errors.append(f"{app_delegate_path}: didFinishLaunchingWithOptions must invoke startObservers()")

    return errors


def check_design_system_core_tokens(palette_swift_text: str) -> list[str]:
    """Enforce locked Palette hex tokens, Metrics scale, and paired StatusTone symbols."""
    errors: list[str] = []
    clean = strip_swift_comments(palette_swift_text)

    expected_brand = {
        "ivory50": "FFFDF8",
        "ivory200": "F6F2EA",
        "ink900": "0F1317",
        "ink850": "151A1F",
        "sea700": "1E6B64",
        "sea600": "2A7C73",
        "sea300": "7CC4B8",
        "sea200": "A7DBD1",
    }
    for name, hex_code in expected_brand.items():
        m = re.search(rf"\b{name}\s*=\s*0x([0-9A-Fa-f]{{6}})\b", clean)
        if not m or m.group(1).upper() != hex_code:
            got = m.group(1).upper() if m else "missing"
            errors.append(f"Aurora/Theme/Palette.swift: Brand.{name} must be 0x{hex_code} (got {got})")

    indigo_m = re.search(r"\bauroraIndigo\s*=\s*Color\s*\(\s*light:\s*0x([0-9A-Fa-f]{6})\s*,\s*dark:\s*0x([0-9A-Fa-f]{6})\s*\)", clean)
    if not indigo_m or indigo_m.group(1).upper() != "4A5590" or indigo_m.group(2).upper() != "A3ADE6":
        errors.append("Aurora/Theme/Palette.swift: Palette.auroraIndigo must be light: 0x4A5590, dark: 0xA3ADE6")

    expected_metrics = {
        "xxs": 4,
        "xs": 8,
        "sm": 12,
        "md": 16,
        "lg": 20,
        "xl": 24,
        "xxl": 32,
        "controlRadius": 12,
        "cardRadius": 16,
        "heroRadius": 24,
        "minimumTouchTarget": 44,
        "contentMaxWidth": 600,
    }
    for name, value in expected_metrics.items():
        m = re.search(rf"\b{name}(?:\s*:\s*CGFloat)?\s*=\s*([0-9]+(?:\.[0-9]+)?)\b", clean)
        if not m or float(m.group(1)) != float(value):
            got = m.group(1) if m else "missing"
            errors.append(f"Aurora/Theme/Palette.swift: Metrics.{name} must be {value} (got {got})")

    tone_m = re.search(r"\benum\s+StatusTone\s*\{(.*?)\n\}", clean, flags=re.S)
    if not tone_m:
        errors.append("Aurora/Theme/Palette.swift: missing enum StatusTone")
    else:
        tone_body = tone_m.group(1)
        case_line = re.search(r"\bcase\s+([^\n]+)", tone_body)
        sym_m = re.search(r"\bvar\s+symbol:\s*String\s*\{(.*?)\n\s*\}", tone_body, flags=re.S)
        if not case_line or not sym_m:
            errors.append("Aurora/Theme/Palette.swift: StatusTone must declare cases and var symbol: String")
        else:
            cases = [c.strip() for c in case_line.group(1).split(",") if c.strip()]
            sym_body = sym_m.group(1)
            for case_name in cases:
                cm = re.search(rf'\bcase\s+\.{case_name}\s*:\s*"([^"]*)"', sym_body)
                if not cm or not cm.group(1).strip():
                    errors.append(f"Aurora/Theme/Palette.swift: StatusTone.{case_name} must provide a non-empty symbol")

    return errors


def _tracked_repo_files(root: Path) -> dict[str, str]:
    try:
        out = subprocess.check_output(["git", "-C", str(root), "ls-files"], text=True, stderr=subprocess.DEVNULL)
        rel_paths = [line.strip() for line in out.splitlines() if line.strip()]
    except (subprocess.SubprocessError, OSError):
        rel_paths = [
            str(p.relative_to(root))
            for p in root.rglob("*")
            if p.is_file() and ".git" not in p.parts
        ]
    files: dict[str, str] = {}
    for rel in rel_paths:
        if rel.endswith(".swift") or rel.startswith((".husky/", ".githooks/")) or re.match(
            r"^\.(?:claude|gemini|agents)/settings[^/]*\.json$", rel
        ):
            p = root / rel
            if p.is_file():
                files[rel] = p.read_text(encoding="utf-8", errors="replace")
    return files


def verify_repo(root: Path = ROOT) -> list[str]:
    """Run all 7 static agent-instruction invariant checks against a repository checkout."""
    errors: list[str] = []

    def read_text(rel: str) -> str:
        p = root / rel
        if not p.is_file():
            errors.append(f"{rel}: missing required file")
            return ""
        return p.read_text(encoding="utf-8", errors="replace")

    def read_bytes(rel: str) -> bytes:
        p = root / rel
        if not p.is_file():
            errors.append(f"{rel}: missing required file")
            return b""
        return p.read_bytes()

    aurora_app = read_text("Aurora/App/AuroraApp.swift")
    make_icons = read_text("scripts/make-icons.mjs")
    aurora_svg = read_text("website/public/aurora-mark.svg")
    if aurora_app and make_icons and aurora_svg:
        errors.extend(check_wave_mark_sync(aurora_app, make_icons, aurora_svg))

    pbxproj = read_text("Aurora.xcodeproj/project.pbxproj")
    entitlements = read_bytes("Aurora/Aurora.entitlements")
    device_plist = read_bytes("Aurora/Info.plist")
    sim_plist = read_bytes("Aurora/Info-Simulator.plist")
    if pbxproj and entitlements and device_plist and sim_plist:
        errors.extend(check_project_plist_and_entitlements(pbxproj, entitlements, device_plist, sim_plist))

    repo_files = _tracked_repo_files(root)
    swift_files = {
        k: v for k, v in repo_files.items()
        if k.startswith(("Aurora/", "AuroraCore/Sources/")) and k.endswith(".swift")
    }
    aurora_swift_files = {k: v for k, v in swift_files.items() if k.startswith("Aurora/")}

    errors.extend(check_local_ai_and_dictation_boundaries(swift_files))
    errors.extend(check_save_policy_locked_confirm(aurora_swift_files))
    errors.extend(check_no_automatic_agent_hooks(repo_files))
    errors.extend(check_healthkit_isolation(aurora_swift_files))

    palette = read_text("Aurora/Theme/Palette.swift")
    if palette:
        errors.extend(check_design_system_core_tokens(palette))

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", type=Path, default=ROOT, help="repository root (default: this repo)")
    args = parser.parse_args(argv)
    errors = verify_repo(args.root.resolve())
    for error in errors:
        print(f"::error::{error}")
    if not errors:
        print("All 7 static agent-instruction invariant checks passed")
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
