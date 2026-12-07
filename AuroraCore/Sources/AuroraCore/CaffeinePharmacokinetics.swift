import Foundation

/// Typed, versioned pharmacokinetic specification, provenance, and primary
/// literature citations for Aurora's modeled caffeine estimates.
///
/// Aurora models caffeine in milligrams (never plasma concentration, since
/// distribution volume depends on body weight and composition), uses the
/// user's own half-life setting without silent recalibration, and keeps
/// optional faster/slower curves strictly illustrative rather than individual
/// confidence bounds.
public struct CaffeineModelDetails: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let instantModelVersion = "caffeine-pk-instant-1"
    public static let gradualOnsetModelVersion = "caffeine-pk-onset-ramp-1"

    public static let estimateNotice =
        "Modeled estimate in mg, not a measured blood level or sleep prediction."
    public static let illustrativeSensitivityNotice =
        "Illustrative faster and slower clearance reference — not a personal confidence range."

    public struct Citation: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var shortLabel: String
        public var fullCitation: String
        public var url: String?

        public init(id: String, shortLabel: String, fullCitation: String, url: String? = nil) {
            self.id = id
            self.shortLabel = shortLabel
            self.fullCitation = fullCitation
            self.url = url
        }

        public static let blanchard1983 = Citation(
            id: "blanchard-sawers-1983",
            shortLabel: "Blanchard & Sawers 1983",
            fullCitation: CaffeineAtTime.halfLifeRangeCitation,
            url: "https://doi.org/10.1007/BF00613933"
        )

        public static let liguori1997 = Citation(
            id: "liguori-1997",
            shortLabel: "Liguori et al. 1997",
            fullCitation: "Liguori A, Hughes JR, Grass JA. Absorption and subjective effects of caffeine from coffee, cola and capsules. Pharmacol Biochem Behav 1997;58:721–726. doi:10.1016/S0091-3057(97)00003-8.",
            url: "https://doi.org/10.1016/S0091-3057(97)00003-8"
        )

        public static let grzegorzewski2022 = Citation(
            id: "grzegorzewski-2022",
            shortLabel: "Grzegorzewski et al. 2022",
            fullCitation: "Grzegorzewski J, Bartsch F, Köller A, König M. Pharmacokinetics of caffeine: a systematic analysis of reported data for application in metabolic phenotyping and liver function testing. Front Pharmacol 2022;12:752826. doi:10.3389/fphar.2021.752826.",
            url: "https://www.frontiersin.org/journals/pharmacology/articles/10.3389/fphar.2021.752826/full"
        )
    }

    public struct Assumption: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var summary: String
        public var limit: String
        public var citations: [Citation]

        public init(id: String, title: String, summary: String, limit: String, citations: [Citation]) {
            self.id = id
            self.title = title
            self.summary = summary
            self.limit = limit
            self.citations = citations
        }
    }

    /// Illustrative faster/slower half-life reference values derived solely from
    /// the current half-life setting within the typical healthy adult range.
    /// Never an individual confidence interval or clinical threshold.
    public struct SensitivityReference: Codable, Equatable, Sendable {
        public var fasterHalfLifeHours: Double
        public var slowerHalfLifeHours: Double
        public var note: String

        public init(fasterHalfLifeHours: Double, slowerHalfLifeHours: Double, note: String = CaffeineModelDetails.illustrativeSensitivityNotice) {
            self.fasterHalfLifeHours = fasterHalfLifeHours
            self.slowerHalfLifeHours = slowerHalfLifeHours
            self.note = note
        }

        public static func forHalfLife(_ halfLifeHours: Double) -> SensitivityReference? {
            guard halfLifeHours.isFinite, halfLifeHours > 0 else { return nil }
            let faster = max(1.5, min(halfLifeHours - 0.5, (halfLifeHours * 0.7 * 2.0).rounded() / 2.0))
            let slower = min(16.0, max(halfLifeHours + 0.5, (halfLifeHours * 1.4 * 2.0).rounded() / 2.0))
            guard faster < halfLifeHours, halfLifeHours < slower else { return nil }
            return SensitivityReference(fasterHalfLifeHours: faster, slowerHalfLifeHours: slower)
        }
    }

    public struct InputProvenance: Codable, Equatable, Sendable {
        public var manualDoseCount: Int
        public var healthDoseCount: Int
        public var sampleDoseCount: Int
        public var excludedFutureDoseCount: Int
        public var halfLifeSource: String
        public var absorptionMode: String
        public var bedtimeSource: String

        public var totalKnownDoseCount: Int {
            manualDoseCount + healthDoseCount + sampleDoseCount
        }
    }

    public var schemaVersion: Int
    public var modelVersion: String
    public var halfLifeHours: Double
    public var usesAbsorptionRamp: Bool
    public var peakAbsorptionMinutes: Double?
    public var estimateNotice: String
    public var provenance: InputProvenance
    public var sensitivity: SensitivityReference?
    public var assumptions: [Assumption]

    public var hasValidHalfLife: Bool {
        halfLifeHours.isFinite && halfLifeHours > 0
    }

    public static func make(
        halfLifeHours: Double,
        usesAbsorptionRamp: Bool,
        doses: [Dose],
        now: Millis,
        bedtimeSource: String
    ) -> CaffeineModelDetails {
        let validHalfLife = halfLifeHours.isFinite && halfLifeHours > 0
        let known = doses.filter { $0.timestamp <= now }
        let sampleCount = known.filter { RecordID.isSample($0.id) }.count
        let healthCount = known.filter { RecordID.isHealthCaffeine($0.id) }.count
        let manualCount = known.count - sampleCount - healthCount
        let excludedFuture = doses.count - known.count

        let peakMinutes: Double? = (usesAbsorptionRamp && validHalfLife)
            ? Caffeine.peakAbsorptionMinutes(halfLifeHours: halfLifeHours)
            : nil

        let halfLifeLabel: String = if !validHalfLife {
            "Unavailable (invalid setting)"
        } else if halfLifeHours == Prefs.defaultHalfLife {
            "Default (\(numberText(halfLifeHours)) h)"
        } else {
            "Your setting (\(numberText(halfLifeHours)) h)"
        }

        let absorptionLabel = usesAbsorptionRamp
            ? "Gradual onset (generic ~35–42 min peak)"
            : "Instant availability (default)"

        let eliminationSummary = validHalfLife
            ? "First-order exponential decay using a \(numberText(halfLifeHours)) h half-life over real elapsed instants."
            : "First-order exponential decay requires a positive half-life setting."

        let absorptionSummary = usesAbsorptionRamp
            ? "Applies a generic oral uptake curve (ka = \(numberText(Caffeine.absorptionRatePerHour)) h⁻¹, peak near \(Int(jsRound(peakMinutes ?? 40))) min) with complete bioavailability before converging onto half-life decay."
            : "Counts each recorded amount in full at its logged time with no modeled absorption delay (bioavailability F = 1)."

        let assumptions: [Assumption] = [
            Assumption(
                id: "elimination",
                title: "Elimination half-life",
                summary: eliminationSummary,
                limit: "Assumes constant linear clearance in mg; ignores genetics (CYP1A2), smoking, hormonal contraceptives, pregnancy, liver function, and high-dose saturation. Sleep and reaction logs never alter it silently.",
                citations: [.blanchard1983, .grzegorzewski2022]
            ),
            Assumption(
                id: "absorption",
                title: "Oral absorption",
                summary: absorptionSummary,
                limit: "Does not separate drink form, sipping speed, or meals (reported Tmax spans roughly 30–120 min), and does not convert mg into blood concentration.",
                citations: [.blanchard1983, .liguori1997, .grzegorzewski2022]
            ),
            Assumption(
                id: "aggregation",
                title: "Dose aggregation",
                summary: "Sums all recorded caffeine at or before the snapshot time using linear superposition; entries dated in the future are excluded.",
                limit: "Does not model dose-dependent saturation at high intakes or active metabolites such as paraxanthine.",
                citations: [.grzegorzewski2022]
            ),
            Assumption(
                id: "variability",
                title: "Inter-individual variability",
                summary: "Measured healthy adult caffeine half-lives spanned roughly 2.7–9.9 hours in Blanchard & Sawers (1983) and vary substantially across populations in Grzegorzewski et al. (2022).",
                limit: "Any faster or slower reference lines are illustrative sensitivity checks around your setting, not personal error bars.",
                citations: [.blanchard1983, .grzegorzewski2022]
            ),
        ]

        return CaffeineModelDetails(
            schemaVersion: Self.schemaVersion,
            modelVersion: usesAbsorptionRamp ? gradualOnsetModelVersion : instantModelVersion,
            halfLifeHours: halfLifeHours,
            usesAbsorptionRamp: usesAbsorptionRamp,
            peakAbsorptionMinutes: peakMinutes,
            estimateNotice: estimateNotice,
            provenance: InputProvenance(
                manualDoseCount: manualCount,
                healthDoseCount: healthCount,
                sampleDoseCount: sampleCount,
                excludedFutureDoseCount: excludedFuture,
                halfLifeSource: halfLifeLabel,
                absorptionMode: absorptionLabel,
                bedtimeSource: bedtimeSource
            ),
            sensitivity: SensitivityReference.forHalfLife(halfLifeHours),
            assumptions: assumptions
        )
    }
}

