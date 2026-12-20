# Aurora App Store metadata draft

This unpublished draft describes the approved Apple-synced-calendar beta candidate.
Revisit paid App Store scope before submission, and submit only after its release
checklist passes.

## Name and subtitle

Aurora — Energy and daily rhythm

## Description

A little clarity for your day. Aurora helps you explore recorded sleep, caffeine, commitments, and reaction speed through interactive native cards on iPhone and iPad.

- Review and save caffeine or manual sleep entries, with editable times and Undo.
- Optionally read sleep and caffeine from Apple Health, and add caffeine you save in Aurora. Each is a separate choice.
- Explore recorded trends, with gaps shown as gaps and every number traced to your records.
- Take a 30-second reaction test and compare it with your own recent results once you have three tests.
- Review selected calendars synced with Apple Calendar. Each change shows a specific preview and waits for your approval. Google calendars come through Apple Calendar sync in this beta.
- Export records through the native share sheet.
- Opt into a morning briefing and reminders at times you set, including times after you wake.
- Optionally follow up on yesterday’s drinks, so logging one takes a tap.

Your health records and calculations stay on your device. Supported devices can classify requests using local intelligence, and explicit quick actions work on every supported device. Calendars synced with Apple Calendar can be included.

Alertness values are estimates from your own records. Aurora is a wellness app, not a medical device. Informational only. Doesn’t diagnose, treat, cure or prevent any condition. Check with a doctor before medical decisions.

## Commercial defaults

Planned App Store model: free download with a free core plus an optional one-time advanced unlock (US$9.99 in the US storefront; localized via StoreKit `displayPrice` in native UI, including Settings, with no fixed US fallback once implemented). Free TestFlight beta is separate and currently has no live in-app purchases; the planned unlock is not yet deployed or verified for submission. Initial English storefronts: United States, Canada, United Kingdom, Australia, and New Zealand, subject to regional review.

App Privacy: Data Not Collected. Health, caffeine, sleep, and reaction data stay on the device and are never sent to the developer or third parties; `Aurora/PrivacyInfo.xcprivacy` declares no collected data types and no tracking. Calendar access uses EventKit; iOS may sync calendars through the account provider configured by the person. This beta does not authenticate directly with Google or call its Calendar API, and Aurora runs no server. CSV export happens only through the user-initiated share sheet.

## Keywords

caffeine,sleep,energy,coffee,calendar,reaction,alertness,wellness

## URLs and support

Privacy: https://aurora.nmapaye.com/privacy.html
Support: https://aurora.nmapaye.com/support.html
Verify deployed pages and configure a real private support contact before submission. These drafts have not been published.

The canonical pages returned HTTPS 200 on October 28. The served privacy page
still described direct Google Calendar access, and the support page still asked
for Health read decisions Aurora cannot observe. Repository corrections require
an approved website publication and a post-publication content check before beta;
URL reachability alone does not satisfy that gate. No publication is implied by
these metadata changes.

## Reviewer notes

Complete manual setup to use Aurora without Health or Calendar access. HealthKit has three separate opt-ins (read sleep, read caffeine, write caffeine saved in Aurora); imported records are read-only, and Aurora edits or deletes only its own caffeine samples. Missing sleep remains missing. App Privacy answer: Data Not Collected. Aurora reads sleep and caffeine from HealthKit and writes dietary caffeine samples, but that Health data is processed and stored only on the device and is never transmitted to the developer or any third party; there is no tracking. Aurora's own records store (Application Support/Aurora) is excluded from device backups and is not opened until that exclusion is confirmed. Health data appears in the app on the Sleep screen (imported nights, marked read-only), in the caffeine Log (imported Health caffeine entries are read-only; Aurora's own entries show their Apple Health write status), on the Apple Health connection screen, and as inputs to the on-device energy estimates in Summary, Insights, and Assistant cards. Calendar access uses EventKit; iOS may sync calendars through the account provider configured by the person. Direct Google OAuth and Google Calendar API calls are disabled in this beta, and Aurora runs no server. CSV export happens only through the user-initiated share sheet. The optional "Update in the background" choice uses HealthKit background delivery (entitlement declared; provisioning profile must include it). Explicit quick actions work without a local model. Verify Apple Calendar consent and the absence of direct Google configuration in the beta archive. Account access must never be supplied in repository files.

Debug Design Gallery is excluded from Release. No Mac app or cross-device health/conversation sync is included. Notifications use permitted foreground/background opportunities, not continuous reasoning.

## Remaining metadata gates

Verify signed build, age rating, privacy answers, encryption/export compliance, accessibility, real screenshots, support contact, and final storefront pricing. Do not claim measured speed, battery savings, or medical outcomes without evidence.
