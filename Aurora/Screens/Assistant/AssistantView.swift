import AuroraCore
import EventKit
import SwiftUI
import UIKit

struct AssistantView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AssistantModel.self) private var assistant
    @State private var dictation = OnDeviceDictation()
    @State private var input = ""
    @State private var caffeineShortcut = CaffeineReviewHandoff.shared
    /// RootView owns the blocking welcome; do not open a review behind it.
    var shortcutCovered: () -> Bool = { false }
    /// How far the software keyboard reaches up from the screen's bottom.
    @State private var keyboardOverlap: CGFloat = 0
    /// The largest keyboard overlap since a card field started being edited.
    @State private var heldOverlap: CGFloat = 0
    /// Messages at least partly on screen, and whether the end is.
    /// Which messages, and whether the end, are on screen. Held by
    /// reference, not as view state: they change on every scroll and are
    /// only read when a message arrives. As state, each change re-ran the
    /// conversation's layout, and on iOS 26.5 at the largest text that
    /// flipped them again, so the main thread never went idle.
    @State private var visibility = Visibility()
    fileprivate final class Visibility {
        var messages: Set<UUID> = []
        var end = true
        /// Within most of a screen of the end (iOS 18 and later only).
        var nearEnd = true
        /// Whether the end really is on screen now. `end` stays true while
        /// Aurora shows a long reply's start; this one doesn't, so a taller
        /// bottom area can't pull the page to the end past that start.
        var endOnScreen = true
        /// The person's own message just showed the end and they haven't
        /// scrolled since, so the reply is what they are waiting to read,
        /// even if the scroll to the end hasn't finished when it arrives.
        var awaitingReply = false
        /// The person is dragging or flinging the conversation (iOS 18 and
        /// later). Only their own scrolling changes where they are reading;
        /// Aurora revealing a long card's start doesn't move them away from
        /// the latest message.
        var userScrolling = false {
            didSet { if userScrolling { awaitingReply = false } }
        }
        /// What a taller bottom area keeps in view (`ConversationFollow`).
        var follow = ConversationFollow()
        var revealTask: Task<Void, Never>?
    }
    @State private var viewportHeight: CGFloat = 0
    /// Where the visible part of the conversation ends, in its own
    /// coordinates: above the bottom area's inset (iOS 18 and later; nil
    /// uses the viewport's height).
    @State private var visibleBottom: CGFloat?
    /// The first message added while earlier messages were being read.
    @State private var heldMessage: UUID?
    /// The held message's top is below the visible area. Measured, so "New
    /// message below" never shows while the message is on screen.
    @State private var heldBelow = false
    private static let top = "top"
    /// The first message shown (`ConversationWindow`); nil shows the latest.
    @State private var windowStart: Int?
    @State private var composerWidth: CGFloat = 0
    /// The fixed bottom area's height; it changes when quick actions hide
    /// for card editing and come back.
    @State private var composerHeight: CGFloat = 0
    @FocusState private var composerFocused: Bool
    private static let viewport = "conversation"
    /// How far Clear conversation's erase has run (`ConversationErase`).
    @State private var erased: Double = 0
    /// From the erase's start until the welcome is back; takes no touches.
    @State private var clearing = false
    @State private var showBedtimeDetails = false
    @State private var previousMessageCount = 0

    var body: some View {
        @Bindable var assistant = assistant
        @Bindable var router = router
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            top(proxy)
                            messageList(proxy)
                            followUpActions
                            statusAndFailure
                            Color.clear.frame(height: 1).id("bottom")
                                .trackingVisibility(onScreen) { visible in
                                    visibility.end = visible; visibility.endOnScreen = visible
                                    if visible { visibility.follow.stopFollowing() }
                                    if visible && heldMessage != nil { heldMessage = nil }
                                }
                                .onDisappear { visibility.end = false; visibility.endOnScreen = false }
                            // QA showed the conversation could not scroll a card's
                            // Save above the composer while the number pad was up:
                            // its extent stopped short by about the keyboard. While
                            // a card field is edited, extend the end by the keyboard
                            // overlap so Save can always be scrolled into view.
                            // Gate on the held slack, not the live overlap: on
                            // iPad the overlap can read 0 for a frame while the
                            // keyboard collapses, and dropping the spacer then
                            // clamped the scroll offset and moved Save from
                            // under the first tap (#71).
                            if editingCard && editingSlack > 0 {
                                Color.clear.frame(height: editingSlack).accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: Metrics.contentMaxWidth).frame(maxWidth: .infinity)
                        .padding(Metrics.lg)
                    }
                    // Exactly the window's width. Unpinned, the conversation laid
                    // out 1/3 pt wider than a 402 pt iPhone, the composer inset
                    // took that width too, and without the old opaque bar behind
                    // it (#87's glass) the field sat 1/3 pt off the cards' column
                    // (testComposerSharesTheCardColumn).
                    .containerRelativeFrame(.horizontal)
                    // Opens at the latest message, including right after the
                    // launch welcome; a new conversation opens on its welcome card,
                    // read from the top. Scrolled once rather than with
                    // defaultScrollAnchor(.bottom): on iOS 26.5 that anchor, with
                    // the lazy stack's estimated heights, kept the conversation
                    // re-laying out so the main thread never went idle.
                    .onAppear { if !ConversationReveal.opensAtWelcome(assistant.conversation.messages) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onDisappear { visibility.revealTask?.cancel() }
                    .coordinateSpace(.named(Self.viewport))
                    .trackingConversationEnd(visibility, layoutChanged: { old, new in
                        guard !visibility.userScrolling,
                              case .start(let id) = visibility.follow.afterLayoutChanged(
                                from: old, to: new, latestMessage: assistant.conversation.messages.last?.id,
                                holding: heldMessage != nil)
                        else { return }
                        reveal(proxy, id, anchor: .top)
                    }, conversationEndChanged)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if viewportHeight != $0 { viewportHeight = $0 } }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: keyboardOverlap) { _, new in if editingCard && new > heldOverlap { heldOverlap = new } }
                    .onChange(of: editingCard) { _, editing in heldOverlap = editing ? max(heldOverlap, keyboardOverlap) : 0 }
                    .overlay { ConversationErase(progress: erased, reduceMotion: reduceMotion) }
                    .overlay(alignment: .bottom) { newMessageBelow(proxy) }
                    .animation(Motion.content(reduceMotion: reduceMotion), value: showsNewBelow)
                    // A taller bottom area would otherwise cover what the person
                    // was reading: the end, only when it really is on screen, or
                    // the start of the reply just revealed.
                    .onChange(of: composerHeight) { old, new in
                        switch visibility.follow.afterBottomAreaGrew(from: old, to: new, atEnd: visibility.endOnScreen, holding: heldMessage != nil) {
                        case .start(let id): reveal(proxy, id, anchor: .top)
                        case .end: reveal(proxy, "bottom", anchor: .bottom)
                        case .none, .hold, .top: break
                        }
                    }
                    // Dismissing the keyboard can shift a revealed title under
                    // the bar without changing the composer's measured height.
                    // Wait for UIKit's completion rather than guessing a delay.
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                        guard !visibility.userScrolling,
                              case .start(let id) = visibility.follow.afterKeyboardDismissed(
                                latestMessage: assistant.conversation.messages.last?.id, holding: heldMessage != nil)
                        else { return }
                        reveal(proxy, id, anchor: .top)
                    }
                    .onChange(of: assistant.conversation.messages.last?.id) { _, _ in
                        let count = assistant.conversation.messages.count
                        let prior = previousMessageCount
                        previousMessageCount = count
                        // Completing an editor replaces it with a receipt, often
                        // leaving the same number of messages.
                        if prior == count, let last = assistant.conversation.messages.last, last.card?.kind == .receipt {
                            heldMessage = nil
                            reveal(proxy, last.id, anchor: .top)
                            repliesArrived(assistant.conversation.messages.suffix(1), announce: true)
                        } else {
                            messagesChanged(from: prior, proxy)
                        }
                    }
                    .onAppear { previousMessageCount = assistant.conversation.messages.count }
                    .onChange(of: assistant.pendingMessageID) { _, id in
                        guard let id, assistant.conversation.messages.contains(where: { $0.id == id && $0.card?.unfinishedDrink != nil }) else { return }
                        reveal(proxy, id, anchor: .top)
                    }
                }
                composer
            }
            .background(Palette.screen)
            // A solid bar: on iOS 26 the default only fades, and scrolled
            // cards stayed readable behind the title and buttons.
            .toolbarBackground(Palette.screen, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationTitle("Aurora")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 7) {
                        // The crisp mark at rest; the flowing ribbon only while working.
                        ZStack {
                            if assistant.processing {
                                AuroraActivity(active: true, subdued: true).frame(width: 28, height: 20)
                                    .transition(.opacity)
                            } else {
                                AuroraMark().frame(width: 22, height: 22).transition(.opacity)
                            }
                        }
                        .frame(width: 28, height: 22)
                        .animation(Motion.content(reduceMotion: reduceMotion), value: assistant.processing)
                        Text("Aurora").font(.headline)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("Aurora")
                    // The bar caps its text size; a long press shows it full size.
                    .accessibilityShowsLargeContentViewer()
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { assistant.historySheet = .history } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("Your records").accessibilityIdentifier("assistant-history")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { assistant.showAssistantSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Aurora Settings").accessibilityIdentifier("assistant-settings")
                }
            }
            // Inside the NavigationStack: placed over it, the glow's full-window
            // host took every accessibility hit on iPadOS 26, so nothing under
            // it was reachable by VoiceOver or UI tests.
            .overlay { AuroraEdgeGlow(active: assistant.processing).allowsHitTesting(false).accessibilityHidden(true).ignoresSafeArea() }
            .allowsHitTesting(!clearing)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: clearing) { _, started in started }
        }
        // One continuous screen color edge to edge: behind the conversation,
        // the glass composer, the home indicator and the keyboard.
        .background(Palette.screen.ignoresSafeArea())
        .task { await assistant.start(app: app); await reviewShortcutIfReady() }
        .task(id: caffeineShortcut.request.requested) { await reviewShortcutIfReady() }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await reviewShortcutIfReady() } }
        }
        .modifier(ConversationObservers(assistant: assistant, router: router, app: app, dictation: dictation,
                                        input: $input, keyboardOverlap: $keyboardOverlap, composerFocused: composerFocused))
        .modifier(ConversationSheets(assistant: assistant, router: router, app: app, showHealthConnection: $router.showHealthConnection, onDismiss: sheetClosed))
        .sheet(isPresented: $showBedtimeDetails) { CaffeineModelDetailsSheet() }
    }

    /// This UI owner reads the real presentation state at consumption time,
    /// including again after start() suspends. Dismissal never replays a request.
    @MainActor private func reviewShortcutIfReady() async {
        guard caffeineShortcut.request.requested else { return }
        if coversShortcut {
            assistant.reviewCaffeineShortcut(&caffeineShortcut.request, app: app,
                foreground: phase == .active, coveringWork: true)
            return
        }
        guard phase == .active else { return }
        await assistant.start(app: app)
        assistant.reviewCaffeineShortcut(&caffeineShortcut.request, app: app,
            foreground: phase == .active, coveringWork: coversShortcut)
    }

    private var coversShortcut: Bool {
        router.coversCaffeineReview || TermsUpdatePrompt.coversWork(app.state.onboarding) || shortcutCovered() || clearing
    }

    /// A message was added or removed: reveal it, or hold it below while
    /// earlier messages are being read.
    private func messagesChanged(from old: Int, _ proxy: ScrollViewProxy) {
        let messages = assistant.conversation.messages
        let previous = old > 0 && old <= messages.count ? messages[old - 1] : nil
        let readingLatest = visibility.end || visibility.nearEnd || (previous?.isUser == true && visibility.awaitingReply)
            || previous.map { visibility.messages.contains($0.id) } == true
        windowStart = ConversationWindow.start(windowStart, count: messages.count, previousCount: old)
        let next = ConversationReveal.after(messages, previousCount: old, readingLatest: readingLatest)
        visibility.follow.revealed(next)
        switch next {
        case .none:
            if messages.isEmpty { heldMessage = nil }
        case .end:
            // Going to the end anyway: drop revealed earlier messages so
            // the plain stack doesn't grow without bound.
            heldMessage = nil; windowStart = nil
            visibility.awaitingReply = old > 0
            self.reveal(proxy, "bottom", anchor: .bottom)
        case .top:
            heldMessage = nil
            Task { @MainActor in proxy.scrollTo(Self.top, anchor: .top) }
        case .start(let id):
            heldMessage = nil; visibility.awaitingReply = false
            self.reveal(proxy, id, anchor: .top)
        case .hold(let id):
            // Keep the earliest unseen message; reading resumes there. The
            // capsule and its announcement wait for its measured position.
            if heldMessage == nil { heldMessage = id; heldBelow = false }
        }
        // A held reply is announced by its capsule instead.
        var held = false
        if case .hold = next { held = true }
        if old > 0, messages.count > old { repliesArrived(messages[old...], announce: !held) }
    }

    /// Aurora's reply arrived. A new draft takes the keyboard down so the
    /// card shows from its title, not cut off above a letter keyboard it
    /// doesn't use. VoiceOver hears the reply's title; focus stays put.
    private func repliesArrived(_ added: ArraySlice<ConversationMessage>, announce: Bool) {
        guard let reply = added.first(where: { !$0.isUser }) else { return }
        let drafts: Set<AssistantCard.Kind> = [.caffeineDraft, .sleepDraft, .energyCheckIn]
        if added.contains(where: { $0.card.map { drafts.contains($0.kind) } == true }) { composerFocused = false }
        if announce { Self.announce(reply.card?.title ?? reply.text) }
    }

    /// Spoken at high priority so the keyboard leaving or a layout change
    /// doesn't cut it off.
    static func announce(_ text: String) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
    }

    /// From the scroll view's geometry (iOS 18 and later).
    private func conversationEndChanged(_ now: ConversationEnd) {
        visibility.endOnScreen = now.end
        if visibility.userScrolling || now.end {
            visibility.end = now.end
            visibility.nearEnd = now.nearEnd || now.end
        }
        if now.end && heldMessage != nil { heldMessage = nil }
        if visibleBottom != now.visibleBottom { visibleBottom = now.visibleBottom }
    }

    /// Work in progress, then any failure. Stop lives in the composer, so it
    /// stays reachable while earlier messages are being read. The status
    /// changes as work moves on, so VoiceOver treats it as live. A failure
    /// carries the error symbol, not colour alone, and is announced when it
    /// appears (`ConversationObservers`).
    @ViewBuilder private var statusAndFailure: some View {
        if assistant.processing {
            HStack(spacing: Metrics.sm) {
                AuroraActivity(active: true).frame(width: 54, height: 36)
                Text(assistant.status).font(.subheadline).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
        if let failure = assistant.failure ?? dictation.error {
            Label(failure, systemImage: StatusTone.error.symbol)
                .font(.footnote)
                .foregroundStyle(StatusTone.error.foreground)
                .padding(.horizontal, Metrics.sm).padding(.vertical, Metrics.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StatusTone.error.background, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("assistant-error")
        }
    }

    /// The welcome, then the control for messages left out of the stack.
    /// One member, so the body stays quick to type-check.
    @ViewBuilder private func top(_ proxy: ScrollViewProxy) -> some View {
        identity
        if app.phase == .ready {
            BedtimeCaffeineSummaryCard(
                onOpenDetails: { showBedtimeDetails = true },
                onOpenTimeline: { assistant.send("Show my energy curve", app: app) }
            )
        }
        if ConversationWindow.first(windowStart, count: assistant.conversation.messages.count) > 0 {
            Button { showEarlierMessages(proxy) } label: {
                Label("Show earlier messages", systemImage: "arrow.up")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, Metrics.md)
                    .frame(minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(CapsuleActionStyle())
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("assistant-show-earlier")
        }
    }

    /// Adds one batch above and keeps the place: the message that was first
    /// is put back at the top once the batch is laid out.
    private func showEarlierMessages(_ proxy: ScrollViewProxy) {
        let messages = assistant.conversation.messages
        let first = ConversationWindow.first(windowStart, count: messages.count)
        guard first > 0 else { return }
        let top = messages[first].id
        windowStart = ConversationWindow.earlier(windowStart, count: messages.count)
        Task { @MainActor in proxy.scrollTo(top, anchor: .top) }
    }

    /// All contextual actions live together at the end of the scrollable
    /// conversation. Earlier rows keep their height and the shortcuts stay put.
    @ViewBuilder private var followUpActions: some View {
        if let card = assistant.conversation.messages.last?.card,
           assistant.pendingMessageID == nil, !assistant.processing {
            let actions = FollowUps.after(card, now: card.capturedAt, clock: app.clock)
            if !actions.isEmpty {
                VStack(spacing: Metrics.xs) {
                    ForEach(actions) { action in
                        Button(action.title) { assistant.send(action.phrase, app: app) }
                            .buttonStyle(.auroraSecondary)
                            .accessibilityIdentifier("assistant-follow-up-\(action.intent.rawValue)")
                    }
                }
            }
        }
    }

    /// The rendered messages, with the control for any the cap left out.
    /// One member, so the body stays quick to type-check.
    private func messageList(_ proxy: ScrollViewProxy) -> some View {
        ForEach(ConversationWindow.rows(assistant.conversation.messages, start: windowStart)) { row in
            if row.afterGap { showLaterButton(proxy) }
            conversationRow(row)
        }
    }

    /// Where the cap left messages out, above the latest.
    private func showLaterButton(_ proxy: ScrollViewProxy) -> some View {
        Button { showLaterMessages(proxy) } label: {
            Label("Show later messages", systemImage: "arrow.down")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, Metrics.md)
                .frame(minHeight: Metrics.minimumTouchTarget)
        }
        .buttonStyle(CapsuleActionStyle())
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("assistant-show-later")
    }

    /// Brings back one left-out batch below the earlier messages and keeps
    /// the place: the message just above the control stays where it was.
    private func showLaterMessages(_ proxy: ScrollViewProxy) {
        let messages = assistant.conversation.messages
        let shown = ConversationWindow.shown(windowStart, count: messages.count)
        guard shown.count > 1, let last = shown.first?.last else { return }
        let anchor = messages[last].id
        windowStart = ConversationWindow.later(windowStart, count: messages.count)
        Task { @MainActor in proxy.scrollTo(anchor, anchor: .bottom) }
    }

    @ViewBuilder private var identity: some View {
        // Stops at the first of the person's messages, near the start.
        if !assistant.conversation.messages.hasUserMessages(atLeast: 1) {
            VStack(alignment: .leading, spacing: 6) {
                Text("A little clarity for your day.").font(.title2.weight(.medium))
                Text("Type a drink to log it, or ask a question.").font(.caption).foregroundStyle(Palette.textSecondary)
                if app.state.demoMode { SampleDataBadge() }
            }.padding(.vertical, 6)
            // A new conversation opens here, with its welcome card below.
            .id(Self.top)
        }
    }
    /// `startsGroup` comes from `ConversationWindow.rows`, worked out in one
    /// pass rather than by finding each message in the whole history.
    @ViewBuilder private func messageView(_ message: ConversationMessage, startsGroup: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if startsGroup {
                Text(message.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Palette.textSecondary)
            }
            if let card = message.card, !message.isUser {
                AssistantCardView(message: message, card: card)
            } else {
                Text(message.text).textSelection(.enabled)
                    .foregroundStyle(Palette.textPrimary).padding(16)
                    .background(message.isUser ? Palette.selectionFill : Palette.card, in: RoundedRectangle(cornerRadius: Metrics.heroRadius, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
                    .accessibilityLabel("\(message.isUser ? "You" : "Aurora"): \(message.text)")
                // Legacy text remains as originally shown. Do not attach live
                // charts or executable proposals to old messages after migration.
            }
            if message.suggestionKey != nil { Button("Dismiss Suggestion") { assistant.dismissSuggestion(message) }.font(.caption).frame(minHeight: 44) }
        }
    }

    /// At least partly inside the conversation's visible height.
    private func onScreen(_ proxy: GeometryProxy) -> Bool {
        let frame = proxy.frame(in: .named(Self.viewport))
        return frame.maxY > 0 && frame.minY < viewportHeight
    }

    /// A sheet closed: run the erase or clear confirmed in it.
    private func sheetClosed() {
        if assistant.takeClearRequest() { clearConversation(); return }
        guard assistant.takeEraseRequest() else { return }
        if !app.eraseAllLocalData(assistant: assistant) { assistant.failure = app.mutationFailure }
    }

    /// The conversation erases on screen, then clears and brings the welcome
    /// in. If it can't be cleared, it comes back with the failure below it.
    private func clearConversation() {
        clearing = true
        withAnimation(ConversationErase.animation(reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
            erased = 1
        } completion: {
            if assistant.clearConversation(app: app) {
                windowStart = nil; heldMessage = nil
                Self.announce("Conversation cleared.")
            }
            withAnimation(ConversationErase.returning(reduceMotion: reduceMotion)) { erased = 0 } completion: { clearing = false }
        }
    }

    /// Runs after this update, so a message added in it has been laid out.
    /// Short and interruptible; instant under Reduce Motion.
    private func reveal<ID: Hashable>(_ proxy: ScrollViewProxy, _ id: ID, anchor: UnitPoint) {
        visibility.revealTask?.cancel()
        visibility.revealTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(Motion.content(reduceMotion: reduceMotion)) { proxy.scrollTo(id, anchor: anchor) }
        }
    }

    private var showsNewBelow: Bool { heldMessage != nil && heldBelow }

    /// Only on the held message's row, so one row is measured, not every
    /// row (a geometry observer per row kept iOS 26.5 laying out forever).
    /// In a background, so adding it doesn't change the row's identity.
    @ViewBuilder private func heldTracker(_ id: UUID) -> some View {
        if id == heldMessage {
            let edge = visibleBottom ?? viewportHeight
            let space = Self.viewport
            Color.clear.onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .named(space)).minY >= edge
            } action: { below in heldMoved(below: below) }
        }
    }

    /// The capsule shows only while the held message starts below the
    /// visible area, so it never covers the message's own time row or its
    /// controls. Once its top is in view, it has been seen.
    private func heldMoved(below: Bool) {
        if !below { heldMessage = nil; heldBelow = false; return }
        guard !heldBelow else { return }
        heldBelow = true
        Self.announce("New message below")
    }

    @ViewBuilder private func newMessageBelow(_ proxy: ScrollViewProxy) -> some View {
        if let held = heldMessage, heldBelow {
            Button {
                heldMessage = nil; heldBelow = false
                reveal(proxy, held, anchor: .top)
            } label: {
                Label("New message below", systemImage: "arrow.down")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, Metrics.md)
                    .frame(minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(CapsuleActionStyle())
            .padding(.bottom, Metrics.xs)
            .transition(.opacity)
            .accessibilityHint("Shows the start of the newest message.")
            .accessibilityIdentifier("assistant-new-below")
        }
    }

    /// While a card's own field is being edited, the inset rides above the
    /// keyboard. Keep only the composer field so the card's Save stays
    /// visible and swipes can't land on quick actions.
    private var editingCard: Bool { assistant.editingCardField && !composerFocused }

    /// The end spacer while a card field is edited. On iPad the software
    /// keyboard can drop to its 64 pt accessory bar while the field keeps
    /// focus (#71: CI showed Save 251 pt lower after the first Save tap, which
    /// then hit the amount field). Both the spacer and the viewport follow the
    /// overlap, so the scrollable range moved by twice the change and the
    /// offset was clamped. Holding spacer plus overlap at the largest overlap
    /// keeps that range, and so Save, where it was.
    private var editingSlack: CGFloat {
        let held = max(heldOverlap, keyboardOverlap)
        return held + (held - keyboardOverlap)
    }

    /// The bottom area. Only `$input` is passed, never read here: the draft
    /// lives in `ConversationComposer` so a keystroke re-renders the bar,
    /// not every message. Re-running the whole conversation per keystroke
    /// left CI's simulator behind on typing when Send was tapped.
    private var composer: some View {
        @Bindable var router = router
        return ConversationComposer(input: $input, focused: $composerFocused, composerWidth: $composerWidth,
                             composerHeight: $composerHeight, showHealthConnection: $router.showHealthConnection,
                             dictation: dictation, editingCard: editingCard)
    }

    /// How far the keyboard's end frame reaches up into Aurora's window. The
    /// frame is in screen coordinates; measured against the screen, a
    /// Stage Manager or Slide Over window that doesn't reach the screen's
    /// bottom got the wrong overlap. A hardware keyboard's offscreen frame
    /// gives zero.
    fileprivate static func keyboardOverlap(_ note: Notification) -> CGFloat {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return 0 }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
              let screen = (note.object as? UIScreen) ?? window.windowScene?.screen else { return frame.height }
        let local = window.convert(frame, from: screen.coordinateSpace)
        guard local.intersects(window.bounds) else { return 0 }
        return max(0, window.bounds.maxY - local.minY)
    }

    /// One message. Its own member so the conversation's body stays quick to
    /// type-check (Xcode 26.6 in CI). Next steps sit after the message list.
    private func conversationRow(_ row: ConversationRow) -> some View {
        let message = row.message
        return messageView(message, startsGroup: row.startsGroup)
        .id(message.id)
        .background { heldTracker(message.id) }
        .trackingVisibility(onScreen) { visible in
            if visible { visibility.messages.insert(message.id) } else { visibility.messages.remove(message.id) }
            if visible && heldMessage == message.id { heldMessage = nil }
        }
        .onDisappear { visibility.messages.remove(message.id) }
    }
}

private extension View {
    /// The conversation's column: at most `contentMaxWidth`, centered, `lg`
    /// from the edges, matching the message list.
    func conversationColumn() -> some View {
        frame(maxWidth: Metrics.contentMaxWidth).frame(maxWidth: .infinity).padding(.horizontal, Metrics.lg)
    }

    /// The bottom area is capped at the first accessibility size, so a long
    /// press shows a control's name and symbol in the large content viewer.
    func largeContent(_ title: String, symbol: String) -> some View {
        accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

/// Groups the quick-action tiles and the field so their Liquid Glass
/// samples and blends as one bar on iOS 26; a plain stack before that.
private struct ComposerGlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: Metrics.xs) {
                VStack(spacing: Metrics.xs) { content }
            }
        } else {
            VStack(spacing: Metrics.xs) { content }
        }
    }
}