public enum PlannedBedtimeSource: String, Codable, Equatable, Sendable {
    case selected
    case recentSleepStart
}

public struct PlannedBedtime: Codable, Equatable, Sendable {
    public var at: Millis
    public var minuteOfDay: Int
    public var source: PlannedBedtimeSource
    public var recordedNights: Int?

    public init(at: Millis, minuteOfDay: Int, source: PlannedBedtimeSource, recordedNights: Int? = nil) {
        self.at = at
        self.minuteOfDay = minuteOfDay
        self.source = source
        self.recordedNights = recordedNights
    }
}

public enum BedtimeResolution: Codable, Equatable, Sendable {
    case resolved(PlannedBedtime)
    case unset
    case skipped(minuteOfDay: Int, source: PlannedBedtimeSource)
    case repeated(minuteOfDay: Int, first: Millis, second: Millis, source: PlannedBedtimeSource)

    public var resolvedBedtime: PlannedBedtime? {
        if case .resolved(let bedtime) = self { return bedtime }
        return nil
    }

    public var provenanceText: String {
        switch self {
        case .resolved(let bedtime):
            switch bedtime.source {
            case .selected:
                return "Selected bedtime"
            case .recentSleepStart:
                let n = bedtime.recordedNights ?? CaffeineAtTime.sleepChipMinimumNights
                return "Recent sleep start · \(n) \(n == 1 ? "night" : "nights")"
            }
        case .unset:
            return "No bedtime set"
        case .skipped:
            return "Bedtime skipped by clock change"
        case .repeated:
            return "Bedtime happens twice tonight"
        }
    }
}

