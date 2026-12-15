# Aurora Verified Code Reduction

- **Branch:** `dot/verified-code-reduction`
- **Base commit:** `9ed393ff` (`Merge pull request #113 from nmapaye/chore/remove-dead-code`, where `fa0c59d7` had just removed 945 lines / added 111 lines = −834 net LOC of unreachable tab screens and unused members)
- **Target:** Aurora only, zero behavioral changes; 50% treated strictly as a stretch ceiling, never a quota.
- **Protected boundaries:** Photo pipeline (`Aurora/Screens/PhotoLog/*`, `Aurora/Services/DrinkPhotoAnalyzer.swift`, `AuroraCore/Sources/AuroraCore/DrinkPhotoLogging.swift`), all test suites (including property/parity lanes), `AuroraCore` `public` API, dynamic entries (AppIntents, deep links, URL schemes, `Info.plist`, `Assets.xcassets`, HealthKit identifiers, `Codable` keys), and production config (`.github/`, `Config/`, `Aurora.xcodeproj/`, `Package.swift`, `wrangler.toml`) were left untouched. No simulator, physical phone, native Xcode build, secrets, push, merge, or deploy were run.

## Net Reduction Summary & Denominator

| Denominator Scope | Baseline Files | Baseline LOC | Post-Change LOC | Net Delta | % Change |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Active shipped handwritten runtime** (`Aurora/`, `AuroraCore` non-research, `website` runtime, `waitlist-worker` runtime) | 142 | 29,221 | 29,215 | **−6** | **−0.02%** |
| **Combined handwritten runtime** (above + compile-flag-gated `AuroraCore/Sources/AuroraCore/Research/*.swift`) | 145 | 29,990 | 29,984 | **−6** | **−0.02%** |

Why net deletion is small on `9ed393ff`:
1. PR #113 (`fa0c59d7`) already removed the unreachable legacy tab screens (`MainTabs`, `SummaryView`, `LogView`, `CaffeineTodayChart`) and dead members immediately before this branch.
2. `AuroraCore` `public` APIs and test suites are protected, leaving only one verified internal dead constant (`JSONValue.maxInstant` in `AuroraCore/Sources/AuroraCore/LegacyState.swift`).
3. Remaining small unreachable branches in `Aurora/` (~48 LOC across `AppScreen.swift`, `InsightsView.swift`, `SleepView.swift`, and `EnergyCardViews.swift`) are **documented below without deletion** because native Xcode/iOS builds and simulator tests are disallowed in this session.

---

## Tracked Handwritten Runtime LOC by Component

Line counts are computed from tracked files (`git ls-files` at `9ed393ff`, excluding binary files). `AuroraCore/Sources/AuroraCore/Research/*.swift` is listed separately because `AuroraCore/Package.swift` gates it behind `-DAURORA_RESEARCH_KSS` and `-DAURORA_RESEARCH_CAFFEINE` (excluded from Release/TestFlight).