/// iOS 26: transparent, with the soft bottom scroll edge so text passing
/// under the glass stays legible. Before iOS 26: the solid screen bar.
private struct ComposerBackdrop: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content.background(Palette.screen)
        }
    }
}

private extension View {
    /// Liquid Glass tinted toward the card color on iOS 26, so Teal & Ecru
    /// text keeps its contrast over scrolled content; the solid card fill
    /// before that.
    @ViewBuilder func composerSurface<S: Shape>(_ shape: S, interactive: Bool) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.tint(Palette.card.opacity(0.55)).interactive() : .regular.tint(Palette.card.opacity(0.55)), in: shape)
        } else {
            background(Palette.card, in: shape)
        }
    }
}

/// Quick actions and the new-message control: a card capsule whose press
/// and disabled states show at once.
private struct CapsuleActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CapsuleActionBody(configuration: configuration) }
}

private struct CapsuleActionBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? Palette.textPrimary : Palette.primaryButtonDisabledText)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.cardBorder))
            .contentShape(Capsule())
            .pressFeedback(configuration.isPressed)
    }
}

/// Quick action tiles: a card surface with the shared press feedback.
private struct TileActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TileActionBody(configuration: configuration) }
}

private struct TileActionBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius + 2, style: .continuous)
        configuration.label
            .foregroundStyle(isEnabled ? Palette.textPrimary : Palette.primaryButtonDisabledText)
            .composerSurface(shape, interactive: true)
            .overlay(shape.strokeBorder(Palette.cardBorder))
            .contentShape(shape)
            .pressFeedback(configuration.isPressed)
    }
}