/// Authoritative caffeine timeline, bedtime caffeine estimate, and separate
/// observed markers for the 24-hour graph and main-screen bedtime summary.
///
/// Every mg calculation delegates to `Caffeine.activeMg` and `Caffeine.singleDoseMg`;
/// sleep interval merging reuses `SleepIntervals.merge`; bedtime resolution reuses
/// `CaffeineAtTime.recentSleepStart`, `CaffeineQuestion.targetLocalTime`, and
/// `CutoffScenario.resolve`.
public struct CaffeineTimeline: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let stepMs: Millis = 15 * minuteMs
    public static let drinkCurveStepMs: Millis = 10 * minuteMs

    public struct DrinkPoint: Codable, Equatable, Sendable {
        public var t: Millis
        public var kind: EnergyProjection.PointKind
        public var estimatedMg: Double

        public init(t: Millis, kind: EnergyProjection.PointKind, estimatedMg: Double) {
            self.t = t
            self.kind = kind
            self.estimatedMg = estimatedMg
        }
    }

    public struct DrinkMilestones: Codable, Equatable, Sendable {
        public var loggedAt: Millis
        public var loggedMg: Double
        /// Populated only when gradual onset modeling is enabled; never fabricated.
        public var peakAt: Millis?
        public var peakMg: Double?
        public var halfLifeAt: Millis
        public var halfLifeMg: Double
        public var remainingAtNowMg: Double
        public var remainingAtBedtimeMg: Double?
        public var usesAbsorptionRamp: Bool

        public init(
            loggedAt: Millis,
            loggedMg: Double,
            peakAt: Millis?,
            peakMg: Double?,
            halfLifeAt: Millis,
            halfLifeMg: Double,
            remainingAtNowMg: Double,
            remainingAtBedtimeMg: Double?,
            usesAbsorptionRamp: Bool
        ) {
            self.loggedAt = loggedAt
            self.loggedMg = loggedMg
            self.peakAt = peakAt
            self.peakMg = peakMg
            self.halfLifeAt = halfLifeAt
            self.halfLifeMg = halfLifeMg
            self.remainingAtNowMg = remainingAtNowMg
            self.remainingAtBedtimeMg = remainingAtBedtimeMg
            self.usesAbsorptionRamp = usesAbsorptionRamp
        }
    }

    public struct DrinkCurve: Codable, Equatable, Sendable {
        public var drink: DrinkMarker
        public var halfLifeHours: Double
        public var usesAbsorptionRamp: Bool
        public var points: [DrinkPoint]
        public var milestones: DrinkMilestones

        public init(
            drink: DrinkMarker,
            halfLifeHours: Double,
            usesAbsorptionRamp: Bool,
            points: [DrinkPoint],
            milestones: DrinkMilestones
        ) {
            self.drink = drink
            self.halfLifeHours = halfLifeHours
            self.usesAbsorptionRamp = usesAbsorptionRamp
            self.points = points
            self.milestones = milestones
        }

        public func estimatedMg(at t: Millis) -> Double {
            guard t >= drink.at else { return 0 }
            return Caffeine.singleDoseMg(
                mg: drink.mg,
                elapsedMs: t - drink.at,
                halfLifeHours: halfLifeHours,
                useAbsorptionRamp: usesAbsorptionRamp
            )
        }
    }

    public struct Point: Codable, Equatable, Sendable {
        public var t: Millis
        public var kind: EnergyProjection.PointKind
        public var estimatedMg: Double
        public var recordedMg: Double
        public var sampleMg: Double
        public var fasterMg: Double?
        public var slowerMg: Double?
        public var contributingCount: Int
        public var includesSample: Bool

        public var isNoRecord: Bool { contributingCount == 0 }
        public var displayMg: Int? { isNoRecord ? nil : CaffeineAtTime.displayMg(estimatedMg) }
        public var valueText: String {
            CaffeineTimeline.formatMg(estimatedMg: estimatedMg, contributingCount: contributingCount)
        }
    }

    public struct DrinkMarker: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var at: Millis
        public var mg: Double
        public var label: String?
        public var source: EnergyInputSource
        public var estimatedMgAtDrink: Double
    }

    public struct SleepMarker: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var start: Millis
        public var end: Millis
        public var includesSample: Bool
    }

    public struct ReactionMarker: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var completedAt: Millis
        public var score: Int
        public var displayLabel: String?
        public var sample: Bool
    }

    public struct BedtimeEstimate: Codable, Equatable, Sendable {
        public var bedtime: PlannedBedtime
        public var estimatedMg: Double
        public var recordedMg: Double
        public var sampleMg: Double
        public var fasterMg: Double?
        public var slowerMg: Double?
        public var contributingCount: Int
        public var includesSample: Bool

        public var isNoRecord: Bool { contributingCount == 0 }
        public var displayMg: Int? { isNoRecord ? nil : CaffeineAtTime.displayMg(estimatedMg) }
        public var valueText: String {
            CaffeineTimeline.formatMg(estimatedMg: estimatedMg, contributingCount: contributingCount)
        }
    }

    /// Lean summary for the main screen ("Estimated caffeine at bedtime").
    public struct BedtimeSummary: Codable, Equatable, Sendable {
        public var capturedAt: Millis
        public var timeZoneIdentifier: String
        public var bedtimeResolution: BedtimeResolution
        public var bedtimeEstimate: BedtimeEstimate?
        public var activeNowMg: Double
        public var activeNowContributingCount: Int
        public var includesSample: Bool
        public var modelDetails: CaffeineModelDetails

        public var activeNowText: String {
            CaffeineTimeline.formatMg(estimatedMg: activeNowMg, contributingCount: activeNowContributingCount)
        }
    }

    public var version: Int
    public var capturedAt: Millis
    public var timeZoneIdentifier: String
    public var windowStart: Millis
    public var windowEnd: Millis
    public var points: [Point]
    public var currentIndex: Int
    public var drinkMarkers: [DrinkMarker]
    public var sleepMarkers: [SleepMarker]
    public var reactionMarkers: [ReactionMarker]
    public var bedtimeResolution: BedtimeResolution
    public var bedtimeEstimate: BedtimeEstimate?
    public var modelDetails: CaffeineModelDetails

    public var includesSample: Bool {
        drinkMarkers.contains { $0.source == .sample }
            || sleepMarkers.contains(where: \.includesSample)
            || reactionMarkers.contains(where: \.sample)
            || points.contains(where: \.includesSample)
            || (bedtimeEstimate?.includesSample == true)
    }

    static func formatMg(estimatedMg: Double, contributingCount: Int) -> String {
        guard contributingCount > 0 else { return CaffeineAtTime.noRecordText }
        let rounded = CaffeineAtTime.displayMg(estimatedMg)
        return rounded == 0 ? CaffeineAtTime.lessThanFiveText : "About \(rounded) mg"
    }

    /// Resolves the next occurrence of the person's selected bedtime or, when
    /// unset, the median sleep start from >= 3 recent recorded nights.
    public static func resolveBedtime(
        plannedMinute: Int?,
        occurrence: CutoffScenario.Occurrence? = nil,
        sleeps: [SleepSession],
        now: Millis,
        clock: LocalClock
    ) -> BedtimeResolution {
        if let plannedMinute, (0..<1440).contains(plannedMinute) {
            let local = CaffeineQuestion.targetLocalTime(
                hour: plannedMinute / 60,
                minute: plannedMinute % 60,
                after: now,
                timeZone: clock.timeZone
            )
            switch CutoffScenario.resolve(local, in: clock.timeZone) {
            case .exact(let instant):
                return .resolved(PlannedBedtime(at: instant, minuteOfDay: plannedMinute, source: .selected, recordedNights: nil))
            case .repeated(let first, let second):
                if let occurrence {
                    let chosen = occurrence == .first ? first : second
                    return .resolved(PlannedBedtime(at: chosen, minuteOfDay: plannedMinute, source: .selected, recordedNights: nil))
                }
                return .repeated(minuteOfDay: plannedMinute, first: first, second: second, source: .selected)
            case .skipped, .invalid:
                return .skipped(minuteOfDay: plannedMinute, source: .selected)
            }
        }
        guard let chip = CaffeineAtTime.recentSleepStart(sleeps, now: now, clock: clock) else {
            return .unset
        }
        switch chip.nextStart(after: now, timeZone: clock.timeZone) {
        case .exact(let instant):
            return .resolved(PlannedBedtime(at: instant, minuteOfDay: chip.minuteOfDay, source: .recentSleepStart, recordedNights: chip.nights))
        case .repeated(let first, let second):
            if let occurrence {
                let chosen = occurrence == .first ? first : second
                return .resolved(PlannedBedtime(at: chosen, minuteOfDay: chip.minuteOfDay, source: .recentSleepStart, recordedNights: chip.nights))
            }
            return .repeated(minuteOfDay: chip.minuteOfDay, first: first, second: second, source: .recentSleepStart)
        case .skipped, .invalid:
            return .skipped(minuteOfDay: chip.minuteOfDay, source: .recentSleepStart)
        }
    }

    public static func evaluateBedtime(
        _ bedtime: PlannedBedtime,
        knownDoses: [Dose],
        halfLifeHours: Double,
        useAbsorptionRamp: Bool,
        sensitivity: CaffeineModelDetails.SensitivityReference?
    ) -> BedtimeEstimate? {
        guard halfLifeHours.isFinite, halfLifeHours > 0 else { return nil }
        let contributing = knownDoses.filter { $0.timestamp <= bedtime.at && $0.mg.isFinite && $0.mg > 0 }
        let recorded = contributing.filter { !RecordID.isSample($0.id) }
        let sample = contributing.filter { RecordID.isSample($0.id) }
        let recordedMg = Caffeine.activeMg(at: bedtime.at, doses: recorded, halfLifeHours: halfLifeHours, useAbsorptionRamp: useAbsorptionRamp)
        let sampleMg = Caffeine.activeMg(at: bedtime.at, doses: sample, halfLifeHours: halfLifeHours, useAbsorptionRamp: useAbsorptionRamp)
        let fasterMg = sensitivity.map {
            Caffeine.activeMg(at: bedtime.at, doses: contributing, halfLifeHours: $0.fasterHalfLifeHours, useAbsorptionRamp: useAbsorptionRamp)
        }
        let slowerMg = sensitivity.map {
            Caffeine.activeMg(at: bedtime.at, doses: contributing, halfLifeHours: $0.slowerHalfLifeHours, useAbsorptionRamp: useAbsorptionRamp)
        }
        return BedtimeEstimate(
            bedtime: bedtime,
            estimatedMg: recordedMg + sampleMg,
            recordedMg: recordedMg,
            sampleMg: sampleMg,
            fasterMg: fasterMg,
            slowerMg: slowerMg,
            contributingCount: contributing.count,
            includesSample: !sample.isEmpty
        )
    }

    /// Lean calculation for the main screen summary card without generating
    /// the full 24-hour curve grid.
    public static func bedtimeSummary(
        state: AppState,
        now: Millis,
        clock: LocalClock,
        bedtimeOccurrence: CutoffScenario.Occurrence? = nil
    ) -> BedtimeSummary {
        let effectiveClock = state.prefs.tz.flatMap(TimeZone.init(identifier:)).map(LocalClock.init(timeZone:)) ?? clock
        let known = EnergyProjection.knownRecords(doses: state.doses, sleeps: state.sleeps, at: now)
        let validDoses = known.doses.filter { $0.timestamp.isFinite && $0.mg.isFinite && $0.mg > 0 }
        let useRamp = state.prefs.usesGradualCaffeineOnset
        let halfLife = state.prefs.halfLife
        let resolution = resolveBedtime(
            plannedMinute: state.prefs.validPlannedBedtimeMinute,
            occurrence: bedtimeOccurrence,
            sleeps: known.sleeps,
            now: now,
            clock: effectiveClock
        )
        let details = CaffeineModelDetails.make(
            halfLifeHours: halfLife,
            usesAbsorptionRamp: useRamp,
            doses: state.doses,
            now: now,
            bedtimeSource: resolution.provenanceText
        )
        let bedtimeEstimate = resolution.resolvedBedtime.flatMap {
            evaluateBedtime(
                $0,
                knownDoses: validDoses,
                halfLifeHours: halfLife,
                useAbsorptionRamp: useRamp,
                sensitivity: details.sensitivity
            )
        }
        let activeNowMg = (halfLife.isFinite && halfLife > 0)
            ? Caffeine.activeMg(at: now, doses: validDoses, halfLifeHours: halfLife, useAbsorptionRamp: useRamp)
            : 0
        let includesSample = validDoses.contains { RecordID.isSample($0.id) } || (bedtimeEstimate?.includesSample == true)

        return BedtimeSummary(
            capturedAt: now,
            timeZoneIdentifier: effectiveClock.timeZone.identifier,
            bedtimeResolution: resolution,
            bedtimeEstimate: bedtimeEstimate,
            activeNowMg: activeNowMg,
            activeNowContributingCount: validDoses.count,
            includesSample: includesSample,
            modelDetails: details
        )
    }

    public static func build(
        state: AppState,
        now: Millis,
        clock: LocalClock,
        bedtimeOccurrence: CutoffScenario.Occurrence? = nil
    ) -> CaffeineTimeline {
        let effectiveClock = state.prefs.tz.flatMap(TimeZone.init(identifier:)).map(LocalClock.init(timeZone:)) ?? clock
        let known = EnergyProjection.knownRecords(doses: state.doses, sleeps: state.sleeps, at: now)
        let validDoses = known.doses
            .filter { $0.timestamp.isFinite && $0.mg.isFinite && $0.mg > 0 }
            .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
        let useRamp = state.prefs.usesGradualCaffeineOnset
        let halfLife = state.prefs.halfLife
        let validHalfLife = halfLife.isFinite && halfLife > 0

        let resolution = resolveBedtime(
            plannedMinute: state.prefs.validPlannedBedtimeMinute,
            occurrence: bedtimeOccurrence,
            sleeps: known.sleeps,
            now: now,
            clock: effectiveClock
        )
        let details = CaffeineModelDetails.make(
            halfLifeHours: halfLife,
            usesAbsorptionRamp: useRamp,
            doses: state.doses,
            now: now,
            bedtimeSource: resolution.provenanceText
        )

        let anchor = (now / EnergyProjection.stepMs).rounded(.down) * EnergyProjection.stepMs
        let windowStart = anchor - EnergyProjection.pastSpanMs
        var windowEnd = anchor + EnergyProjection.futureSpanMs
        if let bedtime = resolution.resolvedBedtime, bedtime.at > windowEnd, bedtime.at <= now + 24 * hourMs {
            windowEnd = min(now + 24 * hourMs, bedtime.at + hourMs)
        }

        let bedtimeEstimate = resolution.resolvedBedtime.flatMap {
            evaluateBedtime(
                $0,
                knownDoses: validDoses,
                halfLifeHours: halfLife,
                useAbsorptionRamp: useRamp,
                sensitivity: details.sensitivity
            )
        }

        let drinkMarkers: [DrinkMarker] = validDoses
            .filter { $0.timestamp >= windowStart && $0.timestamp <= now }
            .map { dose in
                let activeAtDrink = validHalfLife
                    ? Caffeine.activeMg(at: dose.timestamp, doses: validDoses, halfLifeHours: halfLife, useAbsorptionRamp: useRamp)
                    : 0
                return DrinkMarker(
                    id: dose.id,
                    at: dose.timestamp,
                    mg: dose.mg,
                    label: dose.source,
                    source: .of(doseID: dose.id),
                    estimatedMgAtDrink: activeAtDrink
                )
            }

        let validSleeps = known.sleeps.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > windowStart
        }
        let mergedSleep = SleepIntervals.merge(validSleeps, gapMs: 0)
        let sleepMarkers: [SleepMarker] = mergedSleep.compactMap { interval in
            let clippedStart = max(interval.start, windowStart)
            let clippedEnd = min(interval.end, now)
            guard clippedEnd > clippedStart else { return nil }
            let includesSample = validSleeps.contains {
                RecordID.isSample($0.id) && $0.end > clippedStart && $0.start < clippedEnd
            }
            return SleepMarker(
                id: "\(Int64(clippedStart))-\(Int64(clippedEnd))",
                start: clippedStart,
                end: clippedEnd,
                includesSample: includesSample
            )
        }

        let reactionMarkers: [ReactionMarker] = state.vigilanceSessions
            .filter { $0.completedAt.isFinite && $0.completedAt >= windowStart && $0.completedAt <= now }
            .sorted { ($0.completedAt, $0.id) < ($1.completedAt, $1.id) }
            .map { session in
                ReactionMarker(
                    id: session.id,
                    completedAt: session.completedAt,
                    score: session.score,
                    displayLabel: session.displayLabel,
                    sample: RecordID.isSample(session.id)
                )
            }

        var points: [Point] = []
        var currentIndex = 0
        if validHalfLife {
            var timestamps = Set<Millis>()
            var cursor = windowStart
            while cursor <= windowEnd + 1 {
                timestamps.insert(min(cursor, windowEnd))
                cursor += stepMs
            }
            timestamps.insert(now)
            for drink in drinkMarkers {
                timestamps.insert(drink.at)
                if useRamp, let peakMin = details.peakAbsorptionMinutes {
                    let peakAt = drink.at + peakMin * minuteMs
                    if peakAt >= windowStart && peakAt <= windowEnd {
                        timestamps.insert(peakAt)
                    }
                }
            }
            if let bedtime = resolution.resolvedBedtime, bedtime.at >= windowStart && bedtime.at <= windowEnd {
                timestamps.insert(bedtime.at)
            }

            let orderedTimes = timestamps.sorted()
            let recordedDoses = validDoses.filter { !RecordID.isSample($0.id) }
            let sampleDoses = validDoses.filter { RecordID.isSample($0.id) }

            points = orderedTimes.map { t in
                let contributing = validDoses.filter { $0.timestamp <= t }
                let sampleContrib = contributing.filter { RecordID.isSample($0.id) }
                let recordedMg = Caffeine.activeMg(at: t, doses: recordedDoses, halfLifeHours: halfLife, useAbsorptionRamp: useRamp)
                let sampleMg = Caffeine.activeMg(at: t, doses: sampleDoses, halfLifeHours: halfLife, useAbsorptionRamp: useRamp)
                let fasterMg = details.sensitivity.map {
                    Caffeine.activeMg(at: t, doses: validDoses, halfLifeHours: $0.fasterHalfLifeHours, useAbsorptionRamp: useRamp)
                }
                let slowerMg = details.sensitivity.map {
                    Caffeine.activeMg(at: t, doses: validDoses, halfLifeHours: $0.slowerHalfLifeHours, useAbsorptionRamp: useRamp)
                }
                let kind: EnergyProjection.PointKind = t < now ? .modeledPast : (t == now ? .current : .projected)
                return Point(
                    t: t,
                    kind: kind,
                    estimatedMg: recordedMg + sampleMg,
                    recordedMg: recordedMg,
                    sampleMg: sampleMg,
                    fasterMg: fasterMg,
                    slowerMg: slowerMg,
                    contributingCount: contributing.count,
                    includesSample: !sampleContrib.isEmpty
                )
            }
            currentIndex = points.firstIndex { $0.kind == .current } ?? 0
        }

        return CaffeineTimeline(
            version: currentVersion,
            capturedAt: now,
            timeZoneIdentifier: effectiveClock.timeZone.identifier,
            windowStart: windowStart,
            windowEnd: windowEnd,
            points: points,
            currentIndex: currentIndex,
            drinkMarkers: drinkMarkers,
            sleepMarkers: sleepMarkers,
            reactionMarkers: reactionMarkers,
            bedtimeResolution: resolution,
            bedtimeEstimate: bedtimeEstimate,
            modelDetails: details
        )
    }

    /// Full-precision per-drink trajectory starting strictly at the drink's
    /// logged time, separate from aggregate totals.
    public func drinkCurve(for drinkID: String) -> DrinkCurve? {
        guard let drink = drinkMarkers.first(where: { $0.id == drinkID }) else { return nil }
        return Self.singleDrinkCurve(
            for: drink,
            windowStart: windowStart,
            windowEnd: windowEnd,
            capturedAt: capturedAt,
            halfLifeHours: modelDetails.halfLifeHours,
            useAbsorptionRamp: modelDetails.usesAbsorptionRamp,
            bedtime: bedtimeResolution.resolvedBedtime
        )
    }

    public static func singleDrinkCurve(
        for drink: DrinkMarker,
        windowStart: Millis,
        windowEnd: Millis,
        capturedAt: Millis,
        halfLifeHours: Double,
        useAbsorptionRamp: Bool,
        bedtime: PlannedBedtime?
    ) -> DrinkCurve? {
        guard halfLifeHours.isFinite, halfLifeHours > 0, drink.mg.isFinite, drink.mg > 0 else { return nil }
        let start = max(drink.at, windowStart)
        guard start <= windowEnd else { return nil }

        let peakAt: Millis? = useAbsorptionRamp
            ? drink.at + Caffeine.peakAbsorptionMinutes(halfLifeHours: halfLifeHours) * minuteMs
            : nil
        let halfLifeAt = drink.at + halfLifeHours * hourMs

        var timestamps = Set<Millis>()
        timestamps.insert(start)
        var cursor = start + drinkCurveStepMs
        while cursor < windowEnd {
            timestamps.insert(cursor)
            cursor += drinkCurveStepMs
        }
        timestamps.insert(windowEnd)
        if capturedAt >= start, capturedAt <= windowEnd { timestamps.insert(capturedAt) }
        if let peakAt, peakAt >= start, peakAt <= windowEnd { timestamps.insert(peakAt) }
        if halfLifeAt >= start, halfLifeAt <= windowEnd { timestamps.insert(halfLifeAt) }
        if let bedtime, bedtime.at >= start, bedtime.at <= windowEnd { timestamps.insert(bedtime.at) }

        let points = timestamps.sorted().map { t -> DrinkPoint in
            let mg = Caffeine.singleDoseMg(
                mg: drink.mg,
                elapsedMs: t - drink.at,
                halfLifeHours: halfLifeHours,
                useAbsorptionRamp: useAbsorptionRamp
            )
            let kind: EnergyProjection.PointKind = t < capturedAt ? .modeledPast : (t == capturedAt ? .current : .projected)
            return DrinkPoint(t: t, kind: kind, estimatedMg: mg)
        }

        let peakMg = peakAt.map {
            Caffeine.singleDoseMg(
                mg: drink.mg,
                elapsedMs: $0 - drink.at,
                halfLifeHours: halfLifeHours,
                useAbsorptionRamp: true
            )
        }
        let halfLifeMg = Caffeine.singleDoseMg(
            mg: drink.mg,
            elapsedMs: halfLifeHours * hourMs,
            halfLifeHours: halfLifeHours,
            useAbsorptionRamp: useAbsorptionRamp
        )
        let remainingAtNowMg = capturedAt >= drink.at
            ? Caffeine.singleDoseMg(
                mg: drink.mg,
                elapsedMs: capturedAt - drink.at,
                halfLifeHours: halfLifeHours,
                useAbsorptionRamp: useAbsorptionRamp
            )
            : 0
        let remainingAtBedtimeMg: Double? = bedtime.flatMap { bed in
            guard bed.at >= drink.at else { return nil }
            return Caffeine.singleDoseMg(
                mg: drink.mg,
                elapsedMs: bed.at - drink.at,
                halfLifeHours: halfLifeHours,
                useAbsorptionRamp: useAbsorptionRamp
            )
        }

        let milestones = DrinkMilestones(
            loggedAt: drink.at,
            loggedMg: drink.mg,
            peakAt: peakAt,
            peakMg: peakMg,
            halfLifeAt: halfLifeAt,
            halfLifeMg: halfLifeMg,
            remainingAtNowMg: remainingAtNowMg,
            remainingAtBedtimeMg: remainingAtBedtimeMg,
            usesAbsorptionRamp: useAbsorptionRamp
        )
        return DrinkCurve(
            drink: drink,
            halfLifeHours: halfLifeHours,
            usesAbsorptionRamp: useAbsorptionRamp,
            points: points,
            milestones: milestones
        )
    }
}
