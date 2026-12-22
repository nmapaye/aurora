import Foundation

/// One logged caffeine entry. `source` is the drink label ("Drip",
/// "Espresso"), not where the record came from; that comes from the id.
/// Health-imported entries also keep the sample's provenance. It is absent
/// from every other entry, so their stored JSON keeps its original keys.
public struct Dose: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var timestamp: Millis
    public var mg: Double
    public var source: String?
    public var note: String?
    public var health: HealthSampleProvenance?

    public init(
        id: String,
        timestamp: Millis,
        mg: Double,
        source: String? = nil,
        note: String? = nil,
        health: HealthSampleProvenance? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.mg = mg
        self.source = source
        self.note = note
        self.health = health
    }
}

public enum SleepType: String, Codable, Sendable {
    case sleep
    case nap
}

public struct SleepSession: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var start: Millis
    public var end: Millis
    public var type: SleepType
    public var note: String?
    /// Health sleep read with its sample identity keeps the provenance Health
    /// reported. Absent everywhere else, so stored sessions keep their keys.
    public var health: HealthSampleProvenance?

    public init(id: String, start: Millis, end: Millis, type: SleepType = .sleep, note: String? = nil, health: HealthSampleProvenance? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.type = type
        self.note = note
        self.health = health
    }
}

/// The start and end of any sleep interval, for the algorithms that ignore
/// ids and types.
public struct Interval: Equatable, Sendable {
    public var start: Millis
    public var end: Millis

    public init(start: Millis, end: Millis) {
        self.start = start
        self.end = end
    }
}

public enum AppearanceMode: String, Codable, Sendable, CaseIterable {
    case system
    case light
    case dark
}

public enum OnboardingSource: String, Codable, Sendable {
    case healthkit
    case manual
}

/// `granted` means the permission request completed. HealthKit never says
/// whether read access was actually allowed.
public enum HealthPermissionStatus: String, Codable, Sendable {
    case idle
    case granted
    case denied
    case unsupported
}

public enum HealthImportStatus: String, Codable, Sendable {
    case idle
    case importing
    case succeeded
    case failed
    /// Some of Health's changes were read; the rest follow at the next
    /// refresh. Never shown as current or as "no sleep found".
    case partial
}

/// The person's preferences.
///
/// **Compatibility keys.** Builds before October 2026 require `cutoffHour`
/// and `dailyLimitMg` (and `halfLife`, `targetSleep`, `notifyCutoff`) and
/// set the whole file aside as corrupt without them. So every file still
/// carries them as *legacy placeholders* that only older builds read:
/// `cutoffHour` is the chosen hour or 16, and `dailyLimitMg` is always 400.
/// The real value lives under a `chosen…` key (`chosenCutoffHour`), and
/// `legacyPlaceholders` lists the legacy keys that are only placeholders in
/// this file. When a key is listed, decoding reads only its `chosen…` key;
/// when it isn't (a file from an older build, or one re-saved by an older
/// build after a downgrade, which drops unknown keys), the stored legacy
/// value is the person's. `dailyLimitMg` is never read back.
/// `notifyCutoff` is written true only while a cutoff is chosen, so a
/// downgraded build never starts a 4 PM reminder nobody set.
public struct Prefs: Equatable, Sendable {
    /// Caffeine half-life in hours.
    public var halfLife: Double
    /// Nightly sleep target in hours.
    public var targetSleep: Double
    public var tz: String?
    /// The person's own cutoff time, in hours after midnight. Nil until they
    /// set one: Aurora never picks it. Files from earlier builds keep the
    /// value they stored, because nothing records whether the person chose
    /// it or left the old 4 PM default. The one exception is an import from
    /// the React Native build that never stored a cutoff (`LegacyState`).
    public var cutoffHour: Double?
    /// The daily cutoff reminder. Only turned on once a cutoff time is set.
    public var notifyCutoff: Bool
    /// What Aurora calls the person in greetings. Optional, stays on device,
    /// and isn't written while unset.
    public var displayName: String?
    /// `CaffeinePreset` ids chosen as favorites. Optional and isn't written
    /// while unset.
    public var favoriteDrinkIDs: [String]?
    /// Caffeine reminders the person set relative to waking. Nil until set
    /// up, and in files from older builds.
    public var wakeReminders: WakeReminderSettings?
    /// Next-day follow-ups on yesterday's drinks. Nil (off) until turned on,
    /// and in files from older builds.
    public var repeatDrinks: RepeatDrinkSettings?
    /// Anchor circadian curve to recorded sleep midpoint (off by default).
    public var personalCircadianPhase: Bool?
    /// Apply ~35–42 min oral caffeine onset ramp (off by default).
    public var gradualCaffeineOnset: Bool?
    /// Planned bedtime chosen by the person, in minutes after midnight
    /// (0...1439). Nil until explicitly set; never silently populated.
    public var plannedBedtimeMinute: Int?
    /// Personal serving shortcuts, pinned ordering, and hidden shortcut/recent
    /// preferences. Optional and isn't written while unset.
    public var servingWorkflow: ServingWorkflowSettings?