/// A small identity at rest; a brighter ribbon accompanies actual processing.
struct AuroraActivity: View {
    let active: Bool
    var subdued = false
    /// False draws the Reduce Motion treatment (Design Gallery review).
    var allowsMotion = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if active && allowsMotion && !reduceMotion && scenePhase == .active {
            TimelineView(.animation(minimumInterval: Motion.decorationFrameInterval)) { timeline in
                ribbon(phase: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            ribbon(phase: 0)
        }
    }

    private func ribbon(phase: Double) -> some View {
        Canvas { context, size in
            let speed = subdued ? 0.35 : 0.8
            for band in 0..<3 {
                var path = Path()
                for step in 0...60 {
                    let x = size.width * Double(step) / 60
                    let y = size.height * (0.5 + 0.18 * sin(Double(step) / 10 + phase * speed + Double(band)))
                    if step == 0 { path.move(to: .init(x: x, y: y)) }
                    else { path.addLine(to: .init(x: x, y: y)) }
                }
                let brightness = (subdued ? 0.45 : 0.65) + 0.08 * sin(phase * speed + Double(band))
                let color = Palette.auroraColors[band]
                context.stroke(path, with: .linearGradient(.init(colors: [.clear, color.opacity(brightness), .clear]), startPoint: .zero, endPoint: .init(x: size.width, y: 0)), style: .init(lineWidth: size.height * 0.17, lineCap: .round))
            }
        }
        .blur(radius: subdued ? 1 : 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Your records. Every screen is pushed in this sheet's own stack and keeps
/// the system bar, so Back and the edge swipe work; Done sits trailing on
/// the root, as in every other sheet.
struct AssistantToolsView: View {
    let destination: AssistantIntent
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if destination == .logSleep { SleepHistoryView() }
                else if destination == .logCaffeine { CaffeineHistoryView() }
                else { records }
            }
            .toolbar { done }
        }
        .pageSizedSheet()
    }

    private var records: some View {
        List {
            Section {
                row("Caffeine", symbol: "cup.and.saucer", id: "records-caffeine") { CaffeineHistoryView() }
                // Sleep's own "All sleep entries" holds the full list.
                row("Sleep", symbol: "bed.double", id: "records-sleep") { SleepView(pushed: true) }
                row("Insights", symbol: "chart.bar", id: "records-insights") { InsightsView(pushed: true) }
            }
            .auroraRows()
            Section {
                row(SettingsView.recordsTitle, symbol: "lock", id: "records-settings") { SettingsView(pushed: true) }
            }
            .auroraRows()
        }
        .auroraGroupedList()
        .navigationTitle("Your Records")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row<Destination: View>(_ title: String, symbol: String, id: String, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label(title, systemImage: symbol)
        }
        .accessibilityIdentifier(id)
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
    }
}

private extension View {
    /// Per-message visibility, used only before iOS 18. On iOS 26.5 a
    /// visibility observer on every message kept the lazy conversation
    /// laying out forever (the main thread never went idle), whether it was
    /// onGeometryChange or onScrollVisibilityChange.
    @ViewBuilder
    func trackingVisibility(_ onScreen: @escaping (GeometryProxy) -> Bool, action: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 18, *) {
            self
        } else {
            onGeometryChange(for: Bool.self, of: onScreen, action: action)
        }
    }

