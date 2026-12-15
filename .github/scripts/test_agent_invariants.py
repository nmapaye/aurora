from pathlib import Path
import plistlib
import unittest

import verify_agent_invariants as vai

ROOT = Path(__file__).resolve().parents[2]


def _read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def _read_bytes(rel: str) -> bytes:
    return (ROOT / rel).read_bytes()


class LiveRepoPositiveTests(unittest.TestCase):
    def test_live_repo_passes_all_invariants(self):
        self.assertEqual(vai.verify_repo(ROOT), [])


class WaveMarkSyncNegativeControls(unittest.TestCase):
    def setUp(self):
        self.swift = _read("Aurora/App/AuroraApp.swift")
        self.icons_js = _read("scripts/make-icons.mjs")
        self.svg = _read("website/public/aurora-mark.svg")

    def test_swift_wave_point_drift_fails(self):
        mutated = self.swift.replace("CGPoint(x: 30, y: 84)", "CGPoint(x: 32, y: 84)", 1)
        errors = vai.check_wave_mark_sync(mutated, self.icons_js, self.svg)
        self.assertTrue(any("wave path mismatch" in e for e in errors), errors)

    def test_icons_js_stroke_width_drift_fails(self):
        mutated = self.icons_js.replace("const WAVE_STROKE = 13;", "const WAVE_STROKE = 15;", 1)
        errors = vai.check_wave_mark_sync(self.swift, mutated, self.svg)
        self.assertTrue(any("stroke width mismatch" in e for e in errors), errors)

    def test_svg_dot_radius_drift_fails(self):
        mutated = self.svg.replace('r="9"', 'r="11"', 1)
        errors = vai.check_wave_mark_sync(self.swift, self.icons_js, mutated)
        self.assertTrue(any("dot geometry mismatch" in e for e in errors), errors)


class ProjectPlistEntitlementsNegativeControls(unittest.TestCase):
    def setUp(self):
        self.pbx = _read("Aurora.xcodeproj/project.pbxproj")
        self.ent = _read_bytes("Aurora/Aurora.entitlements")
        self.dev = _read_bytes("Aurora/Info.plist")
        self.sim = _read_bytes("Aurora/Info-Simulator.plist")

    def test_missing_membership_exception_fails(self):
        mutated = self.pbx.replace('"Info-Simulator.plist",', "", 1)
        errors = vai.check_project_plist_and_entitlements(mutated, self.ent, self.dev, self.sim)
        self.assertTrue(any("Info-Simulator.plist missing from membershipExceptions" in e for e in errors), errors)

    def test_device_infoplist_pointing_to_simulator_fails(self):
        mutated = self.pbx.replace("INFOPLIST_FILE = Aurora/Info.plist;", "INFOPLIST_FILE = Aurora/Info-Simulator.plist;", 1)
        errors = vai.check_project_plist_and_entitlements(mutated, self.ent, self.dev, self.sim)
        self.assertTrue(any("INFOPLIST_FILE must be Aurora/Info.plist" in e for e in errors), errors)

    def test_export_compliance_key_in_info_plist_fails(self):
        plist = plistlib.loads(self.dev)
        plist["ITSAppUsesNonExemptEncryption"] = False
        errors = vai.check_project_plist_and_entitlements(self.pbx, self.ent, plistlib.dumps(plist), self.sim)
        self.assertTrue(any("ITSAppUsesNonExemptEncryption" in e for e in errors), errors)

    def test_aps_environment_entitlement_fails(self):
        ent = plistlib.loads(self.ent)
        ent["aps-environment"] = "development"
        errors = vai.check_project_plist_and_entitlements(self.pbx, plistlib.dumps(ent), self.dev, self.sim)
        self.assertTrue(any("aps-environment" in e for e in errors), errors)


class LocalAIAndDictationNegativeControls(unittest.TestCase):
    def test_unguarded_localhost_fails(self):
        swift = {
            "Aurora/Services/LocalIntelligence.swift": 'let url = URL(string: "http://127.0.0.1:11434/api/chat")!\n'
        }
        errors = vai.check_local_ai_and_dictation_boundaries(swift)
        self.assertTrue(any("targetEnvironment(simulator)" in e for e in errors), errors)

    def test_ollama_else_branch_fails(self):
        swift = {
            "Aurora/Services/LocalIntelligence.swift": (
                "#if targetEnvironment(simulator)\n"
                "#else\n"
                'let url = URL(string: "http://127.0.0.1:11434/api/chat")!\n'
                "#endif\n"
            )
        }
        errors = vai.check_local_ai_and_dictation_boundaries(swift)
        self.assertTrue(any("targetEnvironment(simulator)" in e for e in errors), errors)

    def test_ollama_ui_outside_debug_fails(self):
        swift = {
            "Aurora/Screens/Assistant/AssistantSettingsView.swift": (
                "#if targetEnvironment(simulator)\n"
                'Toggle("Use Mac", isOn: $assistant.conversation.preferences.useMacModel)\n'
                "#endif\n"
            )
        }
        errors = vai.check_local_ai_and_dictation_boundaries(swift)
        self.assertTrue(any("both #if DEBUG and #if targetEnvironment(simulator)" in e for e in errors), errors)

    def test_dictation_without_on_device_flag_fails(self):
        swift = {
            "Aurora/Services/OnDeviceDictation.swift": (
                "let req = SFSpeechAudioBufferRecognitionRequest()\n"
                "req.requiresOnDeviceRecognition = false\n"
            )
        }
        errors = vai.check_local_ai_and_dictation_boundaries(swift)
        self.assertTrue(any("requiresOnDeviceRecognition = true" in e for e in errors), errors)
        self.assertTrue(any("requiresOnDeviceRecognition = false" in e for e in errors), errors)
        self.assertTrue(any("supportsOnDeviceRecognition" in e for e in errors), errors)

    def test_cloud_ai_and_analytics_imports_fail(self):
        for mod in ("OpenAI", "Anthropic", "FirebaseAnalytics", "Sentry"):
            with self.subTest(mod=mod):
                errors = vai.check_local_ai_and_dictation_boundaries({"Aurora/App/Test.swift": f"import {mod}\n"})
                self.assertTrue(any("disallowed cloud AI or analytics import" in e for e in errors), errors)

    def test_api_key_ui_field_fails(self):
        swift = {"Aurora/Screens/Settings/SettingsView.swift": 'SecureField("OpenAI API Key", text: $apiKey)\n'}
        errors = vai.check_local_ai_and_dictation_boundaries(swift)
        self.assertTrue(any("disallowed AI API-key input field" in e for e in errors), errors)


