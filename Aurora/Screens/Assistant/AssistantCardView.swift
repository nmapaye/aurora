import AuroraCore
import SwiftUI

struct AssistantCardView: View {
    let message: ConversationMessage
    let card: AssistantCard
    @Environment(AppModel.self) private var app
    @Environment(AdvancedInsightsStore.self) private var advancedInsights
    @Environment(AssistantModel.self) private var assistant
    @Environment(Router.self) private var router
    @State private var metric = "Caffeine"
    /// The open draft's "nothing is saved yet" note, behind its info button.
    @State private var showsReviewInfo = false
    @State private var checkingAmount = false
    @State private var checkingSleep = false
    @State private var undoReady = false
    @State private var triedSaving = false
    /// The KSS explanation and citation, behind the question's info button.
    @State private var showsKSSInfo = false
    @State private var days = 7
    @State private var editingDose: DoseSheet?
    /// The caffeine entry whose Sleep Impact sheet is open.
    @State private var impactDose: Dose?
    @State private var editingSleep: SleepSheet?
    @FocusState private var field: CardField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Set when this card turns Saved while on screen, for the save moment.
    @State private var justSaved = false
    @State private var editingWakeReminders = false
    @State private var showModelDetails = false
    @State private var projectionMode: EnergyTimelineChart.DisplayMode?
    @State private var showsEnergyInfo = false
    @State private var showsExportPicker = false

    fileprivate enum CardField: Hashable { case amount, source, note, search }

    private var snapshotClock: LocalClock { LocalClock(timeZone: TimeZone(identifier: card.timeZone) ?? .current) }
    private var snapshotText: DateText { .localized(timeZone: snapshotClock.timeZone) }
    private var active: Bool { assistant.activeCards.contains(message.id) && card.state == .ready }
    private var draftActive: Bool { active && assistant.pendingMessageID == message.id }
    /// The open check-in editor states what a rating is; a summary saying the
    /// same sentence above it is skipped. Corrections still show their summary.
    private var repeatsCheckInLabel: Bool {
        card.kind == .energyCheckIn && draftActive && assistant.pendingCheckIn != nil && card.summary == EnergyCheckIn.kindLabel
    }

    /// The card's own summary line; energy and briefing cards say it in their
    /// content, an open check-in editor already states it, and saved receipts
    /// state their outcome in the title without repeating "Saved.".
    private var showsSummary: Bool {
        if card.kind == .receipt && card.state == .saved && ["Saved.", "Correction saved.", "Your rating, saved."].contains(card.summary) {
            return false
        }
        return !card.summary.isEmpty && ![.energy, .briefing, .energyProjection].contains(card.kind) && !repeatsCheckInLabel
            && !(advancedInsights.locked && card.kind == .cutoffScenario)
    }

    // The body is split into members so each is type-checked on its own;
    // Xcode 26.6 gave up on it as one expression.
    var body: some View {
        let chrome = card.captureChrome(draftActive: draftActive)
        VStack(alignment: .leading, spacing: Metrics.sm) {
            cardContent
            if chrome.showsCaptured || chrome.showsRefresh {
                captureRow(showsCaptured: chrome.showsCaptured, showsRefresh: chrome.showsRefresh)
            }
        }
        .onChange(of: card.state, stateChanged)
        // Save or Discard removes the focused field, which clears focus too.
        .onChange(of: field, focusChanged)
        .onDisappear { assistant.cardFocus(message.id, focused: false) }
        .toolbar { keyboardDone }
        .sensoryFeedback(.success, trigger: justSaved) { _, now in now }
        .sheet(item: $editingDose, content: doseEditor)
        .sheet(item: $impactDose) { dose in
            if advancedInsights.locked {
                AdvancedInsightsOffer().padding(Metrics.lg)
            } else {
                DrinkImpactSheet(dose: dose, input: DrinkImpact.Input(
                    kind: DrinkImpact.Kind.guess(from: dose.source), loggedMg: dose.mg, drankAt: dose.timestamp,
                    bedtime: DrinkImpact.defaultBedtime(after: dose.timestamp, sleeps: app.state.sleeps, now: app.now, clock: app.clock),
                    halfLifeHours: app.state.prefs.halfLife))
            }
        }
        .sheet(item: $editingSleep, content: sleepEditor)
        .sheet(isPresented: $showModelDetails) { CaffeineModelDetailsSheet() }
        .alert("Check the caffeine amount", isPresented: $checkingAmount) {
            Button("Save \(assistant.pendingDraft?.mg ?? "") mg") { saveDrink() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("Check the label and number of zeros. If you’re guessing, keep editing and choose a serving instead.")
        }
        .alert("Check the sleep dates and AM/PM", isPresented: $checkingSleep) {
            Button("Save as entered") { if draftActive { assistant.saveSleep(app: app) } }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("This entry spans more than 16 hours. Check both days and times.")
        }
        .sheet(isPresented: $showsEnergyInfo) {
            EnergyInfoSheet(card: card, text: snapshotText)
        }
        .sheet(isPresented: $showsExportPicker) {
            ExportPickerSheet()
        }
    }

    /// The number pad has no return key; Done ends editing so the rest of
    /// the card, and its Save, can be reached. Only the card being edited
    /// adds it.
    @ToolbarContentBuilder private var keyboardDone: some ToolbarContent {
        if field != nil {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { field = nil }.accessibilityIdentifier("assistant-keyboard-done")
            }
        }
    }

    private func stateChanged(from old: AssistantCard.State, to new: AssistantCard.State) {
        justSaved = old == AssistantCard.State.ready && new == AssistantCard.State.saved
    }

    private func focusChanged(from _: CardField?, to value: CardField?) {
        assistant.cardFocus(message.id, focused: value != nil)
    }

    @ViewBuilder private var cardContent: some View {
        if card.kind == .calendar {
            calendar
        } else {
            Card {
                header
                if showsSummary {
                    Text(card.summary).font(Typography.explanation).foregroundStyle(Palette.textSecondary)
                }
                content
            }
            // Draft → saved and saved → removed change the card in place;
            // the conversation never re-animates a card's entrance.
            .animation(Motion.stateChange(reduceMotion: reduceMotion), value: card.state)
            .animation(Motion.stateChange(reduceMotion: reduceMotion), value: draftActive)
        }
    }