    /// On iOS 18 and later, one observer on the scroll view says whether the
    /// end of the conversation is on screen, whether it is within most of a
    /// screen of it (still reading the latest message), and where the
    /// visible area ends above the bottom inset.
    @ViewBuilder
    func trackingConversationEnd(_ visibility: AssistantView.Visibility,
                                 layoutChanged: @escaping (ConversationLayout, ConversationLayout) -> Void,
                                 _ action: @escaping (ConversationEnd) -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in
                visibility.userScrolling = phase == .interacting || phase == .decelerating
                if visibility.userScrolling {
                    visibility.follow.stopFollowing()
                    visibility.revealTask?.cancel()
                }
            }
            .onScrollGeometryChange(for: ConversationEnd.self) { geometry in
                let maxOffset = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height
                let gap = max(0, maxOffset - geometry.contentOffset.y - geometry.contentInsets.top)
                return ConversationEnd(end: gap <= 24, nearEnd: gap < geometry.containerSize.height * 0.75,
                                       visibleBottom: geometry.containerSize.height - geometry.contentInsets.bottom,
                                       layout: ConversationLayout(container: geometry.containerSize,
                                           contentHeight: geometry.contentSize.height, topInset: geometry.contentInsets.top,
                                           bottomInset: geometry.contentInsets.bottom))
            } action: { old, now in
                action(now)
                layoutChanged(old.layout, now.layout)
            }
        } else {
            self
        }
    }
}

