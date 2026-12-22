import AuroraCore
import SwiftUI

/// Model details, bedtime selector, illustrative faster/slower sensitivity,
/// and primary literature citations behind Aurora's bedtime caffeine estimate.
struct CaffeineModelDetailsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var showSensitivity = false
    @State private var pickerDate = Date()
    @State private var occurrence: CutoffScenario.Occurrence = .first
    @State private var initializedPicker = false

    private var summary: CaffeineTimeline.BedtimeSummary {
        CaffeineTimeline.bedtimeSummary(
            state: app.state,
            now: app.now,
            clock: app.clock,
            bedtimeOccurrence: occurrence
        )
    }

    private var rawResolution: BedtimeResolution {
        let known = EnergyProjection.knownRecords(doses: app.state.doses, sleeps: app.state.sleeps, at: app.now)
        return CaffeineTimeline.resolveBedtime(
            plannedMinute: app.state.prefs.validPlannedBedtimeMinute,
            occurrence: nil,
            sleeps: known.sleeps,
            now: app.now,
            clock: app.clock
        )
    }

    var body: some View {
        let current = summary
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.md) {
                    estimateCard(current)
                    bedtimeCard(current)
                    provenanceCard(current.modelDetails)
                    if let sensitivity = current.modelDetails.sensitivity {
                        sensitivityCard(current, sensitivity: sensitivity)
                    }
                    assumptionsCard(current.modelDetails)
                }
                .padding(Metrics.md)
                .frame(maxWidth: Metrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.modalBackground)
            .navigationTitle("Caffeine model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("model-details-done")
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear { syncPickerFromPrefs() }
    }

    private func estimateCard(_ current: CaffeineTimeline.BedtimeSummary) -> some View {
        Card {
            SectionLabel(text: "Estimated caffeine at bedtime")
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    Text(current.bedtimeEstimate?.valueText ?? fallbackValue(current.bedtimeResolution))
                        .font(Typography.heroValue).monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 0)
                    if current.includesSample { SampleDataBadge() }
                }
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    Text(current.bedtimeEstimate?.valueText ?? fallbackValue(current.bedtimeResolution))
                        .font(Typography.heroValue).monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    if current.includesSample { SampleDataBadge() }
                }
            }
            if let bedtime = current.bedtimeResolution.resolvedBedtime {
                Text("\(app.text.clockTime(bedtime.at)) · \(current.bedtimeResolution.provenanceText)")
                    .font(Typography.label).foregroundStyle(Palette.textSecondary)
            } else {
                Text(current.bedtimeResolution.provenanceText)
                    .font(Typography.label).foregroundStyle(Palette.textSecondary)
            }
            detailRow("Estimated active now", current.activeNowText)
            Text(current.modelDetails.estimateNotice)
                .font(.footnote).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bedtimeCard(_ current: CaffeineTimeline.BedtimeSummary) -> some View {
        Card {
            SectionLabel(text: "Planned bedtime")
            DatePicker("Bedtime", selection: $pickerDate, displayedComponents: .hourAndMinute)
                .environment(\.timeZone, app.clock.timeZone)
                .accessibilityIdentifier("model-details-bedtime-picker")
            if case .skipped = current.bedtimeResolution {
                Label("That clock time is skipped by a clock change tonight.", systemImage: StatusTone.warning.symbol)
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .repeated(_, let first, let second, _) = rawResolution {
                Text("Clocks repeat this time tonight (\(app.text.clockTime(first)) and \(app.text.clockTime(second))).")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Occurrence", selection: $occurrence) {
                    Text("First").tag(CutoffScenario.Occurrence.first)
                    Text("Second").tag(CutoffScenario.Occurrence.second)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("model-details-occurrence-picker")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.sm) {
                    useBedtimeButton
                    if app.state.prefs.validPlannedBedtimeMinute != nil { clearBedtimeButton }
                }
                VStack(spacing: Metrics.xs) {
                    useBedtimeButton
                    if app.state.prefs.validPlannedBedtimeMinute != nil { clearBedtimeButton }
                }
            }
        }
    }

    private var useBedtimeButton: some View {
        Button("Use Bedtime") {
            let parts = app.clock.calendar.dateComponents([.hour, .minute], from: pickerDate)
            let minute = (parts.hour ?? 23) * 60 + (parts.minute ?? 0)
            app.tick()
            app.setPrefs { $0.plannedBedtimeMinute = minute }
        }
        .buttonStyle(.auroraPrimary)
        .accessibilityIdentifier("model-details-save-bedtime")
    }

    private var clearBedtimeButton: some View {
        Button("Use Recent Sleep") {
            app.tick()
            app.setPrefs { $0.plannedBedtimeMinute = nil }
        }
        .buttonStyle(.auroraSecondary)
        .accessibilityIdentifier("model-details-clear-bedtime")
    }

    private func provenanceCard(_ details: CaffeineModelDetails) -> some View {
        Card {
            SectionLabel(text: "Model inputs & version")
            detailRow("Model version", details.modelVersion)
            detailRow("Half-life", details.provenance.halfLifeSource)
            detailRow("Onset", details.provenance.absorptionMode)
            detailRow("Bedtime source", details.provenance.bedtimeSource)
            detailRow("Known drinks", countsSummary(details.provenance))
            if details.provenance.excludedFutureDoseCount > 0 {
                Text("\(details.provenance.excludedFutureDoseCount) future-dated entries are excluded from this snapshot.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func sensitivityCard(
        _ current: CaffeineTimeline.BedtimeSummary,
        sensitivity: CaffeineModelDetails.SensitivityReference
    ) -> some View {
        Card {
            SectionLabel(text: "Illustrative sensitivity")
            Toggle("Show faster/slower reference", isOn: $showSensitivity)
                .accessibilityIdentifier("model-details-sensitivity-toggle")
            if showSensitivity {
                if let estimate = current.bedtimeEstimate, !estimate.isNoRecord {
                    if let faster = estimate.fasterMg {
                        detailRow(
                            "Faster (\(numberText(sensitivity.fasterHalfLifeHours)) h)",
                            formattedMg(faster)
                        )
                    }
                    if let slower = estimate.slowerMg {
                        detailRow(
                            "Slower (\(numberText(sensitivity.slowerHalfLifeHours)) h)",
                            formattedMg(slower)
                        )
                    }
                } else {
                    Text("Faster: \(numberText(sensitivity.fasterHalfLifeHours)) h · Slower: \(numberText(sensitivity.slowerHalfLifeHours)) h")
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                Text(sensitivity.note)
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func assumptionsCard(_ details: CaffeineModelDetails) -> some View {
        Card {
            SectionLabel(text: "Assumptions & primary sources")
            ForEach(details.assumptions) { assumption in
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text(assumption.title).font(Typography.label.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                    Text(assumption.summary).font(.footnote).foregroundStyle(Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Limit: \(assumption.limit)").font(.footnote).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(assumption.citations) { citation in
                        citationRow(citation)
                    }
                }
                .padding(.vertical, Metrics.xxs)
            }
        }
    }

    @ViewBuilder private func citationRow(_ citation: CaffeineModelDetails.Citation) -> some View {
        if let raw = citation.url, let url = URL(string: raw) {
            Link(destination: url) {
                VStack(alignment: .leading, spacing: 2) {
                    Label { Text(citation.shortLabel) } icon: { Image(systemName: "arrow.up.right.square").accessibilityHidden(true) }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.tint)
                    Text(citation.fullCitation)
                        .font(Typography.source).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
        } else {
            Text(citation.fullCitation)
                .font(Typography.source).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                Text(label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
                Text(value).font(.subheadline.weight(.medium)).monospacedDigit().multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                Text(value).font(.subheadline.weight(.medium)).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func fallbackValue(_ resolution: BedtimeResolution) -> String {
        switch resolution {
        case .unset: "Set bedtime"
        case .skipped: "Clock skipped"
        case .repeated: "Pick occurrence"
        case .resolved: CaffeineAtTime.noRecordText
        }
    }

    private func formattedMg(_ mg: Double) -> String {
        let rounded = CaffeineAtTime.displayMg(mg)
        return rounded == 0 ? CaffeineAtTime.lessThanFiveText : "About \(rounded) mg"
    }

    private func countsSummary(_ p: CaffeineModelDetails.InputProvenance) -> String {
        var parts: [String] = []
        if p.manualDoseCount > 0 { parts.append("\(p.manualDoseCount) manual") }
        if p.healthDoseCount > 0 { parts.append("\(p.healthDoseCount) Health") }
        if p.sampleDoseCount > 0 { parts.append("\(p.sampleDoseCount) sample") }
        return parts.isEmpty ? "None recorded" : parts.joined(separator: " · ")
    }

    private func syncPickerFromPrefs() {
        guard !initializedPicker else { return }
        initializedPicker = true
        let minute = app.state.prefs.validPlannedBedtimeMinute
            ?? summary.bedtimeResolution.resolvedBedtime?.minuteOfDay
            ?? (23 * 60)
        var components = app.clock.calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: app.now / 1000))
        components.hour = minute / 60
        components.minute = minute % 60
        if let resolved = app.clock.calendar.date(from: components) {
            pickerDate = resolved
        }
    }
}