    public static let defaultHalfLife: Double = 5
    public static let defaultTargetSleep: Double = 8

    /// No cutoff time. Builds before October 2026 started at 16:00 and
    /// stored it in every file; those stored values are kept as they are.
    public static let defaults = Prefs(
        halfLife: defaultHalfLife,
        targetSleep: defaultTargetSleep,
        tz: nil,
        cutoffHour: nil,
        notifyCutoff: false
    )

    /// True when the daily cutoff reminder can actually be scheduled.
    public var cutoffReminderOn: Bool { notifyCutoff && cutoffHour?.isFinite == true }
    public var usesPersonalCircadianPhase: Bool { personalCircadianPhase ?? false }
    public var usesGradualCaffeineOnset: Bool { gradualCaffeineOnset ?? false }
    public var validPlannedBedtimeMinute: Int? {
        plannedBedtimeMinute.flatMap { (0..<1440).contains($0) ? $0 : nil }
    }

    public init(
        halfLife: Double,
        targetSleep: Double,
        tz: String? = nil,
        cutoffHour: Double? = nil,
        notifyCutoff: Bool,
        displayName: String? = nil,
        favoriteDrinkIDs: [String]? = nil,
        wakeReminders: WakeReminderSettings? = nil,
        repeatDrinks: RepeatDrinkSettings? = nil,
        personalCircadianPhase: Bool? = nil,
        gradualCaffeineOnset: Bool? = nil,
        plannedBedtimeMinute: Int? = nil,
        servingWorkflow: ServingWorkflowSettings? = nil
    ) {
        self.halfLife = halfLife
        self.targetSleep = targetSleep
        self.tz = tz
        self.cutoffHour = cutoffHour
        self.notifyCutoff = notifyCutoff
        self.displayName = displayName
        self.favoriteDrinkIDs = favoriteDrinkIDs
        self.wakeReminders = wakeReminders
        self.repeatDrinks = repeatDrinks
        self.personalCircadianPhase = personalCircadianPhase
        self.gradualCaffeineOnset = gradualCaffeineOnset
        self.plannedBedtimeMinute = plannedBedtimeMinute
        self.servingWorkflow = servingWorkflow
    }
}

extension Prefs: Codable {
    /// Values written only for older builds, never read as the person's.
    public enum LegacyPlaceholder {
        public static let cutoffHour: Double = 16
        public static let dailyLimitMg: Double = 400
    }

    /// The legacy keys this build writes as placeholders. Another field that
    /// moves to a `chosen…` key adds its legacy key here.
    public static let placeholderKeys = [CodingKeys.cutoffHour.rawValue, CodingKeys.dailyLimitMg.rawValue]