private struct ConversationEnd: Equatable {
    var end: Bool
    var nearEnd: Bool
    /// The visible area's bottom edge in the scroll view's own space.
    var visibleBottom: CGFloat
    var layout: ConversationLayout
}

/// The conversation's sheets. A modifier of its own: chained on the body
/// they made it too slow to type-check for CI's Xcode 26.6.
private struct ConversationSheets: ViewModifier {
    @Bindable var assistant: AssistantModel
    @Bindable var router: Router
    let app: AppModel
    @Binding var showHealthConnection: Bool
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $assistant.showSleepEntry) {
                SleepEntrySheet(mode: .new) { draft in
                    app.addManualSleep(draft)
                    if app.mutationFailure == nil { assistant.append("Sleep session saved.") }
                    else { assistant.failure = app.mutationFailure }
                } onDelete: {}
            }
            .sheet(isPresented: $assistant.showAssistantSettings, onDismiss: onDismiss) { AssistantSettingsView(assistant: assistant) }
            .sheet(isPresented: $showHealthConnection) { HealthConnectionView() }
            .sheet(item: $assistant.databaseLookup) { lookup in DrinkPhotoSheet(typed: lookup) }
            .sheet(isPresented: $assistant.showCalendarSettings) { CalendarConnectionsView(service: assistant.calendars) }
            .sheet(item: sheetDestination, onDismiss: onDismiss) { intent in
                if intent == .settings { SettingsView() }
                else { AssistantToolsView(destination: intent) }
            }
            // The Reaction Test is always full screen: a sheet's dismiss pan
            // took short slides on the test area.
            .fullScreenCover(isPresented: reactionTest, onDismiss: onDismiss) { ReactionTestView() }
            .fullScreenCover(isPresented: $router.showReactionTest) { ReactionTestView() }
    }

    /// `historySheet` except the Reaction Test, which `reactionTest` covers.
    private var sheetDestination: Binding<AssistantIntent?> {
        Binding(
            get: { assistant.historySheet == .reactionTest ? nil : assistant.historySheet },
            set: { value in if value != nil || assistant.historySheet != .reactionTest { assistant.historySheet = value } }
        )
    }

    private var reactionTest: Binding<Bool> {
        Binding(
            get: { assistant.historySheet == .reactionTest },
            set: { shown in if !shown, assistant.historySheet == .reactionTest { assistant.historySheet = nil } }
        )
    }
}

