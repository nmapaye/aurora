import AuroraCore
import Charts
import SwiftUI

/// Evidence captured with an energy card: what the model used, what was
/// missing, its limits, and the person's own ratings and tests, kept apart.
/// Everything reads from the snapshot, never from current records.
struct EnergyEvidenceSections: View {
    let snapshot: EnergySnapshot
    let text: DateText
    var showsRecordedByYou = true
    /// "Why This Number": the current card's score explained part by part
    /// (`AlertnessExplanation`) in place of the plain list of model inputs.
    var explainsScore = false

    private var estimate: EnergyEstimate { snapshot.estimate }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            status
            if explainsScore { WhyThisNumberCard(estimate: estimate, text: text) } else { contributions }
            if showsRecordedByYou { EnergyRecordedByYou(snapshot: snapshot, text: text) }
        }
    }

    @ViewBuilder private var status: some View {
        if snapshot.includesSample || !estimate.missingInputs.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                if snapshot.includesSample { SampleDataBadge() }
                ForEach(estimate.missingInputs, id: \.self) { missing in
                    Label(missing.text, systemImage: StatusTone.warning.symbol)
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    private var contributions: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            SectionLabel(text: "What the Model Used")
            if estimate.contributions.isEmpty {
                Text(EnergyEstimate.missingSleepLine)
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            ForEach(estimate.contributions, id: \.kind) { part in
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                            Text(part.kind.label).font(Typography.label)
                            Spacer(minLength: 0)
                            Text(part.pointsText).font(Typography.value).monospacedDigit()
                        }
                        VStack(alignment: .leading, spacing: Metrics.xxs) {
                            Text(part.kind.label).font(Typography.label)
                            Text(part.pointsText).font(Typography.value).monospacedDigit()
                        }
                    }
                    Text(detail(part)).font(Typography.source).foregroundStyle(Palette.textSecondary)
                }
                .padding(.vertical, Metrics.xxs)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(part.kind.label), \(part.pointsText) points. \(detail(part))")
            }
        }
    }

    private func detail(_ part: EnergyContribution) -> String {
        switch part.kind {
        case .baseline: return "Where every estimate starts."
        case .timeOfDay:
            if let anchor = estimate.circadianAnchor {
                switch anchor.source {
                case .personalized:
                    return "Anchored to your \(Circadian.Anchor.formatClockHour(anchor.troughHour)) sleep midpoint (\(anchor.recordedNights) nights)."
                case .earlyRead:
                    return "Early read anchored to your \(Circadian.Anchor.formatClockHour(anchor.troughHour)) sleep midpoint (\(anchor.recordedNights) nights)."
                case .defaultFixed:
                    return "Default 3:00 AM daily curve (needs \(Circadian.earlyReadNights) recorded nights to personalize)."
                }
            }
            return "The same daily curve for everyone, by local time."
        case .caffeine:
            let ramp = estimate.usesAbsorptionRamp == true ? " Typical ~40 min onset ramp." : ""
            return "\(numberText(jsRound(estimate.evidence.activeCaffeineMg))) mg active.\(ramp)"
        case .sleepDebt:
            return "Recorded sleep in the 24 hours before: \(formatSleepHours(estimate.sleepHoursLast24)). Your goal: \(numberText(estimate.targetSleepHours))h."
        case .inertia:
            return estimate.evidence.lastWakeAt.map { "Recorded sleep ended at \(text.clockTime($0))." } ?? "Not shortly after recorded sleep."
        }
    }
}

/// One energy or briefing metric. A value is a hero quantity with its
/// source; alertness with no score leads with the record that's missing
/// instead, with no scale for a value that doesn't exist.
struct EnergyMetricHero: View {
    let item: AssistantCard.Metric
    var sourceOverride: String? = nil
    var showsOutOfHundred = false

    /// Cards captured before the missing line existed say "Modeled" there.
    private var missingLine: String {
        item.source.hasPrefix("No ") ? item.source : EnergyEstimate.missingSleepLine
    }

    private var displayedSource: String {
        sourceOverride ?? item.source
    }