    enum CodingKeys: String, CodingKey {
        case halfLife, targetSleep, tz, notifyCutoff, displayName, favoriteDrinkIDs, wakeReminders, repeatDrinks
        case personalCircadianPhase, gradualCaffeineOnset, plannedBedtimeMinute, servingWorkflow
        /// Legacy keys older builds require.
        case cutoffHour, dailyLimitMg
        /// The real values, which older builds ignore.
        case chosenCutoffHour
        /// Which legacy keys in this file are only placeholders.
        case legacyPlaceholders
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        halfLife = try container.decode(Double.self, forKey: .halfLife)
        targetSleep = try container.decode(Double.self, forKey: .targetSleep)
        tz = try container.decodeIfPresent(String.self, forKey: .tz)
        let placeholders = Set(try container.decodeIfPresent([String].self, forKey: .legacyPlaceholders) ?? [])
        if placeholders.contains(CodingKeys.cutoffHour.rawValue) {
            cutoffHour = try container.decodeIfPresent(Double.self, forKey: .chosenCutoffHour)
        } else {
            // From an older build, or re-saved by one: its value is kept,
            // 16 included, since an older build can't say it was a
            // placeholder.
            cutoffHour = try container.decodeIfPresent(Double.self, forKey: .cutoffHour)
        }
        // `dailyLimitMg` is never read.
        notifyCutoff = (try container.decodeIfPresent(Bool.self, forKey: .notifyCutoff) ?? false) && cutoffHour != nil
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        favoriteDrinkIDs = try container.decodeIfPresent([String].self, forKey: .favoriteDrinkIDs)
        wakeReminders = try container.decodeIfPresent(WakeReminderSettings.self, forKey: .wakeReminders)
        repeatDrinks = try container.decodeIfPresent(RepeatDrinkSettings.self, forKey: .repeatDrinks)
        personalCircadianPhase = try container.decodeIfPresent(Bool.self, forKey: .personalCircadianPhase)
        gradualCaffeineOnset = try container.decodeIfPresent(Bool.self, forKey: .gradualCaffeineOnset)
        plannedBedtimeMinute = try container.decodeIfPresent(Int.self, forKey: .plannedBedtimeMinute)
        servingWorkflow = try container.decodeIfPresent(ServingWorkflowSettings.self, forKey: .servingWorkflow)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(halfLife, forKey: .halfLife)
        try container.encode(targetSleep, forKey: .targetSleep)
        try container.encodeIfPresent(tz, forKey: .tz)
        // Placeholders for older builds. Off unless a cutoff is chosen, so a
        // downgraded build never schedules a reminder nobody set.
        try container.encode(cutoffHour ?? LegacyPlaceholder.cutoffHour, forKey: .cutoffHour)
        try container.encode(LegacyPlaceholder.dailyLimitMg, forKey: .dailyLimitMg)
        try container.encode(cutoffReminderOn, forKey: .notifyCutoff)
        try container.encodeIfPresent(cutoffHour, forKey: .chosenCutoffHour)
        try container.encode(Self.placeholderKeys, forKey: .legacyPlaceholders)
        try container.encodeIfPresent(displayName, forKey: .displayName)
        try container.encodeIfPresent(favoriteDrinkIDs, forKey: .favoriteDrinkIDs)
        try container.encodeIfPresent(wakeReminders, forKey: .wakeReminders)
        try container.encodeIfPresent(repeatDrinks, forKey: .repeatDrinks)
        try container.encodeIfPresent(personalCircadianPhase, forKey: .personalCircadianPhase)
        try container.encodeIfPresent(gradualCaffeineOnset, forKey: .gradualCaffeineOnset)
        try container.encodeIfPresent(plannedBedtimeMinute, forKey: .plannedBedtimeMinute)
        try container.encodeIfPresent(servingWorkflow?.normalized(), forKey: .servingWorkflow)
    }
}

public struct Onboarding: Codable, Equatable, Sendable {
    public var completed: Bool
    public var source: OnboardingSource
    public var permissionStatus: HealthPermissionStatus
    public var completedAt: Millis?
    public var appWalkthroughCompleted: Bool
    /// 0 through 9.
    public var appWalkthroughStep: Int
    /// The next unanswered first-run setup question (`SetupStep` raw value),
    /// so a relaunch resumes there. Nil before setup starts and in files
    /// from older builds; not written while nil.
    public var setupStep: Int?
    /// What the person actually did at each setup question they were asked,
    /// keyed by `SetupStep` raw value: `SetupOutcome` raw values. Questions
    /// passed over by "Skip to the end" have no entry. Plain strings so a
    /// value from another build is ignored instead of failing the decode.
    /// Nil in older files; not written while nil.
    public var setupOutcomes: [String: String]?
    /// The `LegalCopy.version` acknowledged at first launch. Nil before then
    /// and in files from older builds; not written while nil.
    public var termsAcceptedVersion: Int?

    public static let defaults = Onboarding(
        completed: false,
        source: .healthkit,
        permissionStatus: .idle,
        completedAt: nil,
        appWalkthroughCompleted: false,
        appWalkthroughStep: 0
    )

    public init(
        completed: Bool,
        source: OnboardingSource,
        permissionStatus: HealthPermissionStatus,
        completedAt: Millis? = nil,
        appWalkthroughCompleted: Bool,
        appWalkthroughStep: Int,
        setupStep: Int? = nil,
        setupOutcomes: [String: String]? = nil,
        termsAcceptedVersion: Int? = nil
    ) {
        self.completed = completed
        self.source = source
        self.permissionStatus = permissionStatus
        self.completedAt = completedAt
        self.appWalkthroughCompleted = appWalkthroughCompleted
        self.appWalkthroughStep = appWalkthroughStep
        self.setupStep = setupStep
        self.setupOutcomes = setupOutcomes
        self.termsAcceptedVersion = termsAcceptedVersion
    }
}