| Component | Files | Baseline LOC | Post-Change LOC | Delta | Notes |
| --- | ---: | ---: | ---: | ---: | --- |
| `AuroraCore` (active) | 59 | 12,944 | 12,938 | **−6** | Includes protected `DrinkPhotoLogging.swift` (422 LOC) |
| `AuroraCore/Research` (flag-gated) | 3 | 769 | 769 | 0 | Requires `AURORA_RESEARCH_KSS` + `AURORA_RESEARCH_CAFFEINE` |
| `Aurora/App` | 9 | 2,473 | 2,473 | 0 | Entry point, models, router, AppIntents |
| `Aurora/Components` | 8 | 936 | 936 | 0 | Shared UI components |
| `Aurora/Screens/Assistant` | 17 | 5,058 | 5,058 | 0 | Primary conversation UI + Debug DesignGallery |
| `Aurora/Screens/Debug` | 1 | 91 | 91 | 0 | `ResearchModelsView.swift` (`#if DEBUG && AURORA_RESEARCH_*`) |
| `Aurora/Screens/Insights` | 1 | 152 | 152 | 0 | `InsightsView.swift` |
| `Aurora/Screens/Log` | 3 | 340 | 340 | 0 | `CaffeineHistoryView`, `DoseEntrySheet`, `DoseRow` |
| `Aurora/Screens/Onboarding` | 3 | 739 | 739 | 0 | First-run onboarding & legal acknowledgement |
| `Aurora/Screens/PhotoLog` | 3 | 464 | 464 | 0 | Protected photo pipeline |
| `Aurora/Screens/ReactionTest` | 3 | 585 | 585 | 0 | 30-second reaction test |
| `Aurora/Screens/Settings` | 3 | 629 | 629 | 0 | Settings, drink follow-up & wake reminders |
| `Aurora/Screens/Sleep` | 1 | 424 | 424 | 0 | `SleepView.swift` (`SleepView`, `SleepHistoryView`, entry sheet) |
| `Aurora/Screens/Welcome` | 2 | 241 | 241 | 0 | Launch welcome overlay & sky |
| `Aurora/Services` | 16 | 1,931 | 1,931 | 0 | Includes protected `DrinkPhotoAnalyzer.swift` (110 LOC) |
| `Aurora/Theme` | 2 | 278 | 278 | 0 | `Palette.swift`, `DesignTokens.swift` |
| `website` runtime (`src/`, `index.html`, `public/*.{html,css,svg}`) | 10 | 1,833 | 1,833 | 0 | Marketing site, KSS preview, waitlist form |
| `waitlist-worker` runtime (`waitlist-worker/src/index.js`) | 1 | 103 | 103 | 0 | Cloudflare Worker `/signup` |
| **Total (active shipped runtime)** | **142** | **29,221** | **29,215** | **−6** | **Denominator for active runtime reduction** |
| **Total (incl. flag-gated Research)** | **145** | **29,990** | **29,984** | **−6** | **Combined handwritten runtime denominator** |

---

## Separated Non-Runtime Tracked LOC (Excluded from Runtime Denominator)

Baseline repository had 527 tracked files (`9ed393ff`); `REDUCTION.md` is an added documentation file excluded from both baseline and post-change runtime denominators.

| Non-Runtime Category | Subcomponents | Files | Tracked Text LOC | Notes |
| --- | --- | ---: | ---: | --- |
| **Tests** | `AuroraCoreTests` (71 / 13,522), `AuroraTests` (28 / 9,248), `AuroraUITests` (13 / 2,828), `.github/scripts` tests & fixtures (15 / 1,091), `website/tests` (2 / 367) | 129 | 27,056 | Protected test & property-test suites |
| **Vendor (agent skills)** | `.agents/` (57 / 20,369), `.claude/` (59 / 20,617) | 116 | 40,986 | Repo-local skill bundles |
| **Vendor (fonts)** | `website/public/fonts/` (2 license `.txt` + 2 binary fonts) | 4 | 186 | Binary font payloads excluded from LOC |
| **Docs** | `docs/` (35 / 6,195), root docs (7 / 1,293), `website/*.md` (5 / 436), `AuroraCore` docs (2 / 150), `spikes` README (1 / 81), `waitlist-worker/README.md` (1 / 20) | 51 | 8,175 | Baseline before adding `REDUCTION.md` |
| **Generated** | `package-lock.json`, `website/package-lock.json` (2 / 2,018), `AuroraCore/.../caffeine-db.json` (1 / 1) | 3 | 2,019 | Lockfiles & generated caffeine DB |
| **Generated review artifacts** | `website/review/` (4 JSON + 10 PNG/JPG screenshots) | 14 | 226 | Browser capture & layout checks |
| **CI & CI scripts** | `.github/` non-test workflows, CODEOWNERS, issue template, scripts | 17 | 2,109 | Production CI gates |
| **Scripts** | `scripts/*` (caffeine DB build/merge, privacy manifest, design tokens, icons, local eval, contrib art) | 8 | 1,253 | Developer & CI tooling |
| **Config / Build / Manifests** | `Aurora.xcodeproj` (3 / 677), `Aurora` manifests/plist/entitlements (4 / 149), `website` config (5 / 100), root config (2 / 67), `Config/` (2 / 38), `AuroraCore/Package.swift` (1 / 32), `waitlist-worker` config (2 / 16), `.vscode/settings.json` (1 / 5) | 20 | 1,084 | Protected build & release config |
| **Research / Spikes / Tools** | `website/research/` (4 / 884), `spikes/` Python scripts (2 / 415), `AuroraCore/Tools/` (3 / 325) | 9 | 1,624 | Offline reference generators & eval tools |
| **Dynamic Assets** | `Aurora/Assets.xcassets/` (4 JSON + 3 PNG icon sets) | 7 | 120 | Referenced by Xcode & `Info.plist` |
| **Misc** | `contribs/starry.txt` | 1 | 805 | Used by `scripts/paint-contribs.js` |

