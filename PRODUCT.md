# Aurora product truth

Native SwiftUI iPhone/iPad assistant for energy and daily rhythm. Helps people
record sleep/caffeine, review deterministic estimates and measured reaction tests,
and review selected commitments. It does not diagnose fatigue, make medical or
health claims, or act as an unrestricted general assistant.

Conversation contains finite native cards. Logging is low-friction and reversible,
and each new drink has its own Undo. Send a single recognized drink such as
“1 coffee” to log it immediately. A receipt states the amount and assumed
serving, with controls to edit the drink or time. If Aurora needs the variety,
size or time, it asks before writing. Unnamed manual amounts and entries of
400 mg or more get a typo check. This is a transcription check only.

Log tab Quick Add saves directly. Drink chips inside an editor fill its fields.
Photo and model proposals, repeat prompts, follow-up questions and shortcuts
still require Save. A manual sleep entry distinguishes a nap from overnight
sleep and checks dates before saving a span over 16 hours. A reaction test
needs a valid tap to earn a score and count toward the baseline.
Calendar changes require fresh explicit
approval. Historical cards are snapshots with Refresh. A day with no record is
"No record", never 0. Sample Data is labeled and read-only. Health records are
read-only, apart from Aurora's own caffeine samples.

Aurora gives direct, practical guidance (owner decision, Nov 20, 2026): when
to have or stop a drink, how much caffeine is still in you at bed, a suggested
bedtime, and how a drink will likely affect sleep. Estimates are labeled as
estimates and explained. Two things stay out: promising that a caffeine amount
is "safe", and medical diagnosis or treatment claims. Aurora may propose a setting value with its reason;
the person confirms it with one tap, never silently applied. Insights may show
before full thresholds as an "early read" labeled with the data used (e.g. "early
read, 5 nights"); full-confidence thresholds are unchanged.

Inference is local. On-device generated text is allowed, but every number in it
comes from deterministic app code; models never invent values. Quick actions work
offline without Apple Intelligence. Foundation Models requires runtime
availability; Mac Ollama is simulator-only development tooling. No cloud
inference, AI keys, analytics, or autonomous calendar edits. Health data stays on
device apart from the person's own iCloud sync. The person sets the daily cap on
notifications Aurora starts itself (default 1).

Sync (pending verification): cross-device sync through the person's own private
iCloud (CloudKit private database) is allowed in principle. Before shipping,
confirm the App Privacy label stays Data Not Collected. Not yet settled.

Launch (planned): free App Store download with a free core plus an optional
one-time advanced unlock (US$9.99 in the US storefront; localized via StoreKit
`displayPrice` in native UI, including Settings, once implemented and verified,
with no fixed US fallback). The free TestFlight beta is separate from the planned unlock;
verify the selected beta build before stating whether purchases are available. Current
TestFlight beta uses Apple-synced calendars only; direct Google OAuth is
deferred. Revisit App Store calendar scope before submission. App Privacy label: Data Not Collected (Health data never
leaves the device; Google Calendar, when connected, exchanges data directly between
the device and the user's own Google account, so nothing is sent to or stored by the
developer, and Aurora runs no server; CSV export happens only through the
user-initiated share sheet). English initial storefronts: US, Canada, UK, Australia,
New Zealand after regional checks.
Target iOS 17+ with explicit native controls when local AI is unavailable.

Apple Developer enrollment is active: agreements are active, the App ID is
registered, and the App Store Connect record "Aurora: Energy & Daily Rhythm"
exists. Distribution signing, real-device acceptance, performance and battery
evidence, privacy/store metadata, TestFlight, and App Review are gates, not
completed facts.

Design authority: `design.md`. Execution rules: `agents.md`. Work on isolated
branches with verification evidence; nothing merges to main without the owner's
explicit approval, and main is never force-pushed. Preserve other checkouts and
local data.
