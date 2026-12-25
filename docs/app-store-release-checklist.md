# Aurora release checklist

October 25 beta sprint: use the [current evidence ledger](beta-sprint.md) for
test counts, exact candidate revisions and open blockers. Older receipts below
are historical baselines. The candidate is **NO-GO** pending final CI, physical
acceptance, approved scope and signed distribution evidence.

## Locked release

Native iPhone/iPad, English; planned App Store commercial model is a free
download with a free core plus an optional one-time advanced unlock (US$9.99 in
the US storefront), with separate free TestFlight beta testing. App Privacy
label: Data Not Collected. Initial storefronts: US, Canada, UK, Australia, New
Zealand after regional business/privacy checks. The current beta uses
Apple-synced calendars only, including Google calendars synced through iOS.
Direct Google OAuth is deferred; revisit App Store calendar scope before
submission. The free TestFlight beta is separate. Verify purchase availability on the
selected beta build. Keep the planned unlock separate until signed runtime
and storefront verification pass. No cloud AI, keys, subscriptions, analytics
SDK, cross-device conversation/health sync, or medical/dosing prescriptions.

Keep fixed store prices out of the native app; the App Store shows the download
listing for the shopper’s storefront. For the planned optional one-time
advanced unlock (once implemented), use the matching StoreKit product’s
`displayPrice` in the paywall, Settings, and any other in-app price copy. When
the product is unavailable, show a loading/unavailable state rather than
falling back to a US amount. Website and docs may show the explicitly labeled
US price (with public website copy noting it is planned). Release safety checks
native Swift and localized copy for fixed currency amounts; review planned
IAP UI with at least one non-US storefront as well.

## Owners and milestones

| Gate | Owner | Status / evidence required |
|---|---|---|
| Design tokens and synthetic gallery | Claude + Codex | Shared tokens and Debug synthetic gallery implemented; physical visual acceptance pending |
| Native style / motion polish | Claude | Reviewed card polish and website preview integrated from isolated Claude commits |
| Full erase and interruption recovery | Codex | 39 native tests and focused signed-simulator erase/relaunch pass; final combined runs recorded in verification doc |
| Privacy manifest / data-flow audit | Codex | UserDefaults declaration added; signed archive report pending |
| Core UTC/LA, native, phone/pad UI, Release | Codex | 64/64 both zones, 39/39 native and 16/16 UI per device, unsigned Release passed; xcresults in verification doc |
| Public CI | Codex | Serial ad-hoc simulator tests, time-zone parity, token checks and xcresult artifacts configured; remote run unverified |
| Apple enrollment / paid agreements | User | Pending; user completes legal agreements and payment |
| Signing and App Store Connect record | User + Codex | Team 72DC9RVDYJ configured; local development archive timed out at signing; distribution signing/ASC setup and upload remain unproven |
| Direct Google OAuth | User + Codex | Deferred from beta; client/callback configuration must remain absent. Public-client eligibility is required before a future Google-enabled release |
| Health read/write opt-ins, allow/deny/revoke/empty/import | User + Codex | Physical signed-device tests pending; imports read-only, export changes only Aurora-owned caffeine samples |
| Apple-synced calendars | User + Codex | Live EventKit account matrix pending, including an OS-synced Google calendar where available; no direct Google sign-in |
| Migration / storage recovery | Codex + User | Fixtures plus real prior-version device upgrade required |
| VoiceOver / large text / Reduce Motion | Claude + User | Physical phone/pad acceptance pending |
| Dictation / notifications / background refresh | User + Codex | Real-device allow/deny/interruption tests pending |
| Latency / scrolling / thermal / battery | Codex + User | Measured hardware evidence required; no speed claim yet |
| Website / privacy / support / metadata | Codex + Claude | Local drafts updated; verified hosting/contact required |
| TestFlight beta | User + Codex | Signed build, beta feedback and blocking defects resolved |
| App Review / publication | User | Final approval and store submission pending |

