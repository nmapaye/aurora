import AuroraCore
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// Settings: appearance, the values estimates use, the person's own cutoff
/// time and its reminder, About, and Data (exports and deletion). Nothing
/// here starts with a value Aurora picked for them.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AssistantModel.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmDelete = false
    @State private var confirmErase = false
    @State private var reminderBusy = false
    @State private var deletedCount = 0
    @State private var legal: LegalDocument?
    @State private var dismissedHalfLifeProposal: Double?

    static let cutoffInfo = "Your own time for the cutoff marker and optional reminder. On the hour."

    static let privacyPolicyURL = URL(string: "https://nmapaye.github.io/aurora/privacy.html")!
    static let supportURL = URL(string: "https://nmapaye.github.io/aurora/support.html")!
    /// The one name for the links into this screen from Aurora settings and
    /// Your records.
    static let recordsTitle = "Records, exports and privacy"

    /// True when pushed onto another screen's NavigationStack. A second
    /// stack nested inside it crashed iPadOS 26's focus system as soon as
    /// an alert appeared.
    var pushed = false

    var body: some View {
        if pushed {
            settings
        } else {
            NavigationStack { settings }.pageSizedSheet()
        }
    }

    // A plain scrolling stack, not a Form: on iPadOS 26.5 with a keyboard
    // attached, any alert presented over a scrolled Form crashed UIKit's
    // focus system on the Form's lazily built rows.
    private var settings: some View {
        let state = model.state
        let prefs = state.prefs
        return ScrollView {
            VStack(alignment: .leading, spacing: Metrics.lg) {
                group("Appearance") {
                    Picker("Appearance", selection: Binding(get: { state.appearanceMode }, set: { model.setAppearance($0) })) {
                        Text("System").tag(AppearanceMode.system)
                        Text("Light").tag(AppearanceMode.light)
                        Text("Dark").tag(AppearanceMode.dark)
                    }
                    .pickerStyle(.segmented)
                }

                group("Estimates and References") {
                    ExplainedRow(topic: "Caffeine Half-Life", info: CaffeineAtTime.settingsHalfLifeInfo(prefs.halfLife), infoID: "settings-half-life-info") {
                        stepper("Caffeine Half-Life", value: prefs.halfLife, in: 0.5...16, step: 0.5, text: hoursText) { v in
                            model.setPrefs { $0.halfLife = v }
                        }
                    }
                    if case .proposed(let proposal) = HalfLifeCalibration.evaluate(state: state, now: model.now, clock: model.clock),
                       dismissedHalfLifeProposal != proposal.proposedHalfLifeHours {
                        VStack(alignment: .leading, spacing: Metrics.xs) {
                            Text("Proposed Half-Life: \(hoursText(proposal.proposedHalfLifeHours))")
                                .font(Typography.label)
                                .foregroundStyle(Palette.textPrimary)
                            Text(proposal.reason)
                                .font(.footnote)
                                .foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: Metrics.xs) {
                                Button("Use \(hoursText(proposal.proposedHalfLifeHours))") {
                                    model.setPrefs { $0.halfLife = proposal.proposedHalfLifeHours }
                                }
                                .buttonStyle(.auroraSecondary)
                                .accessibilityIdentifier("settings-apply-half-life-proposal")
                                Button("Keep \(hoursText(proposal.currentHalfLifeHours))") {
                                    dismissedHalfLifeProposal = proposal.proposedHalfLifeHours
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Palette.textSecondary)
                                .frame(minHeight: Metrics.minimumTouchTarget)
                                .accessibilityIdentifier("settings-dismiss-half-life-proposal")
                            }
                        }
                        .padding(Metrics.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.cardMuted, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                    }
                    Divider()
                    ExplainedRow(topic: "Daily Sleep Target", info: "Your own sleep goal. Summary and Sleep compare against it, and the alertness estimate uses it.") {
                        stepper("Daily Sleep Target", value: prefs.targetSleep, in: 5...10, step: 0.5, text: hoursText) { v in
                            model.setPrefs { $0.targetSleep = v }
                        }
                    }
                    Divider()
                    ExplainedRow(
                        topic: "Personal Rhythm from Sleep",
                        info: "Shifts your daily alertness curve toward your 14-day median sleep midpoint. Shows an early read at 5 nights and full rhythm at 7 nights, falling back to 3:00 AM otherwise.",
                        infoID: "settings-personal-circadian-info"
                    ) {
                        Toggle("Personal Rhythm from Sleep", isOn: Binding(
                            get: { prefs.usesPersonalCircadianPhase },
                            set: { enabled in model.setPrefs { $0.personalCircadianPhase = enabled } }
                        ))
                        .accessibilityIdentifier("settings-personal-circadian")
                    }
                    Divider()
                    ExplainedRow(
                        topic: "Gradual Caffeine Onset",
                        info: "Applies a typical ~35–40 minute oral absorption ramp to new drinks so modeled active caffeine rises smoothly before following your half-life decay after about 2 hours.",
                        infoID: "settings-gradual-onset-info"
                    ) {
                        Toggle("Gradual Caffeine Onset", isOn: Binding(
                            get: { prefs.usesGradualCaffeineOnset },
                            set: { enabled in model.setPrefs { $0.gradualCaffeineOnset = enabled } }
                        ))
                        .accessibilityIdentifier("settings-gradual-onset")
                    }
                    Divider()
                    cutoffTime(prefs.cutoffHour)
                }

                group("Notifications") {
                    Toggle(isOn: Binding(get: { prefs.cutoffReminderOn }, set: { enabled in
                        Task {
                            reminderBusy = true
                            await model.setReminder(enabled: enabled)
                            reminderBusy = false
                        }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Cutoff Reminder")
                            Text(prefs.cutoffHour.map { "Daily at \(model.text.clockHour($0, clock: model.clock)), the cutoff time you set." } ?? "Set a cutoff time first.")
                                .font(.footnote)
                                .foregroundStyle(Palette.textSecondary)
                        }
                    }
                    .disabled(prefs.cutoffHour == nil)
                    .accessibilityIdentifier("settings-cutoff-reminder")
                    Divider()
                    reminderStatusRow(enabled: prefs.cutoffReminderOn)
                }

                group("About") {
                    legalRow("Terms", id: "settings-terms") { legal = .terms }
                    Divider()
                    legalRow("Privacy Policy", id: "settings-privacy") { legal = .privacy }
                    Divider()
                    linkRow("Full Privacy Policy", detail: "On the web.") { openURL(Self.privacyPolicyURL) }
                    Divider()
                    linkRow("Support", detail: "Get help and report issues.") { openURL(Self.supportURL) }
                    Divider()
                    LabeledContent("Version", value: Self.version)
                }

                group("Data") {
                    row("Stored on This Device", detail: "Aurora keeps your entries on this iPhone or iPad. Deleting them leaves Apple Health as it is.")
                    Divider()
                    ShareLink(item: CSVFile(name: "aurora-caffeine-entries.csv") { [doses = state.doses, clock = model.clock] in
                        Export.doseEntriesCSV(doses, clock: clock)
                    },
                              preview: SharePreview("Caffeine entries")) {
                        row("Export Caffeine Entries", detail: "CSV of every recorded entry (\(state.doses.count)), with its source.", tinted: true)
                    }
                    Divider()
                    ShareLink(item: CSVFile(name: "aurora-daily-caffeine.csv") { [doses = state.doses, now = model.now, clock = model.clock] in
                        Export.dailyTotalsCSV(Export.dailyTotalRows(doses, now: now, clock: clock))
                    },
                              preview: SharePreview("Daily caffeine totals")) {
                        row("Export Daily Caffeine Totals", detail: "CSV by day. Empty days read “no record”, so they stay distinct from 0 mg days.", tinted: true)
                    }
                    Divider()
                    ShareLink(item: CSVFile(name: "aurora-reaction-tests.csv") { [sessions = state.vigilanceSessions] in
                        Export.vigilanceSessionsCSV(sessions)
                    },
                              preview: SharePreview("Reaction Tests")) {
                        row("Export Reaction Tests", detail: "CSV of every Reaction Test (\(state.vigilanceSessions.count)), with its source.", tinted: true)
                    }
                    Divider()
                    destructiveButton("Delete Recorded Data", id: "delete-all-data") { confirmDelete = true }
                        .alert("Delete Recorded Data?", isPresented: $confirmDelete) {
                            Button("Cancel", role: .cancel) {}
                            Button("Delete", role: .destructive) {
                                deletedCount += 1
                                model.deleteAllData()
                            }
                        } message: {
                            Text("This clears current caffeine, sleep, and reaction records. Settings, conversation snapshots, and recovery copies remain. Apple Health data stays as it is.")
                        }
                    destructiveButton("Erase All Local Data", id: "erase-all-local-data") { confirmErase = true }
                        .alert("Erase All Local Aurora Data?", isPresented: $confirmErase) {
                            Button("Erase All Local Data", role: .destructive) {
                                assistant.requestErase()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This permanently removes records, conversation, recovery and migration copies, preferences, local calendar connections, and Aurora reminders. Apple Health and external calendar events stay as they are. Export anything you want to keep first.")
                        }
                    if let failure = model.mutationFailure { Text(failure).foregroundStyle(Palette.destructive) }
                }
            }
            .frame(maxWidth: Metrics.contentMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(Metrics.md)
        }
        .background(Palette.screen)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !pushed {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .sheet(item: $legal) { LegalDocumentView(document: $0) }
        .sensoryFeedback(.warning, trigger: deletedCount)
        .task { await model.resyncReminder() }
    }

    private func group<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return VStack(alignment: .leading, spacing: Metrics.xs) {
            SectionLabel(text: label).padding(.horizontal, Metrics.xxs)
            Card { rows }
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Terms or Privacy, read in the app. The medical disclaimer App Review
    /// 1.4.1 asks for is in Terms, acknowledged at first launch.
    private func legalRow(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: Metrics.xs)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textTertiary).accessibilityHidden(true)
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func linkRow(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                row(title, detail: detail, tinted: true)
                Spacer(minLength: Metrics.xs)
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isLink)
    }

    private func destructiveButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Text(title).foregroundStyle(Palette.destructive)
                .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    private func hoursText(_ value: Double) -> String {
        "\(OnboardingCopy.formatSleepTarget(value).value)h"
    }

    private func stepper(
        _ title: String,
        value: Double,
        in range: ClosedRange<Double>,
        step: Double,
        text: @escaping (Double) -> String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        Stepper(value: Binding(get: { value }, set: onChange), in: range, step: step) {
            // Stacked: title, value and the stepper on one line cut longer
            // titles off ("Personal caffeine refer…").
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text(value)).foregroundStyle(Palette.textSecondary).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
        }
        .accessibilityValue(text(value))
    }

    /// The cutoff time starts unset. Set adds one at the current hour, never
    /// a proposed time; Remove clears it and turns the reminder off.
    @ViewBuilder
    private func cutoffTime(_ hour: Double?) -> some View {
        if let hour {
            ExplainedRow(topic: "Cutoff Time", info: Self.cutoffInfo) {
                HourPicker(title: "Cutoff Time", hour: Binding(get: { jsRoundInt(hour) }, set: { v in
                    setCutoff(Double(v))
                }), id: "settings-cutoff-hour")
                .frame(minHeight: Metrics.minimumTouchTarget)
            }
            Button("Remove Cutoff Time") { setCutoff(nil) }
                .frame(minHeight: Metrics.minimumTouchTarget)
                .accessibilityIdentifier("settings-cutoff-remove")
        } else {
            ExplainedRow(topic: "Cutoff Time", info: Self.cutoffInfo) {
                LabeledContent("Cutoff Time", value: "Not set")
                    .frame(minHeight: Metrics.minimumTouchTarget)
            }
            Button("Set a Cutoff Time") {
                model.tick()
                setCutoff(Double(model.clock.hour(model.now)))
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
            .accessibilityIdentifier("settings-cutoff-set")
        }
    }

    /// Wake reminders and drink follow-ups stop at the cutoff, so both are
    /// planned again with the cutoff reminder.
    private func setCutoff(_ hour: Double?) {
        Task {
            await model.setCutoffHour(hour)
            await assistant.syncRepeatDrinkNotifications(app: model)
        }
    }

    @ViewBuilder
    private func reminderStatusRow(enabled: Bool) -> some View {
        let denied = !reminderBusy && model.reminderStatus == .denied
        let status: (text: String, failed: Bool) = {
            if reminderBusy { return ("Updating reminder…", false) }
            switch model.reminderStatus {
            case .off: return (enabled ? "Updating reminder…" : "Reminder off.", false)
            case .scheduled: return ("Reminder scheduled.", false)
            case .denied: return ("", true)
            case .failed: return ("The reminder couldn’t be scheduled. Retry.", true)
            }
        }()
        if denied {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reminder Status")
                NotificationsOffNotice()
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reminder Status")
                Text(status.text)
                    .font(.footnote)
                    .foregroundStyle(status.failed ? StatusTone.error.foreground : Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(status.failed ? .isStaticText : [])
        }
        if status.failed {
            Button("Retry Reminder") {
                Task { await model.setReminder(enabled: true) }
            }
        }
    }

    private func row(_ title: String, detail: String, tinted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(tinted ? Palette.tint : Palette.textPrimary)
            Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        // Share link labels center wrapped text by default.
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A CSV export handed to the share sheet as a file. The text is built only
/// when the share actually happens, not each time Settings draws, and
/// exports are written to one temporary folder so Delete All Data can remove
/// them.
struct CSVFile: Transferable {
    let name: String
    let contents: @Sendable () -> String

    init(name: String, contents: @escaping @Sendable () -> String) {
        self.name = name
        self.contents = contents
    }

    init(name: String, text: String) {
        self.init(name: name) { text }
    }

    static var exportDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AuroraExports", isDirectory: true)
    }

    static func purgeExports() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: exportDirectory.path) {
            try manager.removeItem(at: exportDirectory)
        }
    }

    /// Writes the file into `directory`, the shared export folder unless a
    /// test passes its own.
    func write(to directory: URL = CSVFile.exportDirectory) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(contents().utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            SentTransferredFile(try file.write())
        }
    }
}