public struct HealthSync: Codable, Equatable, Sendable {
    public var lastSyncedAt: Millis?
    public var lastMessage: String?
    public var importedCount: Int
    public var importStatus: HealthImportStatus

    public static let defaults = HealthSync(lastSyncedAt: nil, lastMessage: nil, importedCount: 0, importStatus: .idle)

    public init(lastSyncedAt: Millis? = nil, lastMessage: String? = nil, importedCount: Int, importStatus: HealthImportStatus) {
        self.lastSyncedAt = lastSyncedAt
        self.lastMessage = lastMessage
        self.importedCount = importedCount
        self.importStatus = importStatus
    }

    /// No import is running when Aurora loads. An "importing" status saved
    /// by an import that was cut off (the app suspended or killed mid-read)
    /// would otherwise block every later refresh, so it settles to idle.
    public func settledAfterLaunch() -> HealthSync {
        guard importStatus == .importing else { return self }
        var settled = self
        settled.importStatus = .idle
        return settled
    }
}

/// Ids carry the record's origin; it is never stored as a separate field.
public enum RecordID {
    public static let samplePrefix = "demo:"
    public static let healthSleepPrefix = "healthkit:sleep:"
    public static let manualSleepPrefix = "manual:sleep:"
    public static let healthCaffeinePrefix = "healthkit:caffeine:"
    public static let energyCheckInPrefix = "checkin:"

    public static func isSample(_ id: String) -> Bool {
        id.hasPrefix(samplePrefix)
    }

    public static func isHealthSleep(_ id: String) -> Bool {
        id.hasPrefix(healthSleepPrefix)
    }

    /// `healthkit:sleep:sample:<sample uuid>`: Health sleep read with its
    /// sample identity. Two samples with the same interval stay two records.
    public static let healthSleepSamplePrefix = "healthkit:sleep:sample:"

    public static func healthSleepID(sampleUUID: String) -> String {
        "\(healthSleepSamplePrefix)\(sampleUUID.lowercased())"
    }

    public static func isHealthSleepSample(_ id: String) -> Bool {
        id.hasPrefix(healthSleepSamplePrefix)
    }

    /// Health sleep from before sample identity: `healthkit:sleep:<start>:<end>`.
    public static func isLegacyHealthSleep(_ id: String) -> Bool {
        isHealthSleep(id) && !isHealthSleepSample(id)
    }

    /// Health caffeine is read-only here; Health owns the record.
    public static func isHealthCaffeine(_ id: String) -> Bool {
        id.hasPrefix(healthCaffeinePrefix)
    }

    /// `healthkit:caffeine:<sample uuid>`. The Health sample UUID is the only
    /// identity: two samples with the same time and amount stay two entries.
    public static func healthCaffeineID(sampleUUID: String) -> String {
        "\(healthCaffeinePrefix)\(sampleUUID.lowercased())"
    }

    /// Energy check-in ids: `checkin:<ms>:<entropy>`.
    public static func newEnergyCheckInID(now: Millis, entropy: String = RecordID.entropy()) -> String {
        "\(energyCheckInPrefix)\(Int64(now)):\(entropy)"
    }

    public static func isManualSleep(_ id: String) -> Bool {
        id.hasPrefix(manualSleepPrefix)
    }

    /// Base-36 digits, as `Number.prototype.toString(36)` writes them.
    public static func base36(_ value: Int64) -> String {
        String(value, radix: 36)
    }

    /// Random lowercase base-36 characters, standing in for
    /// `Math.random().toString(36).slice(2)`.
    public static func entropy(length: Int = 11) -> String {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        return String((0..<length).map { _ in alphabet.randomElement()! })
    }

    /// Dose ids: `<base36 ms>-<entropy>`.
    public static func newDoseID(now: Millis, entropy: String = RecordID.entropy()) -> String {
        "\(base36(Int64(now)))-\(entropy)"
    }

    /// Manual sleep ids: `manual:sleep:<ms>:<entropy>`.
    public static func newManualSleepID(now: Millis, entropy: String = RecordID.entropy()) -> String {
        "\(manualSleepPrefix)\(Int64(now)):\(entropy)"
    }

    /// Reaction Test ids: `vig-<base36 ms>-<6 chars>`.
    public static func newVigilanceID(now: Millis, entropy: String = RecordID.entropy(length: 6)) -> String {
        "vig-\(base36(Int64(now)))-\(entropy)"
    }
}