---

## Reachability Evidence Audit

### 1. Xcode & SwiftPM
- `Aurora.xcodeproj/project.pbxproj`: Uses `PBXFileSystemSynchronizedRootGroup` for `Aurora/`, `AuroraTests/`, and `AuroraUITests/`, linking local SPM product `AuroraCore`. `membershipExceptions` excludes `Info.plist`, `Info-Simulator.plist`, and `Aurora.entitlements` from bundle resources.
- `AuroraCore/Package.swift`: Single library target `AuroraCore` bundling `Resources/caffeine-db.json` (excluding `Research/CITATIONS.md`), tested by `AuroraCoreTests` with `Fixtures/`. Research models in `AuroraCore/Sources/AuroraCore/Research/` compile only under `-DAURORA_RESEARCH_KSS -DAURORA_RESEARCH_CAFFEINE`.

### 2. Native Routes, Intents & Dynamic Assets
- **Entry & scenes:** `AuroraApp` (`@main` in `Aurora/App/AuroraApp.swift`) mounts `RootView` (or `#if DEBUG` `DesignGalleryView` when `-AuroraDesignGallery` is passed) and `.backgroundTask(.appRefresh(BackgroundRefresh.identifier))` (`com.nmapaye.aurora.assistant.refresh` declared in `Info.plist`). `AppDelegate` runs launch storage load and registers HealthKit observers at launch.
- **URL schemes & routing:** `Info.plist` / `Info-Simulator.plist` declare schemes `aurora` and `com.nmapaye.aurora`. `AuroraApp.onOpenURL` parses `DeepLink(url:)` and calls `Router.open(_:)`. `Router.sleepPath` and `Router.logPath` are observed in `AssistantView.swift:903-904` to open `.logSleep` and `.logCaffeine` history sheets.
- **AppIntents:** `LogDrinkIntents.swift` defines `ShortcutDrink` (`AppEnum`), `LogDrinkIntent`, and `AuroraShortcuts` (`AppShortcutsProvider`); `ReviewCaffeineIntent.swift` defines `ReviewCaffeineIntent` and `CaffeineReviewHandoff`.
- **Assets (`Aurora/Assets.xcassets`):** `AppIcon` (`ASSETCATALOG_COMPILER_APPICON_NAME`), `AccentColor` (`ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`) in `project.pbxproj`, and `LaunchBackground` (`UIColorName` under `UILaunchScreen` in `Info.plist`) each have live references.

