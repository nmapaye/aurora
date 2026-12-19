import AuroraCore
import Foundation
import Testing
@testable import Aurora

/// One dose and one authorized Health action per save. Exercise both
/// deterministic logging and the paths that must wait for confirmation.
@MainActor
@Suite struct SavePolicyAppTests {
    let root: URL
    let health = ScriptedHealth()
    let model: AppModel
    let assistant: AssistantModel

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-save-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("Support/Aurora", isDirectory: true)
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        model = AppModel(
            clock: LocalClock(timeZone: TimeZone(identifier: "America/Los_Angeles")!),
            health: health,
            reminders: ReminderService(backend: DailyReminderSyncTests.ScriptedBackend()),
            makeStore: { StateStore(directory: directory) },
            legacy: { LegacyImport(documents: docs) }
        )
        model.load()
        _ = model.completeOnboarding()
        _ = await model.setHealthChoice(.writeCaffeine, enabled: true)
        assistant = AssistantModel(
            calendars: CalendarService(providers: [], defaults: UserDefaults(suiteName: UUID().uuidString)!),
            makeStore: { ConversationStore(directory: directory) }
        )
        await assistant.start(app: model)
        assistant.intelligenceOffOverride = true
    }

    private func settleHealth() async {
        await model.waitForHealthExports()
        await model.healthSync.runPendingActions()
    }
    private func own(_ dose: Dose) -> String { HealthOrigin.syncIdentifier(forDoseID: dose.id) }

    private func expectNothingWritten() async {
        #expect(model.state.doses.isEmpty)
        await settleHealth()
        #expect(health.savedSyncIdentifiers.isEmpty)
    }

    /// Instant: one dose, its sample, a receipt; Undo removes it and deletes only its sample.
    private func expectInstantThenUndo() async throws {
        #expect(model.state.doses.count == 1)
        let dose = try #require(model.state.doses.first)
        await settleHealth()
        #expect(health.savedSyncIdentifiers == [own(dose)])
        #expect(assistant.pendingDraft == nil)
        let receipt = try #require(assistant.conversation.messages.last { $0.card?.kind == .receipt })
        #expect(receipt.card?.title == "Caffeine saved" && receipt.card?.recordID == dose.id)
        assistant.undoReceipt(receipt, app: model)
        #expect(model.state.doses.isEmpty)
        await settleHealth()
        #expect(health.deletedSyncIdentifiers == [own(dose)])
    }

    @Test func defaultSavesTypedDrinks() { #expect(assistant.savePolicySetting == .typedDrinks) }

    @Test(arguments: ["1 coffee", "coffee", "energy drink", "I had an espresso", "8oz coffee", "espresso 64mg"])
    func singleDrinkSavesAndUndoes(_ drink: String) async throws {
        assistant.send(drink, app: model)
        try await expectInstantThenUndo()
    }

    @Test func noSilentWriteForUncertainAmounts() async {
        for input in ["coffee 500mg", "coffee 5000mg", "coffee 0mg", "coffee -20mg", "coffee 1.5mg", "2 coffees", "coffee?", "no coffee", "Starbucks venti", "a big one"] {
            assistant.send(input, app: model)
            #expect(model.state.doses.isEmpty, "\(input)")
        }
        await expectNothingWritten()
    }

    @Test func restoresUnfinishedDrinkWithoutSaving() async throws {
        assistant.send("Log caffeine", app: model)
        await assistant.waitForCurrentRequest()
        assistant.updateDrink { $0.source = "Latte"; $0.mg = "092" }
        let id = try #require(assistant.pendingMessageID)
        let directory = root.appendingPathComponent("Support/Aurora", isDirectory: true)
        let recovery = directory.appendingPathComponent(ConversationStore.draftFile)
        #expect(FileManager.default.fileExists(atPath: recovery.path))
        let other = AssistantModel(calendars: CalendarService(providers: [], defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                   makeStore: { ConversationStore(directory: directory) })
        await other.start(app: model)
        #expect(other.pendingDraft == nil)
        other.resumeDrink(id, app: model)
        #expect(other.pendingDraft?.source == "Latte" && other.pendingDraft?.mg == "092")
        await expectNothingWritten()
        other.saveDose(app: model)
        #expect(!FileManager.default.fileExists(atPath: recovery.path))
        #expect(model.state.doses.map(\.mg) == [92])
        #expect(!other.conversation.messages.contains { $0.id == id })
    }

    @Test func manualNameAloneLogsOnceOnSubmit() async throws {
        await assistant.handle(.logCaffeine, input: "Log caffeine", app: model)
        assistant.updateDrink { $0.source = "12oz coffee" }
        #expect(assistant.submitNamedDrink(app: model))
        #expect(!assistant.submitNamedDrink(app: model))
        #expect(model.state.doses.map(\.mg) == [142])
        try await expectInstantThenUndo()
    }

    @Test func changedTimeRetiresOldUndo() throws {
        assistant.send("1 coffee", app: model)
        let original = try #require(assistant.conversation.messages.last)
        let dose = try #require(model.state.doses.first)
        var draft = CaffeineLog.editDraft(for: dose)
        draft.timestamp -= dayMs
        model.correctDose(id: dose.id, with: draft)
        assistant.reconcileReceipts(app: model)
        #expect(assistant.conversation.messages.last?.card?.state == .expired)
        assistant.undoReceipt(original, app: model)
        #expect(model.state.doses.map(\.timestamp) == [draft.timestamp])
        #expect(assistant.failure == nil)
    }

    @Test func deterministicDrinkPrecedesModelAndSizeFollowUpReplaces() async throws {
        assistant.intelligenceOffOverride = false
        assistant.extractLocalDrink = { _ in Issue.record("No model needed"); throw CancellationError() }
        assistant.send("energy drink", app: model)
        let dose = try #require(model.state.doses.first)
        #expect(dose.mg == 160)
        assistant.send("a big one", app: model)
        #expect(assistant.databaseLookup?.replacing == dose.id)
        #expect(model.state.doses == [dose])
    }

    @Test func interruptedRunLeavesOneRestartNotice() async throws {
        let key = AssistantModel.reactionInProgressKey
        let directory = root.appendingPathComponent("Support/Aurora", isDirectory: true)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let other = AssistantModel(calendars: CalendarService(providers: [], defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                   makeStore: { ConversationStore(directory: directory) })
        await other.start(app: model)
        let notice = try #require(other.conversation.messages.last?.card)
        #expect(notice.kind == .reaction && notice.title == "Test interrupted")
        #expect(!UserDefaults.standard.bool(forKey: key))
        #expect(model.state.vigilanceSessions.isEmpty)
    }

    @Test func zeroValidTapsNeverCount() {
        let run = Vigilance.buildSession(id: "invalid", startedAt: model.now - 30000, completedAt: model.now,
                                         trials: [.init(cueAt: model.now - 2000, reactionMs: 1500)], falseStarts: [])
        #expect(run.validReactionCount == 0)
        model.saveReactionTest(run, hasTimedResponse: true)
        #expect(model.state.vigilanceSessions.isEmpty)
        let empty = Insights.reactionSignal(sessions: [], now: model.now, clock: model.clock, text: model.text)
        let old = Insights.reactionSignal(sessions: [run], now: model.now, clock: model.clock, text: model.text)
        #expect(old == empty)
    }

    // Typed entries.

    @Test func confirmTypedEntryWritesNothingBeforeSave() async throws {
        assistant.savePolicySetting = .confirm
        assistant.send("espresso 64mg", app: model)
        #expect(assistant.pendingDraft?.mg == "64")
        await expectNothingWritten()
        assistant.saveDose(app: model)
        try await expectInstantThenUndo()
    }

    @Test func instantTypedEntryWithItsOwnMgSavesOnceWithUndo() async throws {
        assistant.savePolicySetting = .instant
        assistant.send("espresso 64mg", app: model)
        #expect(model.state.doses.first?.mg == 64 && model.state.doses.first?.source == "Espresso")
        try await expectInstantThenUndo()
    }

    @Test func instantTypedChipSizeSavesOnceWithUndo() async throws {
        assistant.savePolicySetting = .instant
        assistant.send("8oz coffee", app: model)
        #expect(model.state.doses.first?.mg == 95)
        try await expectInstantThenUndo()
    }

    @Test func instantStillConfirmsDefaultsDatabaseAndScaledAmounts() async throws {
        assistant.savePolicySetting = .instant
        for text in ["coffee", "12oz latte", "tea", "celsius", "matcha"] {
            assistant.send(text, app: model)
            #expect(assistant.pendingDraft != nil, "\(text)")
            #expect(model.state.doses.isEmpty, "\(text)")
        }
        await expectNothingWritten()
    }

    // Repeat-drink "Log It".

    private func repeatPrompt(mg: Double? = nil) async -> (Dose, ConversationMessage) {
        model.tick()
        let yesterday = model.addCustomDose(.init(mg: "95", source: "Drip", timestamp: model.now - dayMs, note: ""))
        await settleHealth()
        let prompt = RepeatDrinks.Prompt(doseID: yesterday.id, source: "Drip", mg: mg ?? 95, yesterdayAt: yesterday.timestamp, dueAt: model.now)
        var card = AssistantCard(kind: .repeatDrink, capturedAt: model.now, title: "Did you have a Drip?", summary: "")
        card.repeatDrink = prompt
        let message = ConversationMessage(text: card.title, intent: .logCaffeine, suggestionKey: prompt.id, card: card)
        assistant.conversation.messages.append(message)
        return (yesterday, message)
    }

    @Test func confirmRepeatDrinkWritesNothingBeforeSave() async throws {
        let (yesterday, message) = await repeatPrompt()
        assistant.reviewRepeatDrink(message, app: model)
        #expect(model.state.doses.map(\.id) == [yesterday.id] && assistant.pendingDraft?.mg == "95")
    }

    @Test func instantRepeatDrinkExactCopySavesOnceWithUndo() async throws {
        assistant.savePolicySetting = .instant
        let (yesterday, message) = await repeatPrompt()
        assistant.reviewRepeatDrink(message, app: model)
        #expect(model.state.doses.count == 2)
        let dose = try #require(model.state.doses.first { $0.id != yesterday.id })
        #expect(dose.mg == 95 && dose.source == "Drip")
        await settleHealth()
        #expect(health.savedSyncIdentifiers == [own(yesterday), own(dose)])
        let receipt = try #require(assistant.conversation.messages.last { $0.card?.kind == .receipt })
        assistant.undoReceipt(receipt, app: model)
        #expect(model.state.doses.map(\.id) == [yesterday.id])
        await settleHealth()
        #expect(health.deletedSyncIdentifiers == [own(dose)])
    }

    @Test func instantRepeatDrinkThatIsNotAnExactCopyConfirms() async throws {
        assistant.savePolicySetting = .instant
        let (yesterday, message) = await repeatPrompt(mg: 120)
        assistant.reviewRepeatDrink(message, app: model)
        #expect(model.state.doses.map(\.id) == [yesterday.id] && assistant.pendingDraft?.mg == "120")
    }

    // Shortcuts always confirm.

    @Test func instantStillConfirmsTheLogDrinkShortcut() async throws {
        assistant.savePolicySetting = .instant
        var request = CaffeineReviewShortcut(); request.request(drink: .espresso)
        assistant.reviewCaffeineShortcut(&request, app: model, foreground: true, coveringWork: false)
        #expect(assistant.pendingDraft?.mg == "60")
        await expectNothingWritten()
    }
}