/// What the conversation reacts to: scene changes, drafts, records, the
/// keyboard, calendars and routing. A modifier of its own for the same
/// type-checking reason as `ConversationSheets`.
private struct ConversationObservers: ViewModifier {
    let assistant: AssistantModel
    let router: Router
    let app: AppModel
    let dictation: OnDeviceDictation
    @Binding var input: String
    @Binding var keyboardOverlap: CGFloat
    let composerFocused: Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            // Becoming active refreshes through AppModel's shared scheduler.
            .onChange(of: phase) { _, value in
                if value != .active { dictation.stop(); assistant.releaseWarmResources(); assistant.clearCardFocus(); assistant.captureDraft(app: app) }
            }
            .onChange(of: app.state.vigilanceSessions) { old, new in
                if assistant.historySheet == .reactionTest, new.contains(where: { record in !RecordID.isSample(record.id) && !old.contains(where: { $0.id == record.id }) }) { assistant.reactionCompleted(app: app) }
            }
            .onChange(of: app.state.sleeps) { old, _ in
                assistant.sleepChanged(app: app, before: old)
                assistant.reconcileReceipts(app: app)
            }
            // A drink logged today can answer a follow-up still ahead.
            .onChange(of: app.state.doses) { _, _ in
                assistant.reconcileReceipts(app: app)
                Task { await assistant.syncRepeatDrinkNotifications(app: app) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                keyboardOverlap = AssistantView.keyboardOverlap(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardOverlap = 0 }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                Task { await assistant.calendars.refreshCalendars(); await assistant.foreground(app: app) }
            }
            .onChange(of: composerFocused) { _, focused in
                if focused { assistant.prepareForInput() }
            }
            .onChange(of: dictation.transcript) { _, text in input = text }
            // A failure is shown under the conversation, often off screen
            // and away from VoiceOver's focus; say it when it appears.
            .onChange(of: assistant.failure) { _, failure in if let failure { AssistantView.announce(failure) } }
            .onChange(of: dictation.error) { _, failure in if let failure { AssistantView.announce(failure) } }
            .onChange(of: router.showSettings) { _, value in if value { assistant.showAssistantSettings = true; router.showSettings = false } }
            .onChange(of: router.sleepPath) { _, path in if !path.isEmpty { assistant.historySheet = .logSleep; router.sleepPath = [] } }
            .onChange(of: router.logPath) { _, path in if !path.isEmpty { assistant.historySheet = .logCaffeine; router.logPath = [] } }
    }
}

