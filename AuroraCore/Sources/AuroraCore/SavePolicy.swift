import Foundation

/// The default saves only a complete, deterministically recognized typed
/// drink. Photos, inferred values, repeats and shortcuts still need review.
public enum SavePolicy {
    public enum Setting: String, Codable, Sendable { case confirm, instant, typedDrinks }
    public enum Decision: Equatable, Sendable { case confirmCard, instantWithUndo }
    public enum Path: Equatable, Sendable { case photo, modelInferred, logDrinkShortcut, reviewDrinkShortcut }

    public static let defaultSetting: Setting = .typedDrinks

    /// A transcription check, not a recommended intake or daily limit.
    public static func needsAmountCheck(_ value: Double) -> Bool { value >= 400 }

    public static func needsReview(_ draft: CustomDoseDraft) -> Bool {
        let dose = CaffeineLog.patch(from: draft)
        return dose.source == nil || needsAmountCheck(dose.mg)
    }

    public static func directDrink(_ entry: TypedDrinkEntry.Entry, now: Millis, setting: Setting) -> Decision {
        guard setting == .typedDrinks, entry.amountSource != .none,
              !entry.draft.source.isEmpty, CaffeineLog.validate(entry.draft, now: now) == .valid,
              !needsAmountCheck(CaffeineLog.patch(from: entry.draft).mg) else { return .confirmCard }
        return .instantWithUndo
    }

    public static func decide(_ path: Path, setting: Setting) -> Decision { .confirmCard }

    public static func typedEntrySavePolicy(_ entry: TypedDrinkEntry.Entry, setting: Setting) -> Decision {
        guard setting == .instant else { return .confirmCard }
        switch entry.amountSource {
        case .typedMg, .chipSize:
            let named = !entry.draft.source.trimmingCharacters(in: .whitespaces).isEmpty
            return named && CaffeineLog.validate(entry.draft, now: entry.draft.timestamp) == .valid ? .instantWithUndo : .confirmCard
        case .quickAddDefault, .database, .scaled, .none:
            return .confirmCard
        }
    }

    /// `draft` is the card's draft as it stands; it must still be the copy.
    public static func repeatDrinkSavePolicy(_ prompt: RepeatDrinks.Prompt, doses: [Dose], draft: CustomDoseDraft, now: Millis,
                                             setting: Setting) -> Decision {
        guard setting == .instant, let recorded = doses.first(where: { $0.id == prompt.doseID }),
              CaffeineLog.isEditable(recorded), recorded.mg == prompt.mg, recorded.source == prompt.source,
              draft == RepeatDrinks.draft(prompt, now: now), CaffeineLog.validate(draft, now: now) == .valid else { return .confirmCard }
        return .instantWithUndo
    }
}