    var body: some View {
        if item.id == "alertness" && item.missing {
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(item.label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                Label(missingLine, systemImage: StatusTone.warning.symbol)
                    .font(Typography.evidence.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("assistant-energy-missing")
        } else {
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(item.label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(item.value).font(Typography.heroValue).monospacedDigit()
                    if showsOutOfHundred {
                        Text("/100").font(Typography.label).foregroundStyle(Palette.textSecondary).monospacedDigit()
                    }
                }
                if !displayedSource.isEmpty { Text(displayedSource).font(Typography.source).foregroundStyle(Palette.textSecondary) }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A way to add each missing record. Sleep is the primary action when its
/// absence is what keeps alertness from being modeled; otherwise every
/// action is secondary.
struct EnergyRecordActions: View {
    let metrics: [AssistantCard.Metric]
    /// "sleep" or "caffeine".
    let record: (String) -> Void

    var body: some View {
        let unscored = metrics.contains { $0.id == "alertness" && $0.missing }
        ForEach(metrics.filter { $0.missing && ($0.id == "sleep" || $0.id == "caffeine") }) { item in
            if item.id == "sleep" && unscored {
                Button("Record Sleep") { record("sleep") }.buttonStyle(.auroraPrimary)
            } else {
                Button(item.id == "sleep" ? "Record sleep" : "Record caffeine") { record(item.id) }.buttonStyle(.auroraSecondary)
            }
        }
    }
}

/// Ratings and Reaction Tests captured with the card. Listed as recorded,
/// never plotted against or compared with the model.
struct EnergyRecordedByYou: View {
    let snapshot: EnergySnapshot
    let text: DateText

    var body: some View {
        if !snapshot.checkIns.isEmpty || !snapshot.reactions.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                SectionLabel(text: "Recorded by You")
                ForEach(snapshot.checkIns) { checkIn in
                    CheckInRow(checkIn: checkIn, text: text)
                }
                ForEach(snapshot.reactions) { test in
                    VStack(alignment: .leading, spacing: Metrics.xxs) {
                        Text("\(test.title) · \(test.score)" + (test.displayLabel.map { " · \($0)" } ?? "")).font(.subheadline.weight(.medium)).monospacedDigit()
                        Text((test.sample ? "Sample Data" : "Recorded") + " · " + text.fullDateTime(test.completedAt))
                            .font(Typography.source).foregroundStyle(Palette.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct CheckInRow: View {
    let checkIn: EnergyCheckIn
    let text: DateText

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.xxs) {
            Text("Check-in · \(checkIn.ratingText)").font(.subheadline.weight(.medium)).monospacedDigit()
            Text(text.fullDateTime(checkIn.recordedAt))
                .font(Typography.source).foregroundStyle(Palette.textSecondary)
            if let note = checkIn.note { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The 24-hour modeled curve with its current marker. Recorded sleep,
/// caffeine, observed reaction tests, and planned/selected bedtime are drawn
/// as distinct marks; modeled points are a line, solid before capture and
/// dashed after. Tap or drag to read a point; VoiceOver steps through points.
struct EnergyTimelineChart: View {
    enum DisplayMode: String, CaseIterable, Identifiable {
        case caffeine = "Caffeine"
        case alertness = "Alertness"
        var id: String { rawValue }
    }

    let snapshot: EnergySnapshot
    let projection: EnergyProjection
    let text: DateText
    let timeZone: TimeZone
    @Binding var mode: DisplayMode
    /// The Energy card's short alertness curve: no mode picker, jumps or
    /// outlook, which stay on the full timeline card.
    var compact = false
    var identifier = "assistant-energy-curve"
    var onOpenModelDetails: (() -> Void)? = nil

    static func defaultMode(for snapshot: EnergySnapshot) -> DisplayMode {
        guard let tl = snapshot.caffeineTimeline else { return .alertness }
        let hasCaffeine = !tl.drinkMarkers.isEmpty || tl.points.contains { !$0.isNoRecord }
        return hasCaffeine ? .caffeine : .alertness
    }

    @State private var selected: Date?
    @State private var adjustedIndex: Int?
    @State private var showSensitivity = false
    @State private var selectedDrinkID: String?
    @Environment(\.isWideLayout) private var wide
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var isAccessibilityText: Bool { typeSize.isAccessibilitySize }
    private var snapshotClock: LocalClock { LocalClock(timeZone: timeZone) }

    private struct Run: Identifiable {
        let id: Int
        let projected: Bool
        let points: [EnergyProjection.Point]
    }

    private struct CaffeineRun: Identifiable {
        let id: Int
        let projected: Bool
        let points: [CaffeineTimeline.Point]
    }

    private struct DrinkCurveRun: Identifiable {
        let id: Int
        let projected: Bool
        let points: [CaffeineTimeline.DrinkPoint]
    }

    private struct Band: Identifiable {
        let id: Int
        let start: Millis
        let end: Millis
    }

    /// Derived once from the frozen snapshot, not on every selection redraw.
    private let runs: [Run]
    private let sleepBands: [Band]
    private let doses: [EnergyObservation]
    private let timeline: CaffeineTimeline?
    private let caffeineRuns: [CaffeineRun]
    private let drinkMarkers: [CaffeineTimeline.DrinkMarker]
    private let labeledDrinkIDs: Set<String>
    private let reactionMarkers: [CaffeineTimeline.ReactionMarker]
    private let bedtimeEstimate: CaffeineTimeline.BedtimeEstimate?
    private let caffeineYMax: Double

    init(
        snapshot: EnergySnapshot,
        projection: EnergyProjection,
        text: DateText,
        timeZone: TimeZone,
        mode: Binding<DisplayMode> = .constant(.alertness),
        compact: Bool = false,
        identifier: String = "assistant-energy-curve",
        onOpenModelDetails: (() -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.projection = projection
        self.text = text
        self.timeZone = timeZone
        self.compact = compact
        self.identifier = identifier
        _mode = mode
        self.onOpenModelDetails = onOpenModelDetails

        let tl = snapshot.caffeineTimeline
        self.timeline = tl

        let first = projection.points.first?.t
        runs = Self.runs(projection.points)
        sleepBands = snapshot.mergedSleep.enumerated().map {
            Band(id: $0.offset, start: max($0.element.start, first ?? $0.element.start), end: $0.element.end)
        }
        doses = snapshot.observations.filter { $0.kind == .caffeine && $0.start >= (first ?? 0) }

        if let tl {
            caffeineRuns = Self.caffeineRuns(
                tl.points,
                drinkMarkers: tl.drinkMarkers,
                usesAbsorptionRamp: tl.modelDetails.usesAbsorptionRamp
            )
            drinkMarkers = tl.drinkMarkers.filter { $0.at >= tl.windowStart && $0.at <= tl.windowEnd }
            labeledDrinkIDs = Self.spacedDrinkLabelIDs(drinkMarkers)
            reactionMarkers = tl.reactionMarkers.filter { $0.completedAt >= tl.windowStart && $0.completedAt <= tl.windowEnd }
            if let bed = tl.bedtimeEstimate, bed.bedtime.at >= tl.windowStart, bed.bedtime.at <= tl.windowEnd {
                bedtimeEstimate = bed
            } else {
                bedtimeEstimate = nil
            }
            let maxPoint = tl.points.map(\.estimatedMg).max() ?? 0
            let maxSlow = tl.points.compactMap(\.slowerMg).max() ?? 0
            let maxDrink = drinkMarkers.map(\.estimatedMgAtDrink).max() ?? 0
            let maxBed = tl.bedtimeEstimate?.estimatedMg ?? 0
            let peak = max(maxPoint, maxSlow, maxDrink, maxBed)
            caffeineYMax = max(100, ceil((peak * 1.15) / 50) * 50)
        } else {
            caffeineRuns = []
            drinkMarkers = []
            labeledDrinkIDs = []
            reactionMarkers = []
            bedtimeEstimate = nil
            caffeineYMax = 100
        }
    }

    /// Every mark's style, shared by the chart and its legend.
    private enum Style {
        static let lineWidth: CGFloat = 2
        static let selectedDrinkWidth: CGFloat = 2.5
        static let subduedLineWidth: CGFloat = 1.25
        static let projectedDash: [CGFloat] = [5, 4]
        static let sensitivityDash: [CGFloat] = [3, 3]
        static let bedtimeDash: [CGFloat] = [4, 4]
        static let line = Palette.tint
        static let caffeineLine = Palette.caffeineAccent
        static let aggregateSubdued = Palette.textTertiary.opacity(0.42)
        static let now = Palette.textTertiary
        static let selection = Palette.textTertiary
        static let sensitivity = Palette.textTertiary.opacity(0.65)
        static let caffeine = Palette.caffeineAccent
        static let sleep = Palette.sleepAccent.opacity(0.14)
        static let bedtime = Palette.sleepAccent
        static let reaction = Palette.vigilanceAccent
    }

    private var selectedDrinkCurve: CaffeineTimeline.DrinkCurve? {
        guard let selectedDrinkID, let timeline else { return nil }
        return timeline.drinkCurve(for: selectedDrinkID)
    }

    private func selectDrink(_ drink: CaffeineTimeline.DrinkMarker) {
        if selectedDrinkID == drink.id {
            selectedDrinkID = nil
        } else {
            selectedDrinkID = drink.id
            mode = .caffeine
            adjustedIndex = nil
            selected = date(drink.at)
        }
    }

    private var chartHeight: CGFloat {
        compact
            ? (wide ? 160 : (typeSize.isAccessibilitySize ? 176 : 136))
            : (wide || isAccessibilityText ? 240 : 192)
    }

    var body: some View {
        let index = currentIndex
        VStack(alignment: .leading, spacing: Metrics.sm) {
            if timeline != nil, !compact { modeBar }
            readoutView(index: index)
            if mode == .caffeine, let drinkCurve = selectedDrinkCurve {
                selectedDrinkSummaryView(drinkCurve)
            }
            if mode == .caffeine, timeline != nil, isAccessibilityText {
                Text("Caffeine (mg)")
                    .font(Typography.source)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("timeline-caffeine-axis-unit")
            }
            if mode == .alertness, !compact {
                Text("Higher means more alert. Estimated from sleep, time of day and active caffeine.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            activeChart(highlight: index)
                .frame(height: chartHeight)
                .environment(\.timeZone, timeZone)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilitySummary)
                .accessibilityValue(spoken(index: index))
                .accessibilityAdjustableAction { direction in
                    let maxCount = max(1, activePointCount)
                    switch direction {
                    case .increment: adjustedIndex = min(maxCount - 1, index + 1)
                    case .decrement: adjustedIndex = max(0, index - 1)
                    @unknown default: break
                    }
                    selected = nil
                }
                .accessibilityIdentifier(identifier)
            if isAccessibilityText, !compact { accessiblePlotSummary }
            if let timeline, !compact { quickJumpControls(timeline) }
            legend
            if mode == .alertness, let outlook = snapshot.outlook {
                EnergyOutlookView(outlook: outlook, text: text, clock: snapshotClock)
            }
        }
    }

    @ViewBuilder private var accessiblePlotSummary: some View {
        let windowStartMs = mode == .caffeine ? (timeline?.windowStart ?? projection.capturedAt) : (projection.points.first?.t ?? projection.capturedAt)
        let windowEndMs = mode == .caffeine ? (timeline?.windowEnd ?? projection.capturedAt) : (projection.points.last?.t ?? projection.capturedAt)
        let nowLine: String = {
            if mode == .caffeine, let tl = timeline {
                if let singleCurve = selectedDrinkCurve {
                    return "Selected drink now: \(formattedMgText(singleCurve.milestones.remainingAtNowMg))"
                }
                let cafNow = tl.points.indices.contains(tl.currentIndex)
                    ? tl.points[tl.currentIndex].valueText
                    : CaffeineAtTime.noRecordText
                return "Now: \(cafNow)"
            }
            if let score = projection.current.modeledScore {
                return "Now: \(TimelineLabels.alertnessSummaryText(score))"
            }
            return "Now: \(TimelineLabels.missingAlertnessNote)"
        }()
        VStack(alignment: .leading, spacing: Metrics.xxs) {
            Text("Window: \(TimelineLabels.windowRange(start: windowStartMs, end: windowEndMs, clock: snapshotClock, text: text))")
                .font(Typography.source).monospacedDigit().foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(nowLine)
                .font(Typography.source).monospacedDigit().foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !drinkMarkers.isEmpty {
                let drinksText = drinkMarkers
                    .map { "\($0.label ?? "Caffeine") \(numberText($0.mg)) mg (\(TimelineLabels.contextualTime($0.at, reference: projection.capturedAt, clock: snapshotClock, text: text)))" }
                    .joined(separator: ", ")
                Text("Drinks: \(drinksText)")
                    .font(Typography.source).monospacedDigit().foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Drinks: None recorded")
                    .font(Typography.source).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let bed = bedtimeEstimate {
                let singleSuffix: String = {
                    guard let singleCurve = selectedDrinkCurve,
                          let bedMg = singleCurve.milestones.remainingAtBedtimeMg else { return "" }
                    return " (\(formattedMgText(bedMg)) from \(singleCurve.drink.label ?? "drink"))"
                }()
                let bedTime = TimelineLabels.contextualTime(bed.bedtime.at, reference: projection.capturedAt, clock: snapshotClock, text: text)
                Text("Bedtime (\(bedTime)): \(bed.valueText)\(singleSuffix)")
                    .font(Typography.source).monospacedDigit().foregroundStyle(Style.bedtime)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !sleepBands.isEmpty {
                let sleepText = sleepBands
                    .map { TimelineLabels.windowRange(start: $0.start, end: $0.end, clock: snapshotClock, text: text) }
                    .joined(separator: ", ")
                Text("Sleep: \(sleepText)")
                    .font(Typography.source).monospacedDigit().foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !reactionMarkers.isEmpty {
                let reactionText = reactionMarkers
                    .map { "\($0.score) at \(TimelineLabels.contextualTime($0.completedAt, reference: projection.capturedAt, clock: snapshotClock, text: text))" }
                    .joined(separator: ", ")
                Text("Reaction Test: \(reactionText)")
                    .font(Typography.source).monospacedDigit().foregroundStyle(Style.reaction)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.sm).padding(.vertical, Metrics.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.cardMuted, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline-accessible-summary")
    }

    @ViewBuilder private var modeBar: some View {
        if isAccessibilityText {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                ForEach(DisplayMode.allCases) { option in
                    let selectedMode = mode == option
                    Button {
                        mode = option
                        adjustedIndex = nil
                    } label: {
                        HStack(spacing: Metrics.xs) {
                            Text(option.rawValue)
                                .font(.body.weight(.semibold))
                                .allowsTightening(true)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if selectedMode {
                                Image(systemName: "checkmark")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 22, height: 22)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, Metrics.sm)
                        .padding(.vertical, Metrics.xs)
                        .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                        .background(
                            selectedMode ? Palette.primaryButton : Palette.selectionFill,
                            in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                        )
                    }
                    .buttonStyle(.auroraPress)
                    .foregroundStyle(selectedMode ? Palette.primaryButtonText : Palette.textPrimary)
                    .accessibilityAddTraits(selectedMode ? .isSelected : [])
                    .accessibilityIdentifier("timeline-mode-\(option.rawValue.lowercased())")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("timeline-mode-picker")
        } else {
            Picker("Timeline view", selection: $mode) {
                ForEach(DisplayMode.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("timeline-mode-picker")
            .onChange(of: mode) { _, _ in adjustedIndex = nil }
        }
    }

    private var activePointCount: Int {
        if mode == .caffeine, let timeline { return timeline.points.count }
        return projection.points.count
    }

    private var currentIndex: Int {
        if mode == .caffeine, let timeline, !timeline.points.isEmpty {
            if let selected {
                let ms = selected.timeIntervalSince1970 * 1000
                return timeline.points.indices.min {
                    abs(timeline.points[$0].t - ms) < abs(timeline.points[$1].t - ms)
                } ?? timeline.currentIndex
            }
            if let adjustedIndex, timeline.points.indices.contains(adjustedIndex) { return adjustedIndex }
            return timeline.currentIndex
        }
        if let selected {
            let ms = selected.timeIntervalSince1970 * 1000
            return projection.points.indices.min {
                abs(projection.points[$0].t - ms) < abs(projection.points[$1].t - ms)
            } ?? projection.currentIndex
        }
        if let adjustedIndex, projection.points.indices.contains(adjustedIndex) { return adjustedIndex }
        return projection.currentIndex
    }

    private func selectedTimeMs(index: Int) -> Millis {
        if let selected { return selected.timeIntervalSince1970 * 1000 }
        if mode == .caffeine, let timeline, timeline.points.indices.contains(index) {
            return timeline.points[index].t
        }
        return projection.points[index].t
    }

    private func alertPoint(at timeMs: Millis, index: Int) -> EnergyProjection.Point {
        if mode == .alertness, projection.points.indices.contains(index) {
            return projection.points[index]
        }
        return projection.points.min { abs($0.t - timeMs) < abs($1.t - timeMs) } ?? projection.current
    }

    private func caffeinePoint(at timeMs: Millis, index: Int) -> CaffeineTimeline.Point? {
        guard let timeline, !timeline.points.isEmpty else { return nil }
        if mode == .caffeine, timeline.points.indices.contains(index) {
            return timeline.points[index]
        }
        return timeline.points.min { abs($0.t - timeMs) < abs($1.t - timeMs) }
    }

    private func nearbyDrink(at timeMs: Millis) -> CaffeineTimeline.DrinkMarker? {
        drinkMarkers
            .filter { abs($0.at - timeMs) <= 15 * minuteMs }
            .min { abs($0.at - timeMs) < abs($1.at - timeMs) }
    }

    private func nearbyReaction(at timeMs: Millis) -> CaffeineTimeline.ReactionMarker? {
        reactionMarkers
            .filter { abs($0.completedAt - timeMs) <= 20 * minuteMs }
            .min { abs($0.completedAt - timeMs) < abs($1.completedAt - timeMs) }
    }

    private func nearbyBedtime(at timeMs: Millis) -> CaffeineTimeline.BedtimeEstimate? {
        guard let bed = bedtimeEstimate, abs(bed.bedtime.at - timeMs) <= 15 * minuteMs else { return nil }
        return bed
    }

    private func coveringSleep(at timeMs: Millis) -> Band? {
        sleepBands.first { $0.start <= timeMs && timeMs <= $0.end }
    }

    private func conciseKindLabel(_ kind: EnergyProjection.PointKind) -> String {
        switch kind {
        case .modeledPast: "Modeled"
        case .current: "Now"
        case .projected: "Projected"
        }
    }

    private func formattedMgText(_ mg: Double) -> String {
        let rounded = CaffeineAtTime.displayMg(mg)
        return rounded == 0 ? CaffeineAtTime.lessThanFiveText : "About \(rounded) mg"
    }

    private func value(_ point: EnergyProjection.Point) -> String {
        point.modeledScore.map { "\($0)" } ?? "Alertness unavailable"
    }

    private func spoken(index: Int) -> String {
        let timeMs = selectedTimeMs(index: index)
        let alert = alertPoint(at: timeMs, index: index)
        let caf = caffeinePoint(at: timeMs, index: index)
        var parts: [String] = []
        if mode == .caffeine, let caf {
            if let drinkCurve = selectedDrinkCurve {
                parts.append(text.fullDateTime(timeMs))
                if timeMs < drinkCurve.drink.at {
                    parts.append("Before \(drinkCurve.drink.label ?? "selected drink")")
                } else {
                    parts.append("Selected drink \(formattedMgText(drinkCurve.estimatedMg(at: timeMs)))")
                }
                parts.append("All drinks \(caf.valueText)")
            } else if let bed = nearbyBedtime(at: timeMs), abs(bed.bedtime.at - timeMs) <= 5 * minuteMs {
                parts.append(text.fullDateTime(bed.bedtime.at))
                parts.append("Bedtime estimate \(bed.valueText)")
            } else {
                parts.append(text.fullDateTime(caf.t))
                parts.append("Estimated caffeine \(caf.valueText)")
            }
            if let score = alert.modeledScore { parts.append(TimelineLabels.alertnessSummaryText(score)) }
            parts.append(conciseKindLabel(caf.kind))
        } else {
            parts.append(text.fullDateTime(alert.t))
            let score = alert.modeledScore.map { TimelineLabels.alertnessSummaryText($0) }
                ?? String(TimelineLabels.missingAlertnessNote.dropLast())
            parts.append(score)
            if let caf, !caf.isNoRecord { parts.append("Estimated caffeine \(caf.valueText)") }
            parts.append(conciseKindLabel(alert.kind))
        }
        if let drink = nearbyDrink(at: timeMs) {
            parts.append("Drink \(drink.label ?? "Caffeine") \(numberText(drink.mg)) mg")
        }
        if let reaction = nearbyReaction(at: timeMs) {
            parts.append("Observed Reaction Test \(reaction.score)")
        }
        if coveringSleep(at: timeMs) != nil {
            parts.append("Recorded sleep")
        }
        return parts.joined(separator: ", ") + "."
    }

    private var accessibilitySummary: String {
        if mode == .caffeine, let timeline {
            return TimelineLabels.projectionAccessibilitySummary(
                isCaffeineMode: true,
                windowStart: timeline.windowStart,
                windowEnd: timeline.windowEnd,
                clock: snapshotClock,
                text: text
            )
        }
        let firstT = projection.points.first?.t ?? projection.capturedAt
        let lastT = projection.points.last?.t ?? projection.capturedAt
        return TimelineLabels.projectionAccessibilitySummary(
            isCaffeineMode: false,
            windowStart: firstT,
            windowEnd: lastT,
            clock: snapshotClock,
            text: text
        )
    }

    @ViewBuilder private func readoutView(index: Int) -> some View {
        let timeMs = selectedTimeMs(index: index)
        let alert = alertPoint(at: timeMs, index: index)
        let caf = caffeinePoint(at: timeMs, index: index)
        let exactBed = nearbyBedtime(at: timeMs).flatMap { abs($0.bedtime.at - timeMs) <= 5 * minuteMs ? $0 : nil }
        let drinkCurve = mode == .caffeine ? selectedDrinkCurve : nil
        let displayTime: Millis = {
            if let exactBed, drinkCurve == nil { return exactBed.bedtime.at }
            if selected != nil { return timeMs }
            return mode == .caffeine ? (caf?.t ?? alert.t) : alert.t
        }()
        let pointKind: EnergyProjection.PointKind = displayTime < projection.capturedAt
            ? .modeledPast
            : (displayTime == projection.capturedAt ? .current : .projected)

        VStack(alignment: .leading, spacing: Metrics.xxs) {
            if mode == .alertness && alert.modeledScore == nil {
                alertnessMissingReadout(displayTime: displayTime, kind: pointKind, caf: caf)
                    .accessibilityHidden(true)
            } else {
                standardReadoutHeader(
                    displayTime: displayTime,
                    kind: pointKind,
                    alert: alert,
                    caf: caf,
                    exactBed: exactBed,
                    drinkCurve: drinkCurve
                )
                .accessibilityHidden(true)
            }
            contextBadges(timeMs: timeMs)
        }
    }

    @ViewBuilder private func alertnessMissingReadout(
        displayTime: Millis,
        kind: EnergyProjection.PointKind,
        caf: CaffeineTimeline.Point?
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(text.fullDateTime(displayTime)) · \(conciseKindLabel(kind))")
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Label {
                Text(TimelineLabels.missingAlertnessNote)
            } icon: {
                Image(systemName: StatusTone.warning.symbol).accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("timeline-alertness-missing-sleep")
            if let caf, !caf.isNoRecord {
                Text("Caffeine remaining: \(caf.valueText)")
                    .font(Typography.source).foregroundStyle(Style.caffeine)
            }
        }
    }

    @ViewBuilder private func heroMetricBlock(
        label: String?,
        value: String,
        alignment: HorizontalAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            if let label {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(value)
                .font(Typography.heroValue)
                .monospacedDigit()
        }
    }

    @ViewBuilder private func standardReadoutHeader(
        displayTime: Millis,
        kind: EnergyProjection.PointKind,
        alert: EnergyProjection.Point,
        caf: CaffeineTimeline.Point?,
        exactBed: CaffeineTimeline.BedtimeEstimate?,
        drinkCurve: CaffeineTimeline.DrinkCurve?
    ) -> some View {
        let primaryLabel: String? = (mode == .alertness && alert.modeledScore != nil)
            ? TimelineLabels.alertnessEstimateLabel
            : nil
        let primaryValue: String = {
            if let drinkCurve {
                guard displayTime >= drinkCurve.drink.at else { return "Before drink" }
                return formattedMgText(drinkCurve.estimatedMg(at: displayTime))
            }
            if mode == .caffeine {
                if let exactBed { return exactBed.valueText }
                return caf?.valueText ?? CaffeineAtTime.noRecordText
            }
            return alert.modeledScore.map { TimelineLabels.alertnessScoreValue($0) } ?? CaffeineAtTime.noRecordText
        }()
        let secondaryLine: String = {
            let kindText = exactBed != nil && drinkCurve == nil ? "Bedtime estimate" : conciseKindLabel(kind)
            if let drinkCurve {
                let drinkName = drinkCurve.drink.label ?? "Caffeine"
                let totalPart = caf.map { " · All \($0.valueText)" } ?? ""
                return "From \(drinkName)\(totalPart) · \(kindText)"
            }
            if mode == .caffeine {
                if let score = alert.modeledScore {
                    return "\(kindText) · Alertness \(TimelineLabels.alertnessScoreValue(score))"
                }
                return TimelineLabels.caffeineSecondaryWithoutAlertness(kindText: kindText)
            }
            if let caf, !caf.isNoRecord {
                return "\(kindText) · Caffeine \(caf.valueText)"
            }
            return kindText
        }()

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.fullDateTime(displayTime)).font(.caption).foregroundStyle(Palette.textSecondary)
                    Text(secondaryLine).font(.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
                heroMetricBlock(label: primaryLabel, value: primaryValue, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                heroMetricBlock(label: primaryLabel, value: primaryValue, alignment: .leading)
                Text(text.fullDateTime(displayTime)).font(.caption).foregroundStyle(Palette.textSecondary)
                Text(secondaryLine).font(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func selectedDrinkSummaryView(_ curve: CaffeineTimeline.DrinkCurve) -> some View {
        let m = curve.milestones
        let drinkTitle = curve.drink.label ?? "Recorded caffeine"
        return VStack(alignment: .leading, spacing: Metrics.xxs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    Text("\(drinkTitle) · \(numberText(m.loggedMg)) mg at \(text.clockTime(m.loggedAt))")
                        .font(.footnote.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 0)
                    Button("All drinks") { selectedDrinkID = nil }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.tint)
                        .accessibilityIdentifier("timeline-clear-drink-selection")
                }
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text("\(drinkTitle) · \(numberText(m.loggedMg)) mg at \(text.clockTime(m.loggedAt))")
                        .font(.footnote.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    Button("All drinks") { selectedDrinkID = nil }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.tint)
                        .accessibilityIdentifier("timeline-clear-drink-selection")
                }
            }
            if m.usesAbsorptionRamp, let peakAt = m.peakAt, let peakMg = m.peakMg {
                Text("Peak ~\(text.clockTime(peakAt)) (\(formattedMgText(peakMg))) · 50% fade ~\(text.clockTime(m.halfLifeAt)) (\(formattedMgText(m.halfLifeMg)))")
                    .font(Typography.source).monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Onset: immediate model · 50% fade ~\(text.clockTime(m.halfLifeAt)) (\(formattedMgText(m.halfLifeMg)))")
                    .font(Typography.source).monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let bed = bedtimeEstimate, let bedMg = m.remainingAtBedtimeMg {
                let bedTime = TimelineLabels.contextualTime(bed.bedtime.at, reference: projection.capturedAt, clock: snapshotClock, text: text)
                Text("At bedtime (\(bedTime)): \(formattedMgText(bedMg)) from this drink")
                    .font(Typography.source).monospacedDigit()
                    .foregroundStyle(Style.bedtime)
            }
        }
        .padding(.horizontal, Metrics.sm).padding(.vertical, Metrics.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.cardMuted, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline-selected-drink-summary")
    }

    @ViewBuilder private func contextBadges(timeMs: Millis) -> some View {
        let drink = nearbyDrink(at: timeMs)
        let reaction = nearbyReaction(at: timeMs)
        let bed = nearbyBedtime(at: timeMs)
        let sleeping = coveringSleep(at: timeMs) != nil
        if drink != nil || reaction != nil || bed != nil || sleeping {
            VStack(alignment: .leading, spacing: 2) {
                if let drink {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Metrics.xs) {
                            Label {
                                Text("\(drink.label ?? "Caffeine") · \(numberText(drink.mg)) mg · \(text.clockTime(drink.at))")
                            } icon: {
                                Image(systemName: "arrowtriangle.up.fill").accessibilityHidden(true)
                            }
                            .font(Typography.source).foregroundStyle(Style.caffeine)
                            if selectedDrinkID != drink.id {
                                Button("Single drink") { selectDrink(drink) }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Palette.tint)
                                    .accessibilityIdentifier("timeline-inspect-nearby-drink")
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Label {
                                Text("\(drink.label ?? "Caffeine") · \(numberText(drink.mg)) mg · \(text.clockTime(drink.at))")
                            } icon: {
                                Image(systemName: "arrowtriangle.up.fill").accessibilityHidden(true)
                            }
                            .font(Typography.source).foregroundStyle(Style.caffeine)
                            if selectedDrinkID != drink.id {
                                Button("Single drink") { selectDrink(drink) }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Palette.tint)
                                    .accessibilityIdentifier("timeline-inspect-nearby-drink")
                            }
                        }
                    }
                }
                if let bed {
                    let bedTime = TimelineLabels.contextualTime(bed.bedtime.at, reference: projection.capturedAt, clock: snapshotClock, text: text)
                    Label {
                        Text("Bedtime \(bedTime) · \(bed.valueText)")
                    } icon: {
                        Image(systemName: "moon.zzz").accessibilityHidden(true)
                    }
                    .font(Typography.source).foregroundStyle(Style.bedtime)
                }
                if let reaction {
                    Label {
                        Text("Observed Reaction Test · \(reaction.score)\(reaction.displayLabel.map { " · \($0)" } ?? "")")
                    } icon: {
                        Image(systemName: "diamond.fill").accessibilityHidden(true)
                    }
                    .font(Typography.source).foregroundStyle(Style.reaction)
                }
                if sleeping {
                    Text("Inside recorded sleep window")
                        .font(Typography.source).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    @ViewBuilder private func quickJumpControls(_ tl: CaffeineTimeline) -> some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            bedtimeJumpButton
            if mode == .caffeine, selectedDrinkCurve == nil, let sensitivity = tl.modelDetails.sensitivity {
                Toggle("Faster/slower reference", isOn: $showSensitivity)
                    .font(.footnote)
                    .accessibilityIdentifier("timeline-sensitivity-toggle")
                if showSensitivity {
                    Text("\(CaffeineModelDetails.illustrativeSensitivityNotice) (\(numberText(sensitivity.fasterHalfLifeHours))h / \(numberText(sensitivity.slowerHalfLifeHours))h).")
                        .font(Typography.source).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !drinkMarkers.isEmpty {
                if isAccessibilityText {
                    VStack(alignment: .leading, spacing: Metrics.xs) {
                        ForEach(Array(drinkMarkers.enumerated()), id: \.element.id) { index, drink in
                            drinkChipButton(index: index, drink: drink, fullWidth: true)
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Metrics.xs) {
                            ForEach(Array(drinkMarkers.enumerated()), id: \.element.id) { index, drink in
                                drinkChipButton(index: index, drink: drink, fullWidth: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func drinkChipButton(index: Int, drink: CaffeineTimeline.DrinkMarker, fullWidth: Bool) -> some View {
        let chosen = selectedDrinkID == drink.id
        return Button {
            selectDrink(drink)
        } label: {
            Text("\(text.clockTime(drink.at)) · \(numberText(drink.mg)) mg")
                .font(.caption.weight(.medium)).monospacedDigit()
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Metrics.sm)
                .padding(.vertical, fullWidth ? Metrics.xs : 0)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: Metrics.minimumTouchTarget, alignment: fullWidth ? .leading : .center)
                .background(
                    chosen ? Palette.primaryButton : Palette.selectionFill,
                    in: RoundedRectangle(cornerRadius: fullWidth ? Metrics.controlRadius : Metrics.minimumTouchTarget / 2, style: .continuous)
                )
        }
        .buttonStyle(.auroraPress)
        .foregroundStyle(chosen ? Palette.primaryButtonText : Style.caffeine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("timeline-drink-\(index)")
    }

    @ViewBuilder private var bedtimeJumpButton: some View {
        if let bed = bedtimeEstimate {
            let bedTime = TimelineLabels.contextualTime(bed.bedtime.at, reference: projection.capturedAt, clock: snapshotClock, text: text)
            Button {
                adjustedIndex = nil
                selected = date(bed.bedtime.at)
            } label: {
                Text("Bed · \(bedTime) · \(bed.valueText)")
                    .font(.footnote.weight(.medium)).monospacedDigit()
            }
            .buttonStyle(.auroraSecondary)
            .accessibilityIdentifier("timeline-bedtime-chip")
        } else if let onOpenModelDetails {
            Button("Set bedtime", action: onOpenModelDetails)
                .buttonStyle(.auroraSecondary)
                .accessibilityIdentifier("timeline-set-bedtime")
        }
    }

    /// Contiguous scored points, split where there is no score and where
    /// modeled turns to projected. The current point joins both sides.
    private static func runs(_ points: [EnergyProjection.Point]) -> [Run] {
        var runs: [Run] = []
        var current: [EnergyProjection.Point] = []
        var projected = false
        func close() {
            if !current.isEmpty { runs.append(Run(id: runs.count, projected: projected, points: current)) }
            current = []
        }
        for point in points {
            guard point.plotScore != nil else { close(); continue }
            let isProjected = point.kind == .projected
            if isProjected != projected {
                let joint = current.last
                close()
                if let joint, joint.kind == .current { current = [joint] }
                projected = isProjected
            }
            current.append(point)
        }
        close()
        return runs
    }

    private static func caffeineRuns(
        _ points: [CaffeineTimeline.Point],
        drinkMarkers: [CaffeineTimeline.DrinkMarker],
        usesAbsorptionRamp: Bool
    ) -> [CaffeineRun] {
        var runs: [CaffeineRun] = []
        var current: [CaffeineTimeline.Point] = []
        var projected = false
        let instantIntakeTimes = usesAbsorptionRamp ? [] : Set(drinkMarkers.map(\.at))
        func close() {
            if current.count >= 2 {
                runs.append(CaffeineRun(id: runs.count, projected: projected, points: current))
            }
            current = []
        }
        for point in points {
            guard point.contributingCount > 0 else { close(); continue }
            if instantIntakeTimes.contains(point.t), !current.isEmpty {
                close()
            }
            let isProjected = point.kind == .projected
            if isProjected != projected {
                let joint = current.last
                close()
                if let joint, joint.kind == .current { current = [joint] }
                projected = isProjected
            }
            current.append(point)
        }
        close()
        return runs
    }

    private static func drinkCurveRuns(_ points: [CaffeineTimeline.DrinkPoint]) -> [DrinkCurveRun] {
        var runs: [DrinkCurveRun] = []
        var current: [CaffeineTimeline.DrinkPoint] = []
        var projected = false
        func close() {
            if current.count >= 2 {
                runs.append(DrinkCurveRun(id: runs.count, projected: projected, points: current))
            }
            current = []
        }
        for point in points {
            let isProjected = point.kind == .projected
            if isProjected != projected {
                let joint = current.last
                close()
                if let joint, joint.kind == .current { current = [joint] }
                projected = isProjected
            }
            current.append(point)
        }
        close()
        return runs
    }

    /// Selects a collision-spaced subset of drink markers to carry compact chart annotations.
    private static func spacedDrinkLabelIDs(_ markers: [CaffeineTimeline.DrinkMarker]) -> Set<String> {
        var kept: Set<String> = []
        var lastLabeledAt: Millis?
        for marker in markers.sorted(by: { $0.at < $1.at }) {
            if let last = lastLabeledAt, marker.at - last < 150 * minuteMs { continue }
            kept.insert(marker.id)
            lastLabeledAt = marker.at
        }
        return kept
    }

    private func date(_ t: Millis) -> Date { Date(timeIntervalSince1970: t / 1000) }

    @ViewBuilder private func accessibilityEndpointLabel(
        value: AxisValue,
        windowStart: Millis,
        windowEnd: Millis
    ) -> some View {
        let isStart = value.index == 0
        let tickMs = value.as(Date.self).map { $0.timeIntervalSince1970 * 1000 } ?? (isStart ? windowStart : windowEnd)
        let endpoint = TimelineLabels.endpoint(
            at: tickMs,
            windowStart: windowStart,
            windowEnd: windowEnd,
            clock: snapshotClock,
            text: text,
            locale: locale
        )
        VStack(alignment: isStart ? .leading : .trailing, spacing: 0) {
            if let dayLabel = endpoint.date {
                Text(dayLabel).lineLimit(1).fixedSize()
            }
            Text(endpoint.time).lineLimit(1).fixedSize()
        }
        .multilineTextAlignment(isStart ? .leading : .trailing)
    }

    @ViewBuilder private func defaultStrideTickLabel(
        value: AxisValue,
        windowStart: Millis
    ) -> some View {
        if let tickDate = value.as(Date.self) {
            let tickMs = tickDate.timeIntervalSince1970 * 1000
            let hourText = TimelineLabels.compactHour(tickMs, locale: locale, timeZone: snapshotClock.timeZone)
            let nextDayCue = TimelineLabels.strideTickDateCue(
                at: tickMs,
                windowStart: windowStart,
                strideHours: 6,
                clock: snapshotClock,
                text: text
            )
            VStack(alignment: .center, spacing: 0) {
                Text(hourText).lineLimit(1).fixedSize()
                if let nextDayCue {
                    Text(nextDayCue)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }

    @ViewBuilder private func activeChart(highlight: Int) -> some View {
        if mode == .caffeine, let tl = timeline {
            caffeineChart(tl, highlight: highlight)
        } else {
            alertnessChart(highlight: highlight)
        }
    }

    private func caffeineChart(_ tl: CaffeineTimeline, highlight: Int) -> some View {
        let singleCurve = selectedDrinkCurve
        let startDate = date(tl.windowStart)
        let endDate = date(max(tl.windowEnd, tl.windowStart + minuteMs))
        return Chart {
            caffeineBackgroundMarks()
            if showSensitivity, singleCurve == nil, tl.modelDetails.sensitivity != nil {
                caffeineSensitivityMarks(tl)
            }
            caffeineCurveMarks(singleCurve: singleCurve)
            caffeineMarkerMarks(tl, singleCurve: singleCurve)
            caffeineSelectionMarks(tl, highlight: highlight, singleCurve: singleCurve)
        }
        .chartXScale(domain: startDate...endDate)
        .chartYScale(domain: 0...caffeineYMax)
        .chartXAxis {
            if isAccessibilityText {
                AxisMarks(values: [startDate, endDate]) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel(
                        anchor: value.index == 0 ? .topLeading : .topTrailing,
                        collisionResolution: .greedy(minimumSpacing: 8)
                    ) {
                        accessibilityEndpointLabel(value: value, windowStart: tl.windowStart, windowEnd: tl.windowEnd)
                    }
                }
            } else {
                AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 8)) {
                        defaultStrideTickLabel(value: value, windowStart: tl.windowStart)
                    }
                }
            }
        }
        .chartYAxis {
            if isAccessibilityText {
                AxisMarks(position: .leading, values: [0.0, caffeineYMax]) { _ in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel()
                }
            } else {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel {
                        if let mg = value.as(Double.self) {
                            let rounded = Int(mg.rounded())
                            Text(value.index == value.count - 1 ? "\(rounded) mg" : "\(rounded)")
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .chartXSelection(value: $selected)
    }

    @ChartContentBuilder private func caffeineBackgroundMarks() -> some ChartContent {
        ForEach(sleepBands) { sleep in
            RectangleMark(
                xStart: .value("Sleep start", date(sleep.start)),
                xEnd: .value("Sleep end", date(sleep.end)),
                yStart: .value("Caffeine", 0), yEnd: .value("Caffeine", caffeineYMax)
            )
            .foregroundStyle(Style.sleep)
        }
    }

    @ChartContentBuilder private func caffeineSensitivityMarks(_ tl: CaffeineTimeline) -> some ChartContent {
        ForEach(tl.points.filter { $0.contributingCount > 0 }, id: \.t) { point in
            if let fast = point.fasterMg {
                LineMark(x: .value("Time", date(point.t)), y: .value("Caffeine", fast), series: .value("Series", "faster"))
                    .foregroundStyle(Style.sensitivity)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: Style.sensitivityDash))
                    .interpolationMethod(.monotone)
            }
            if let slow = point.slowerMg {
                LineMark(x: .value("Time", date(point.t)), y: .value("Caffeine", slow), series: .value("Series", "slower"))
                    .foregroundStyle(Style.sensitivity)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: Style.sensitivityDash))
                    .interpolationMethod(.monotone)
            }
        }
    }

    @ChartContentBuilder private func caffeineCurveMarks(singleCurve: CaffeineTimeline.DrinkCurve?) -> some ChartContent {
        let aggregateColor = singleCurve != nil ? Style.aggregateSubdued : Style.caffeineLine
        let aggregateWidth = singleCurve != nil ? Style.subduedLineWidth : Style.lineWidth
        ForEach(caffeineRuns) { run in
            ForEach(run.points, id: \.t) { point in
                LineMark(
                    x: .value("Time", date(point.t)),
                    y: .value("Estimated caffeine", point.estimatedMg),
                    series: .value("CaffeineRun", "\(run.id)")
                )
                .foregroundStyle(aggregateColor)
                .lineStyle(StrokeStyle(lineWidth: aggregateWidth, dash: run.projected ? Style.projectedDash : []))
                .interpolationMethod(.monotone)
            }
        }
        if let singleCurve {
            ForEach(Self.drinkCurveRuns(singleCurve.points)) { run in
                ForEach(run.points, id: \.t) { point in
                    LineMark(
                        x: .value("Time", date(point.t)),
                        y: .value("Selected drink caffeine", point.estimatedMg),
                        series: .value("DrinkCurveRun", "\(run.id)")
                    )
                    .foregroundStyle(Style.caffeineLine)
                    .lineStyle(StrokeStyle(lineWidth: Style.selectedDrinkWidth, dash: run.projected ? Style.projectedDash : []))
                    .interpolationMethod(.monotone)
                }
            }
            if singleCurve.milestones.usesAbsorptionRamp,
               let peakAt = singleCurve.milestones.peakAt,
               let peakMg = singleCurve.milestones.peakMg,
               peakAt >= timeline?.windowStart ?? peakAt,
               peakAt <= timeline?.windowEnd ?? peakAt {
                PointMark(x: .value("Drink peak", date(peakAt)), y: .value("Selected drink caffeine", peakMg))
                    .symbol(.circle)
                    .symbolSize(45)
                    .foregroundStyle(Style.caffeineLine)
                    .annotation(
                        position: .top,
                        spacing: 2,
                        overflowResolution: AnnotationOverflowResolution(x: .fit(to: .chart), y: .disabled)
                    ) {
                        if !isAccessibilityText {
                            Text("Peak")
                                .font(.caption2)
                                .foregroundStyle(Style.caffeineLine)
                        }
                    }
            }
        }
    }

    @ChartContentBuilder private func caffeineMarkerMarks(
        _ tl: CaffeineTimeline,
        singleCurve: CaffeineTimeline.DrinkCurve?
    ) -> some ChartContent {
        ForEach(drinkMarkers) { drink in
            let isSelected = singleCurve?.drink.id == drink.id
            let yMg = isSelected ? (singleCurve?.estimatedMg(at: drink.at) ?? drink.estimatedMgAtDrink) : drink.estimatedMgAtDrink
            let baseOpacity = drink.source == .sample ? 0.5 : 1.0
            let opacity = singleCurve == nil ? baseOpacity : (isSelected ? baseOpacity : baseOpacity * 0.45)
            PointMark(x: .value("Recorded caffeine", date(drink.at)), y: .value("Estimated caffeine", yMg))
                .symbol(.triangle)
                .symbolSize(isSelected ? 90 : 55)
                .foregroundStyle(Style.caffeine.opacity(opacity))
                .annotation(
                    position: .top,
                    spacing: 2,
                    overflowResolution: AnnotationOverflowResolution(x: .fit(to: .chart), y: .disabled)
                ) {
                    if !isAccessibilityText && (isSelected || (singleCurve == nil && labeledDrinkIDs.contains(drink.id))) {
                        Text("\(numberText(drink.mg)) mg")
                            .font(.caption2).monospacedDigit()
                            .foregroundStyle(isSelected ? Style.caffeine : Palette.textSecondary)
                    }
                }
        }
        ForEach(reactionMarkers) { test in
            PointMark(x: .value("Observed Reaction Test", date(test.completedAt)), y: .value("Observed rail", 0))
                .symbol(.diamond)
                .symbolSize(55)
                .foregroundStyle(Style.reaction.opacity(test.sample ? 0.5 : 1))
        }
        if let bed = bedtimeEstimate {
            RuleMark(x: .value("Bedtime", date(bed.bedtime.at)))
                .foregroundStyle(Style.bedtime)
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: Style.bedtimeDash))
                .accessibilityHidden(true)
            let bedY = singleCurve?.milestones.remainingAtBedtimeMg ?? bed.estimatedMg
            PointMark(x: .value("Bedtime", date(bed.bedtime.at)), y: .value("Estimated caffeine", bedY))
                .symbol(.circle)
                .symbolSize(60)
                .foregroundStyle(Style.bedtime)
                .accessibilityHidden(true)
        }
    }

    @ChartContentBuilder private func caffeineSelectionMarks(
        _ tl: CaffeineTimeline,
        highlight: Int,
        singleCurve: CaffeineTimeline.DrinkCurve?
    ) -> some ChartContent {
        RuleMark(x: .value("Now", date(tl.capturedAt)))
            .foregroundStyle(Style.now)
            .lineStyle(StrokeStyle(lineWidth: 1))
            .accessibilityHidden(true)
        if let singleCurve {
            if tl.capturedAt >= singleCurve.drink.at {
                PointMark(
                    x: .value("Now", date(tl.capturedAt)),
                    y: .value("Estimated caffeine", singleCurve.milestones.remainingAtNowMg)
                )
                .symbolSize(65)
                .foregroundStyle(Style.caffeineLine)
                .accessibilityHidden(true)
            }
        } else if tl.points.indices.contains(tl.currentIndex), tl.points[tl.currentIndex].contributingCount > 0 {
            PointMark(x: .value("Now", date(tl.capturedAt)), y: .value("Estimated caffeine", tl.points[tl.currentIndex].estimatedMg))
                .symbolSize(65)
                .foregroundStyle(Style.caffeineLine)
                .accessibilityHidden(true)
        }
        if let selected {
            RuleMark(x: .value("Selected", selected))
                .foregroundStyle(Style.selection)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                .accessibilityHidden(true)
        } else if highlight != tl.currentIndex, tl.points.indices.contains(highlight) {
            RuleMark(x: .value("Selected", date(tl.points[highlight].t)))
                .foregroundStyle(Style.selection)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                .accessibilityHidden(true)
        }
    }

    private func alertnessChart(highlight: Int) -> some View {
        let firstT = projection.points.first?.t ?? projection.capturedAt
        let lastT = projection.points.last?.t ?? (firstT + dayMs)
        let startDate = date(firstT)
        let endDate = date(max(lastT, firstT + minuteMs))
        return Chart {
            ForEach(sleepBands) { sleep in
                RectangleMark(
                    xStart: .value("Sleep start", date(sleep.start)),
                    xEnd: .value("Sleep end", date(sleep.end)),
                    yStart: .value("Score", 0), yEnd: .value("Score", 100)
                )
                .foregroundStyle(Style.sleep)
            }
            ForEach(runs) { run in
                ForEach(run.points, id: \.t) { point in
                    LineMark(
                        x: .value("Time", date(point.t)),
                        y: .value("Modeled alertness", point.plotScore ?? 0),
                        series: .value("Run", "\(run.id)")
                    )
                    .foregroundStyle(Style.line)
                    .lineStyle(StrokeStyle(lineWidth: Style.lineWidth, dash: run.projected ? Style.projectedDash : []))
                    .interpolationMethod(.monotone)
                }
            }
            ForEach(doses) { dose in
                PointMark(x: .value("Recorded caffeine", date(dose.start)), y: .value("Score", 4))
                    .symbol(.triangle)
                    .symbolSize(50)
                    .foregroundStyle(Style.caffeine.opacity(dose.source == .sample ? 0.5 : 1))
            }
            ForEach(reactionMarkers.filter { $0.completedAt >= firstT && $0.completedAt <= lastT }) { test in
                PointMark(x: .value("Observed Reaction Test", date(test.completedAt)), y: .value("Observed rail", 0))
                    .symbol(.diamond)
                    .symbolSize(55)
                    .foregroundStyle(Style.reaction.opacity(test.sample ? 0.5 : 1))
            }
            if let bed = bedtimeEstimate, bed.bedtime.at >= firstT, bed.bedtime.at <= lastT {
                RuleMark(x: .value("Bedtime", date(bed.bedtime.at)))
                    .foregroundStyle(Style.bedtime)
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: Style.bedtimeDash))
                    .accessibilityHidden(true)
            }
            // The legend and the chart's summary say where now is; as its own
            // element this hairline was a 1 pt target.
            RuleMark(x: .value("Now", date(projection.capturedAt)))
                .foregroundStyle(Style.now)
                .lineStyle(StrokeStyle(lineWidth: 1))
                .accessibilityHidden(true)
            if let score = projection.current.plotScore {
                // The score is the card's headline; as a point it was a tiny target.
                PointMark(x: .value("Now", date(projection.capturedAt)), y: .value("Modeled alertness", score))
                    .symbolSize(70)
                    .foregroundStyle(Style.line)
                    .accessibilityHidden(true)
            }
            if let selected {
                RuleMark(x: .value("Selected", selected))
                    .foregroundStyle(Style.selection)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .accessibilityHidden(true)
            } else if highlight != projection.currentIndex, projection.points.indices.contains(highlight) {
                let point = projection.points[highlight]
                RuleMark(x: .value("Selected", date(point.t)))
                    .foregroundStyle(Style.selection)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: startDate...endDate)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            if isAccessibilityText {
                AxisMarks(values: [startDate, endDate]) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel(
                        anchor: value.index == 0 ? .topLeading : .topTrailing,
                        collisionResolution: .greedy(minimumSpacing: 8)
                    ) {
                        accessibilityEndpointLabel(value: value, windowStart: firstT, windowEnd: lastT)
                    }
                }
            } else {
                AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 8)) {
                        defaultStrideTickLabel(value: value, windowStart: firstT)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: isAccessibilityText ? [0, 100] : [0, 50, 100]) { value in
                AxisGridLine().foregroundStyle(Palette.separator)
                if let score = value.as(Int.self) {
                    AxisValueLabel {
                        Text("\(score)")
                            .font(.caption.monospacedDigit())
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                }
            }
        }
        .chartXSelection(value: $selected)
    }

    /// Shapes and dash patterns name each mark, so color is never the only
    /// cue. Each swatch uses its mark's own style, and only marks the chart
    /// draws are listed.
    private var legend: some View {
        var items: [ChartLegend.Item] = []
        if mode == .caffeine && timeline != nil {
            if let singleCurve = selectedDrinkCurve {
                let singleRuns = Self.drinkCurveRuns(singleCurve.points)
                if singleRuns.contains(where: { !$0.projected }) {
                    items.append(.init(title: "Selected drink", swatch: AnyView(Self.lineSwatch(color: Style.caffeineLine, dash: [], width: Style.selectedDrinkWidth))))
                }
                if singleRuns.contains(where: \.projected) {
                    items.append(.init(title: "Projected drink", swatch: AnyView(Self.lineSwatch(color: Style.caffeineLine, dash: Style.projectedDash, width: Style.selectedDrinkWidth))))
                }
                if !caffeineRuns.isEmpty {
                    items.append(.init(title: "All drinks", swatch: AnyView(Self.lineSwatch(color: Style.aggregateSubdued, dash: [], width: Style.subduedLineWidth))))
                }
            } else {
                if caffeineRuns.contains(where: { !$0.projected }) {
                    items.append(.init(title: "Modeled", swatch: AnyView(Self.lineSwatch(color: Style.caffeineLine, dash: []))))
                }
                if caffeineRuns.contains(where: \.projected) {
                    items.append(.init(title: "Projected", swatch: AnyView(Self.lineSwatch(color: Style.caffeineLine, dash: Style.projectedDash))))
                }
                if showSensitivity, timeline?.modelDetails.sensitivity != nil {
                    items.append(.init(title: "Faster/slower ref", swatch: AnyView(Self.lineSwatch(color: Style.sensitivity, dash: Style.sensitivityDash, width: 1))))
                }
            }
        } else {
            if runs.contains(where: { !$0.projected }) { items.append(.init(title: "Modeled", swatch: AnyView(Self.lineSwatch(color: Style.line, dash: [])))) }
            if runs.contains(where: \.projected) { items.append(.init(title: "Projected", swatch: AnyView(Self.lineSwatch(color: Style.line, dash: Style.projectedDash)))) }
        }
        let dotColor = (mode == .caffeine && timeline != nil) ? Style.caffeineLine : Style.line
        let showsNowDot: Bool = {
            if mode == .caffeine, let tl = timeline {
                if let singleCurve = selectedDrinkCurve { return tl.capturedAt >= singleCurve.drink.at }
                return tl.points.indices.contains(tl.currentIndex) && tl.points[tl.currentIndex].contributingCount > 0
            }
            return projection.current.plotScore != nil
        }()
        items.append(.init(title: "Now", swatch: AnyView(Rectangle().fill(Style.now).frame(width: 1).overlay {
            if showsNowDot { Circle().fill(dotColor).frame(width: 6, height: 6) }
        })))
        if (mode == .caffeine && !drinkMarkers.isEmpty) || (mode == .alertness && !doses.isEmpty) {
            items.append(.init(title: "Recorded caffeine", swatch: AnyView(
                Image(systemName: "triangle.fill").resizable().scaledToFit().frame(width: 10, height: 10).foregroundStyle(Style.caffeine)
            )))
        }
        if !sleepBands.isEmpty { items.append(.init(title: "Recorded sleep", swatch: AnyView(Rectangle().fill(Style.sleep)))) }
        let alertnessFirstT = projection.points.first?.t ?? projection.capturedAt
        let alertnessLastT = projection.points.last?.t ?? (alertnessFirstT + dayMs)
        let showsBedtime: Bool = {
            guard let bed = bedtimeEstimate else { return false }
            if mode == .caffeine && timeline != nil { return true }
            return bed.bedtime.at >= alertnessFirstT && bed.bedtime.at <= alertnessLastT
        }()
        if showsBedtime {
            items.append(.init(title: "Bedtime", swatch: AnyView(Rectangle().fill(Style.bedtime).frame(width: 2))))
        }
        let showsReactions: Bool = {
            if mode == .caffeine && timeline != nil { return !reactionMarkers.isEmpty }
            return reactionMarkers.contains { $0.completedAt >= alertnessFirstT && $0.completedAt <= alertnessLastT }
        }()
        if showsReactions {
            items.append(.init(title: "Observed reaction test", swatch: AnyView(
                Image(systemName: "diamond.fill").resizable().scaledToFit().frame(width: 10, height: 10).foregroundStyle(Style.reaction)
            )))
        }
        return ChartLegend(items: items, prominence: .emphasized)
    }

    private static func lineSwatch(color: Color = Style.line, dash: [CGFloat], width: CGFloat = Style.lineWidth) -> some View {
        Path { path in path.move(to: CGPoint(x: 0, y: 6)); path.addLine(to: CGPoint(x: 18, y: 6)) }
            .stroke(color, style: StrokeStyle(lineWidth: width, dash: dash))
    }

    var observations: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            if snapshot.observations.isEmpty && snapshot.reactions.isEmpty {
                Text("No sleep or caffeine recorded in this window.").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            ForEach(snapshot.observations) { item in
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text(item.kind == .sleep
                         ? "Sleep · \(text.clockTime(item.start)) – \(text.clockTime(item.end)) · \(formatHoursMinutes(durationMs: item.end - item.start))"
                         : "Caffeine · \(numberText(item.mg ?? 0)) mg · \(text.clockTime(item.start))")
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                    Text(sourceLabel(item.source)).font(Typography.source).foregroundStyle(Palette.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(snapshot.reactions) { test in
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text("Observed Reaction Test · \(test.score)\(test.displayLabel.map { " · \($0)" } ?? "") · \(text.clockTime(test.completedAt))")
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                    Text(test.sample ? "Sample Data" : "Recorded").font(Typography.source).foregroundStyle(Palette.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func sourceLabel(_ source: EnergyInputSource) -> String {
        switch source {
        case .manual: "Manual"
        case .health: "Health · read-only"
        case .sample: "Sample Data"
        }
    }
}

/// What the curve means for the day, up front: when modeled energy is
/// highest and lowest, and how now compares with the past week.
struct EnergyOutlookView: View {
    let outlook: EnergyOutlook
    let text: DateText
    var clock: LocalClock = .current
    @Environment(\.locale) private var locale
    var compact = false

    var body: some View {
        let lines = outlook.lines(text: text)
        if !lines.isEmpty {
            let scope = outlook.scopeSummary(clock: clock, locale: locale)
            VStack(alignment: .leading, spacing: compact ? Metrics.xxs : Metrics.xs) {
                if !compact { Text(EnergyOutlook.summaryTitle).font(Typography.label).foregroundStyle(Palette.textSecondary) }
                if !compact, !scope.isEmpty {
                    Text(scope)
                        .font(Typography.source)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    // The line says highest or lowest; the arrow is decoration.
                    Label { Text(line) } icon: { Image(systemName: symbol(index, line)).accessibilityHidden(true) }
                        .font((compact ? Font.footnote : Typography.evidence).monospacedDigit())
                        .foregroundStyle(compact ? Palette.textSecondary : Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if outlook.includesSample {
                    SampleDataBadge()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("assistant-energy-outlook")
        }
    }

    private func symbol(_ index: Int, _ line: String) -> String {
        if line.hasPrefix("Highest") { return "arrow.up.right" }
        if line.hasPrefix("Lowest") { return "arrow.down.right" }
        return "calendar.badge.clock"
    }
}

/// Consolidated provenance, model breakdown, and limitations for "Your energy signals",
/// shown behind a single unobtrusive info button instead of three inline disclosures.
struct EnergyInfoSheet: View {
    let card: AssistantCard
    let text: DateText
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.lg) {
                    let recorded = card.metrics.filter { $0.id != "alertness" }
                    if !recorded.isEmpty {
                        VStack(alignment: .leading, spacing: Metrics.xs) {
                            SectionLabel(text: "What’s recorded")
                            Card {
                                ForEach(Array(recorded.enumerated()), id: \.element.id) { index, metric in
                                    EnergyMetricHero(item: metric)
                                    if index < recorded.count - 1 { Divider() }
                                }
                            }
                        }
                    }
                    if let snapshot = card.energy {
                        VStack(alignment: .leading, spacing: Metrics.xs) {
                            SectionLabel(text: AlertnessExplanation.title)
                            Card {
                                EnergyEvidenceSections(
                                    snapshot: snapshot,
                                    text: text,
                                    showsRecordedByYou: !snapshot.checkIns.isEmpty || !snapshot.reactions.isEmpty,
                                    explainsScore: true
                                )
                            }
                        }
                        VStack(alignment: .leading, spacing: Metrics.xs) {
                            SectionLabel(text: "Method & Limits")
                            Card {
                                Text(EnergyExplainer.meaning)
                                    .font(.footnote)
                                    .foregroundStyle(Palette.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(snapshot.estimate.limitations, id: \.self) { limitation in
                                    Text(limitation.text)
                                        .font(.footnote)
                                        .foregroundStyle(Palette.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: Metrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(Metrics.lg)
            }
            .background(Palette.screen)
            .navigationTitle("About Energy Signals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("assistant-energy-info-done")
                }
            }
        }
        .pageSizedSheet()
    }
}

enum EnergyExplainer {
    /// "What this means", in plain words.
    static let meaning = "Aurora estimates your alertness from 0 to 100 using your recorded sleep, caffeine and the time of day. Higher means more alert. After now, the line assumes you add no more sleep or caffeine."
}

/// Unobtrusive consolidated model details, limits, and primary literature links
/// shown inside the single "Model details" disclosure on the timeline card.
struct ProjectionModelDetailsContent: View {
    let snapshot: EnergySnapshot
    let text: DateText
    var onOpenSheet: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            if let details = snapshot.caffeineTimeline?.modelDetails {
                caffeineSection(details)
            }
            alertnessSection
            if let onOpenSheet {
                Button("Bedtime & sensitivity settings", action: onOpenSheet)
                    .buttonStyle(.auroraSecondary)
                    .accessibilityIdentifier("timeline-model-details")
            }
        }
        .padding(.top, Metrics.xs)
    }

    private func caffeineSection(_ details: CaffeineModelDetails) -> some View {
        let citations = uniqueCitations(from: details.assumptions)
        return VStack(alignment: .leading, spacing: Metrics.xs) {
            SectionLabel(text: "Caffeine model")
            Text("\(details.provenance.halfLifeSource) · \(details.provenance.absorptionMode)")
                .font(Typography.source).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(details.estimateNotice)
                .font(.footnote).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(details.assumptions) { assumption in
                VStack(alignment: .leading, spacing: 2) {
                    Text(assumption.title).font(Typography.label.weight(.semibold))
                    Text(assumption.summary).font(.footnote).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Limit: \(assumption.limit)").font(.footnote).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !citations.isEmpty {
                SectionLabel(text: "Primary sources")
                ForEach(citations) { citation in
                    if let raw = citation.url, let url = URL(string: raw) {
                        Link(destination: url) {
                            Label {
                                Text(citation.shortLabel)
                            } icon: {
                                Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Palette.tint)
                            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
        }
    }

    private var alertnessSection: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            SectionLabel(text: "Alertness curve")
            Text(EnergyExplainer.meaning)
                .font(.footnote).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            EnergyEvidenceSections(snapshot: snapshot, text: text, showsRecordedByYou: false)
        }
    }

    private func uniqueCitations(from assumptions: [CaffeineModelDetails.Assumption]) -> [CaffeineModelDetails.Citation] {
        var seen: Set<String> = []
        var list: [CaffeineModelDetails.Citation] = []
        for citation in assumptions.flatMap(\.citations) where seen.insert(citation.id).inserted {
            list.append(citation)
        }
        return list
    }
}
