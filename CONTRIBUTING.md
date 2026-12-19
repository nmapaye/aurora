# Contributing to Aurora

Aurora is an AGPL-3.0 SwiftUI app with a portable Swift core. You don't need a
paid Apple developer account or personal Health data to inspect the source,
run the core tests, or try the sample flow in a simulator.

## Pick a change

- **Documentation:** Fix an unclear setup step or describe how to reproduce a
  screen using Sample Data.
- **Accessibility:** Test a supported iPhone or iPad layout with large text or
  VoiceOver. Include the simulator/device model, OS and steps; use synthetic
  data if sharing a screenshot.
- **App behavior:** Keep pure rules and presentation logic in `AuroraCore`.
  Add tests for missing records, rejected drafts or other edge cases where
  relevant. Changes to modeled health estimates need evidence, not just a
  more convincing-looking curve.

For substantial new features, open an issue before writing a large patch.
Keep unrelated code, signing, generated media and dependencies out of the diff.

## Test and open a pull request

1. Follow the [Xcode setup](README.md#develop-in-xcode) and make a branch from `main`.
2. Run `swift test --package-path AuroraCore` for a core change. Run the Xcode
   app tests on a simulator for an app change. Note exactly what you ran in the
   pull request and what still needs verification.
3. Describe the problem, the fix, and one way a reviewer can confirm it. For
   UI changes, include synthetic examples and tested screen sizes.

Use the [issue form](https://github.com/nmapaye/aurora/issues/new/choose) for
product bugs. Never submit real Apple Health, calendar or conversation records,
exports, credentials or signed app files. For security concerns, follow the
private process in [SECURITY.md](SECURITY.md).
