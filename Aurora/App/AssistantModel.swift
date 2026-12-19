import AuroraCore
import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class AssistantModel {
    var conversation = ConversationState()
    var processing = false
    var status = ""
    var failure: String?
    var pendingDraft: CustomDoseDraft?
    var followsDrinkClock = false
    private(set) var lastEntryReceipt: UUID?
    private(set) var lastEntrySave: ContinuousClock.Instant?

    /// The typed entry the open card was filled from (AI off), so the card
    /// can name where its amount came from until the person edits it.
    var typedEntry: TypedDrinkEntry.Entry?
    /// The shortcut chip that last filled the open caffeine draft.
    var shortcutProvenance: CaffeineShortcutProvenance?
    /// The open "Estimated Active Caffeine" follow-up card.
    var caffeineAtTimeID: UUID?
    var pendingMessageID: UUID?
    /// An open sleep review. Its times stay empty until the person adds them.
    var pendingSleep: ManualSleep.Entry?
    /// An open check-in review. Its id is fixed when the review opens.
    var pendingCheckIn: EnergyCheckInDraft?
    /// An open cutoff scenario's inputs, apart from its card's frozen result.
    var pendingCutoff: CutoffScenario.Input?
    /// A scenario reminder shown for review; nothing is scheduled until Save.
    var cutoffPreview: CutoffReminderPreview?
    /// The scenario reminder Save in flight. Closing or replacing the
    /// scenario clears it, so a late result can't act on newer state.
    var cutoffSaveOperation: UUID?
    /// Tests and the Design Gallery replace this; nil uses the app's ReminderService.
    /// Production follows the system zone as it changes; tests pin it.
    @ObservationIgnored var cutoffZone: () -> TimeZone = { TimeZone(identifier: TimeZone.autoupdatingCurrent.identifier) ?? .current }
    @ObservationIgnored var scheduleCutoffReminder: (@MainActor (CutoffScenario.ReminderContent) async -> ReminderService.ScenarioOutcome)?
    var activeCards: Set<UUID> = []
    var showSleepEntry = false
    var showCalendarSettings = false
    var showAssistantSettings = false
    var historySheet: AssistantIntent?
    /// Set when erase is confirmed in a sheet. The sheet closes first and the
    /// erase runs once it's gone: erasing swaps the conversation for setup,
    /// and tearing down a sheet's presenter while it's still up crashed
    /// iPadOS 26's focus system.
    private(set) var eraseRequested = false

    func requestErase() {
        eraseRequested = true
        historySheet = nil
        showAssistantSettings = false
    }

    /// Runs a requested erase; false when there was none to run.
    func takeEraseRequest() -> Bool {
        defer { eraseRequested = false }
        return eraseRequested
    }
    /// Set when Clear conversation is confirmed in settings. Like erase, it
    /// waits for the sheet to close, so the person sees the conversation go.
    private(set) var clearRequested = false

    func requestClear() {
        clearRequested = true
        showAssistantSettings = false
    }

    /// True once per confirmed clear.
    func takeClearRequest() -> Bool {
        defer { clearRequested = false }
        return clearRequested
    }
    /// Messages whose card has a text field with keyboard focus. Each card
    /// releases only its own entry, so a card losing focus after another
    /// gained it can't clear the other's. Interaction state, never saved.
    private(set) var focusedCards: Set<UUID> = []
    /// While true the composer inset keeps only its field, so the card's
    /// Save stays above the keyboard.
    var editingCardField: Bool { !focusedCards.isEmpty }

    func cardFocus(_ message: UUID, focused: Bool) {
        if focused { focusedCards.insert(message) } else { focusedCards.remove(message) }
    }

    func clearCardFocus() { focusedCards = [] }
    let calendars: CalendarService
    private let makeConversationStore: () throws -> ConversationStore
    private var store: ConversationStore?
    private var task: Task<Void, Never>?
    private var started = false
    private var requestID: UUID?
    /// The drink request a time or amount question is waiting on. Memory
    /// only, one reply only; never saved or shown.
    private var pendingDrinkQuestion: String?
    /// A typed drink waiting in the database chooser sheet.
    var databaseLookup: LocalDrinkUnderstanding.DatabaseLookup?
    private var storageReady = false
    private let appleModel = AppleIntentModel()
    private let onDeviceFeatures = AppleOnDeviceFeatures()
    private(set) var localDrinkReview = LocalDrinkReview()
    // Test seams for deterministic race/failure checks, never persisted.
    @ObservationIgnored var extractLocalDrink: ((String) async throws -> LocalDrinkUnderstanding.Evidence)?
    /// Tests can also exercise the explicit-review and legacy instant policies.
    @ObservationIgnored var savePolicySetting: SavePolicy.Setting = SavePolicy.defaultSetting
    /// Tests: forces the AI-off typed entry path regardless of the model.
    @ObservationIgnored var intelligenceOffOverride: Bool?
    /// Apple Intelligence is off (and no Mac development model or test
    /// extractor stands in): typed drink entries use `TypedDrinkEntry`.
    var intelligenceOff: Bool {
        intelligenceOffOverride ?? (!modelAvailable && !conversation.preferences.useMacModel && extractLocalDrink == nil)
    }
    @ObservationIgnored var composeLocalExplanation: ((GroundedLocalExplanation) async throws -> String)?
    var reviewingLocalDrink: Bool { localDrinkReview.proposal != nil }
    func waitForCurrentRequest() async { await task?.value }

    private var intentCache = IntentCache()
    private var cacheGeneration = 0

    init(calendars: CalendarService? = nil, makeStore: @escaping () throws -> ConversationStore = {
        ConversationStore(directory: try StateStore.live().directory)
    }) {
        // Created with the App, before the first frame: EventKit store and
        // the Google credential lookup run synchronously here.
        self.calendars = calendars ?? Signposts.measure("Launch.CalendarServiceInit") { CalendarService() }
        self.makeConversationStore = makeStore
        #if DEBUG
        scheduleCutoffReminder = Self.uiTestCutoffScheduler()
        extractLocalDrink = Self.uiTestDrinkExtractor()
        #endif
    }

    #if DEBUG
    /// UI tests on a simulator without Apple's on-device model: with
    /// `-AuroraUITestEchoDrinkEvidence` the extraction step returns the spans
    /// the deterministic parser found, so the typed-drink review (#79) runs end
    /// to end. Nil otherwise, and compiled out of Release.
    static func uiTestDrinkExtractor(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> ((String) async throws -> LocalDrinkUnderstanding.Evidence)? {
        guard arguments.contains("-AuroraUITestEchoDrinkEvidence") else { return nil }
        return { input in
            guard case .proposal(let proposal) = LocalDrinkUnderstanding.prepare(input, doses: [], now: AppModel.currentMillis(), clock: .current) else {
                throw AppleOnDeviceFeatures.FeatureFailure("No drink in this request.")
            }
            return proposal.evidence
        }
    }
    #endif

    /// Whether Apple's on-device model is ready, checked off the main thread.
    /// Views read this cached value: asking the system from a view body can
    /// block the main thread while its model service starts.
    private(set) var modelAvailable = false
    private var availabilityTask: Task<Void, Never>?

    func refreshModelAvailability() {
        guard availabilityTask == nil else { return }
        availabilityTask = Task { [weak self] in
            let available = await Task.detached(priority: .utility) {
                Signposts.measure("Assistant.ModelAvailability") { AppleIntentModel.available }
            }.value
            self?.modelAvailable = available
            self?.availabilityTask = nil
        }
    }

    var intelligenceName: String {
        if conversation.preferences.useMacModel { return "Mac local · \(conversation.preferences.macModel)" }
        return modelAvailable ? "On-device intelligence" : "Local quick actions · AI unavailable"
    }

    static let reactionInProgressKey = "aurora.reactionInProgress"

    func start(app: AppModel) async {
        guard !started else { return }
        started = true
        refreshModelAvailability()
        let interval = Signposts.signposter.beginInterval("Assistant.Start")
        defer { Signposts.signposter.endInterval("Assistant.Start", interval) }
        do {
            let store = try makeConversationStore()
            self.store = store
            conversation = try Signposts.measure("Assistant.ConversationLoad") {
                AppModel.launchedForUITestReset ? Self.uiTestConversation() : try store.load()
            }
            storageReady = true
            for index in conversation.messages.indices {
                if let card = conversation.messages[index].card {
                    if card.state == .loading {
                        conversation.messages[index].card?.state = .failed
                        conversation.messages[index].card?.summary = "This request didn't finish. Refresh for a current result."
                    } else if [.caffeineDraft, .sleepDraft, .calendar, .energyCheckIn, .cutoffScenario, .caffeineAtTime].contains(card.kind), card.state == .ready {
                        conversation.messages[index].card?.state = .expired
                    }
                }
            }
            reconcileReceipts(app: app)
            if UserDefaults.standard.bool(forKey: Self.reactionInProgressKey) {
                UserDefaults.standard.removeObject(forKey: Self.reactionInProgressKey)
                var card = AssistantCards.make(.reaction, state: app.state, now: app.now, clock: app.clock, text: app.text)
                card.title = "Test interrupted"
                card.summary = "Your unfinished test wasn’t saved. Start again when you’re ready."
                appendCard(card, intent: .reactionTest)
            }
            // A new conversation opens on a short welcome, not the full list
            // of capabilities: that stays one "What can you do?" away.
            if conversation.messages.isEmpty {
                appendCard(AssistantCards.make(.welcome, state: app.state, now: app.now, clock: app.clock, text: app.text))
            }
            if app.state.isWalkthroughPending { app.completeWalkthrough() }
            await Signposts.measureAsync("Assistant.CalendarListRefresh") { await calendars.refreshCalendars() }
            await foreground(app: app)
        } catch {
            Signposts.lifecycle.error("conversation storage did not open")
            failure = "Your conversation couldn't be opened. It has been preserved. Records and native tools remain available."
        }
    }

    func prepareForInput() {
        guard !processing, !conversation.preferences.useMacModel else { return }
        // Runs as the keyboard appears; times the synchronous part only.
        Signposts.measure("Assistant.Prewarm") { appleModel.prewarm(available: modelAvailable) }
    }

    func releaseWarmResources() {
        appleModel.releasePreparedSession()
        intentCache.clear()
        cacheGeneration += 1
    }

    /// Empty for UI tests, or with `-AuroraUITestLongConversation` more
    /// messages than the conversation shows at first. Empty in Release.
    static func uiTestConversation(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> ConversationState {
        var state = ConversationState()
        #if DEBUG
        if arguments.contains("-AuroraUITestLongConversation") {
            state.messages = (1...70).map { ConversationMessage(text: "Earlier message \($0)", isUser: $0.isMultiple(of: 2)) }
        }
        #endif
        return state
    }

    /// With `app`, the cleared conversation opens on its welcome, as a new
    /// one does. False when the saved conversation couldn't be cleared.
    @discardableResult func clearConversation(app: AppModel? = nil) -> Bool {
        task?.cancel(); task = nil; requestID = nil; processing = false; status = ""
        var cleared = conversation; cleared.messages = []
        do { try store?.save(cleared) }
        catch { failure = "Couldn't clear the saved conversation. It has been preserved. Please retry."; return false }
        followsDrinkClock = false
        conversation = cleared; pendingDraft = nil; pendingSleep = nil; pendingCheckIn = nil
        typedEntry = nil; shortcutProvenance = nil
        localDrinkReview.cancel()
        closeCutoff()
        pendingMessageID = nil; activeCards = []; caffeineAtTimeID = nil
        releaseWarmResources()
        if let app { appendCard(AssistantCards.make(.welcome, state: app.state, now: app.now, clock: app.clock, text: app.text)) }
        do { try store?.removeMigrationSource() }
        catch { failure = "The conversation was cleared, but its migration source couldn't be removed. Please retry." }
        return true
    }

    func resetAfterErase() {
        task?.cancel(); task = nil; requestID = nil; processing = false; status = ""
        followsDrinkClock = false
        conversation = ConversationState(); pendingDrinkQuestion = nil; pendingDraft = nil; pendingSleep = nil; pendingCheckIn = nil
        typedEntry = nil; shortcutProvenance = nil
        localDrinkReview.cancel()
        closeCutoff()
        pendingMessageID = nil; activeCards = []; historySheet = nil; caffeineAtTimeID = nil
        showSleepEntry = false; showCalendarSettings = false; showAssistantSettings = false; clearCardFocus()
        releaseWarmResources(); calendars.resetAfterErase()
        failure = nil
    }

    func save() {
        guard storageReady else { return }
        do { try store?.save(conversation) }
        catch { failure = "Couldn't save the conversation. Your records have not been deleted. Please retry." }
    }
    func append(_ text: String, intent: AssistantIntent? = nil, user: Bool = false) {
        conversation.messages.append(.init(text: text, isUser: user, intent: intent))
        // Keep model prompts independent of transcript size; history remains local.
        save()
    }
    /// Foreground-only shortcut handoff. No model input or record/Health writer.
    /// Keep every existing review and in-flight operation; do not queue a later log.
    func reviewCaffeineShortcut(_ request: inout CaffeineReviewShortcut, app: AppModel, foreground: Bool, coveringWork: Bool) {
        let ready = foreground && app.phase == .ready && storageReady
        let occupied = coveringWork || !app.state.onboarding.completed || processing || pendingMessageID != nil
            || pendingDraft != nil || pendingSleep != nil || pendingCheckIn != nil
            || pendingCutoff != nil || cutoffSaveOperation != nil || localDrinkReview.request != nil
            || showSleepEntry || showCalendarSettings || showAssistantSettings || historySheet != nil
            || eraseRequested || clearRequested || editingCardField
        guard request.consume(ready: ready, hasOpenReview: occupied) else { return }
        app.tick()
        // Exactly the existing manual Log caffeine review; Save/Undo stay unchanged.
        // Log Drink prefills the drink it named; Review Drink starts empty.
        pendingDraft = request.drink.map { LogDrinkShortcut.reviewDraft($0, doses: app.state.doses, now: app.now) }
            ?? AssistantPlanner.caffeineDraft("Log caffeine", doses: app.state.doses, now: app.now, clock: app.clock)
        pendingMessageID = appendCard(AssistantCards.make(.caffeineDraft, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: .logCaffeine)
        captureDraft(app: app)
    }

    func send(_ input: String, app: AppModel) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !processing else { return }
        let completingQuestion = pendingDrinkQuestion != nil
        // "Now" after "When did you have this drink?" finishes that drink.
        if let original = pendingDrinkQuestion {
            pendingDrinkQuestion = nil
            if let combined = LocalDrinkUnderstanding.answering(original, with: text) { text = combined }
        }
        guard text.count <= 2000 else {
            append("Please shorten this request to one task. Nothing was saved.")
            return
        }
        let knownIntent = AssistantPlanner.explicitIntent(text)
        // Follow-up questions are routed in code first, AI on or off.
        let followUp = CaffeineQuestion.route(text)
        let correction = CaffeineAtTimeCard.correctionPhrase(text)
        let correctsFollowUp = correction != nil && pendingDraft == nil && localDrinkReview.request == nil
            && openCaffeineAtTimeCard(caffeineAtTimeID) != nil
        let useDrinkUnderstanding = !correctsFollowUp && (followUp == nil || followUp == .unsupported) && !intelligenceOff
            && LocalDrinkUnderstanding.shouldUnderstand(text, knownIntent: knownIntent)
        append(useDrinkUnderstanding ? "Log a drink · original text kept private" : text, user: true)
        // A generated review is immutable. Corrections must start a new full
        // request, never patch selected fields using the legacy manual parser.
        if localDrinkReview.request != nil {
            expireDraft()
            if ["actually", "correction", "make it", "it was"].contains(where: text.lowercased().hasPrefix) {
                append("Please state the complete single drink, caffeine amount and time again. Nothing was saved.")
                return
            }
        }
        if correctsFollowUp, let correction, correctCaffeineAtTime(correction, app: app) { return }
        // "Change the last entry to matcha": the chooser, then Save corrects
        // that dose in place (and Aurora's copy in Health).
        let bareEdit = LocalDrinkUnderstanding.isBareLastEntryEdit(text)
        if bareEdit || LocalDrinkUnderstanding.lastEntryCorrection(text, db: CaffeineDatabase.bundled) != nil, pendingDraft == nil {
            let named = LocalDrinkUnderstanding.lastEntryCorrection(text, db: CaffeineDatabase.bundled)
            app.tick()
            guard let target = LocalDrinkUnderstanding.correctionTarget(app.state.doses) else {
                append("There’s no caffeine entry of yours to change. Entries read from Apple Health are edited in Health.")
                return
            }
            expireDraft()
            append("Pick what it was. Saving updates your \(app.text.clockTime(target.timestamp)) entry instead of adding a new one.")
            databaseLookup = .init(phrase: named ?? target.source ?? "", timestamp: target.timestamp, replacing: target.id)
            return
        }
        if Welcome.isSmallTalk(text), pendingDraft == nil, localDrinkReview.request == nil {
            app.tick()
            append(Welcome.smallTalkReply(state: app.state, now: app.now, clock: app.clock, text: app.text))
            return
        }
        switch followUp {
        case .caffeineAt(let parsed)?:
            openCaffeineAtTime(parsed, question: text, app: app)
            return
        case .showCapabilities?:
            // Past amounts aren't answered yet: the standard capability list.
            expireDraft()
            appendCard(AssistantCards.make(.capabilities, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: .help)
            return
        case .clarify(let message)?:
            // An amount outside 1–1999 whole mg: ask again, nothing opens.
            append(message)
            return
        case .unsupported?, nil: break
        }
        // "How much caffeine does beer have?": a drink's caffeine, answered
        // from the bundled database in code, AI on or off. Never a draft.
        if followUp == nil, let answer = CaffeineContentQuestion.answer(text) {
            append(answer.message)
            return
        }
        // Route only self-contained statements. A clarification or a model's
        // reconstructed request must never become an automatic write.
        if savePolicySetting == .typedDrinks, !completingQuestion, knownIntent == nil || knownIntent == .logCaffeine,
           followUp == nil || followUp == .unsupported {
            app.tick()
            if handleDrinkSize(text, app: app) { return }
            if let entry = TypedDrinkEntry.direct(text, db: CaffeineDatabase.bundled, now: app.now, clock: app.clock) {
                if SavePolicy.directDrink(entry, now: app.now, setting: savePolicySetting) == .instantWithUndo {
                    expireDraft()
                    if let dose = addDose(entry.draft, app: app) {
                        failure = nil
                        receipt(recordID: dose.id, kind: "caffeine", app: app, title: "Caffeine saved",
                                detail: TypedDrinkEntry.receiptDescription(entry))
                    } else {
                        openTypedEntry(.entry(entry), app: app)
                        failure = app.mutationFailure ?? "Couldn’t save this drink. Review it and try again."
                    }
                    return
                }
                openTypedEntry(.entry(entry), app: app)
                return
            }
        }
        if let draft = pendingDraft, let corrected = AssistantPlanner.correctedDraft(draft, input: text, now: app.now, clock: app.clock),
           !text.lowercased().contains("i had"), !text.lowercased().contains("i drank") {
            if corrected.timestamp != draft.timestamp { followsDrinkClock = false }
            pendingDraft = corrected
            updateCard(pendingMessageID) {
                $0.summary = "Updated drink. Check the amount and time."
                $0.unfinishedDrink = corrected
            }
            return
        }
        if let checkInScale = pendingCheckIn?.scale, let correction = AssistantPlanner.checkInCorrection(text, scale: checkInScale) {
            switch correction {
            case .rating(let rating):
                pendingCheckIn?.rating = rating
                updateCard(pendingMessageID) { $0.summary = "Updated rating." }
            case .outOfScale:
                updateCard(pendingMessageID) { $0.summary = "Ratings run from \(checkInScale.range.lowerBound) to \(checkInScale.range.upperBound). Nothing changed." }
            }
            return
        }
        // Apple Intelligence off: a simple typed drink opens a filled entry
        // card; one it can't read gets a plain message and the manual card.
        if intelligenceOff, knownIntent == nil || knownIntent == .logCaffeine {
            app.tick()
            if let typed = TypedDrinkEntry.parse(text, db: CaffeineDatabase.bundled, now: app.now, clock: app.clock) {
                openTypedEntry(typed, app: app)
                return
            }
        }
        // Apple Intelligence on: any logged drink in the bundled database
        // opens the filled entry card rather than a follow-up question.
        if !intelligenceOff, knownIntent == nil || knownIntent == .logCaffeine {
            app.tick()
            switch LocalDrinkUnderstanding.databaseRoute(text, doses: app.state.doses, db: CaffeineDatabase.bundled, now: app.now, clock: app.clock) {
            case .entry(let entry)?:
                openTypedEntry(.entry(entry), app: app)
                return
            case .choose(let lookup)?:
                expireDraft()
                append("Pick the exact drink and size. Nothing is saved until you tap Save.")
                databaseLookup = lookup
                return
            case nil: break
            }
        }
        processing = true; status = "Understanding your request"; failure = nil
        let id = UUID(); requestID = id
        let generation = cacheGeneration
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.requestID == id { self.processing = false; self.status = ""; self.task = nil }
            }
            do {
                if useDrinkUnderstanding {
                    await self.understandDrink(text, request: id, app: app)
                    return
                }
                // Route words only; the request text is never recorded.
                var route = "explicit"
                let classifying = Signposts.signposter.beginInterval("Assistant.Classify")
                var classified = false
                // Also ends the interval on failure or Stop.
                defer { if !classified { Signposts.signposter.endInterval("Assistant.Classify", classifying, "\(route, privacy: .public) ended") } }
                var intent = knownIntent
                if intent == nil {
                    let source = self.conversation.preferences.useMacModel
                        ? "mac:\(self.conversation.preferences.macModel)" : "apple"
                    if let cached = self.intentCache.lookup(text, model: source) {
                        self.status = "Checking your request"
                        route = "cached"
                        intent = cached
                    } else if self.conversation.preferences.useMacModel {
                        self.status = "Asking your Mac’s local model"
                        route = "mac-local"
                        intent = try await MacIntentModel(model: self.conversation.preferences.macModel).classify(text)
                    } else {
                        self.status = "Using on-device intelligence"
                        route = "on-device"
                        intent = try await self.appleModel.classify(text)
                    }
                    try Task.checkCancellation()
                    if let intent, self.cacheGeneration == generation {
                        self.intentCache.insert(intent, text: text, model: source)
                    }
                }
                classified = true
                Signposts.signposter.endInterval("Assistant.Classify", classifying, "\(route, privacy: .public)")
                try Task.checkCancellation()
                guard self.requestID == id else { return }
                if intent == .logCaffeine, text.lowercased() != "log caffeine" {
                    // A classifier label alone cannot turn a question into a
                    // consumed-drink instruction or open a guessed manual draft.
                    self.append("To record a drink, state one drink you had, its caffeine amount and time, or choose manual Log caffeine.")
                } else {
                    await Signposts.measureAsync("Assistant.Card") { await self.handle(intent ?? .unsupported, input: text, app: app) }
                }
            } catch is CancellationError { }
            catch {
                guard self.requestID == id else { return }
                self.append((error as? LocalizedError)?.errorDescription ?? "I couldn't understand that locally. Try a quick action below.")
            }
        }
    }
    func cancel() {
        Signposts.event("Assistant.Cancel")
        task?.cancel(); task = nil; requestID = nil; processing = false; status = ""
        if localDrinkReview.request != nil { expireDraft() }
        for message in conversation.messages where message.card?.kind == .energy && message.card?.state == .loading {
            updateCard(message.id) { $0.state = .ready } // Keep the labeled deterministic snapshot, never late generated text.
        }
        append("Stopped. No proposed action was saved.")
    }
    /// Open review when the text does not qualify for an immediate save.
    func openTypedEntry(_ result: TypedDrinkEntry.Result, app: AppModel) {
        expireDraft()
        switch result {
        case .entry(let entry):
            pendingDraft = entry.draft
            typedEntry = entry
            shortcutProvenance = nil
        case .unreadable(let message):
            append(message)
            pendingDraft = AssistantPlanner.caffeineDraft("Log caffeine", doses: app.state.doses, now: app.now, clock: app.clock)
        }
        pendingMessageID = appendCard(AssistantCards.make(.caffeineDraft, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: .logCaffeine)
        captureDraft(app: app)
        // Instant only when the switch allows it for this exact entry; the
        // same Save then posts the receipt with Undo for that entry.
        if case .entry(let entry) = result, SavePolicy.typedEntrySavePolicy(entry, setting: savePolicySetting) == .instantWithUndo {
            saveDose(app: app)
        }
    }

    /// The entry card's source line (see `TypedDrinkEntry.sourceLine`).
    var draftSourceLine: String {
        guard let draft = pendingDraft else { return TypedDrinkEntry.manualSourceLine }
        if let shortcutProvenance, draft.mg == shortcutProvenance.mg, draft.source == shortcutProvenance.source {
            return shortcutProvenance.line + " · local time"
        }
        return TypedDrinkEntry.sourceLine(for: draft, entry: typedEntry)
    }

    /// Visible provenance for the caffeine entry card: suppresses the redundant
    /// "Manual · local time" line and strips trailing " · local time" from sourced lines.
    var visibleDraftProvenance: String? {
        let line = draftSourceLine
        guard line != TypedDrinkEntry.manualSourceLine else { return nil }
        let suffix = " · local time"
        return line.hasSuffix(suffix) ? String(line.dropLast(suffix.count)) : line
    }

    private func understandDrink(_ input: String, request id: UUID, app: AppModel) async {
        expireDraft()
        app.tick()
        switch LocalDrinkUnderstanding.prepare(input, doses: app.state.doses, now: app.now, clock: app.clock) {
        case .clarify(let question):
            if question == LocalDrinkUnderstanding.timeQuestion || LocalDrinkUnderstanding.asksForAmount(question) {
                pendingDrinkQuestion = input
            }
            append(question)
        case .proposal(let proposal):
            localDrinkReview.begin(id)
            status = "Understanding one drink on device"
            do {
                let extracted: LocalDrinkUnderstanding.Evidence
                if let extractLocalDrink { extracted = try await extractLocalDrink(input) }
                else { extracted = try await onDeviceFeatures.extract(input) }
                try Task.checkCancellation()
                guard requestID == id, localDrinkReview.request == id else { return }
                guard LocalDrinkUnderstanding.validate(extracted, against: proposal) else {
                    localDrinkReview.cancel()
                    append("I couldn't verify this drink's fields. Please use manual Log caffeine or state one drink, amount and time again.")
                    return
                }
                guard localDrinkReview.offer(proposal, request: id) else { return }
                pendingDraft = proposal.draft
                var card = AssistantCards.make(.caffeineDraft, state: app.state, now: app.now, clock: app.clock, text: app.text)
                card.timeZone = proposal.timeZone
                card.summary = "On-device proposal · " + proposal.provenance + " · " + proposal.timeZone
                pendingMessageID = appendCard(card, intent: .logCaffeine)
                captureDraft(app: app)
                // No autosave call exists. Save is the existing durable mutation boundary.
            } catch {
                guard requestID == id else { return }
                localDrinkReview.cancel()
                guard !Task.isCancelled else { return }
                append((error as? LocalizedError)?.errorDescription ?? "On-device understanding failed. Manual Log caffeine and quick actions still work.")
            }
        }
    }

    func handle(_ intent: AssistantIntent, input: String, app: AppModel) async {
        let generation = cacheGeneration
        app.tick()
        switch intent {
        case .logCaffeine:
            expireDraft()
            followsDrinkClock = input.lowercased() == "log caffeine"
            pendingDraft = AssistantPlanner.caffeineDraft(input, doses: app.state.doses, now: app.now, clock: app.clock)
            pendingMessageID = appendCard(AssistantCards.make(.caffeineDraft, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
            captureDraft(app: app)
        case .logSleep:
            expireDraft()
            // Only a usual night the person recorded may fill it; otherwise
            // both times start empty.
            pendingSleep = AssistantPlanner.usualNight(app.state.sleeps, now: app.now, clock: app.clock).map(ManualSleep.Entry.init) ?? ManualSleep.Entry()
            pendingMessageID = appendCard(AssistantCards.make(.sleepDraft, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
            captureDraft(app: app)
        case .explainEnergy, .weeklyTrends, .reactionTest, .history, .exports, .reminders:
            let kind: AssistantCard.Kind = switch intent {
            case .weeklyTrends: .trends
            case .reactionTest: .reaction
            case .history: .history
            case .exports: .exports
            case .reminders: .reminders
            default: .energy
            }
            var card = AssistantCards.make(kind, state: app.state, now: app.now, clock: app.clock, text: app.text)
            if kind == .reminders { card.metrics = reminderMetrics(app: app) }
            if intent == .explainEnergy, let estimate = card.energy?.estimate {
                let bundle = GroundedLocalExplanation(estimate: estimate)
                let request = requestID
                card.summary = bundle.fallback
                // There is nothing to compose when sleep is missing. Waiting
                // on model startup here locked the composer after first launch.
                guard composeLocalExplanation != nil || (estimate.modeledScore != nil && modelAvailable) else {
                    appendCard(card, intent: intent)
                    return
                }
                card.state = .loading
                let message = appendCard(card, intent: intent)
                do {
                    let generated: String
                    if let composeLocalExplanation { generated = try await composeLocalExplanation(bundle) }
                    else { generated = try await onDeviceFeatures.explain(bundle) }
                    try Task.checkCancellation()
                    guard generation == cacheGeneration, request == requestID else { return }
                    updateCard(message) { $0.summary = generated; $0.state = .ready }
                } catch {
                    guard generation == cacheGeneration, request == requestID else { return }
                    updateCard(message) {
                        $0.summary = bundle.fallback
                        $0.state = .ready
                    }
                }
            } else { appendCard(card, intent: intent) }
        case .briefing:
            status = "Preparing your recorded day"
            var card = AssistantCards.make(.briefing, state: app.state, now: app.now, clock: app.clock, text: app.text)
            card.state = .loading
            let messageID = appendCard(card, intent: intent)
            await calendars.refreshCalendars(); await calendars.refresh()
            guard generation == cacheGeneration else { return }
            guard !Task.isCancelled else { updateCard(messageID) { $0.state = .failed; $0.summary = "Stopped. Refresh to review current commitments." }; return }
            updateCard(messageID) {
                $0.commitments = calendars.commitments.filter { app.clock.dayKey($0.start.timeIntervalSince1970 * 1000) == app.clock.dayKey(app.now) }
                $0.state = calendars.message == nil ? .ready : .failed
                if let error = calendars.message { $0.summary += "\n" + error }
            }
        case .calendar:
            status = "Reading selected commitments"
            var card = AssistantCards.make(.calendar, state: app.state, now: app.now, clock: app.clock, text: app.text)
            card.state = .loading
            let messageID = appendCard(card, intent: intent)
            await calendars.refreshCalendars(); await calendars.refresh()
            guard generation == cacheGeneration else { return }
            guard !Task.isCancelled else { updateCard(messageID) { $0.state = .failed; $0.summary = "Stopped. No calendar changes were made." }; return }
            updateCard(messageID) {
                $0.commitments = calendars.commitments
                $0.state = calendars.message == nil ? .ready : .failed
                $0.summary = calendars.message ?? ""
            }
        case .energyProjection:
            appendCard(AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
        case .energyCheckIn:
            expireDraft()
            pendingCheckIn = .new(now: app.now, rating: AssistantPlanner.statedSelfRating(input))
            pendingMessageID = appendCard(AssistantCards.make(.energyCheckIn, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
            captureDraft(app: app)
        case .cutoffScenario:
            openCutoff(app: app)
        case .settings: showAssistantSettings = true
        case .help:
            appendCard(AssistantCards.make(.capabilities, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
        case .unsupported:
            appendCard(AssistantCards.make(.clarification, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: intent)
        }
    }

    @discardableResult func appendCard(_ card: AssistantCard, intent: AssistantIntent? = nil) -> UUID {
        let message = ConversationMessage(text: card.title + (card.summary.isEmpty ? "" : ". " + card.summary), intent: intent, card: card)
        conversation.messages.append(message)
        activeCards.insert(message.id)
        save()
        return message.id
    }
    func updateCard(_ id: UUID?, change: (inout AssistantCard) -> Void) {
        guard let id, let index = conversation.messages.firstIndex(where: { $0.id == id }), var card = conversation.messages[index].card else { return }
        change(&card); conversation.messages[index].card = card; save()
    }
    /// The user might quit without a scene transition. Store user edits
    /// with the protected conversation, never as a dose or Health action.
    func updateDrink(_ change: (inout CustomDoseDraft) -> Void) {
        guard var draft = pendingDraft, !reviewingLocalDrink, let id = pendingMessageID else { return }
        change(&draft)
        pendingDraft = draft
        failure = nil
        guard let i = conversation.messages.lastIndex(where: { $0.id == id }) else { return }
        conversation.messages[i].card?.unfinishedDrink = draft
        guard storageReady else { return }
        do { try store?.saveDrink(draft, for: id) }
        catch { failure = "Couldn’t keep a copy of this draft. Save or try again before closing Aurora." }
    }

    func expireDraft() {
        followsDrinkClock = false
        localDrinkReview.cancel()
        closeDraftCard(.expired)
        pendingDraft = nil; pendingSleep = nil; pendingCheckIn = nil; pendingMessageID = nil; typedEntry = nil; shortcutProvenance = nil
        closeCutoff()
        closeCaffeineAtTime()
    }
    /// How the open draft's times are written into its card. Set when the
    /// draft opens, so Discard and Expire, which have no app, can still write
    /// its final values.
    @ObservationIgnored private var draftFormat: (text: DateText, zone: String)?

    /// Refresh the visible snapshot on open and when the app goes inactive.
    /// Drink text edits have a separate lightweight recovery write.
    func captureDraft(app: AppModel) {
        if let proposal = localDrinkReview.proposal, let zone = TimeZone(identifier: proposal.timeZone) {
            draftFormat = (.localized(timeZone: zone), proposal.timeZone)
        } else { draftFormat = (app.text, app.clock.timeZone.identifier) }
        guard let metrics = draftMetrics(),
              let id = pendingMessageID, conversation.messages.first(where: { $0.id == id })?.card?.metrics != metrics else { return }
        updateCard(id) { $0.metrics = metrics }
    }

    /// Ends the open draft's card with its final values and new state in
    /// one write.
    private func closeDraftCard(_ state: AssistantCard.State) {
        let metrics = draftMetrics()
        updateCard(pendingMessageID) { card in
            if let metrics { card.metrics = metrics }
            card.state = state
            card.unfinishedDrink = nil
        }
    }

    /// The open draft's values as card rows; nil when no draft is open.
    private func draftMetrics() -> [AssistantCard.Metric]? {
        guard let format = draftFormat else { return nil }
        let text = format.text, zone = format.zone
        if let draft = pendingDraft {
            return [
                .init(id: "amount", label: "Proposed amount", value: draft.mg.isEmpty ? "Not specified" : draft.mg + " mg", source: "User review required"),
                .init(id: "source", label: "Source", value: draft.source.isEmpty ? "Not specified" : draft.source, source: "Proposed entry"),
                .init(id: "time", label: "Time", value: text.fullDateTime(draft.timestamp), source: zone)
            ]
        } else if let draft = pendingSleep {
            return [
                .init(id: "start", label: "Start", value: draft.start.map(text.fullDateTime) ?? "Not set", source: "Manual · local time", missing: draft.start == nil),
                .init(id: "end", label: "End", value: draft.end.map(text.fullDateTime) ?? "Not set", source: "Manual · local time", missing: draft.end == nil)
            ]
        } else if let draft = pendingCheckIn {
            return [
                .init(id: "rating", label: draft.scale == .kss ? "Sleepiness (KSS)" : "Energy", value: draft.rating.map { EnergyCheckIn(id: draft.id, recordedAt: draft.recordedAt, rating: $0, scale: draft.scale).ratingText } ?? "Not chosen", source: "", missing: draft.rating == nil),
                .init(id: "time", label: "Time", value: text.fullDateTime(draft.recordedAt), source: zone)
            ]
        }
        return nil
    }
    func discardDraft() {
        followsDrinkClock = false
        localDrinkReview.cancel()
        closeDraftCard(.discarded)
        pendingDraft = nil; pendingSleep = nil; pendingCheckIn = nil; pendingMessageID = nil; typedEntry = nil; shortcutProvenance = nil
        closeCutoff()
    }
    func refresh(_ card: AssistantCard, app: AppModel) {
        guard let intent = card.refreshIntent, !processing else { return }
        if card.kind == .cutoffScenario { refreshCutoff(card, app: app); return }
        send(Capabilities.capability(intent)?.phrase ?? "How is my energy?", app: app)
    }
    func reminderMetrics(app: AppModel) -> [AssistantCard.Metric] {
        let p = conversation.preferences
        // Clock times in the person's locale (8 AM or 08:00), as everywhere else.
        let hour = { (value: Int) in app.text.clockHour(Double(value), clock: app.clock) }
        return [
            .init(id: "cutoff", label: "Cutoff reminder", value: app.state.prefs.cutoffReminderOn ? app.text.clockHour(app.state.prefs.cutoffHour ?? 0, clock: app.clock) : (app.state.prefs.cutoffHour == nil ? "No time set" : "Off"), source: "Your selected time"),
            .init(id: "briefing", label: "Morning briefing", value: p.proactive && p.morningBriefing ? hour(p.briefingHour) : "Off", source: "Opt-in"),
            .init(id: "quiet", label: "Quiet hours", value: "\(hour(p.quietStartHour))–\(hour(p.quietEndHour))", source: "Up to two unsolicited suggestions daily")
        ]
    }
    func receipt(recordID: String, kind: String, app: AppModel, title: String, detail: String = "") {
        var card = AssistantCard(kind: .receipt, capturedAt: app.now, title: title)
        card.state = .saved; card.recordID = recordID; card.recordKind = kind
        card.timeZone = app.clock.timeZone.identifier
        card.summary = detail
        card.records = AssistantCards.make(.history, state: app.state, now: app.now, clock: app.clock, text: app.text).records.filter { $0.id == recordID && $0.kind == kind }
        if kind == "caffeine", let health = healthMetric(doseID: recordID, app: app) { card.metrics = [health] }
        let id = appendCard(card)
        lastEntryReceipt = id
        lastEntrySave = .now
        if kind == "caffeine" {
            followHealth(doseID: recordID, messageID: id, app: app)
        }
    }

    /// The receipt's Apple Health row, apart from the local outcome in the
    /// title. Nil when Health has nothing to do with this entry.
    func healthMetric(doseID: String, app: AppModel) -> AssistantCard.Metric? {
        Self.healthMetric(app.healthStatus(forDoseID: doseID))
    }

    /// The same row for a given status; the Design Gallery shows each one.
    static func healthMetric(_ status: HealthExportStatus) -> AssistantCard.Metric? {
        guard let value = status.value else { return nil }
        return .init(id: "health", label: "Apple Health", value: value, source: "", detail: status.detail, missing: status.needsAttention)
    }

    /// Waits for the entry's queued Health action, then updates the
    /// receipt's Apple Health row with what Health answered.
    func followHealth(doseID: String, messageID: UUID?, app: AppModel) {
        guard app.state.healthLedger.pendingAction(forDoseID: doseID) != nil else { return }
        Task {
            await app.healthSync.runPendingActions(for: [doseID])
            updateCard(messageID) { card in
                card.metrics.removeAll { $0.id == "health" }
                if let health = healthMetric(doseID: doseID, app: app) { card.metrics.append(health) }
            }
        }
    }

    /// A plain message for a removal outside a receipt, with Health's
    /// part reported on its own line.
    func appendRemoval(_ text: String, doseID: String, app: AppModel) {
        func line() -> String { healthMetric(doseID: doseID, app: app).map { "Apple Health: \($0.value). \($0.detail)" } ?? "" }
        let before = line()
        append(before.isEmpty ? text : text + "\n" + before)
        guard app.state.healthLedger.pendingAction(forDoseID: doseID) != nil else { return }
        Task {
            await app.healthSync.runPendingActions(for: [doseID])
            let after = line()
            if !after.isEmpty && after != before { append(after) }
        }
    }
    func saveSleep(app: AppModel) {
        guard let entry = pendingSleep else { return }
        app.tick()
        if let error = entry.validate(now: app.now).message { failure = error; return }
        guard let draft = entry.draft else { return }
        let previous = Set(app.state.sleeps.map(\.id))
        app.addManualSleep(draft)
        guard app.mutationFailure == nil, let added = app.state.sleeps.first(where: { !previous.contains($0.id) }) else { failure = app.mutationFailure ?? "The sleep entry wasn't saved."; return }
        retireEditor()
        pendingSleep = nil
        receipt(recordID: added.id, kind: "sleep", app: app, title: added.type == .nap ? "Nap saved" : "Sleep saved",
                detail: added.type == .nap ? "Alertness can dip briefly just after waking, even after a nap." : "")
    }
    func undoReceipt(_ message: ConversationMessage, app: AppModel) {
        guard let card = conversation.messages.first(where: { $0.id == message.id })?.card, card.state == .saved, let id = card.recordID, let kind = card.recordKind else { return }
        app.tick()
        let current = AssistantCards.make(.history, state: app.state, now: app.now, clock: app.clock, text: app.text).records.first { $0.id == id && $0.kind == kind }
        guard let current, current.editable, let original = card.records.first,
              original.identity == current.identity, !original.revision.isEmpty, original.revision == current.revision else { failure = "This record changed or is no longer available. Open history to review it."; return }
        if card.title.lowercased().contains("updated") { failure = "Open history to review a correction."; return }
        if kind == "caffeine", let dose = app.state.doses.first(where: { $0.id == id }) { app.undo(dose) }
        else if kind == "sleep" { app.deleteManualSleep(id: id) }
        else { return }
        guard app.mutationFailure == nil else { failure = app.mutationFailure; return }
        updateCard(message.id) {
            $0.state = .undone; $0.title = "Entry removed"; $0.summary = "Removed that \(kind) entry."
            $0.metrics.removeAll { $0.id == "health" }
            if kind == "caffeine", let health = healthMetric(doseID: id, app: app) { $0.metrics.append(health) }
        }
        if kind == "caffeine" { followHealth(doseID: id, messageID: message.id, app: app) }
    }
    // MARK: Energy check-ins

    /// Saves the open check-in. A repeated tap finds no open review, and the
    /// review's fixed id means the record can't be added twice. A failed
    /// write keeps the review open with the same id, so Save can be retried.
    func saveCheckIn(app: AppModel) {
        guard let draft = pendingCheckIn else { return }
        app.tick()
        if let message = draft.validate(now: app.now).message { failure = message; return }
        guard let checkIn = draft.checkIn else { return }
        let saved = draft.original.map { app.replaceEnergyCheckIn(checkIn, expecting: $0) } ?? app.addEnergyCheckIn(checkIn)
        guard saved, app.mutationFailure == nil else { failure = app.mutationFailure ?? "The check-in wasn't saved."; return }
        failure = nil
        closeDraftCard(.saved)
        pendingCheckIn = nil; pendingMessageID = nil
        var card = AssistantCard(kind: .receipt, capturedAt: app.now, title: draft.original == nil ? "Check-in saved" : "Check-in updated")
        card.state = .saved; card.recordID = checkIn.id; card.recordKind = "checkin"
        card.timeZone = app.clock.timeZone.identifier
        card.summary = "Your rating, saved."
        card.checkIn = .init(saved: checkIn, previous: draft.original)
        appendCard(card)
    }

    /// Undo removes a new check-in, or restores the rating a correction
    /// replaced, only while the saved record is unchanged.
    func undoCheckIn(_ message: ConversationMessage, app: AppModel) {
        guard let card = conversation.messages.first(where: { $0.id == message.id })?.card, card.state == .saved,
              let saved = card.checkIn?.saved else { return }
        let previous = card.checkIn?.previous
        let done = previous.map { app.replaceEnergyCheckIn($0, expecting: saved) } ?? app.removeEnergyCheckIn(saved)
        guard done, app.mutationFailure == nil else {
            failure = "This check-in changed or was removed. Nothing else was changed."
            return
        }
        failure = nil
        updateCard(message.id) {
            $0.state = .undone
            $0.title = previous == nil ? "Check-in removed" : "Correction undone"
            $0.summary = previous == nil ? "Removed that check-in." : "Restored the earlier rating."
        }
    }

    /// Opens a correction review for the receipt's check-in, if unchanged.
    func editCheckIn(_ message: ConversationMessage, app: AppModel) {
        guard let saved = message.card?.checkIn?.saved, app.state.energyCheckIns.contains(saved) else {
            failure = "This check-in changed or was removed. Nothing else was changed."
            return
        }
        app.tick()
        expireDraft()
        pendingCheckIn = .editing(saved)
        var card = AssistantCards.make(.energyCheckIn, state: app.state, now: app.now, clock: app.clock, text: app.text)
        card.title = "Edit check-in"
        pendingMessageID = appendCard(card, intent: .energyCheckIn)
        captureDraft(app: app)
    }

    func reactionCompleted(app: AppModel) {
        guard started, !app.state.vigilanceSessions.isEmpty else { return }
        var card = AssistantCards.make(.reaction, state: app.state, now: app.now, clock: app.clock, text: app.text)
        card.title = "Reaction Test recorded"; card.state = .saved
        appendCard(card, intent: .reactionTest)
    }

    /// The stored dose, or nil when the write didn't land.
    private func addDose(_ draft: CustomDoseDraft, app: AppModel) -> Dose? {
        let dose = app.addCustomDose(draft)
        guard app.mutationFailure == nil, app.state.doses.contains(dose) else { return nil }
        return dose
    }

    func saveDose(app: AppModel) {
        guard var draft = pendingDraft else { return }
        if reviewingLocalDrink, !localDrinkReview.canSave(draft) {
            failure = "This proposal changed. Discard it and review a new complete request. Nothing was saved."
            return
        }
        app.tick()
        if followsDrinkClock && !reviewingLocalDrink { draft.timestamp = app.now }
        if let message = CaffeineLog.validate(draft, now: app.now).message { failure = message; return }
        guard let dose = addDose(draft, app: app) else { failure = app.mutationFailure ?? "The caffeine entry wasn't saved."; return }
        failure = nil
        let detail = typedEntry.flatMap { $0.draft.mg == draft.mg && $0.draft.source == draft.source
            ? TypedDrinkEntry.receiptDescription($0) : nil } ?? ""
        retireEditor()
        localDrinkReview.didPersist()
        pendingDraft = nil; pendingMessageID = nil; typedEntry = nil; shortcutProvenance = nil
        followsDrinkClock = false
        receipt(recordID: dose.id, kind: "caffeine", app: app, title: "Caffeine saved", detail: detail)
    }
    /// Saves a drink confirmed on Log from Photo, then shows the same
    /// "Caffeine saved" card as a composer save, with Undo for exactly that
    /// entry. Returns the problem instead when nothing was saved; the photo
    /// sheet shows it and stays open.
    func savePhotoDose(_ draft: CustomDoseDraft, app: AppModel) -> String? {
        app.tick()
        if let message = CaffeineLog.validate(draft, now: app.now).message { return message }
        guard let dose = addDose(draft, app: app) else { return app.mutationFailure ?? "The drink wasn’t saved. Try again." }
        failure = nil
        receipt(recordID: dose.id, kind: "caffeine", app: app, title: "Caffeine saved")
        return nil
    }
    /// Saves a drink picked to correct a saved dose. Returns the problem
    /// instead when nothing changed.
    func correctPhotoDose(id: String, with draft: CustomDoseDraft, app: AppModel) -> String? {
        app.tick()
        if let message = CaffeineLog.validate(draft, now: app.now).message { return message }
        guard let dose = app.state.doses.first(where: { $0.id == id }), CaffeineLog.isEditable(dose) else {
            return "That entry changed or can’t be edited here. Open history to review it."
        }
        app.correctDose(id: id, with: draft)
        if let failure = app.mutationFailure { return failure }
        failure = nil
        receipt(recordID: id, kind: "caffeine", app: app, title: "Caffeine updated")
        return nil
    }
    // MARK: Drink follow-ups

    /// Whether follow-up notifications could be scheduled; shown in settings.
    private(set) var repeatDrinkStatus: ReminderService.RepeatDrinkStatus = .off

    private func repeatDrinksOn(_ app: AppModel) -> RepeatDrinkSettings? {
        guard let settings = app.state.prefs.repeatDrinks, settings.enabled, !app.state.demoMode else { return nil }
        return settings
    }

    /// Whether follow-up notifications are paused after unanswered days;
    /// shown in settings. Turning notifications on again resumes them.
    private(set) var repeatDrinksPaused = false

    /// Shows yesterday's-drink follow-ups whose time has come. Their own
    /// opt-in, not proactive suggestions'; once each; never in quiet hours
    /// or after the person's cutoff time.
    func deliverRepeatDrinks(app: AppModel) {
        guard started, app.phase == .ready, repeatDrinksOn(app) != nil else { return }
        app.tick()
        let cutoff = app.state.prefs.cutoffHour
        let planned = RepeatDrinks.planned(doses: app.state.doses, now: app.now, clock: app.clock, cutoffHour: cutoff)
        let due = RepeatDrinks.due(planned, conversation: conversation, now: app.now, clock: app.clock, cutoffHour: cutoff)
        guard !due.isEmpty else { return }
        var engagement = conversation.repeatDrinkEngagement ?? .init()
        engagement.recordOffered(due, now: app.now, clock: app.clock)
        conversation.repeatDrinkEngagement = engagement
        for prompt in due {
            conversation.deliveredSuggestions[prompt.id] = app.now
            var card = AssistantCard(kind: .repeatDrink, capturedAt: app.now, title: RepeatDrinks.question(prompt, text: app.text), summary: RepeatDrinks.detail(prompt))
            card.timeZone = app.clock.timeZone.identifier
            card.repeatDrink = prompt
            let message = ConversationMessage(text: card.title, intent: .logCaffeine, suggestionKey: prompt.id, card: card)
            conversation.messages.append(message)
            activeCards.insert(message.id)
        }
        save()
    }

    /// "Log It": opens the entry card with yesterday's drink, timed now.
    /// Nothing is saved until Save (receipt with Undo), unless the save
    /// switch is instant and this is an exact copy (`SavePolicy`).
    func reviewRepeatDrink(_ message: ConversationMessage, app: AppModel) {
        // The current card, not the tapped copy: a second tap opens nothing more.
        guard let card = conversation.messages.first(where: { $0.id == message.id })?.card, card.state == .ready,
              let prompt = card.repeatDrink, !processing else { return }
        app.tick()
        expireDraft()
        updateCard(message.id) { $0.state = .saved; $0.summary = "" }
        activeCards.remove(message.id)
        var engagement = conversation.repeatDrinkEngagement ?? .init()
        engagement.recordAnswered(now: app.now, clock: app.clock)
        conversation.repeatDrinkEngagement = engagement
        let draft = RepeatDrinks.draft(prompt, now: app.now)
        pendingDraft = draft
        pendingMessageID = appendCard(AssistantCards.make(.caffeineDraft, state: app.state, now: app.now, clock: app.clock, text: app.text), intent: .logCaffeine)
        captureDraft(app: app)
        // Through the one save switch: instant only as an exact copy of the
        // recorded entry, timed now; otherwise the card waits for Save.
        if SavePolicy.repeatDrinkSavePolicy(prompt, doses: app.state.doses, draft: draft, now: app.now, setting: savePolicySetting) == .instantWithUndo {
            saveDose(app: app)
        }
    }

    /// "Not today": not asked again for that drink. Records nothing, never
    /// a zero: a missing record is not zero.
    func dismissRepeatDrink(_ message: ConversationMessage, app: AppModel) {
        guard let key = message.suggestionKey else { return }
        conversation.dismissedSuggestions.insert(key)
        updateCard(message.id) { $0.state = .discarded; $0.summary = "Not asked again for this drink." }
        activeCards.remove(message.id)
        save()
        Task { await syncRepeatDrinkNotifications(app: app) }
    }

    /// Schedules today's one silent follow-up notification for the
    /// follow-ups still ahead, when the person asked for notifications,
    /// they aren't paused after unanswered days, and the morning briefing
    /// isn't using Aurora's one notification a day (`NotificationBudget`).
    /// Permission is asked only when they turn notifications on.
    func syncRepeatDrinkNotifications(app: AppModel, prompt: Bool = false) async {
        guard started, app.phase == .ready else { return }
        app.tick()
        let settings = repeatDrinksOn(app)
        var engagement = conversation.repeatDrinkEngagement ?? .init()
        engagement.settle(now: app.now, clock: app.clock)
        let paused = engagement.isPaused(doses: app.state.doses, now: app.now, clock: app.clock)
        repeatDrinksPaused = settings?.notify == true && paused
        let enabled = settings?.notify == true && !paused && NotificationBudget.followUpsMayNotify(conversation.preferences)
        let planned = RepeatDrinks.planned(doses: app.state.doses, now: app.now, clock: app.clock, cutoffHour: app.state.prefs.cutoffHour)
        let upcoming = RepeatDrinks.upcoming(planned, conversation: conversation, now: app.now, clock: app.clock)
        let batch = enabled ? RepeatDrinks.batch(upcoming, clock: app.clock) : nil
        let status = await app.reminders.syncRepeatDrinks(batch, enabled: enabled, prompt: prompt, text: app.text)
        repeatDrinkStatus = status
        // Follow-ups shown while scheduling stay recorded.
        let before = conversation.repeatDrinkEngagement
        engagement = before ?? .init()
        engagement.settle(now: app.now, clock: app.clock)
        if case .scheduled(let count) = status, count > 0 { engagement.scheduled = batch } else { engagement.scheduled = nil }
        let after: RepeatDrinks.Engagement? = engagement == .init() ? nil : engagement
        if after != before {
            conversation.repeatDrinkEngagement = after
            save()
        }
    }

    /// Turning follow-up notifications on again resumes them after a pause.
    func resumeRepeatDrinkNotifications() {
        guard conversation.repeatDrinkEngagement != nil else { return }
        conversation.repeatDrinkEngagement = nil
        repeatDrinksPaused = false
        save()
    }

    func dismissSuggestion(_ message: ConversationMessage) {
        if let key = message.suggestionKey { conversation.dismissedSuggestions.insert(key) }
        conversation.messages.removeAll { $0.id == message.id }
        save()
    }
    /// Refreshes calendars and offers suggestions, as the shared refresh
    /// decides. Suggestions keep their opt-in, quiet hours, daily limits and
    /// dismissals.
    func foreground(app: AppModel, steps: Set<RefreshPolicy.Step> = [.calendars, .suggestions]) async {
        refreshModelAvailability()
        if steps.contains(.suggestions) {
            deliverRepeatDrinks(app: app)
            await syncRepeatDrinkNotifications(app: app)
        }
        guard started, conversation.preferences.proactive else { return }
        let generation = cacheGeneration
        if steps.contains(.calendars) { await calendars.refresh() }
        guard steps.contains(.suggestions) else { return }
        guard generation == cacheGeneration, app.phase == .ready, conversation.preferences.proactive else { return }
        guard !Task.isCancelled else { return }
        app.tick()
        let day = app.clock.dayKey(app.now)
        var suggestions: [(String, String)] = []
        if conversation.preferences.morningBriefing && app.clock.hour(app.now) >= conversation.preferences.briefingHour {
            suggestions.append(("brief:\(day)", "Your daily briefing\n\n" + AssistantPlanner.energyExplanation(state: app.state, now: app.now, clock: app.clock)))
        }
        if let sleep = SleepChangeSuggestion.latest(app.state.sleeps, now: app.now) {
            suggestions.append(sleep)
        }
        if let upcoming = calendars.commitments.first(where: { $0.start > .now && $0.start.timeIntervalSinceNow < 3600 }) {
            suggestions.append(("calendar:\(upcoming.identity):\(upcoming.revision)", "You have a commitment coming up: \(upcoming.title). Ask me to review your afternoon if your plans have changed."))
        }
        for (key, text) in suggestions where ProactivePolicy.canDeliver(key: key, state: conversation, now: app.now, clock: app.clock) {
            deliverSuggestion(key: key, text: text, app: app)
        }
        save()
    }

    /// After recorded sleep changed (a Health import or a manual entry):
    /// offers only the sleep suggestion, only if the relevant sleep actually
    /// changed, under the same opt-in policy. No model is involved.
    func sleepChanged(app: AppModel, before: [SleepSession]) {
        guard started, app.phase == .ready else { return }
        app.tick()
        guard let (key, text) = SleepChangeSuggestion.afterChange(
            before: before, after: app.state.sleeps, conversation: conversation, now: app.now, clock: app.clock
        ) else { return }
        deliverSuggestion(key: key, text: text, app: app)
        save()
    }

    private func deliverSuggestion(key: String, text: String, app: AppModel) {
        conversation.deliveredSuggestions[key] = app.now
        var card = AssistantCards.make(.briefing, state: app.state, now: app.now, clock: app.clock, text: app.text)
        card.commitments = calendars.commitments.filter { app.clock.dayKey($0.start.timeIntervalSince1970 * 1000) == app.clock.dayKey(app.now) }
        card.summary = key.hasPrefix("brief:") ? card.summary : text
        conversation.messages.append(.init(text: text, intent: .briefing, suggestionKey: key, card: card))
    }

    /// Energy is modeled, not recorded, so the body names only what is.
    static let briefingNotificationBody = "Today’s sleep, caffeine and commitments."

    /// The briefing is Aurora's first-priority notification of the day
    /// (`NotificationBudget`); callers re-plan follow-up notifications after.
    func syncBriefingNotification(prompt: Bool) async {
        let generation = cacheGeneration
        let center = UNUserNotificationCenter.current()
        // Off the main thread: the system call can wait on a slow service.
        await ReminderService.remove(pending: ["aurora.assistant.briefing"])
        guard conversation.preferences.proactive, conversation.preferences.morningBriefing else { return }
        if prompt { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
        let settings = await center.notificationSettings()
        guard generation == cacheGeneration else { return }
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { failure = "Notifications are off. Your briefing will appear when you open Aurora."; return }
        let p = conversation.preferences
        let hour = p.briefingHour
        let quiet = p.quietStartHour == p.quietEndHour || (p.quietStartHour > p.quietEndHour ? hour >= p.quietStartHour || hour < p.quietEndHour : hour >= p.quietStartHour && hour < p.quietEndHour)
        guard !quiet else { failure = "Choose a briefing time outside quiet hours."; return }
        let content = UNMutableNotificationContent(); content.title = "Your Aurora briefing"; content.body = Self.briefingNotificationBody
        var date = DateComponents(); date.hour = hour; date.minute = 0
        do {
            try await center.add(.init(identifier: "aurora.assistant.briefing", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: true)))
            if generation != cacheGeneration { await ReminderService.remove(pending: ["aurora.assistant.briefing"]) }
        }
        catch { failure = "Couldn't schedule the briefing notification." }
    }
}
