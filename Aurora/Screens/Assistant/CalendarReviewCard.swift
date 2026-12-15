import AuroraCore
import SwiftUI

struct CalendarReviewCard: View {
    @Bindable var service: CalendarService
    var snapshot: [Commitment]? = nil
    var editable = true
    var snapshotMessage: String? = nil
    /// When a snapshot was captured; a snapshot lists what was left of that day.
    var capturedAt: Date? = nil
    var onOutcome: ((String, Commitment?) -> Void)? = nil
    var connect: () -> Void
    @State private var proposal: CalendarChange?
    @State private var result: String?
    @State private var applying = false
    @State private var reversal: CalendarChange?
    @State private var selectedEvent: Commitment?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reference: Date { editable ? .now : (capturedAt ?? .now) }

    var body: some View {
        // Sorted and filtered once per update. `events` is everything loaded,
        // hidden routines included, so a proposed move never lands on them;
        // `shown` is what's left of the day without sleep and routine blocks.
        let events = (snapshot ?? service.commitments).sorted { $0.start < $1.start }
        let shown = CalendarAgenda.restOfToday(events, now: reference, calendar: .current)
        let today = Calendar.current.startOfDay(for: reference)
        Card {
            HStack {
                Label("Calendar", systemImage: "calendar").font(Typography.cardTitle)
                Spacer()
                if service.loading { ProgressView().controlSize(.small) }
                Button(action: connect) {
                    Image(systemName: "gearshape").font(.body).frame(width: Metrics.minimumTouchTarget, height: Metrics.minimumTouchTarget)
                }
                .buttonStyle(.auroraPress)
                .foregroundStyle(Palette.tint)
                .accessibilityLabel("Calendar connections")
            }
            if service.selected.isEmpty && events.isEmpty && snapshotMessage == nil {
                // A connection lists calendars; none selected means nothing is read.
                let connected = !service.calendars.isEmpty
                Text(connected ? "No calendars selected." : "No calendars connected.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                Button(connected ? "Choose calendars" : "Connect calendars", action: connect).buttonStyle(.auroraSecondary)
                    .accessibilityIdentifier("calendar-connect")
            }
            if let message = snapshotMessage ?? (snapshot == nil ? service.message : nil) {
                Label(message, systemImage: StatusTone.error.symbol).font(.footnote).foregroundStyle(StatusTone.error.foreground)
            }
            if shown.isEmpty && snapshotMessage == nil && !service.selected.isEmpty {
                Text("Nothing else today.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            let clashes = CalendarAgenda.clashing(shown)
            let labelSource = CalendarAgenda.showsSource(shown)
            ForEach(Self.days(shown, today: today), id: \.day) { group in
                VStack(alignment: .leading, spacing: Metrics.sm) {
                    Text(dayTitle(group.day)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(CalendarAgenda.sections(group.events, day: group.day, calendar: .current)) { section in
                        VStack(alignment: .leading, spacing: Metrics.xs) {
                            SectionLabel(text: section.section.rawValue)
                            ForEach(section.events, id: \.identity) { event in
                                eventRow(event, clashes: clashes, labelSource: labelSource, allEvents: events)
                            }
                        }
                    }
                }
            }
            if editable, let proposal { review(proposal) }
            if let result { Text(result).font(.footnote).foregroundStyle(Palette.textSecondary).accessibilityIdentifier("calendar-result") }
            if editable, let reversal, proposal == nil, reversal.newStart > .now {
                Button("Undo This Move") { proposal = reversal; self.reversal = nil }
                    .buttonStyle(.auroraSecondary)
                    .disabled(applying)
            }
        }
        .animation(Motion.stateChange(reduceMotion: reduceMotion), value: proposal?.id)
        .sheet(item: $selectedEvent) { event in
            CalendarEventDetailSheet(
                event: event,
                time: time(event),
                isClashing: clashes(in: shown).contains(event.identity),
                canProposeMove: canProposeMove(event, clashes: clashes(in: shown)),
                disabled: applying || service.message != nil,
                onFindLaterSlot: {
                    selectedEvent = nil
                    propose(event, among: events)
                }
            )
        }
    }

    private func clashes(in shown: [Commitment]) -> Set<String> {
        CalendarAgenda.clashing(shown)
    }

    private func canProposeMove(_ event: Commitment, clashes: Set<String>) -> Bool {
        editable && clashes.contains(event.identity) && event.canMove && event.start > .now && proposal?.original.identity != event.identity
    }

    @ViewBuilder
    private func eventRow(_ event: Commitment, clashes: Set<String>, labelSource: Bool, allEvents: [Commitment]) -> some View {
        let canMove = canProposeMove(event, clashes: clashes)
        let trailingAction: AnyView? = canMove ? AnyView(
            Menu {
                Button {
                    propose(event, among: allEvents)
                } label: {
                    Label("Find a Later Slot", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    selectedEvent = event
                } label: {
                    Label("Event Details", systemImage: "info.circle")
                }
            } label: {
                Label("Move", systemImage: "ellipsis.circle")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, Metrics.xs)
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(event.provider == .google ? Color.readableText(onHex: event.colorHex ?? GoogleEventRow.defaultHex) : Palette.tint)
            .disabled(applying || service.message != nil)
            .accessibilityLabel("Move or details for \(event.title)")
            .accessibilityIdentifier("calendar-event-actions-\(event.id)")
        ) : nil

        if event.provider == .google {
            GoogleEventRow(event: event, time: time(event), showsSource: labelSource, actionView: trailingAction) {
                selectedEvent = event
            }
        } else {
            AppleEventRow(event: event, time: time(event), showsSource: labelSource, actionView: trailingAction) {
                selectedEvent = event
            }
        }
    }

    /// Events grouped under their day, in order; an event already running
    /// since yesterday counts as today.
    private static func days(_ shown: [Commitment], today: Date) -> [DayGroup] {
        var groups: [DayGroup] = []
        for event in shown {
            let day = max(Calendar.current.startOfDay(for: event.start), today)
            if let index = groups.firstIndex(where: { $0.day == day }) { groups[index].events.append(event) }
            else { groups.append(DayGroup(day: day, events: [event])) }
        }
        return groups
    }

    private struct DayGroup { let day: Date; var events: [Commitment] }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// Local times; the event's own zone is named only when it differs.
    private func time(_ event: Commitment) -> String {
        if event.allDay == true { return "All day" }
        let ends = event.end.formatted(date: .omitted, time: .shortened)
        let range = "\(event.start.formatted(date: .omitted, time: .shortened)) – \(ends)\(CalendarAgenda.endsNextDay(event, calendar: .current) ? " next day" : "")"
        guard let zone = TimeZone(identifier: event.timeZone), zone.secondsFromGMT(for: event.start) != TimeZone.current.secondsFromGMT(for: event.start) else { return range }
        return "\(range) · \(zone.abbreviation(for: event.start) ?? event.timeZone)"
    }

    private func propose(_ event: Commitment, among events: [Commitment]) {
        reversal = nil
        proposal = CalendarActionValidator.proposedMove(event, among: events, now: .now, calendar: .current)
        if proposal == nil { result = "No free later slot that day." }
    }

    @ViewBuilder private func review(_ proposal: CalendarChange) -> some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            Text("Move \u{201C}\(proposal.original.title)\u{201D}?").font(Typography.cardTitle)
            HStack(spacing: Metrics.xs) {
                Text(proposal.original.start.formatted(date: .omitted, time: .shortened)).strikethrough().foregroundStyle(Palette.textSecondary)
                Image(systemName: "arrow.right").foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
                Text("\(proposal.newStart.formatted(date: .omitted, time: .shortened)) – \(proposal.newEnd.formatted(date: .omitted, time: .shortened))").fontWeight(.semibold)
            }
            .font(.subheadline.monospacedDigit())
            .accessibilityElement(children: .combine)
            Text(proposal.original.recurring ? "This occurrence only. No invitations sent." : "No invitations sent.")
                .font(.caption).foregroundStyle(Palette.textSecondary)
            Button(applying ? "Moving…" : "Approve move") { Task { await apply(proposal) } }
                .buttonStyle(.auroraPrimary).disabled(applying).accessibilityIdentifier("calendar-approve")
            Button("Cancel") { self.proposal = nil }.buttonStyle(.auroraSecondary).disabled(applying)
        }
        .padding(Metrics.sm)
        .background(Palette.cardMuted, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .transition(Motion.stateTransition(reduceMotion: reduceMotion))
    }

    private func apply(_ change: CalendarChange) async {
        guard !applying else { return }
        applying = true; defer { applying = false; proposal = nil }
        do {
            let updated = try await service.approve(change)
            result = "Moved \u{2018}\(updated.title)\u{2019}."
            reversal = .init(original: updated, newStart: change.original.start, newEnd: change.original.end)
            onOutcome?(result ?? "Moved event.", updated)
        } catch CalendarActionError.stale {
            result = "This event changed after the preview. Nothing was moved."
            onOutcome?(result!, nil)
        } catch CalendarActionError.conflict {
            result = "Something now overlaps that slot. Nothing was moved."
            onOutcome?(result!, nil)
        } catch {
            result = "Couldn't confirm the move. Refresh before trying again."
            onOutcome?(result!, nil)
        }
    }
}

extension Color {
    /// "#RRGGBB" from a calendar; nil when it isn't one.
    init?(calendarHex: String?) {
        guard let calendarHex, calendarHex.hasPrefix("#"), calendarHex.count == 7, let value = Int(calendarHex.dropFirst(), radix: 16) else { return nil }
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// Dark or white, whichever has the higher contrast on this color.
    static func readableText(onHex hex: String?) -> Color {
        EventInk.darkReadsBetter(onHex: hex) ? Color(white: EventInk.darkWhite) : .white
    }
}

/// Text on a calendar's own color: the WCAG contrast of each candidate
/// against the event color, so mid-tone colors get whichever reads better.
enum EventInk {
    /// The dark text's gray level (sRGB).
    static let darkWhite = 0.12

    /// WCAG relative luminance of "#RRGGBB"; nil when it isn't one.
    static func luminance(hex: String?) -> Double? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        return 0.2126 * linear(Double((value >> 16) & 0xFF) / 255) + 0.7152 * linear(Double((value >> 8) & 0xFF) / 255) + 0.0722 * linear(Double(value & 0xFF) / 255)
    }

    static func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    static func darkReadsBetter(onHex hex: String?) -> Bool {
        guard let background = luminance(hex: hex) else { return false }
        return contrast(background, linear(darkWhite)) > contrast(background, 1)
    }

    private static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
}

/// Google Calendar's schedule look: a solid block in the calendar's color.
private struct GoogleEventRow: View {
    let event: Commitment
    let time: String
    var showsSource = true
    var actionView: AnyView? = nil
    var onSelect: () -> Void
    static let defaultHex = "#039BE5"

    var body: some View {
        let hex = event.colorHex ?? Self.defaultHex
        let ink = Color.readableText(onHex: hex)
        HStack(alignment: .center, spacing: Metrics.xs) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(time).font(.caption.monospacedDigit())
                    if let location = event.location { Text(location).font(.caption).lineLimit(1) }
                }
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.auroraPress)
            .accessibilityLabel("\(event.title), \(time)\(event.location.map { ", \($0)" } ?? ""), Google Calendar")
            .accessibilityHint("Shows event details")

            VStack(alignment: .trailing, spacing: Metrics.xxs) {
                if showsSource { SourceTag(text: "Google", color: ink) }
                if let actionView {
                    actionView
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ink.opacity(0.75))
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, Metrics.sm)
        .padding(.vertical, Metrics.xs)
        .background(Color(calendarHex: hex) ?? .blue, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

/// Apple Calendar's look: a color bar beside the event on a light tint.
private struct AppleEventRow: View {
    let event: Commitment
    let time: String
    var showsSource = true
    var actionView: AnyView? = nil
    var onSelect: () -> Void
    static let defaultHex = "#007AFF"

    var body: some View {
        let color = Color(calendarHex: event.colorHex ?? Self.defaultHex) ?? .blue
        HStack(alignment: .center, spacing: Metrics.sm) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: Metrics.sm) {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(time).font(.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                        if let location = event.location {
                            Label(location, systemImage: "mappin").font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.auroraPress)
            .accessibilityLabel("\(event.title), \(time)\(event.location.map { ", \($0)" } ?? ""), Apple Calendar")
            .accessibilityHint("Shows event details")

            VStack(alignment: .trailing, spacing: Metrics.xxs) {
                if showsSource { SourceTag(text: "Apple", color: Palette.textSecondary) }
                if let actionView {
                    actionView
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.textTertiary)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, Metrics.xs)
        .padding(.trailing, Metrics.xs)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

private struct CalendarEventDetailSheet: View {
    let event: Commitment
    let time: String
    let isClashing: Bool
    let canProposeMove: Bool
    let disabled: Bool
    let onFindLaterSlot: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.lg) {
                    Card {
                        Text(event.title)
                            .font(.headline)
                            .foregroundStyle(Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Label(time, systemImage: "clock")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Palette.textSecondary)
                        if let location = event.location, !location.isEmpty {
                            Label(location, systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Label(event.provider == .google ? "Google Calendar" : "Apple Calendar", systemImage: "calendar")
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                        if isClashing {
                            Label("Overlaps another event", systemImage: StatusTone.warning.symbol)
                                .font(.footnote)
                                .foregroundStyle(StatusTone.warning.foreground)
                        }
                        if event.recurring {
                            Text("Recurring event. Moving affects this occurrence only.")
                                .font(.footnote)
                                .foregroundStyle(Palette.textSecondary)
                        }
                        if !event.canMove {
                            Text("Read-only or immovable in this calendar.")
                                .font(.footnote)
                                .foregroundStyle(Palette.textSecondary)
                        }
                    }
                    if canProposeMove {
                        Button("Find a Later Slot", action: onFindLaterSlot)
                            .buttonStyle(.auroraPrimary)
                            .disabled(disabled)
                            .accessibilityIdentifier("calendar-detail-find-slot")
                    }
                }
                .frame(maxWidth: Metrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(Metrics.lg)
            }
            .background(Palette.screen)
            .navigationTitle("Event Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .pageSizedSheet()
    }
}

private struct SourceTag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color).accessibilityHidden(true)
    }
}

struct CalendarConnectionsView: View {
    @Bindable var service: CalendarService
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    @State private var appleMirror = ""
    @State private var googleMirror = ""
    @State private var authority = CalendarProviderID.google
    var body: some View {
        NavigationStack {
            Form {
                Section("Apple Calendar") {
                    Text("Aurora reads the calendars you select on this device, and moves an event only after you approve its preview. Google calendars synced to Apple can also be selected here.").font(.footnote)
                    Button("Connect Apple Calendar") {
                        Task { await perform { try await service.apple.connect() } }
                    }.disabled(busy)
                }
                Section("Google Calendar") {
                    if service.google.configured {
                        Button(service.google.connected ? "Reconnect Google" : "Connect Google directly") {
                            Task { await perform { try await service.google.connect() } }
                        }.disabled(busy)
                        if service.google.connected { Button("Disconnect Google", role: .destructive) {
                            Task { await perform {
                                try service.google.disconnect()
                                service.selected = Set(service.selected.filter { !$0.hasPrefix("google:") })
                                await service.refreshCalendars(); await service.refresh()
                            } }
                        }.disabled(busy) }
                    } else {
                        Text("This beta uses Apple Calendar. To include a Google calendar, sync it with Apple Calendar in device settings, then select it here. Direct Google sign-in is not included.").font(.footnote)
                    }
                }
                Section("Include Calendars") {
                    if service.google.connected {
                        Text("If the same Google calendar appears through both connections, select its authoritative connection below. Do not select both copies.").font(.footnote)
                    } else {
                        Text("Select the calendars you want Aurora to include.").font(.footnote)
                    }
                    ForEach(service.calendars, id: \.selfID) { calendar in
                        Toggle(isOn: Binding(get: { service.selected.contains(service.key(calendar)) }, set: { value in
                            if value != service.selected.contains(service.key(calendar)) { service.toggle(calendar) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(calendar.title)
                                Text("\(calendar.provider.rawValue.capitalized) · \(calendar.writable ? "Read and review changes" : "Read-only")").font(.caption)
                            }
                        }
                    }
                }
                if service.google.connected {
                    Section("Identify a Mirrored Calendar") {
                        Text("Pair two copies of one calendar and pick the one Aurora uses.").font(.footnote)
                        Picker("Apple Connection", selection: $appleMirror) {
                            Text("Choose calendar").tag("")
                            ForEach(service.calendars.filter { $0.provider == .apple }) { Text($0.title).tag($0.id) }
                        }
                        Picker("Google Connection", selection: $googleMirror) {
                            Text("Choose calendar").tag("")
                            ForEach(service.calendars.filter { $0.provider == .google }) { Text($0.title).tag($0.id) }
                        }
                        Picker("Use This Connection", selection: $authority) {
                            Text("Apple").tag(CalendarProviderID.apple)
                            Text("Google").tag(CalendarProviderID.google)
                        }
                        Button("Link These Mirrored Connections") {
                            service.linkMirror(appleID: appleMirror, googleID: googleMirror, authority: authority)
                            appleMirror = ""; googleMirror = ""
                        }.disabled(appleMirror.isEmpty || googleMirror.isEmpty)
                    }
                }
                if let error = error ?? service.message { Section { Text(error).foregroundStyle(Palette.destructive) } }
            }
            .navigationTitle("Calendar Connections").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { Task { await service.refresh() }; dismiss() }.keyboardShortcut(.cancelAction) } }
            .task { await service.refreshCalendars() }
        }
    }
    private func perform(_ action: () async throws -> Void) async {
        busy = true; defer { busy = false }
        do { try await action(); await service.refreshCalendars(); error = nil }
        catch { self.error = "Couldn't connect. Check account access and try again." }
    }
}

extension AssistantCalendar { var selfID: String { "\(provider.rawValue):\(id)" } }
