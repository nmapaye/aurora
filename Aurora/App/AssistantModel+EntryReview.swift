import AuroraCore
import Foundation

extension AssistantModel {
    /// A saved receipt replaces its editor, so the conversation has exactly
    /// one editable status for each save (including subsequent removal).
    func retireEditor() {
        guard let id = pendingMessageID else { return }
        conversation.messages.removeAll { $0.id == id }
        activeCards.remove(id)
        cardFocus(id, focused: false)
        pendingMessageID = nil
    }

    func resumeDrink(_ id: UUID, app: AppModel) {
        guard !processing, pendingMessageID == nil,
              let card = conversation.messages.first(where: { $0.id == id })?.card,
              card.kind == .caffeineDraft, card.state == .expired, let draft = card.unfinishedDrink else { return }
        expireDraft()
        app.tick()
        pendingDraft = draft
        pendingMessageID = id
        activeCards.insert(id)
        updateCard(id) {
            $0.state = .ready
            $0.summary = "Check the original time and amount before saving."
        }
        captureDraft(app: app)
    }

    /// Return in the manual source field can submit a complete drink too.
    /// Keep explicit amounts, edited times, recovered drafts and reviews intact.
    func submitNamedDrink(app: AppModel) -> Bool {
        guard followsDrinkClock, !reviewingLocalDrink, let draft = pendingDraft, draft.mg.isEmpty,
              !draft.source.isEmpty, !processing else { return false }
        app.tick()
        guard let entry = TypedDrinkEntry.direct(draft.source, db: CaffeineDatabase.bundled, now: app.now, clock: app.clock),
              SavePolicy.directDrink(entry, now: app.now, setting: savePolicySetting) == .instantWithUndo else { return false }
        typedEntry = entry
        if entry.timeStated { followsDrinkClock = false }
        updateDrink {
            $0.mg = entry.draft.mg
            $0.source = entry.draft.source
            $0.timestamp = entry.draft.timestamp
        }
        saveDose(app: app)
        return true
    }

    func handleDrinkSize(_ input: String, app: AppModel) -> Bool {
        let words = input.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
        if ["starbucks venti", "starbucks grande", "starbucks tall"].contains(words) {
            append("Which Starbucks drink was it? Choose the drink and size to check the amount.")
            databaseLookup = .init(phrase: "Starbucks", timestamp: app.now)
            return true
        }
        guard ["a big one", "a large one", "a small one", "a bigger one", "a medium one"].contains(words) else { return false }
        if pendingDraft != nil {
            append("Which size was it? Enter the amount from the label or pick the closest serving on your open drink.")
        } else if let card = conversation.messages.dropLast().last?.card, card.kind == .receipt,
                  card.recordKind == "caffeine", card.state == .saved, let id = card.recordID,
                  let dose = app.state.doses.first(where: { $0.id == id }), CaffeineLog.isEditable(dose) {
            append("Choose the drink and size to update that entry. This won’t add a second drink.")
            databaseLookup = .init(phrase: dose.source == "Drip" ? "coffee" : dose.source ?? "", timestamp: dose.timestamp, replacing: id)
        } else {
            append("Which drink and size did you have? Try “12 oz coffee” or choose a serving.")
            databaseLookup = .init(phrase: "", timestamp: app.now)
        }
        return true
    }

    /// A history edit invalidates the old undo authorization. Keep the
    /// original snapshot, explicitly labeled, and never retarget its Undo.
    func reconcileReceipts(app: AppModel) {
        let indices = conversation.messages.indices.filter {
            guard let c = conversation.messages[$0].card else { return false }
            return c.kind == .receipt && c.state == .saved && (c.recordKind == "caffeine" || c.recordKind == "sleep")
        }
        guard !indices.isEmpty else { return }
        let records = AssistantCards.make(.history, state: app.state, now: app.now, clock: app.clock, text: app.text).records
        let current = Dictionary(records.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for i in indices {
            guard var card = conversation.messages[i].card, let original = card.records.first else { continue }
            let record = current[original.identity]
            guard record?.revision != original.revision else { continue }
            card.state = record == nil ? .undone : .expired
            card.title = record == nil ? "Entry removed" : "Earlier version"
            card.summary = record == nil ? "" : "This entry changed. See the latest details in your records."
            conversation.messages[i].card = card
            conversation.messages[i].text = card.title
            changed = true
        }
        if changed { save() }
    }
}
