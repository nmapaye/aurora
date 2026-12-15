import AuroraCore
import SwiftUI

enum DoseSheet: Identifiable, Hashable {
    case new
    case edit(Dose)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let dose): dose.id
        }
    }
}

/// One entry: amount, drink, full local date and time, and its source.
/// Sample entries are read-only and visibly quieter.
struct DoseRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let dose: Dose
    let onEdit: () -> Void

    var body: some View {
        let editable = CaffeineLog.isEditable(dose)
        let sample = RecordID.isSample(dose.id)
        let health = editable ? model.healthStatus(forDoseID: dose.id) : .notExported
        let zone = model.clock.timeZone.abbreviation(for: Date(timeIntervalSince1970: dose.timestamp / 1000)) ?? model.clock.timeZone.identifier
        // Beside the text, the source label leaves the drink name too narrow at accessibility sizes.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.xs))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Metrics.sm))
        let content = layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(CaffeineLog.title(dose))
                    .font(.headline)
                    .foregroundStyle(editable ? Palette.textPrimary : Palette.textSecondary)
                Text(model.text.fullDateTime(dose.timestamp) + " · " + zone)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
                if let note = CaffeineLog.displayNote(dose) {
                    Text(note).font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                if CaffeineLog.isEarlierAuroraCopy(dose) {
                    Text(CaffeineLog.earlierAuroraCopyNote).font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                if let value = health.value {
                    Text("Apple Health · \(value)")
                        .font(.footnote)
                        .foregroundStyle(health.needsAttention ? StatusTone.warning.foreground : Palette.textSecondary)
                }
            }
            if !stacked { Spacer(minLength: 0) }
            if sample {
                SampleDataBadge()
            } else {
                Text(CaffeineLog.sourceLabel(dose))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.textSecondary)
            }
            if editable && !stacked {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(Metrics.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        Group {
            if editable {
                Button(action: onEdit) { content }
                    .buttonStyle(.auroraPress)
                    .accessibilityHint("Edit or delete this entry")
            } else {
                content
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CaffeineLog.describe(dose, formatDateTime: { model.text.fullDateTime($0) + " " + zone }) + (health.value.map { ", Apple Health: \($0)" } ?? ""))
        .accessibilityAddTraits(editable ? .isButton : [])
    }
}