/// Hint, quick actions and composer. Its own view so the draft's
/// keystrokes re-evaluate only this bar, not the conversation above it.
private struct ConversationComposer: View {
    @Environment(AppModel.self) private var app
    @Environment(AssistantModel.self) private var assistant
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Binding var input: String
    var focused: FocusState<Bool>.Binding
    @Binding var composerWidth: CGFloat
    @Binding var composerHeight: CGFloat
    @Binding var showHealthConnection: Bool
    let dictation: OnDeviceDictation
    let editingCard: Bool
    @State private var showPhotoLog = false

    private var inputEmpty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Hint, quick actions and composer share the conversation column, so on
    /// iPad they line up with the cards instead of spanning the window.
    var body: some View {
        let typed = Capabilities.matching(input)
        // iPhone landscape with the keyboard up left the conversation a
        // sliver; while typing there, only the field stays, unless the row
        // is offering what the words so far match.
        let roomy = verticalSize != .compact || !focused.wrappedValue || !typed.isEmpty
        VStack(spacing: Metrics.xs) {
            if showsHint && roomy {
                Text("Start with a quick action, or ask in your own words.")
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, Metrics.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .conversationColumn()
            }
            ComposerGlassGroup {
                if !editingCard && roomy { quickActions(typed) }
                field
            }
        }
        .padding(.vertical, Metrics.xs)
        .modifier(ComposerBackdrop())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { composerWidth = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
        // The inset never scrolls, so uncapped accessibility sizes left the
        // conversation a sliver of the screen. Messages and cards still scale fully.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Only before the person's first message, and never beside an open
    /// draft, which already says what to do next.
    private var showsHint: Bool {
        !editingCard && !typeSize.isAccessibilitySize && assistant.pendingMessageID == nil
            && !assistant.conversation.messages.hasUserMessages(atLeast: 1)
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: Metrics.sm) {
            TextField("Log a drink or ask", text: $input, axis: .vertical)
                .lineLimit(1...5).focused(focused).accessibilityLabel("Message Aurora").accessibilityIdentifier("assistant-composer")
                .submitLabel(.send).onSubmit { send() }
                .frame(minHeight: Metrics.minimumTouchTarget)
            DrinkPhotoButton(isPresented: $showPhotoLog)
            Button {
                if dictation.recording { dictation.stop() } else { Task { await dictation.start() } }
            } label: { Image(systemName: dictation.recording ? "stop.circle.fill" : "mic").font(.title3).frame(width: Metrics.minimumTouchTarget, height: Metrics.minimumTouchTarget) }
                .accessibilityLabel(dictation.recording ? "Stop local dictation" : "Dictate on device")
                .largeContent(dictation.recording ? "Stop local dictation" : "Dictate on device", symbol: dictation.recording ? "stop.circle.fill" : "mic")
            sendOrStop
        }
        .padding(.horizontal, Metrics.md).padding(.vertical, Metrics.xs)
        .composerSurface(RoundedRectangle(cornerRadius: Metrics.heroRadius, style: .continuous), interactive: false)
        .overlay(RoundedRectangle(cornerRadius: Metrics.heroRadius, style: .continuous).strokeBorder(focused.wrappedValue ? Palette.tint : Palette.cardBorder))
        // The whole surface focuses the field, not only its text line.
        .contentShape(RoundedRectangle(cornerRadius: Metrics.heroRadius, style: .continuous))
        .onTapGesture { focused.wrappedValue = true }
        .conversationColumn()
    }

    /// Send becomes Stop the moment work starts, and back when it ends.
    @ViewBuilder private var sendOrStop: some View {
        if assistant.processing {
            Button { assistant.cancel() } label: {
                Image(systemName: "stop.fill").font(.title3.weight(.semibold))
                    .frame(width: Metrics.minimumTouchTarget, height: Metrics.minimumTouchTarget)
                    .background(Palette.secondaryButton, in: Circle())
                    .foregroundStyle(Palette.secondaryButtonText)
            }
            .accessibilityLabel("Stop").accessibilityHint("Ends this request. Nothing is saved.")
            .largeContent("Stop", symbol: "stop.fill")
            .accessibilityIdentifier("assistant-stop")
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up").font(.title3.weight(.semibold))
                    .frame(width: Metrics.minimumTouchTarget, height: Metrics.minimumTouchTarget)
                    .background(inputEmpty ? Palette.primaryButtonDisabled : Palette.tint, in: Circle())
                    .foregroundStyle(inputEmpty ? Palette.primaryButtonDisabledText : Palette.primaryButtonText)
            }
            .disabled(inputEmpty)
            .accessibilityLabel("Send to Aurora").largeContent("Send to Aurora", symbol: "arrow.up")
            .accessibilityIdentifier("assistant-send")
        }
    }