### 3. Config, CI & Scripts
- **CI workflows:** `.github/workflows/{core-ci,ios-app-ci,release-safety,release,website-demo,codeql,secret-scan}.yml` and `.github/scripts/*.py` / `keyboard-mode-log.sh` are actively wired (verified by 68 Python unit tests in `.github/scripts/test_*.py`).
- **Scripts (`scripts/`):** `verify-privacy-manifest.py` is run by `ios-app-ci.yml` and `release.yml`; `check-design-tokens.py` is run by `ios-app-ci.yml`; `make-icons.mjs`, `starry-night-grid.js`, and `paint-contribs.js` are wired in `package.json` (`contribs/starry.txt` is read by `paint-contribs.js`); `build_caffeine_db.py`, `merge-manufacturer-caffeine.py`, and `evaluate-local-assistant.py` are documented build/evaluation tools referenced in `docs/` and `AuroraCore`.

### 4. Website & Cloudflare Worker
- **Website (`website/`):** `index.html`, `src/main.tsx`, `src/App.tsx`, `src/kss.ts`, `src/styles.css`, `public/brand.css`, `public/aurora-mark.svg`, `public/{privacy,support,terms}.html`. Every CSS class in `website/src/styles.css` is used. In `public/brand.css`, `.arrow-down` is dynamically composed via `` `arrow arrow-${direction}` `` in `App.tsx:440`, and `woff2` is a substring match in the `@font-face` rule; no unused CSS classes were found. `WaitlistForm` / `loadTurnstile` in `App.tsx` are intentionally gated by `waitlistFormEnabled` (`waitlistEndpoint !== "" && turnstileSiteKey !== ""`).
- **Waitlist Worker (`waitlist-worker/src/index.js`):** Single 103-LOC module handling `OPTIONS` and `POST /signup` with Turnstile verification and D1 insertion (`wrangler.toml`, `schema.sql`); no unreachable code found.

---

## Verified Deleted Batch

### Batch 1 — Unused internal constant in `AuroraCore/Sources/AuroraCore/LegacyState.swift` (−6 LOC)
- **Removed:** `JSONValue.maxInstant` (`static let maxInstant: Double = maxRecordTime`) and its 4-line doc comment + blank line (`LegacyState.swift:64-69`).
- **Two independent signals:**
  1. Whole-repo text search (`grep -rn "maxInstant" .`) matched only its own declaration line (`LegacyState.swift:68`).
  2. Non-`public` (`internal`) `static let` inside `JSONValue` superseded by `isValidRecordTime(number)` (which references `maxRecordTime` directly in `Models.swift`); removing it leaves `public enum JSONValue`, `Decodable` conformance, and all runtime behavior unchanged.
- **Verification:** Passed `AuroraCore` SwiftPM tests before and after deletion across `UTC`, `America/Los_Angeles`, and research-flag runs (`-j 2`).

---

## Documented Candidates NOT Deleted (Blocked by Missing Runnable Checks or Policy)

1. **`Aurora/Components/AppScreen.swift`, `Aurora/Screens/Insights/InsightsView.swift`, `Aurora/Screens/Sleep/SleepView.swift` (~45 LOC):**
   - After PR #113 removed `MainTabs`, `SummaryView`, and `LogView`, the only remaining callers of `AppScreen` are `InsightsView(pushed: true)` and `SleepView(pushed: true)` (`AssistantView.swift:728-729`), making `AppScreen.rootHeader`, `AppScreen.showsSettings`, `AppScreen`'s `pushed = false` branch, and `pushed` parameters on `InsightsView`/`SleepView` unreachable at runtime.
   - **Not deleted** because native iOS builds (`xcodebuild`) and simulator UI/unit tests are disallowed in this session.
2. **`Aurora/Screens/Assistant/EnergyCardViews.swift:11,22` (~2 LOC):**
   - `EnergyEvidenceSections.showsRecordedByYou = true` is never overridden to `false` at any call site (`AssistantCardView.swift:492,507`).
   - **Not deleted** because native iOS builds and tests are disallowed in this session.
3. **`Aurora/Components/AppScreen.swift:122` (~1 LOC):**
   - `Card.padding: CGFloat = Metrics.md` is never overridden at any call site.
   - **Not deleted** because native iOS builds and tests are disallowed in this session.
