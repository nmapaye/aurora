# Aurora TestFlight metadata (public beta)

Copy-ready text for App Store Connect → TestFlight. The App Store Connect
record is "Aurora: Energy & Daily Rhythm" (bundle `com.nmapaye.aurora`).
A public link needs an external testing group, and the first build added to
that group goes through Beta App Review. Each block below is under its App
Store Connect limit.

## Test Information (TestFlight → Test Information)

**Beta App Description** (limit 4,000 characters)

See how much caffeine you'll take to bed. Log a drink in a tap, and Aurora charts it through the day, flags your last call, and keeps every record on your iPhone or iPad. You can also log sleep, ask how much caffeine is in a drink, see an estimate of your alertness, take a 30-second reaction test, and review the day's commitments from the calendars you choose. Aurora's estimates and AI run on the device. Aurora gives wellness estimates; for medical advice, see your doctor.

**Feedback Email**: a monitored address the owner chooses. The address already
published on the Aurora Terms page is `nmapaye@outlook.com`.

**Marketing URL** (optional): https://aurora.nmapaye.com

**Privacy Policy URL**: https://aurora.nmapaye.com/privacy.html

## Beta App Review Information (TestFlight → Test Information)

- Contact: the owner's name, phone and email, entered in App Store Connect only, never in this repository.
- Sign-in required: **No**. Aurora has no account.
- Review notes (limit 4,000 characters):

Aurora works account-free and runs entirely on the device. All records, conversation and estimates stay on the device and are excluded from device backups.

Permissions are optional and asked only when a feature needs them:
- Apple Health (three separate choices under the settings button at the top → Connections → Apple Health): read Sleep Analysis, read dietary caffeine, and add caffeine saved in Aurora. Imported samples stay read-only; Aurora changes or removes only caffeine samples it wrote. Denying Health leaves manual logging available.
- Calendars (EventKit full access): Aurora reads only calendars the person selects and changes an event when the person approves a fresh preview, and leaves attendee notifications to the person.
- Camera: only for Log from Photo. The photo is read on the device with Apple's Vision framework, stays on the device, and is discarded after Save or Cancel. The photo identifies the drink, and the caffeine amount comes from Aurora's bundled database (manufacturer labels and USDA FoodData Central). Choosing an existing photo uses the system photo picker, which needs no permission.
- Microphone and speech recognition: only while dictating a request, with on-device recognition.
- Notifications: optional reminders the person turns on.

To test HealthKit: in the Health app add a Sleep sample and a Caffeine sample. In Aurora tap the settings button at the top, open Connections → Apple Health and turn on the three choices. The imported samples appear as read-only records. Log a drink in Aurora (the Log caffeine tile, then Save), then check Health → Nutrition → Caffeine for Aurora's sample.

To try Aurora with manual logging: tap the Log caffeine tile above the message field, or type "how much caffeine is in a latte" or "I had a cold brew at 9". The records button at the top (clock icon) → Sleep → Load Sample Data fills the app with labeled synthetic records.

Intelligence is local. On devices with Apple Intelligence (iOS 26 or later) Aurora uses Apple's on-device Foundation Models only to understand typed requests; every number comes from Aurora's own code. Quick actions work offline and on every supported device.

Aurora is a wellness tool for adults, not a medical device. It doesn't diagnose, treat or prevent any condition. Terms: https://aurora.nmapaye.com/terms.html

Encryption: the app uses only encryption built into iOS (ITSAppUsesNonExemptEncryption = NO).

## What to Test (per build, limit 4,000 characters)

Thanks for testing Aurora. Please try:
- Logging: tap Log caffeine, pick a drink, Save, then Undo; type a drink in the conversation and confirm it; edit and delete an entry under the records button → Caffeine.
- Caffeine questions: ask "how much caffeine is in a Red Bull" or just "latte caffeine". Answers should appear at once.
- Log from Photo: tap the camera button by the message field, photograph a drink or pick a photo, then check the drink and amount before you save.
- Sleep: tap Log sleep, or turn on Apple Health sleep reading under the settings button at the top → Connections.
- Estimates: "How is my energy?", "Show my energy curve", the Sleep Impact sheet on a drink card, and the half-life suggestion under Records, exports and privacy once you have a few days of records.
- Reminders: set a caffeine cutoff and a wake reminder; Aurora should keep its own notifications within the daily number you allow.
- Calendar: select a calendar and review the day. Only approve a change you really want made.
- Reaction test: tap Reaction test and run the full 30 seconds.
- Accessibility: largest text size, VoiceOver, Reduce Motion, light and dark mode, on iPhone and iPad.
- Erase: records button → Records, exports and privacy → Erase All Local Data, then relaunch.

Send feedback with a screenshot from TestFlight. Please share only details you're happy for the developer to see, and keep health and calendar details private.

## Public testing group setup

1. TestFlight → External Testing → add a group named **Public Beta**.
2. Add the uploaded build to the group, fill **What to Test**, and submit it for Beta App Review.
3. After approval, open the group and turn on **Public Link**. Set a tester limit (for example 1,000; the maximum is 10,000).
4. Later builds of the same version usually reach testers without another full review.

## Encryption and privacy answers

- Export compliance: answered by `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO` (see export-compliance.md), so App Store Connect shouldn't ask per build.
- App Privacy label: Data Not Collected. The privacy manifest (`Aurora/PrivacyInfo.xcprivacy`) declares UserDefaults (CA92.1) and system boot time (35F9.1, 8FFB.1, for reaction-test timing); `scripts/verify-privacy-manifest.py` checks it.
- App Store icon: must have no alpha channel (ITMS-90717). `.github/scripts/verify_app_icon.py` checks it in Release safety, and `scripts/make-icons.mjs` writes it without one.
- If App Store Connect asks for an age rating before external testing, answer the questionnaire to match the Terms and current beta: Aurora is written for adults and the current beta has no user-generated content, web browsing, or live purchases (revisit before submitting a build with the planned optional one-time advanced unlock).

## Price

The TestFlight beta is free and separate from App Store commercialization; the
current beta has no live in-app purchases. The planned App Store model is a
free download with a free core plus an optional one-time advanced unlock
(US$9.99 in the US storefront; localized via StoreKit `displayPrice` in native
UI, including Settings, with no fixed US fallback once implemented and
verified).
