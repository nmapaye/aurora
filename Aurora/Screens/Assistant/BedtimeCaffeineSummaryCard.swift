import AuroraCore
import SwiftUI

/// Lean main-screen summary for "Estimated caffeine at bedtime". Keeps assumptions
/// and literature citations one tap away behind "Model & sources".
struct BedtimeCaffeineSummaryCard: View {
    @Environment(AppModel.self) private var app
    let onOpenDetails: () -> Void
    let onOpenTimeline: () -> Void

    private var summary: CaffeineTimeline.BedtimeSummary {
        CaffeineTimeline.bedtimeSummary(state: app.state, now: app.now, clock: app.clock)
    }

    var body: some View {
        let current = summary
        Card {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    titleLabel
                    Spacer(minLength: 0)
                    heroValue(current)
                }
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    titleLabel
                    heroValue(current)
                }
            }
            subtitleRow(current)
            actionsRow
        }
        .accessibilityIdentifier("main-bedtime-caffeine")
    }

    private var titleLabel: some View {
        Text("Estimated caffeine at bedtime")
            .font(Typography.label.weight(.medium))
            .foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func heroValue(_ current: CaffeineTimeline.BedtimeSummary) -> some View {
        Text(heroText(current))
            .font(Typography.value).monospacedDigit()
            .foregroundStyle(Palette.textPrimary)
    }

    private func subtitleRow(_ current: CaffeineTimeline.BedtimeSummary) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.xs) {
                Text(subtitleText(current))
                    .font(Typography.source).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if current.includesSample { SampleDataBadge() }
            }
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(subtitleText(current))
                    .font(Typography.source).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if current.includesSample { SampleDataBadge() }
            }
        }
    }

    private var actionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.xs) {
                detailsButton
                timelineButton
            }
            VStack(spacing: Metrics.xs) {
                detailsButton
                timelineButton
            }
        }
    }

    private var detailsButton: some View {
        Button("Model & sources", action: onOpenDetails)
            .buttonStyle(.auroraSecondary)
            .accessibilityIdentifier("bedtime-caffeine-details")
    }

    private var timelineButton: some View {
        Button("Timeline", action: onOpenTimeline)
            .buttonStyle(.auroraSecondary)
            .accessibilityIdentifier("bedtime-caffeine-open-timeline")
    }

    private func heroText(_ current: CaffeineTimeline.BedtimeSummary) -> String {
        if let estimate = current.bedtimeEstimate { return estimate.valueText }
        switch current.bedtimeResolution {
        case .unset: return "Set bedtime"
        case .skipped: return "Clock skipped"
        case .repeated: return "Choose time"
        case .resolved: return CaffeineAtTime.noRecordText
        }
    }

    private func subtitleText(_ current: CaffeineTimeline.BedtimeSummary) -> String {
        if let bedtime = current.bedtimeResolution.resolvedBedtime {
            return "\(app.text.clockTime(bedtime.at)) · \(current.bedtimeResolution.provenanceText) · Estimate"
        }
        switch current.bedtimeResolution {
        case .unset: return "Choose a bedtime to estimate"
        case .skipped: return "Clocks skip bedtime tonight · Adjust in details"
        case .repeated: return "Clocks repeat bedtime tonight · Choose occurrence"
        case .resolved: return "Estimate"
        }
    }
}