4. **Protected `AuroraCore` `public` API with zero `Aurora/` app callers:**
   - Read-only audit identified `public` declarations in `AuroraCore` referenced only by tests or unused outside `AuroraCore` (e.g., `Walkthrough`, `AppTab`, `LoggingEval` types, `LegacyPlaceholder`, `Summary.CaffeinePoint` / `TodayCaffeineSeries`, `Onboarding+Copy.StepCopy`, `RefreshCoordinator`, `CopyRules`).
   - **Not deleted** per the rule protecting `public` API and test suites.
5. **Website checks unavailable locally:**
   - `website/node_modules` is not installed (`npm ci` / network not used), so `npm --prefix website run type-check`, `npm --prefix website run build`, and `website/tests/kss.test.mjs` could not run (`tsc: command not found` / `ERR_MODULE_NOT_FOUND: react`). No unreachable code was found in `website/` or `waitlist-worker/`.

---

## Verification Record

### Baseline (at `9ed393ff`)
- `cd AuroraCore && TZ=UTC swift test --disable-sandbox` → **PASS** (`626 tests in 75 suites passed after 1.746 seconds`)
- `cd AuroraCore && TZ=America/Los_Angeles swift test --disable-sandbox` → **PASS** (`626 tests in 75 suites passed after 1.408 seconds`)
- `cd AuroraCore && AURORA_EXPECT_RESEARCH=1 swift test --disable-sandbox -Xswiftc -DAURORA_RESEARCH_KSS -Xswiftc -DAURORA_RESEARCH_CAFFEINE` → **PASS** (`671 tests in 78 suites passed after 1.536 seconds`)
- `python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v` → **PASS** (`Ran 68 tests`, `OK`)
- `python3 .github/scripts/verify_beta_scope.py Aurora/Info.plist Aurora/Info-Simulator.plist` → **PASS** (`Verified Apple-calendar-only beta scope in 2 Info.plist files`)
- `python3 scripts/verify-privacy-manifest.py --verbose` → **PASS** (`0 errors, 0 warnings`)
- `python3 scripts/check-design-tokens.py` → **PASS** (`Aurora brand-token check passed`)
- `node --test website/tests/tpm-research.test.mjs` → **PASS** (`23/23` passed)

### Post-Change (after `LegacyState.swift` −6 LOC)
- `cd AuroraCore && TZ=UTC swift test --disable-sandbox -j 2 -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` → **PASS** (`626 tests in 75 suites passed after 1.354 seconds`)
- `cd AuroraCore && TZ=America/Los_Angeles swift test --disable-sandbox -j 2 -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` → **PASS** (`626 tests in 75 suites passed after 1.518 seconds`)
- `cd AuroraCore && AURORA_EXPECT_RESEARCH=1 swift test --disable-sandbox -j 2 -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing -Xswiftc -DAURORA_RESEARCH_KSS -Xswiftc -DAURORA_RESEARCH_CAFFEINE` → **PASS** (`671 tests in 78 suites passed after 1.720 seconds`)
- `python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v` → **PASS** (`Ran 68 tests`, `OK`)
- `python3 .github/scripts/verify_beta_scope.py Aurora/Info.plist Aurora/Info-Simulator.plist` → **PASS** (`Verified Apple-calendar-only beta scope in 2 Info.plist files`)
- `python3 scripts/verify-privacy-manifest.py --verbose` → **PASS** (`0 errors, 0 warnings`)
- `python3 scripts/check-design-tokens.py` → **PASS** (`Aurora brand-token check passed`)
- `node --test website/tests/tpm-research.test.mjs` → **PASS** (`23/23` passed)

### Not Run (Per Policy / Missing Local Dependencies)
- `xcodebuild` iOS builds, simulator UI/unit tests (`AuroraTests`, `AuroraUITests`), physical device checks: **not run** (reserved simulator / no native builds policy).
- `website` `type-check`, `build`, and `kss.test.mjs`: **not run** (`website/node_modules` absent).