class SavePolicyNegativeControls(unittest.TestCase):
    def test_exposed_save_policy_binding_fails(self):
        errors = vai.check_save_policy_locked_confirm(
            {"Aurora/Screens/Settings/SettingsView.swift": 'Toggle("Instant", isOn: $assistant.savePolicySetting)\n'}
        )
        self.assertTrue(any("must not be bound in UI" in e for e in errors), errors)

    def test_instant_assignment_fails(self):
        errors = vai.check_save_policy_locked_confirm(
            {"Aurora/App/AssistantModel.swift": "var savePolicySetting: SavePolicy.Setting = .instant\n"}
        )
        self.assertTrue(any("must not be set to .instant" in e for e in errors), errors)

    def test_literal_instant_call_fails(self):
        errors = vai.check_save_policy_locked_confirm(
            {"Aurora/App/AssistantModel.swift": "let d = SavePolicy.typedEntrySavePolicy(entry, setting: .instant)\n"}
        )
        self.assertTrue(any("literal .instant" in e for e in errors), errors)


class AgentHooksNegativeControls(unittest.TestCase):
    def test_claude_settings_hooks_fail(self):
        errors = vai.check_no_automatic_agent_hooks({".claude/settings.json": '{"hooks": {"PostToolUse": []}}'})
        self.assertTrue(any("automatic agent hooks are disallowed" in e for e in errors), errors)

    def test_husky_hook_file_fails(self):
        errors = vai.check_no_automatic_agent_hooks({".husky/pre-commit": "#!/bin/sh\nexit 0\n"})
        self.assertTrue(any("automatic git hook directory is disallowed" in e for e in errors), errors)


class HealthKitIsolationNegativeControls(unittest.TestCase):
    def setUp(self):
        self.hk = _read("Aurora/Services/HealthKitService.swift")
        self.delegate = _read("Aurora/App/AppDelegate.swift")

    def test_second_hkhealthstore_site_fails(self):
        files = {
            "Aurora/Services/HealthKitService.swift": self.hk,
            "Aurora/App/AppDelegate.swift": self.delegate,
            "Aurora/Services/RogueHealth.swift": "let s = HKHealthStore()\n",
        }
        errors = vai.check_healthkit_isolation(files)
        self.assertTrue(any("HKHealthStore must live only in" in e for e in errors), errors)

    def test_delete_without_source_predicate_fails(self):
        mutated = self.hk.replace("HKQuery.predicateForObjects(from: HKSource.default())", "NSPredicate(value: true)")
        files = {
            "Aurora/Services/HealthKitService.swift": mutated,
            "Aurora/App/AppDelegate.swift": self.delegate,
        }
        errors = vai.check_healthkit_isolation(files)
        self.assertTrue(any("HKSource.default()" in e for e in errors), errors)

    def test_appdelegate_without_start_observers_fails(self):
        mutated = self.delegate.replace("await model.healthSync.startObservers()", "")
        files = {
            "Aurora/Services/HealthKitService.swift": self.hk,
            "Aurora/App/AppDelegate.swift": mutated,
        }
        errors = vai.check_healthkit_isolation(files)
        self.assertTrue(any("startObservers()" in e for e in errors), errors)


class DesignTokensNegativeControls(unittest.TestCase):
    def setUp(self):
        self.palette = _read("Aurora/Theme/Palette.swift")

    def test_touch_target_below_44_fails(self):
        mutated = self.palette.replace("minimumTouchTarget: CGFloat = 44", "minimumTouchTarget: CGFloat = 36", 1)
        errors = vai.check_design_system_core_tokens(mutated)
        self.assertTrue(any("Metrics.minimumTouchTarget must be 44" in e for e in errors), errors)

    def test_brand_hex_drift_fails(self):
        mutated = self.palette.replace("sea700 = 0x1E6B64", "sea700 = 0x111111", 1)
        errors = vai.check_design_system_core_tokens(mutated)
        self.assertTrue(any("Brand.sea700 must be 0x1E6B64" in e for e in errors), errors)

    def test_empty_status_tone_symbol_fails(self):
        mutated = self.palette.replace('case .error: "exclamationmark.triangle"', 'case .error: ""', 1)
        errors = vai.check_design_system_core_tokens(mutated)
        self.assertTrue(any("StatusTone.error must provide a non-empty symbol" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main()