## Required acceptance matrix

- Every response: populated, missing, samples, insufficient history; corrections,
  Save/Undo, duplicates, failed writes, snapshots/Refresh and expired proposals.
- Models: available/unavailable, unsupported language/device, offline, cancelled,
  ambiguous/unsupported/invented requests; no model-supplied values or controls.
- Calendar: selected Apple-synced calendars, read-only/revoked,
  recurrence occurrence scope, DST/timezones, stale versions, conflicts, ambiguous
  transport failure, outcome/reversal. Use dedicated test events; no attendee notices.
- Storage: verified legacy import, version-1 conversation migration, corrupt/future
  files, retained originals, erase interruption/failure/relaunch, no re-import after
  erase, no stale asynchronous reads restoring snapshots or credentials.
- UI: iPhone/iPad light/dark, largest text, VoiceOver, Reduce Motion, keyboard,
  orientation/multitasking, touches through decoration, Stop/failure/background.
- Export actual CSVs; run the full 30-second reaction test on hardware; confirm results
  and thresholds. Measure <100 ms local control feedback and cold/warm model costs.

## Account preparation

The user enrolls with Apple and completes agreements/payment/tax/banking. Then set
the real Developer team for bundle `com.nmapaye.aurora`, validate HealthKit capability,
archive for generic iOS hardware, validate in Organizer, and upload internally.

Direct Google is outside this beta. Do not configure it in beta artifacts.
For a future Google-enabled release, register an iOS OAuth client for this bundle, enable Calendar API, use
the reversed client callback scheme, and configure AuroraGoogleClientID and
AuroraGoogleCallbackScheme in Info.plist plus that scheme in CFBundleURLTypes.
These are public OAuth identifiers, not API keys or client secrets. Keep a separate
test project/accounts. Verify exact scopes, consent branding, domain ownership,
policy links, and public production eligibility before release. Sign-in testing
does not authorize changing personal events; test only explicitly approved fixtures.

## Publication evidence

Final tag/commit, test logs and xcresults, signed archive validation/privacy report,
device checklist, Apple-only scope verification, methodology/claims review, real support
contact and working URLs, actual screenshots, age rating, export compliance, accurate
privacy/accessibility answers, price/storefronts and reviewer instructions.
No blocking data-loss, unauthorized-write, crash or accessibility defects may remain.

## Free download and Advanced Insights cutover (HOLD)

The upfront paid-download description above records the previous plan, not
approval to change live pricing. The planned replacement is a free download
plus a one-time Advanced Insights unlock. Logging, basic caffeine curve,
weekly caffeine/reaction trends, raw records and export stay free. Longer
trends, sleep trends, Sleep Impact and advanced energy/cutoff forecasts are
the unlock. No records are removed or rewritten.

- Configure `AURORA_INSIGHTS_PRODUCT_ID` only with the exact existing/App
  Store Connect non-consumable identifier. Never substitute a made-up
  production SKU. The app uses StoreKit's localized display price; the
  planned US storefront price is $9.99, not a fallback in the app.
- Verify whether real paid downloads occurred before cutover. If they did,
  set `AURORA_FIRST_FREE_BUILD` to the first free iOS build with a verified
  chronological transition; earlier verified AppTransaction builds retain
  access. If there were provably no paid downloads, only then set
  `AURORA_VERIFIED_NO_PRIOR_PAID_DOWNLOADS=YES` instead. Keep both unset
  until evidence exists. Unconfigured, unknown or unverified historical
  status preserves access and does not present an offer.
- On the exact signed candidate independently verify core use and data
  export with StoreKit unavailable; a configured product's localized
  prices in US and non-US storefronts, missing product, cancel, pending
  and completion, verified purchase, restore after reinstall, refund,
  and a verified previous paid-download customer (if applicable). Never
  count this code or local policy tests as proof of a live purchase path.