    private func captureRow(showsCaptured: Bool, showsRefresh: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                if showsCaptured { captureLabel }
                Spacer(minLength: 0)
                if showsRefresh { refreshButton }
            }
            VStack(alignment: .leading, spacing: Metrics.xs) {
                if showsCaptured { captureLabel }
                if showsRefresh { refreshButton }
            }
        }
    }

    @ViewBuilder private func doseEditor(_ mode: DoseSheet) -> some View {
        if case .edit(let original) = mode {
            DoseEntrySheet(mode: mode, draft: CaffeineLog.editDraft(for: original)) { result in
                finishDoseEdit(original, result)
            }
        }
    }

    private func finishDoseEdit(_ original: Dose, _ result: DoseEntrySheet.Result) {
        guard app.state.doses.first(where: { $0.id == original.id }) == original else { assistant.failure = "This record changed. Refresh history before editing."; return }
        switch result {
        case .saved(let draft):
            app.correctDose(id: original.id, with: draft)
            if app.mutationFailure == nil { assistant.receipt(recordID: original.id, kind: "caffeine", app: app, title: "Caffeine updated") }
            else { assistant.failure = app.mutationFailure }
        case .deleted:
            app.deleteDose(id: original.id)
            if app.mutationFailure == nil { assistant.appendRemoval("Caffeine entry deleted on this device.", doseID: original.id, app: app) }
            else { assistant.failure = app.mutationFailure }
        case .cancelled: break
        }
    }

    @ViewBuilder private func sleepEditor(_ mode: SleepSheet) -> some View {
        if case .edit(let original) = mode {
            SleepEntrySheet(mode: mode) { draft in
                guard app.state.sleeps.first(where: { $0.id == original.id }) == original else { assistant.failure = "This record changed. Refresh history before editing."; return }
                app.correctManualSleep(id: original.id, with: draft)
                if app.mutationFailure == nil { assistant.receipt(recordID: original.id, kind: "sleep", app: app, title: "Sleep updated") }
                else { assistant.failure = app.mutationFailure }
            } onDelete: {
                guard app.state.sleeps.first(where: { $0.id == original.id }) == original else { assistant.failure = "This record changed. Refresh history before deleting."; return }
                app.deleteManualSleep(id: original.id)
                if app.mutationFailure == nil { assistant.append("Sleep entry deleted.") }
                else { assistant.failure = app.mutationFailure }
            }
        }
    }
    private var header: some View {
        // Redrawn once more when an energy snapshot turns earlier.
        TimelineView(.explicit(staleMoment)) { _ in
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) { title; Spacer(minLength: 0); draftBadge }
                VStack(alignment: .leading, spacing: Metrics.xs) { title; draftBadge }
            }
        }
    }
    /// The symbol is decoration: VoiceOver would read its own name ("Do Not
    /// Disturb" for the moon), so only the title is spoken.
    private var displayedTitle: String {
        guard card.kind == .energyProjection,
              let energy = card.energy,
              let projection = energy.projection,
              !projection.points.isEmpty else {
            return card.title
        }
        if activeProjectionMode(for: energy) == .caffeine, let tl = energy.caffeineTimeline {
            return TimelineLabels.projectionCardTitle(isCaffeineMode: true, windowStart: tl.windowStart, windowEnd: tl.windowEnd)
        }
        let firstT = projection.points.first?.t ?? projection.capturedAt
        let lastT = projection.points.last?.t ?? projection.capturedAt
        return TimelineLabels.projectionCardTitle(isCaffeineMode: false, windowStart: firstT, windowEnd: lastT)
    }

    private func activeProjectionMode(for energy: EnergySnapshot) -> EnergyTimelineChart.DisplayMode {
        let desired = projectionMode ?? EnergyTimelineChart.defaultMode(for: energy)
        return (desired == .caffeine && energy.caffeineTimeline == nil) ? .alertness : desired
    }

    private var title: some View {
        Label { Text(displayedTitle) } icon: { Image(systemName: symbol).accessibilityHidden(true) }
            .font(Typography.cardTitle)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            // One header element: automation can otherwise find the symbol
            // with this identifier before the readable title (#38).
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("assistant-card-\(card.kind.rawValue)")
    }
    /// A ready energy snapshot can turn earlier; other cards never change with time.
    private var canTurnEarlier: Bool {
        (card.kind == .energy || card.kind == .energyProjection) && card.energy != nil && card.state == .ready
    }
    /// When a fresh energy snapshot turns earlier; empty otherwise. The badge
    /// reads the time only then: the app's per-minute `now` redrew the whole
    /// card, chart included, every minute.
    private var staleMoment: [Date] {
        let at = (card.capturedAt + EnergyCardTiming.staleAfterMs) / 1000 + 1
        return canTurnEarlier && at > Date.now.timeIntervalSince1970 ? [Date(timeIntervalSince1970: at)] : []
    }
    /// Drafts say where they stand; receipts already do through their title.
    @ViewBuilder private var draftBadge: some View {
        if canTurnEarlier && Date.now.timeIntervalSince1970 * 1000 - card.capturedAt > EnergyCardTiming.staleAfterMs {
            // Old snapshots keep their results; this only says they are old.
            // The badge itself refreshes, so "Refresh" is never a riddle.
            Button { assistant.refresh(card, app: app) } label: {
                Label { Text("Earlier snapshot") } icon: { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(StatusTone.warning.foreground)
                    .padding(.horizontal, Metrics.sm).padding(.vertical, Metrics.xxs)
                    .background(StatusTone.warning.background, in: Capsule())
                    // The capsule stays compact; the whole 44 pt row is the target.
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.auroraPress)
            .disabled(assistant.processing)
            .accessibilityHint("Captures a current one.")
            .accessibilityIdentifier("assistant-earlier-snapshot")
        }
        if card.kind == .energy {
            Button { showsEnergyInfo = true } label: {
                Label("Sources", systemImage: "info.circle")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.tint)
                    .padding(.horizontal, Metrics.sm)
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.auroraPress)
            .accessibilityLabel("Sources and model info")
            .accessibilityHint("Shows recorded inputs, model breakdown, and limits.")
            .accessibilityIdentifier("assistant-energy-info")
        }
        if card.kind == .cutoffScenario {
            let header = CutoffScenarioCardView.header(state: card.state, active: draftActive, reminder: card.cutoff?.reminder, text: snapshotText)
            StatusBadge(text: header.text, tone: header.tone)
        }
        if card.kind == .caffeineDraft || card.kind == .sleepDraft || card.kind == .energyCheckIn {
            switch card.state {
            case .ready:
                if draftActive { InfoButton(topic: "Review", isShown: $showsReviewInfo) } else { StatusBadge(text: "Closed") }
            case .saved: EmptyView()
            case .undone: StatusBadge(text: "Removed")
            case .expired: StatusBadge(text: card.unfinishedDrink == nil ? "Expired" : "Unfinished", tone: .warning)
            case .discarded: StatusBadge(text: "Discarded")
            case .failed: StatusBadge(text: "Not saved", tone: .error)
            case .loading: EmptyView()
            }
        }
    }
    /// One capability as a tappable row; it sends the capability's request.
    /// At accessibility sizes the symbols go, so the title keeps the width
    /// and doesn't break mid-word.
    private func capabilityRow(_ capability: Capability, showsSymbol: Bool = false) -> some View {
        Button { assistant.send(capability.phrase, app: app) } label: {
            HStack(spacing: Metrics.xs) {
                if showsSymbol && !typeSize.isAccessibilitySize {
                    Image(systemName: capability.symbol).frame(width: 24).accessibilityHidden(true)
                }
                Text(capability.intent == .help && !showsSymbol ? "See everything I can do" : capability.title)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.auroraPress).foregroundStyle(Palette.tint).disabled(assistant.processing)
        .accessibilityIdentifier("capability-\(capability.intent.rawValue)")
    }
    /// The person's caffeine reminders after waking, with the next one.
    @ViewBuilder private var wakeReminderRow: some View {
        let settings = app.state.prefs.wakeReminders?.normalized()
        let on = settings?.enabled == true && settings?.offsetsMinutes.isEmpty == false
        let value = on ? settings!.offsetsMinutes.map { "+" + WakeReminders.offsetText($0) }.joined(separator: ", ") : "Off"
        VStack(alignment: .leading, spacing: Metrics.xs) {
            // The value goes under the label at accessibility sizes.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.xxs))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Metrics.sm))
            layout {
                Label { Text("Caffeine after waking") } icon: { Image(systemName: "alarm").accessibilityHidden(true) }
                    .font(Typography.label).foregroundStyle(Palette.textPrimary)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(value).font(Typography.value.monospacedDigit()).foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            if on, let next = app.nextWakeReminder {
                Text("Next \(app.clock.dayKey(next.fireAt) == app.clock.dayKey(app.now) ? "" : "tomorrow ")\(app.text.clockTime(next.fireAt))")
                    .font(Typography.source).foregroundStyle(Palette.textSecondary)
            }
            // The card's one primary action, while nothing is set up.
            Button(on ? "Change" : "Set up") { editingWakeReminders = true }
                .buttonStyle(on ? AnyButtonStyle(.auroraSecondary) : AnyButtonStyle(.auroraPrimary))
                .accessibilityIdentifier("assistant-wake-reminders-edit")
        }
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $editingWakeReminders) { NavigationStack { WakeRemindersView() } }
    }
    /// When the card's records were read: just the time today, the day
    /// otherwise, and the zone only if it isn't the current one.
    private func captureText(now: Date) -> String {
        let sameZone = snapshotClock.timeZone.secondsFromGMT() == TimeZone.current.secondsFromGMT()
        let today = app.clock.dayKey(card.capturedAt) == app.clock.dayKey(now.timeIntervalSince1970 * 1000)
        let when = today ? snapshotText.clockTime(card.capturedAt) : snapshotText.fullDateTime(card.capturedAt)
        return sameZone ? when : "\(when) · \(snapshotClock.timeZone.abbreviation() ?? card.timeZone)"
    }
    /// Only the caption follows the clock, and only at the midnight that
    /// turns today's time into a date; the app's per-minute `now` redrew
    /// every card each minute.
    private var captureLabel: some View {
        TimelineView(.explicit(captionMidnight)) { _ in
            // Shown as read: a spoken label longer than the visible time
            // read as clipped text to the accessibility audit.
            Text("Captured \(captureText(now: .now))")
                .font(.caption2).foregroundStyle(Palette.textSecondary)
        }
    }
    /// The next midnight for a card captured today; empty for earlier days.
    private var captionMidnight: [Date] {
        let now = Date.now.timeIntervalSince1970 * 1000
        guard app.clock.dayKey(card.capturedAt) == app.clock.dayKey(now) else { return [] }
        return [Date(timeIntervalSince1970: app.clock.addingDays(1, to: app.clock.startOfDay(now)) / 1000 + 1)]
    }
    @ViewBuilder private var refreshButton: some View {
        if card.refreshIntent != nil && card.unfinishedDrink == nil {
            // One verb on every card: drafts and snapshots both refresh.
            Button { assistant.refresh(card, app: app) } label: {
                Label { Text("Refresh") } icon: { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, Metrics.sm)
                    .frame(minHeight: 32)
                    .background(Palette.selectionFill, in: Capsule())
                    .frame(minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(.auroraPress)
            .foregroundStyle(Palette.tint)
            .disabled(assistant.processing).accessibilityIdentifier("assistant-refresh-\(card.kind.rawValue)")
        }
    }
    private var symbol: String {
        switch card.kind {
        case .caffeineDraft: "cup.and.saucer"
        case .sleepDraft: "moon"
        case .energy: "sparkles"
        case .trends: "chart.bar"
        case .calendar: "calendar"
        case .reaction: "hand.tap"
        case .history: "clock.arrow.circlepath"
        case .exports: "square.and.arrow.up"
        case .briefing: "sun.horizon"
        case .reminders: "bell"
        case .clarification: "sparkle"
        case .capabilities: "questionmark.circle"
        case .repeatDrink: "cup.and.saucer"
        case .welcome: "hand.wave"
        case .energyProjection: "chart.xyaxis.line"
        case .energyCheckIn: "hand.raised"
        case .cutoffScenario: "moon.zzz"
        case .caffeineAtTime: "clock"
        case .receipt: card.state == .undone ? "arrow.uturn.backward" : "checkmark.circle"
        }
    }
    @ViewBuilder private var content: some View {
        if showsReviewInfo && draftActive && card.state == .ready && ([.caffeineDraft, .sleepDraft, .energyCheckIn] as [AssistantCard.Kind]).contains(card.kind) {
            InfoText(text: "Review before saving. Nothing is recorded until you tap Save.", id: "assistant-review-info")
        }
        switch card.kind {
        case .caffeineDraft: caffeineEditor
        case .sleepDraft: sleepEditor
        case .energy, .briefing:
            evidence
            if card.kind == .briefing {
                if card.state == .loading { ProgressView("Reading selected commitments…") }
                if card.state == .failed { Text(card.summary).font(.footnote).foregroundStyle(Palette.destructive) }
                let upcoming = CalendarAgenda.briefing(card.commitments, now: Date(timeIntervalSince1970: card.capturedAt / 1000), calendar: .current)
                if card.state != .loading && upcoming.isEmpty { Text("Nothing else on your calendars today.").font(.caption).foregroundStyle(Palette.textSecondary) }
                ForEach(upcoming, id: \.identity) { event in BriefingEventRow(event: event) }
                Button("Review My Day") { assistant.send("Review calendar", app: app) }.buttonStyle(.auroraSecondary)
            }
        case .trends: trends
        case .calendar: EmptyView()
        case .reaction:
            metricRows
            Button(card.state == .saved ? "Take another test" : "Start \(Vigilance.durationAdjective) test") { assistant.historySheet = .reactionTest }
                .buttonStyle(.auroraPrimary).accessibilityIdentifier("assistant-reaction-start")
        case .history:
            AssistantHistorySection(
                card: card,
                snapshotClock: snapshotClock,
                snapshotText: snapshotText,
                focusedField: $field,
                onEdit: edit
            )
        case .exports: exports
        case .energyProjection:
            if advancedInsights.locked { AdvancedInsightsOffer() } else { projection }
        case .energyCheckIn: checkInEditor
        case .cutoffScenario:
            if advancedInsights.locked { AdvancedInsightsOffer() }
            else { CutoffScenarioCardView(message: message, card: card, active: draftActive) }
        case .caffeineAtTime: CaffeineAtTimeCardView(message: message, card: card, active: active)
        case .reminders: reminders
        case .clarification:
            ForEach([AssistantIntent.logCaffeine, .logSleep, .explainEnergy, .energyProjection, .energyCheckIn, .weeklyTrends, .calendar, .help].compactMap(Capabilities.capability)) { capability in
                capabilityRow(capability)
            }
        case .capabilities:
            ForEach(Capability.Group.allCases.filter { $0 != .help }, id: \.self) { group in
                VStack(alignment: .leading, spacing: 0) {
                    SectionLabel(text: group.rawValue)
                    ForEach(Capabilities.all.filter { $0.group == group }) { capabilityRow($0, showsSymbol: true) }
                }
            }
        case .welcome: WelcomeChips()
        case .repeatDrink:
            if card.state == .ready {
                Button("Log It") { assistant.reviewRepeatDrink(message, app: app) }
                    .buttonStyle(.auroraPrimary).disabled(assistant.processing)
                    .accessibilityIdentifier("repeat-drink-review")
                Button("Not Today") { assistant.dismissRepeatDrink(message, app: app) }
                    .buttonStyle(.auroraSecondary)
                    .accessibilityIdentifier("repeat-drink-dismiss")
            }
        case .receipt where card.recordKind == "checkin":
            checkInReceipt
        case .receipt:
            if card.state == .expired {
                Button("Open records") { assistant.historySheet = .history }.buttonStyle(.auroraSecondary)
            }
            ForEach(card.records, id: \.identity) { row in
                let removed = card.state == .undone
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    valueRow(row.title, row.detail, labelFont: Typography.evidence, labelColor: removed ? Palette.textSecondary : Palette.textPrimary)
                        .strikethrough(removed)
                    Text(receiptRecordSubtitle(row))
                        .font(Typography.source)
                        .foregroundStyle(Palette.textSecondary)
                }
                .foregroundStyle(removed ? Palette.textSecondary : Palette.textPrimary)
                .accessibilityElement(children: .combine)
            }
            ForEach(card.metrics) { item in
                if item.id == "health" {
                    receiptHealthRow(item)
                    if item.missing {
                        Button("Open Aurora’s Apple Health") { router.showHealthConnection = true }
                            .buttonStyle(.auroraSecondary)
                            .accessibilityIdentifier("assistant-receipt-health-settings")
                    }
                } else {
                    VStack(alignment: .leading, spacing: Metrics.xxs) {
                        valueRow(item.label, item.value)
                        if !item.source.isEmpty { Text(item.source).font(Typography.source).foregroundStyle(Palette.textSecondary) }
                        if !item.detail.isEmpty { Text(item.detail).font(.footnote).foregroundStyle(Palette.textSecondary) }
                    }.padding(.vertical, Metrics.xxs).accessibilityElement(children: .combine)
                }
            }
            if card.state == .saved, card.recordKind == "caffeine", let id = card.recordID,
               let dose = app.state.doses.first(where: { $0.id == id }) {
                Button("Edit drink or time") { editingDose = .edit(dose) }
                    .buttonStyle(.auroraSecondary).accessibilityIdentifier("assistant-edit-dose")
                Button { app.tick(); impactDose = dose } label: { Label("Sleep Impact", systemImage: "moon.zzz") }
                    .buttonStyle(.auroraSecondary).accessibilityIdentifier("assistant-sleep-impact")
            }
            if card.state == .saved && card.recordID != nil && !card.title.lowercased().contains("updated") {
                HStack {
                    Button("Undo Entry") { assistant.undoReceipt(message, app: app) }
                        .buttonStyle(.auroraSecondary)
                        .accessibilityIdentifier("assistant-undo")
                        .disabled(!undoReady)
                        .task(id: message.id) {
                            if assistant.lastEntryReceipt == message.id, let saved = assistant.lastEntrySave {
                                try? await ContinuousClock().sleep(until: saved.advanced(by: .seconds(1)))
                            }
                            if !Task.isCancelled { undoReady = true }
                        }
                }
                    .transition(Motion.stateTransition(reduceMotion: reduceMotion))
            }
        }
    }
    /// Each setting appears once, as its own control, named as in Aurora
    /// settings. A switch that depends on another shows only once that one
    /// is on, nested under it. Aurora settings is the one place for the rest.
    @ViewBuilder private var reminders: some View {
        let prefs = assistant.conversation.preferences
        wakeReminderRow
        DrinkFollowUpControls()
        VStack(alignment: .leading, spacing: Metrics.xs) {
            Toggle("Offer Useful Updates", isOn: Binding(get: { assistant.conversation.preferences.proactive }, set: { enabled in
                assistant.conversation.preferences.proactive = enabled; assistant.save()
                Task { await assistant.syncBriefingNotification(prompt: enabled); await assistant.syncRepeatDrinkNotifications(app: app) }
            }))
            .accessibilityIdentifier("assistant-proactive")
            if prefs.proactive {
                Toggle("Morning Briefing", isOn: Binding(get: { assistant.conversation.preferences.morningBriefing }, set: { enabled in
                    assistant.conversation.preferences.morningBriefing = enabled; assistant.save()
                    Task { await assistant.syncBriefingNotification(prompt: enabled); await assistant.syncRepeatDrinkNotifications(app: app) }
                }))
                .padding(.leading, Metrics.md)
                .accessibilityIdentifier("assistant-morning-briefing")
            } else {
                Text("Morning briefing is available once this is on.").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        Toggle("Cutoff Reminder", isOn: Binding(get: { app.state.prefs.cutoffReminderOn }, set: { enabled in
            Task { await app.setReminder(enabled: enabled) }
        }))
        .disabled(app.state.prefs.cutoffHour == nil)
        if app.state.prefs.cutoffHour == nil {
            Text("Set a cutoff time in Settings first.").font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        if app.reminderStatus == .denied { NotificationsOffNotice() }
        Button("Manage Reminders") { assistant.showAssistantSettings = true }
            .buttonStyle(.auroraSecondary).accessibilityIdentifier("assistant-manage-reminders")
    }
    /// Label leading, quantity trailing on one baseline; stacks when the text
    /// size no longer fits both on a line.
    private func valueRow(_ label: String, _ value: String, labelFont: Font = Typography.label, labelColor: Color = Palette.textSecondary, valueFont: Font = Typography.value) -> some View {
        ViewThatFits(in: .horizontal) {
            // Fixed widths: ViewThatFits chooses this row only when both texts
            // fit whole, so a value just past the width never gets cut off.
            HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                Text(label).font(labelFont).foregroundStyle(labelColor).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text(value).font(valueFont).monospacedDigit().multilineTextAlignment(.trailing).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(label).font(labelFont).foregroundStyle(labelColor)
                Text(value).font(valueFont).monospacedDigit()
            }
        }
    }
    private var metricRows: some View {
        ForEach(card.metrics) { item in
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                valueRow(item.label, item.value)
                Text(item.source).font(Typography.source).foregroundStyle(Palette.textSecondary)
                if !item.detail.isEmpty { Text(item.detail).font(.footnote).foregroundStyle(Palette.textSecondary) }
            }.padding(.vertical, Metrics.xxs).accessibilityElement(children: .combine)
        }
    }
    @ViewBuilder private var evidence: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            if card.kind == .energy && card.state == .failed {
                Text(card.summary).font(.footnote).foregroundStyle(Palette.destructive)
            }
            if card.kind == .energy {
                let alertness = card.metrics.first { $0.id == "alertness" }
                if let alertness, alertness.missing {
                    EnergyMetricHero(item: alertness)
                } else if let snapshot = card.energy, let projection = snapshot.projection,
                          projection.points.contains(where: { $0.modeledScore != nil }) {
                    EnergyTimelineChart(
                        snapshot: snapshot,
                        projection: projection,
                        text: snapshotText,
                        timeZone: snapshotClock.timeZone,
                        compact: true,
                        identifier: "assistant-energy-compact-curve"
                    )
                } else if let alertness {
                    EnergyMetricHero(item: alertness, showsOutOfHundred: true)
                }
                if let outlook = card.energy?.outlook, !advancedInsights.locked {
                    EnergyOutlookView(outlook: outlook, text: snapshotText, clock: snapshotClock, compact: true)
                }
            } else {
                ForEach(card.briefingDisplayMetrics) { item in
                    EnergyMetricHero(
                        item: item,
                        sourceOverride: AssistantCard.briefingSourceText(for: item),
                        showsOutOfHundred: item.id == "alertness" && !item.missing
                    )
                }
                if let outlook = card.energy?.outlook, !advancedInsights.locked {
                    EnergyOutlookView(outlook: outlook, text: snapshotText, clock: snapshotClock, compact: true)
                }
            }
            // Missing inputs stay visible, with a way to add them.
            EnergyRecordActions(metrics: card.metrics) { kind in assistant.send(kind == "sleep" ? "Log sleep" : "Log caffeine", app: app) }
        }
    }
    @ViewBuilder private var projection: some View {
        if let energy = card.energy, let projection = energy.projection, !projection.points.isEmpty {
            if let line = card.projectionStatusLine { Text(line).font(.footnote).foregroundStyle(Palette.destructive) }
            let modeBinding = Binding(
                get: { activeProjectionMode(for: energy) },
                set: { projectionMode = $0 }
            )
            let chart = EnergyTimelineChart(
                snapshot: energy,
                projection: projection,
                text: snapshotText,
                timeZone: snapshotClock.timeZone,
                mode: modeBinding,
                onOpenModelDetails: { showModelDetails = true }
            )
            chart
            CardDisclosure(title: "What’s recorded in this window") { chart.observations.padding(.top, Metrics.xs) }
            CardDisclosure(title: "Model details") {
                ProjectionModelDetailsContent(snapshot: energy, text: snapshotText) {
                    showModelDetails = true
                }
            }
        } else {
            if let line = card.projectionStatusLine {
                Text(line).font(.footnote).foregroundStyle(card.state == .failed ? Palette.destructive : Palette.textSecondary)
            }
        }
    }
    @ViewBuilder private var checkInEditor: some View {
        if draftActive, let draft = assistant.pendingCheckIn {
            VStack(alignment: .leading, spacing: Metrics.md) {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    HStack(alignment: .center, spacing: Metrics.xs) {
                        Text(draft.scale == .kss ? EnergyCheckIn.scaleLabel : "Your energy, from 1 (very low) to 5 (very high)")
                            .font(Typography.label).foregroundStyle(Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if draft.scale == .kss { InfoButton(topic: "the Karolinska Sleepiness Scale", isShown: $showsKSSInfo) }
                    }
                    if showsKSSInfo && draft.scale == .kss { InfoText(text: EnergyCheckIn.kssInfo, id: "assistant-checkin-kss-info") }
                    checkInScale(draft)
                    Text(draft.rating.map { EnergyCheckIn(id: draft.id, recordedAt: draft.recordedAt, rating: $0, scale: draft.scale).ratingText } ?? "No rating chosen")
                        .font(Typography.value).monospacedDigit()
                        .accessibilityIdentifier("assistant-checkin-rating-value")
                }
                DateTimeField(label: "Time", date: Binding(get: { Date(timeIntervalSince1970: (assistant.pendingCheckIn?.recordedAt ?? app.now) / 1000) }, set: { assistant.pendingCheckIn?.recordedAt = $0.timeIntervalSince1970 * 1000 }), id: "assistant-checkin-time")
                if draft.rating != nil, let problem = draft.validate(now: AppModel.currentMillis()).message { fieldProblem(problem) }
                noteField(Binding(get: { assistant.pendingCheckIn?.note ?? "" }, set: { assistant.pendingCheckIn?.note = $0 }), id: "assistant-checkin-note")
                draftActions(save: draft.original == nil ? "Save check-in" : "Save correction", saveID: "assistant-checkin-save", disabled: false) { assistant.saveCheckIn(app: app) }
                recentCheckIns
            }
            .transition(Motion.stateTransition(reduceMotion: reduceMotion))
        } else {
            closedDraft(card.state == .saved ? nil : "This check-in is closed. Refresh to record a rating.")
            recentCheckIns
        }
    }
    /// Every point with its anchor, one row each; nothing is selected until
    /// the person picks. A correction keeps the scale it was recorded on.
    private func checkInScale(_ draft: EnergyCheckInDraft) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(draft.scale.range), id: \.self) { value in
                let selected = draft.rating == value
                Button { assistant.pendingCheckIn?.rating = value } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                        Text("\(value)").font(Typography.label.weight(.semibold)).monospacedDigit().frame(minWidth: 20, alignment: .leading)
                        Text(draft.scale.label(forRating: value) ?? "").font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Palette.tint : Palette.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(Palette.textPrimary)
                    .padding(.vertical, Metrics.xs)
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.auroraPress)
                .accessibilityLabel("\(value), \(draft.scale.label(forRating: value) ?? "")")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("assistant-checkin-rating-\(value)")
                if value != draft.scale.range.upperBound { Divider() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant-checkin-rating")
    }
    @ViewBuilder private var recentCheckIns: some View {
        if let recent = card.checkIn?.recent, !recent.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                SectionLabel(text: "Your Check-Ins · Last 7 Days")
                ForEach(recent.prefix(5)) { CheckInRow(checkIn: $0, text: snapshotText) }
            }
        }
    }
    @ViewBuilder private var checkInReceipt: some View {
        if let info = card.checkIn, let saved = info.saved {
            let undone = card.state == .undone
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                valueRow(saved.recordedScale == .kss ? "Sleepiness (KSS)" : "Energy", saved.ratingText, labelFont: Typography.evidence, labelColor: undone ? Palette.textSecondary : Palette.textPrimary)
                    .strikethrough(undone)
                Text(snapshotText.fullDateTime(saved.recordedAt)).font(Typography.source).foregroundStyle(Palette.textSecondary)
                if let note = saved.note { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
                if let previous = info.previous {
                    Text("Before the correction: \(previous.ratingText)").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
            .foregroundStyle(undone ? Palette.textSecondary : Palette.textPrimary)
            .accessibilityElement(children: .combine)
            if card.state == .saved {
                VStack(spacing: Metrics.xxs) {
                    Button(info.previous == nil ? "Undo Check-In" : "Undo Correction") { assistant.undoCheckIn(message, app: app) }
                        .buttonStyle(.auroraSecondary).accessibilityIdentifier("assistant-checkin-undo")
                    quietButton("Edit Check-In") { assistant.editCheckIn(message, app: app) }
                        .disabled(assistant.processing).accessibilityIdentifier("assistant-checkin-edit")
                }
                .transition(Motion.stateTransition(reduceMotion: reduceMotion))
            }
        }
    }
    private func saveDrink() {
        guard draftActive else { return }
        assistant.saveDose(app: app)
    }

    private func reviewDrink() {
        guard draftActive, let draft = assistant.pendingDraft else { return }
        if assistant.submitNamedDrink(app: app) { return }
        triedSaving = true
        if let error = CaffeineLog.validate(draft, now: AppModel.currentMillis()).message {
            field = .amount
            AssistantView.announce(error)
        } else if SavePolicy.needsReview(draft) {
            checkingAmount = true
        } else { saveDrink() }
    }

    @ViewBuilder private var caffeineEditor: some View {
        if draftActive, let draft = assistant.pendingDraft {
            VStack(alignment: .leading, spacing: Metrics.md) {
                if let proposal = assistant.localDrinkReview.proposal {
                    valueRow("Drink", proposal.draft.source)
                    valueRow("Caffeine", proposal.draft.mg + " mg")
                    Text(proposal.provenance)
                        .font(Typography.source)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(snapshotText.fullDateTime(proposal.draft.timestamp) + " · " + proposal.timeZone)
                        .font(Typography.source)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("To change these fields, Discard and state the complete drink again.")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                    draftActions(save: "Save Caffeine", saveID: "assistant-dose-save",
                                 disabled: !assistant.localDrinkReview.canSave(draft) || CaffeineLog.validate(draft, now: AppModel.currentMillis()) != .valid) {
                        reviewDrink()
                    }
                } else {
                    CaffeineServingBar(draft: draft)
                    LabeledField(label: "Amount", unit: "mg", isFocused: field == .amount) {
                        TextField(typeSize.isAccessibilitySize ? "" : "Enter amount", text: Binding(get: { assistant.pendingDraft?.mg ?? "" }, set: { value in assistant.updateDrink { $0.mg = value } }))
                            .keyboardType(.numberPad).font(Typography.evidence).monospacedDigit().focused($field, equals: .amount)
                            .accessibilityLabel("Amount, milligrams")
                            .accessibilityIdentifier("assistant-dose-amount")
                    }
                    // Mirrors Save's own validation once something is typed; Save
                    // stays enabled and still reports an empty amount itself.
                    if triedSaving || !draft.mg.isEmpty, let problem = CaffeineLog.validate(draft, now: AppModel.currentMillis()).message {
                        fieldProblem(problem).accessibilityIdentifier("assistant-amount-error")
                    }
                    LabeledField(label: "Drink", isFocused: field == .source) {
                        TextField(typeSize.isAccessibilitySize ? "" : "Coffee, tea…", text: Binding(get: { assistant.pendingDraft?.source ?? "" }, set: { value in assistant.updateDrink { $0.source = value } }))
                            .font(Typography.evidence).focused($field, equals: .source)
                            .accessibilityLabel("Drink or source")
                            .accessibilityIdentifier("assistant-dose-source")
                            .submitLabel(draft.mg.isEmpty && assistant.followsDrinkClock ? .send : .done)
                            .onSubmit {
                                if draftActive, !assistant.submitNamedDrink(app: app) { field = nil }
                            }
                    }
                    if draft.mg.isEmpty && assistant.followsDrinkClock {
                        Text("Or type a drink like “coffee” and press Send to log a standard serving.")
                            .font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    DateTimeField(label: assistant.followsDrinkClock ? "Time · now when saved" : "Time", date: Binding(get: {
                        Date(timeIntervalSince1970: (assistant.followsDrinkClock ? app.now : draft.timestamp) / 1000)
                    }, set: { date in
                        assistant.followsDrinkClock = false
                        assistant.updateDrink { $0.timestamp = date.timeIntervalSince1970 * 1000 }
                    }), id: "assistant-dose-time")
                    if !assistant.followsDrinkClock {
                        Button("Use current time") {
                            app.tick()
                            assistant.followsDrinkClock = true
                            assistant.updateDrink { $0.timestamp = app.now }
                        }.buttonStyle(.auroraPress)
                    }
                    if let provenance = assistant.visibleDraftProvenance {
                        Text(provenance)
                            .font(Typography.source)
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("assistant-dose-source-line")
                    }
                    draftActions(save: "Save Caffeine", saveID: "assistant-dose-save", disabled: false) { reviewDrink() }
                }
            }
            .transition(Motion.stateTransition(reduceMotion: reduceMotion))
        } else if card.state == .expired, let draft = card.unfinishedDrink {
            Text("Unfinished drink · " + (draft.source.isEmpty ? "No name" : draft.source) + (draft.mg.isEmpty ? "" : " · " + draft.mg + " mg"))
            Button("Resume drink") { assistant.resumeDrink(message.id, app: app) }
                .buttonStyle(.auroraSecondary).disabled(assistant.pendingMessageID != nil || assistant.processing)
                .accessibilityIdentifier("resume-drink")
        } else if card.state == .saved {
            Text("See the receipt for the saved entry.")
        } else { closedDraft("This draft is closed. Refresh to record an entry.") }
    }
    private func fieldProblem(_ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: StatusTone.error.symbol).accessibilityHidden(true) }
            .font(.footnote).foregroundStyle(Palette.destructive)
    }
    /// An optional note, named once for VoiceOver.
    private func noteField(_ text: Binding<String>, id: String) -> some View {
        LabeledField(label: "Note", isFocused: field == .note) {
            TextField("Optional note", text: text)
                .font(Typography.evidence).focused($field, equals: .note)
                .accessibilityLabel("Note").accessibilityIdentifier(id)
        }
    }
    /// A full-width quiet action: the whole 44 pt row is the target, not
    /// just its text.
    private func quietButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.auroraPress)
        .foregroundStyle(Palette.tint)
    }
    /// Save leads; Discard is the quiet way out. Stacked so both keep a full
    /// touch target at every text size.
    private func draftActions(save: String, saveID: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: Metrics.xxs) {
            // UIKit's touch-up, not SwiftUI's press: an iPad keyboard
            // minimizing at the tap dropped a Button's action (#71).
            PrimaryTouchButton(title: save, identifier: saveID, action: action).disabled(disabled)
            quietButton("Discard") { assistant.discardDraft() }
                .accessibilityIdentifier("assistant-discard")
        }
        .padding(.top, Metrics.xxs)
    }
    @ViewBuilder private func closedDraft(_ note: String?) -> some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            if card.state == .saved {
                Text(closedSavedSummary)
                    .font(Typography.explanation)
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("assistant-draft-closed-summary")
            } else {
                metricRows
            }
            if let note, !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        .transition(Motion.stateTransition(reduceMotion: reduceMotion))
    }

    private var closedSavedSummary: String {
        switch card.kind {
        case .caffeineDraft:
            let amount = card.metrics.first { $0.id == "amount" }?.value
            let source = card.metrics.first { $0.id == "source" }?.value
            let parts = [amount, source].compactMap { value -> String? in
                guard let value, !value.isEmpty, value != "Not specified" else { return nil }
                return value
            }
            return parts.isEmpty ? "Submitted." : parts.joined(separator: " · ")
        case .sleepDraft:
            let start = card.metrics.first { $0.id == "start" }?.value
            let end = card.metrics.first { $0.id == "end" }?.value
            if let start, let end, start != "Not set", end != "Not set" {
                return "\(start) – \(end)"
            }
            return "Submitted."
        case .energyCheckIn:
            if let rating = card.metrics.first(where: { $0.id == "rating" })?.value, rating != "Not chosen" {
                return rating
            }
            return "Submitted."
        default:
            return "Submitted."
        }
    }

    private func receiptRecordSubtitle(_ row: AssistantCard.Record) -> String {
        let zone = snapshotClock.timeZone.abbreviation(for: Date(timeIntervalSince1970: row.date / 1000)) ?? card.timeZone
        let when = snapshotText.fullDateTime(row.date) + " " + zone
        if row.isSample { return "Sample Data · \(when)" }
        if !row.editable && !row.source.isEmpty {
            return "\(row.source) · read-only · \(when)"
        }
        if !row.source.isEmpty && row.source != "Manual" {
            return "\(row.source) · \(when)"
        }
        return when
    }

    private static let legacyHealthSuccessBoilerplate = "Apple Health confirmed Aurora’s copy of this entry."

    @ViewBuilder
    private func receiptHealthRow(_ item: AssistantCard.Metric) -> some View {
        let cleanDetail = item.detail == Self.legacyHealthSuccessBoilerplate ? "" : item.detail
        let isPending = item.value.localizedCaseInsensitiveContains("pending")
        let isCaution = !item.missing && !cleanDetail.isEmpty
        VStack(alignment: .leading, spacing: Metrics.xxs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    Text(item.label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 0)
                    healthStatusBadge(item.value, isError: item.missing, isCaution: isCaution, isPending: isPending)
                }
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text(item.label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                    healthStatusBadge(item.value, isError: item.missing, isCaution: isCaution, isPending: isPending)
                }
            }
            if !cleanDetail.isEmpty {
                Text(cleanDetail)
                    .font(.footnote)
                    .foregroundStyle(item.missing ? StatusTone.error.foreground : Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Metrics.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assistant-receipt-health")
    }

    @ViewBuilder
    private func healthStatusBadge(_ value: String, isError: Bool, isCaution: Bool, isPending: Bool) -> some View {
        if isError {
            StatusBadge(text: value, tone: .error)
        } else if isCaution {
            StatusBadge(text: value, tone: isPending ? .neutral : .warning)
        } else {
            Label {
                Text(value)
            } icon: {
                Image(systemName: "checkmark.circle").accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.textSecondary)
        }
    }
    @ViewBuilder private var sleepEditor: some View {
        if draftActive, let entry = assistant.pendingSleep {
            VStack(alignment: .leading, spacing: Metrics.md) {
                Picker("Sleep type", selection: Binding(get: { entry.type }, set: { assistant.pendingSleep?.type = $0 })) {
                    Text("Sleep").tag(SleepType.sleep)
                    Text("Nap").tag(SleepType.nap)
                }.pickerStyle(.segmented)
                Text(entry.type == .nap ? "Alertness can dip briefly after waking." : "For overnight sleep, start on the day you went to bed.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                sleepTime("Start", key: \.start, id: "start")
                sleepTime("End", key: \.end, id: "end")
                // Duration and problems only once both times are the person's.
                if let draft = entry.draft {
                    valueRow("Duration", draft.end < draft.start ? "Check dates" : formatHoursMinutes(durationMs: draft.end - draft.start))
                        .accessibilityElement(children: .combine)
                    if let problem = entry.validate(now: AppModel.currentMillis()).message { fieldProblem(problem) }
                }
                noteField(Binding(get: { assistant.pendingSleep?.note ?? "" }, set: { assistant.pendingSleep?.note = $0 }), id: "assistant-sleep-note")
                draftActions(save: "Save sleep", saveID: "assistant-sleep-save", disabled: entry.validate(now: AppModel.currentMillis()) != .valid) {
                    if entry.needsTimeCheck { checkingSleep = true } else { assistant.saveSleep(app: app) }
                }
            }
            .transition(Motion.stateTransition(reduceMotion: reduceMotion))
        } else { closedDraft(card.state == .saved ? nil : "This draft is closed. Refresh to record sleep.") }
    }
    /// A sleep time once the person has added it; until then, a button that
    /// adds it at the current minute, a neutral starting point to change,
    /// never a proposed bedtime or wake time.
    @ViewBuilder private func sleepTime(_ label: String, key: WritableKeyPath<ManualSleep.Entry, Millis?>, id: String) -> some View {
        if assistant.pendingSleep?[keyPath: key] != nil {
            DateTimeField(label: label, date: sleepDate(key), id: "assistant-sleep-\(id)")
        } else {
            Button("Add \(label.lowercased())") { assistant.pendingSleep?[keyPath: key] = ManualSleep.addedTime(now: AppModel.currentMillis()) }
                .buttonStyle(.auroraSecondary).accessibilityIdentifier("assistant-sleep-add-\(id)")
        }
    }
    private func sleepDate(_ key: WritableKeyPath<ManualSleep.Entry, Millis?>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: (assistant.pendingSleep?[keyPath: key] ?? app.now) / 1000) }, set: { assistant.pendingSleep?[keyPath: key] = $0.timeIntervalSince1970 * 1000 })
    }
    @ViewBuilder private var trends: some View {
        Picker("Recorded Signal", selection: $metric) { ForEach(["Caffeine", "Sleep", "Reaction"], id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented).accessibilityIdentifier("assistant-trend-metric")
        Picker("Range", selection: $days) { Text("Week").tag(7); Text("Month").tag(30) }.pickerStyle(.segmented).accessibilityIdentifier("assistant-trend-range")
        if advancedInsights.locked && (days > 7 || metric == "Sleep") {
            AdvancedInsightsOffer()
        } else if let series = card.series.first(where: { $0.metric == metric && $0.days == days }) {
            DailyBarChart(title: metric == "Caffeine" && days == 7 ? "Recorded caffeine · this week" : "Recorded \(metric.lowercased()) · \(days) days", days: series.points.map {
                .init(date: $0.date, value: $0.value, title: snapshotText.weekdayDate($0.date), readout: $0.detail, isSample: $0.sample)
            }, unit: series.unit, accent: metric == "Caffeine" ? Palette.caffeineAccent : Palette.tint, defaultIndex: series.points.lastIndex { $0.value != nil }, accessibilitySummary: series.summary, emptyMessage: "No \(metric.lowercased()) recorded in this range.", framed: false)
                .id("\(metric)-\(days)")
                .environment(\.timeZone, snapshotClock.timeZone)
            if let comparison = series.visibleComparison {
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text(comparison).font(.footnote).foregroundStyle(Palette.textSecondary)
                    if let detail = series.visibleComparisonDetail {
                        Text(detail).font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func edit(_ row: AssistantCard.Record) {
        let current = AssistantCards.make(.history, state: app.state, now: app.now, clock: app.clock, text: app.text).records.first { $0.identity == row.identity }
        guard current == row else { assistant.failure = "This record changed. Refresh history before editing."; return }
        if row.kind == "caffeine", let dose = app.state.doses.first(where: { $0.id == row.id }), CaffeineLog.isEditable(dose) { editingDose = .edit(dose) }
        if row.kind == "sleep", let sleep = app.state.sleeps.first(where: { $0.id == row.id }), RecordID.isManualSleep(sleep.id) { editingSleep = .edit(sleep) }
    }
    private var exports: some View {
        Button { showsExportPicker = true } label: {
            Label("Export CSV", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.auroraPrimary)
        .accessibilityIdentifier("assistant-export-open")
    }
    @ViewBuilder private var calendar: some View {
        if card.state == .loading {
            Card { Label(card.title, systemImage: "calendar").font(.headline); ProgressView("Reading selected commitments…"); Text("No changes have been made.").font(.caption) }
        } else {
            CalendarReviewCard(service: assistant.calendars, snapshot: card.commitments, editable: active, snapshotMessage: card.state == .failed ? card.summary : nil, capturedAt: Date(timeIntervalSince1970: card.capturedAt / 1000), onOutcome: { text, updated in
                var receipt = AssistantCard(kind: .receipt, capturedAt: app.now, title: updated == nil ? "Calendar change not confirmed" : "Calendar updated", summary: text)
                receipt.state = updated == nil ? .failed : .saved
                if let updated { receipt.commitments = [updated] }
                assistant.appendCard(receipt)
            }) { assistant.showCalendarSettings = true }
        }
    }
}

private struct AssistantHistorySection: View {
    let card: AssistantCard
    let snapshotClock: LocalClock
    let snapshotText: DateText
    var focusedField: FocusState<AssistantCardView.CardField?>.Binding
    let onEdit: (AssistantCard.Record) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var source = "All sources"
    @State private var historyDays = 0
    @State private var historyDrinkFilter: CaffeineHistoryFilter.DrinkFilter = .all
    @State private var historyLimit = 30

    var body: some View {
        let drinkOptions = self.drinkOptions
        let records = self.filteredRecords
        VStack(alignment: .leading, spacing: Metrics.sm) {
            searchSection
            filterControls(drinkOptions: drinkOptions)
            recordsList(records: records)
        }
    }

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: Metrics.sm) {
            LabeledField(label: "Search saved history", isFocused: focusedField.wrappedValue == .search) {
                TextField(typeSize.isAccessibilitySize ? "" : "Search saved records", text: $query)
                    .font(Typography.evidence)
                    .focused(focusedField, equals: .search)
                    .accessibilityLabel("Search saved history")
                    .accessibilityIdentifier("assistant-history-search")
            }
            Text(CaffeineSearchScope.savedHistory.scopeNotice)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
        }
    }

    @ViewBuilder
    private func filterControls(drinkOptions: [CaffeineHistoryFilter.DrinkOption]) -> some View {
        Picker("Date Range", selection: $historyDays) {
            Text("7d").accessibilityLabel("7 days").tag(7)
            Text("30d").accessibilityLabel("30 days").tag(30)
            Text("All").tag(0)
        }
        .pickerStyle(.segmented)
        Picker("Source", selection: $source) {
            ForEach(["All sources", "Manual", "Health", "Sample Data", "Recorded"], id: \.self) { item in
                Text(item).tag(item)
            }
        }
        if drinkOptions.count > 1 {
            Picker("Drink", selection: $historyDrinkFilter) {
                ForEach(drinkOptions) { option in
                    Text("\(option.label) (\(option.count))").tag(option.filter)
                }
            }
            .accessibilityIdentifier("assistant-history-drink-filter")
        }
    }

    @ViewBuilder
    private func recordsList(records: [AssistantCard.Record]) -> some View {
        let shown = records.prefix(historyLimit)
        let samples = shown.filter(\.isSample)
        if records.isEmpty {
            emptyState
        }
        ForEach(shown.filter { !$0.isSample }, id: \.identity) { row in
            historyRow(row)
        }
        // Sample Data is labeled once, above its own rows.
        if !samples.isEmpty {
            SampleDataBadge().padding(.top, Metrics.xs)
            ForEach(samples, id: \.identity) { row in
                historyRow(row)
            }
        }
        if records.count > historyLimit {
            Button("Show more records (\(records.count) total)") {
                historyLimit += 30
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            Text("No matching records in this snapshot.").foregroundStyle(Palette.textSecondary)
            if !trimmedQuery.isEmpty || source != "All sources" || historyDays != 0 || historyDrinkFilter != .all {
                Button("Clear Filters") {
                    query = ""
                    source = "All sources"
                    historyDays = 0
                    historyDrinkFilter = .all
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.tint)
                .frame(minHeight: Metrics.minimumTouchTarget)
            }
        }
    }

    private func historyRow(_ row: AssistantCard.Record) -> some View {
        // A sample row's source is the section's badge.
        let rowSource = row.isSample ? [] : [row.source]
        let zone = snapshotClock.timeZone.abbreviation(for: Date(timeIntervalSince1970: row.date / 1000)) ?? card.timeZone
        let when = row.kind == "caffeine" ? snapshotText.fullDateTime(row.date) + " " + zone : snapshotText.weekdayDate(row.date)
        let detail = ([when] + rowSource + [row.editable ? "Edit" : "Read-only"]).joined(separator: " · ")
        return Button { onEdit(row) } label: {
            HStack(spacing: Metrics.sm) {
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text(row.title + " · " + row.detail).font(.subheadline.weight(.medium)).monospacedDigit()
                    Text(detail).font(Typography.source).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
                if row.editable {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textTertiary).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.auroraPress)
        .disabled(!row.editable)
    }

    private var rangeStart: Millis? {
        CaffeineHistoryFilter.rangeStart(
            rangeDays: historyDays == 0 ? nil : historyDays,
            now: card.capturedAt,
            clock: snapshotClock
        )
    }

    private var drinkOptions: [CaffeineHistoryFilter.DrinkOption] {
        let start = rangeStart
        var labels: [String?] = []
        for row in card.records where row.kind == "caffeine" {
            if let start, row.date < start { continue }
            labels.append(row.title)
        }
        return CaffeineHistoryFilter.drinkOptions(
            fromSourceLabels: labels,
            activeFilter: historyDrinkFilter,
            treatGenericCaffeineAsUnnamed: true
        )
    }

    private var filteredRecords: [AssistantCard.Record] {
        let start = rangeStart
        return card.records.filter { matches($0, since: start) }
    }

    private func matches(_ row: AssistantCard.Record, since start: Millis?) -> Bool {
        if let start, row.date < start { return false }
        if historyDrinkFilter != .all {
            guard row.kind == "caffeine", historyDrinkFilter.matchesSourceLabel(row.title) else { return false }
        }
        if source != "All sources", row.source != source { return false }
        if !trimmedQuery.isEmpty {
            let haystack = row.title + " " + row.detail + " " + row.kind
            guard haystack.localizedCaseInsensitiveContains(trimmedQuery) else { return false }
        }
        return true
    }
}

/// A disclosure inside a card whose whole title row is a 44 pt target.
struct CardDisclosure<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        DisclosureGroup {
            content()
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}

/// A draft's date and time: the label above, then the date and time chips
/// from the card's leading edge, so every row's chips line up. At
/// accessibility sizes each chip gets its own row instead of squeezing the
/// label. VoiceOver hears each picker's own name once ("Start, date").
private struct DateTimeField: View {
    let label: String
    @Binding var date: Date
    let id: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            Text(label).font(Typography.label).foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.xs))
                : AnyLayout(HStackLayout(spacing: Metrics.xs))
            layout {
                DatePicker("\(label), date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    .labelsHidden().frame(minHeight: Metrics.minimumTouchTarget)
                    .accessibilityIdentifier("\(id)-date")
                DatePicker("\(label), time", selection: $date, in: ...Date.now, displayedComponents: .hourAndMinute)
                    .labelsHidden().frame(minHeight: Metrics.minimumTouchTarget)
                    .accessibilityIdentifier("\(id)-time")
            }
        }
    }
}

private extension AssistantCard.Record {
    var isSample: Bool { source == "Sample Data" }
}

enum EnergyCardTiming {
    /// An energy snapshot older than this is labeled as earlier. Its
    /// results never change; Refresh captures a new one.
    static let staleAfterMs: Millis = hourMs
}

/// One upcoming event in the briefing: its time, then its title, marked by
/// its calendar's color.
private struct BriefingEventRow: View {
    let event: Commitment

    private var time: String {
        event.allDay == true ? "All day" : event.start.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
            Circle().fill(Color(calendarHex: event.colorHex) ?? Palette.tint).frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(time).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            Text(event.title).font(.subheadline).foregroundStyle(Palette.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lets the person pick one of the five CSV export types, then explicitly
/// invoke the native share sheet without auto-exporting.
private struct ExportPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected: ExportKind = .caffeineEntries

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    ForEach(ExportKind.allCases) { kind in
                        let isSelected = selected == kind
                        Button {
                            selected = kind
                        } label: {
                            HStack(spacing: Metrics.sm) {
                                if !typeSize.isAccessibilitySize {
                                    Image(systemName: kind.symbol)
                                        .frame(width: 24)
                                        .foregroundStyle(isSelected ? Palette.tint : Palette.textSecondary)
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Palette.textPrimary)
                                    Text(kind.subtitle(for: app.state))
                                        .font(.caption)
                                        .foregroundStyle(Palette.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: Metrics.xs)
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Palette.tint : Palette.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, Metrics.sm)
                            .padding(.vertical, Metrics.xs)
                            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                                    .fill(isSelected ? Palette.selectionFill : Palette.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                                    .strokeBorder(isSelected ? Palette.tint : Palette.cardBorder)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.auroraPress)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("export-option-\(kind.rawValue)")
                    }
                }
                .frame(maxWidth: Metrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(Metrics.lg)
            }
            .background(Palette.screen)
            .toolbarBackground(Palette.screen, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Metrics.xs) {
                    if typeSize.isAccessibilitySize {
                        Text(selected.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Selected: \(selected.title)")
                            .accessibilityIdentifier("assistant-export-selected")
                    }
                    ShareLink(
                        item: CSVFile(name: selected.filename) { [state = app.state, clock = app.clock, selected] in
                            selected.csv(state: state, now: (Date.now.timeIntervalSince1970 * 1000).rounded(), clock: clock)
                        },
                        preview: SharePreview(selected.title)
                    ) {
                        Label(typeSize.isAccessibilitySize ? "Share CSV" : "Share \(selected.title) CSV", systemImage: "square.and.arrow.up")
                    }
                    .id(selected)
                    .buttonStyle(.auroraPrimary)
                    .accessibilityLabel("Share \(selected.title) CSV")
                    .accessibilityIdentifier("assistant-export-share")
                }
                .frame(maxWidth: Metrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Metrics.lg)
                .padding(.vertical, Metrics.sm)
                .background(Palette.screen)
            }
            .navigationTitle("Export CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.66), .large])
        .presentationDragIndicator(.visible)
    }
}