    /// Keep the four shortcuts in muscle-memory order between entries.
    private func quickActions(_ typed: [Capability]) -> some View {
        // Always one row of one height: wrapping or growing at large text
        // would grow the fixed bottom area and squeeze the conversation, and
        // a row that resized as next steps replaced the tiles scrolled a new
        // card's title away. While typing, the same row offers what matches
        // the words so far, so a request never depends on knowing its exact
        // wording; the tiles stay laid out underneath, hidden, to hold the
        // height.
        let columns = Array(repeating: GridItem(.flexible(), spacing: Metrics.xs), count: 4)
        let tiles = Capabilities.tiles.compactMap(Capabilities.capability)
        return LazyVGrid(columns: columns, spacing: Metrics.xs) {
            ForEach(tiles) { tile in
                if typed.isEmpty { rowTile(tile) } else { tileLabel(tile).hidden() }
            }
        }
        .overlay {
            if !typed.isEmpty {
                LazyVGrid(columns: columns, spacing: Metrics.xs) { ForEach(typed) { suggestion($0) } }
            }
        }
        .padding(.horizontal, Metrics.columnInset(containerWidth: composerWidth))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant-quick-actions")
    }
    /// A matching action while typing: sends its request in place of the
    /// text. Drawn exactly like a tile, so it fits the tile it covers.
    private func suggestion(_ capability: Capability) -> some View {
        Button {
            input = ""
            assistant.send(capability.phrase, app: app)
        } label: {
            tileLabel(capability)
        }
        .buttonStyle(TileActionStyle())
        .disabled(assistant.processing)
        .accessibilityLabel(capability.title)
        .accessibilityHint("Suggested from what you typed.")
        .largeContent(capability.title, symbol: capability.symbol)
        .accessibilityIdentifier("assistant-suggest-\(capability.intent.rawValue)")
    }
    private func tileLabel(_ capability: Capability) -> some View {
        VStack(spacing: Metrics.xxs) {
            Image(systemName: capability.symbol).font(.body.weight(.semibold)).foregroundStyle(Palette.tint)
            Text(capability.shortTitle).font(.caption.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, Metrics.xxs)
        .frame(maxWidth: .infinity, minHeight: 56)
    }

    private func rowTile(_ capability: Capability) -> some View {
        Button { assistant.send(capability.phrase, app: app) } label: { tileLabel(capability) }
        .buttonStyle(TileActionStyle())
        .disabled(assistant.processing)
        .accessibilityLabel(capability.title)
        .largeContent(capability.title, symbol: capability.symbol)
        .accessibilityIdentifier("assistant-quick-\(capability.phrase)")
    }
    /// Reads the field's value as Send is tapped; nothing is debounced.
    private func send() {
        guard !assistant.processing else { return }
        let text = input; input = ""; dictation.stop(); focused.wrappedValue = false
        if ["connect apple health", "connect health", "connect healthkit"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            showHealthConnection = true
        } else {
            assistant.send(text, app: app)
        }
    }
}
