import Foundation
import Testing
@testable import AuroraCore

private let base: Millis = 1_790_527_260_000 // 2026-09-27 16:41 UTC

// MARK: Test doubles

/// Suspends a provider call until the test opens it, so races are explicit.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var arrived = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready: [CheckedContinuation<Void, Never>]? = lock.withLock {
                if opened { return nil }
                waiting.append(continuation)
                arrived = true
                defer { arrivals = [] }
                return arrivals
            }
            guard let ready else { continuation.resume(); return }
            ready.forEach { $0.resume() }
        }
    }

    /// Returns once a call is held at the gate.
    func arrival() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock {
                if arrived { return true }
                arrivals.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let held = lock.withLock {
            opened = true
            defer { waiting = [] }
            return waiting
        }
        held.forEach { $0.resume() }
    }
}

struct FakeFailure: LocalizedError, Equatable {
    var text: String
    var errorDescription: String? { text }
}

/// An in-memory Health store with anchored change history, source bundles
/// and HealthKit's sync-identifier rule (a save replaces Aurora's sample
/// with the same identifier only at a higher version).
final class FakeHealth: HealthDataProvider, @unchecked Sendable {
    private struct Event { var seq: Int; var added: HealthCaffeineSample?; var deleted: String? }

    private let lock = NSLock()
    private var _capabilities: HealthCapabilities = [
        .authorization, .readSleep, .readSleepChanges, .readCaffeineChanges, .writeOwnCaffeine, .deleteOwnCaffeine,
        .observeChanges, .backgroundDelivery,
    ]
    private var sleep: [HealthSleepSample] = []
    private var sleepEvents: [(seq: Int, added: HealthSleepSample?, deleted: String?)] = []
    private var sleepSeq = 0
    private var _background: Set<HealthDataKind> = []
    private var _available = true
    private var samples: [HealthCaffeineSample] = []
    private var events: [Event] = []
    private var seq = 0
    private var nextUUID = 0
    private var handlers: [String: (kind: HealthDataKind, onChange: @Sendable (HealthDataKind) async -> Void)] = [:]
    private var _calls: [String] = []
    private var _authorizations: [(read: Set<HealthDataKind>, write: Set<HealthDataKind>)] = []
    private var _completions = 0
    private var failures: [String: [Error]] = [:]
    private var gates: [String: Gate] = [:]
    private var _landThenFailSave = false

    var capabilities: HealthCapabilities {
        get { lock.withLock { _capabilities } }
        set { lock.withLock { _capabilities = newValue } }
    }
    var isAvailable: Bool {
        get { lock.withLock { _available } }
        set { lock.withLock { _available = newValue } }
    }
    var calls: [String] { lock.withLock { _calls } }
    var authorizations: [(read: Set<HealthDataKind>, write: Set<HealthDataKind>)] { lock.withLock { _authorizations } }
    var completions: Int { lock.withLock { _completions } }
    var activeObservers: Set<HealthDataKind> { lock.withLock { Set(handlers.values.map(\.kind)) } }
    var stored: [HealthCaffeineSample] { lock.withLock { samples } }
    var ownStored: [HealthCaffeineSample] { stored.filter { $0.provenance.sourceBundleIdentifier == HealthOrigin.appBundleIdentifier } }

    func fail(_ operation: String, with error: Error) { lock.withLock { failures[operation, default: []].append(error) } }
    func hold(_ operation: String) -> Gate { lock.withLock { let gate = Gate(); gates[operation] = gate; return gate } }
    func landThenFailNextSave() { lock.withLock { _landThenFailSave = true } }

    func add(_ uuid: String, source: String = "com.example.tracker", at timestamp: Millis, mg: Double, syncIdentifier: String? = nil, syncVersion: Int? = nil) {
        lock.withLock {
            insert(HealthCaffeineSample(
                provenance: HealthSampleProvenance(sampleUUID: uuid, sourceBundleIdentifier: source, syncIdentifier: syncIdentifier, syncVersion: syncVersion),
                timestamp: timestamp, mg: mg
            ))
        }
    }

    func delete(_ uuid: String) { lock.withLock { remove(uuid.lowercased()) } }

    var background: Set<HealthDataKind> { lock.withLock { _background } }

    func addSleep(_ uuid: String, source: String = "com.apple.health", start: Millis, end: Millis) {
        lock.withLock {
            let sample = HealthSleepSample(start: start, end: end, provenance: HealthSampleProvenance(sampleUUID: uuid, sourceBundleIdentifier: source))
            sleep.append(sample)
            sleepSeq += 1
            sleepEvents.append((sleepSeq, sample, nil))
        }
    }

    func deleteSleep(_ uuid: String) {
        lock.withLock {
            let id = uuid.lowercased()
            sleep.removeAll { $0.provenance?.sampleUUID == id }
            sleepSeq += 1
            sleepEvents.append((sleepSeq, nil, id))
        }
    }

    func sleepChanges(after anchor: Data?) async throws -> HealthSleepChanges {
        try await begin("sleepRead")
        return try lock.withLock {
            let from = try position(anchor, kind: .sleepAnalysis)
            let later = sleepEvents.filter { $0.seq > from }
            let page = Array(later.prefix(_pageSize))
            let present = Set(sleep.compactMap(\.provenance?.sampleUUID))
            return HealthSleepChanges(
                added: page.compactMap(\.added).filter { present.contains($0.provenance!.sampleUUID) },
                deletedSampleUUIDs: page.compactMap(\.deleted),
                anchor: Data(String(page.last?.seq ?? max(from, sleepSeq)).utf8),
                hasMore: later.count > page.count
            )
        }
    }

    func setBackgroundDelivery(_ kinds: Set<HealthDataKind>, enabled: Bool) async throws {
        try await begin("background")
        lock.withLock {
            if enabled { _background.formUnion(kinds) } else { _background.subtract(kinds) }
        }
    }

    private func insert(_ sample: HealthCaffeineSample) {
        samples.append(sample)
        seq += 1
        events.append(Event(seq: seq, added: sample))
    }

    private func remove(_ uuid: String) {
        guard samples.contains(where: { $0.provenance.sampleUUID == uuid }) else { return }
        samples.removeAll { $0.provenance.sampleUUID == uuid }
        seq += 1
        events.append(Event(seq: seq, deleted: uuid))
    }

    private var callGates: [String: (call: Int, gate: Gate)] = [:]
    private var callFailures: [String: (call: Int, error: Error)] = [:]
    private var _pageSize = Int.max

    /// Anchored reads return at most this many events per page.
    var pageSize: Int {
        get { lock.withLock { _pageSize } }
        set { lock.withLock { _pageSize = newValue } }
    }

    /// Holds the `call`-th call (1-based, counted over the fake's lifetime).
    func hold(_ operation: String, onCall call: Int) -> Gate {
        lock.withLock { let gate = Gate(); callGates[operation] = (call, gate); return gate }
    }

    func fail(_ operation: String, onCall call: Int, with error: Error) {
        lock.withLock { callFailures[operation] = (call, error) }
    }

    func count(_ operation: String) -> Int { calls.filter { $0 == operation }.count }

    /// Mirrors `HealthAnchorCodec`: nil is a first read; undecodable data fails.
    private func position(_ anchor: Data?, kind: HealthDataKind) throws -> Int {
        guard let anchor else { return 0 }
        guard let value = Int(String(decoding: anchor, as: UTF8.self)) else { throw HealthProviderError.invalidAnchor(kind) }
        return value
    }

    private func begin(_ operation: String) async throws {
        let (gate, failure) = lock.withLock { () -> (Gate?, Error?) in
            _calls.append(operation)
            let n = _calls.filter { $0 == operation }.count
            var gate = gates.removeValue(forKey: operation)
            if let held = callGates[operation], held.call == n { gate = held.gate; callGates[operation] = nil }
            var failure: Error?
            if let failing = callFailures[operation], failing.call == n { failure = failing.error; callFailures[operation] = nil }
            return (gate, failure)
        }
        await gate?.pass()
        if let failure { throw failure }
        if let error = lock.withLock({ () -> Error? in
            guard var queue = failures[operation], !queue.isEmpty else { return nil }
            let error = queue.removeFirst()
            failures[operation] = queue
            return error
        }) { throw error }
    }

    func requestAuthorization(read: Set<HealthDataKind>, write: Set<HealthDataKind>) async throws {
        lock.withLock { _authorizations.append((read, write)) }
        try await begin("authorization")
    }

    func caffeineChanges(after anchor: Data?) async throws -> HealthCaffeineChanges {
        try await begin("read")
        return try lock.withLock {
            let from = try position(anchor, kind: .caffeine)
            let later = events.filter { $0.seq > from }
            let page = Array(later.prefix(_pageSize))
            let present = Set(samples.map(\.provenance.sampleUUID))
            return HealthCaffeineChanges(
                added: page.compactMap(\.added).filter { present.contains($0.provenance.sampleUUID) },
                deletedSampleUUIDs: page.compactMap(\.deleted),
                anchor: Data(String(page.last?.seq ?? max(from, seq)).utf8),
                hasMore: later.count > page.count
            )
        }
    }

    func saveOwnCaffeine(_ write: HealthCaffeineWrite) async throws -> String {
        try await begin("save")
        let (uuid, failAfter) = lock.withLock { () -> (String, Bool) in
            let failAfter = _landThenFailSave
            _landThenFailSave = false
            if let existing = samples.first(where: { isOwn($0) && $0.provenance.syncIdentifier == write.syncIdentifier }) {
                if (existing.provenance.syncVersion ?? 0) >= write.syncVersion { return (existing.provenance.sampleUUID, failAfter) }
                remove(existing.provenance.sampleUUID)
            }
            nextUUID += 1
            let uuid = "aurora-\(nextUUID)"
            insert(HealthCaffeineSample(
                provenance: HealthSampleProvenance(
                    sampleUUID: uuid, sourceBundleIdentifier: HealthOrigin.appBundleIdentifier,
                    syncIdentifier: write.syncIdentifier, syncVersion: write.syncVersion
                ),
                timestamp: write.timestamp, mg: write.mg
            ))
            return (uuid, failAfter)
        }
        if failAfter { throw FakeFailure(text: "Health didn’t answer.") }
        return uuid
    }

    func deleteOwnCaffeine(syncIdentifier: String) async throws {
        try await begin("delete")
        lock.withLock {
            for sample in samples where isOwn(sample) && sample.provenance.syncIdentifier == syncIdentifier {
                remove(sample.provenance.sampleUUID)
            }
        }
    }

    func ownCaffeineSample(syncIdentifier: String) async throws -> HealthSampleProvenance? {
        try await begin("lookup")
        return lock.withLock { samples.first { isOwn($0) && $0.provenance.syncIdentifier == syncIdentifier }?.provenance }
    }

    func startObserving(_ kinds: Set<HealthDataKind>, onChange: @escaping @Sendable (HealthDataKind) async -> Void) async throws -> HealthObservation {
        try await begin("observe")
        let observation = HealthObservation(id: UUID().uuidString, kinds: kinds)
        lock.withLock { handlers[observation.id] = (kinds.first!, onChange) }
        return observation
    }

    func stopObserving(_ observation: HealthObservation) {
        lock.withLock { _ = handlers.removeValue(forKey: observation.id) }
    }

    /// Delivers a change the way HealthKit does, then completes it.
    func fire(_ kind: HealthDataKind) async {
        let targets = lock.withLock { handlers.values.filter { $0.kind == kind }.map(\.onChange) }
        for onChange in targets {
            await onChange(kind)
            lock.withLock { _completions += 1 }
        }
    }

    private func isOwn(_ sample: HealthCaffeineSample) -> Bool {
        sample.provenance.sourceBundleIdentifier == HealthOrigin.appBundleIdentifier
    }
}

/// Stands in for AppModel: an in-memory state saved on every commit, with
/// a switch to make saves fail.
@MainActor
final class Harness {
    var state = AppState()
    /// What a relaunch would read.
    var saved = AppState()
    var failCommits = false
    var now: Millis = base
    private var ids = 0

    init(_ setup: (inout AppState) -> Void = { _ in }) {
        setup(&state)
        saved = state
    }

    /// A host that has gone away, as AppModel's weak host reports it,
    /// while this harness stays inspectable.
    var gone = false

    var host: HealthSyncEngine.Host {
        HealthSyncEngine.Host(
            state: { self.gone ? nil : self.state },
            commit: { self.apply($0) },
            now: { self.now },
            newActionID: { self.ids += 1; return "action-\(self.ids)" }
        )
    }

    /// Captures the harness weakly, as AppModel does, so it can really be
    /// released while the engine still has work in flight.
    var weakHost: HealthSyncEngine.Host {
        HealthSyncEngine.Host(
            state: { [weak self] in self?.state },
            commit: { [weak self] change in self?.apply(change) ?? false },
            now: { [weak self] in self?.now ?? base }
        )
    }

    private func apply(_ change: (inout AppState) -> Void) -> Bool {
        guard !gone else { return false }
        var next = state
        change(&next)
        guard !failCommits else { return false }
        state = next
        saved = next
        return true
    }

    func engine(_ provider: FakeHealth, maxPages: Int = HealthSyncEngine.defaultMaxPagesPerRead) -> HealthSyncEngine {
        HealthSyncEngine(provider: provider, host: host, maxPagesPerRead: maxPages)
    }

    func newID() -> String { ids += 1; return "action-\(ids)" }

    /// Local save first, with the export queued in the same change, as
    /// AppModel does.
    @discardableResult
    func saveDose(_ id: String, mg: Double, at timestamp: Millis) -> Bool {
        host.commit {
            $0.addDose(Dose(id: id, timestamp: timestamp, mg: mg, source: "Drip"))
            $0.queueHealthSave(doseID: id, now: self.now, id: self.newID())
        }
    }

    @discardableResult
    func correctDose(_ id: String, mg: Double) -> Bool {
        let dose = state.doses.first { $0.id == id }!
        return host.commit {
            $0.updateDose(id: id, timestamp: dose.timestamp, mg: mg, source: dose.source, note: dose.note)
            $0.queueHealthCorrection(doseID: id, now: self.now, id: self.newID())
        }
    }

    @discardableResult
    func removeDose(_ id: String) -> Bool {
        host.commit {
            $0.removeDose(id: id)
            $0.queueHealthRemoval(doseID: id, now: self.now, id: self.newID())
        }
    }

    /// Full erase as AppModel performs it.
    func erase(_ engine: HealthSyncEngine) {
        engine.invalidateAll()
        state = AppState()
        saved = state
    }
}

private func exporting(_ state: inout AppState) {
    state.healthChoices = HealthChoices(writeCaffeine: true)
}

private func reading(_ state: inout AppState) {
    state.healthChoices = HealthChoices(readCaffeine: true)
}

// MARK: Choices and permissions

@MainActor
@Suite struct HealthChoiceTests {
    @Test func eachChoiceRequestsOnlyItsOwnPermission() async {
        let health = FakeHealth()
        let harness = Harness()
        let engine = harness.engine(health)
        #expect(await engine.setChoice(.readCaffeine, enabled: true) == .requested)
        #expect(harness.state.healthChoices == HealthChoices(readCaffeine: true))
        #expect(await engine.setChoice(.writeCaffeine, enabled: true) == .requested)
        #expect(harness.state.healthChoices == HealthChoices(readCaffeine: true, writeCaffeine: true))
        #expect(await engine.setChoice(.readSleep, enabled: true) == .requested)
        let requests = health.authorizations
        #expect(requests.count == 3)
        #expect(requests[0].read == [.caffeine] && requests[0].write.isEmpty)
        #expect(requests[1].read.isEmpty && requests[1].write == [.caffeine])
        #expect(requests[2].read == [.sleepAnalysis] && requests[2].write.isEmpty)
        #expect(await engine.setChoice(.readCaffeine, enabled: false) == .turnedOff)
        #expect(harness.state.healthChoices == HealthChoices(readSleep: true, writeCaffeine: true))
    }

    @Test func refusedUnavailableOrUnsupportedRequestsLeaveTheChoiceOff() async {
        let health = FakeHealth()
        health.fail("authorization", with: FakeFailure(text: "Sheet dismissed."))
        let harness = Harness()
        let engine = harness.engine(health)
        #expect(await engine.setChoice(.writeCaffeine, enabled: true) == .failed("Sheet dismissed."))
        health.isAvailable = false
        #expect(await engine.setChoice(.readCaffeine, enabled: true) == .unavailable)
        health.isAvailable = true
        health.capabilities = [.authorization, .readSleep]
        #expect(await engine.setChoice(.writeCaffeine, enabled: true) == .unsupported)
        #expect(harness.state.healthChoices == .off)
    }

    @Test func sampleDataAndANewerLedgerNeverTouchHealth() async {
        let health = FakeHealth()
        let sample = Harness { $0.demoMode = true; $0.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true) }
        let engine = sample.engine(health)
        #expect(await engine.setChoice(.readCaffeine, enabled: true) == .sampleData)
        #expect(await engine.readCaffeineChanges() == .skipped)
        sample.saveDose("d1", mg: 95, at: base - hourMs)
        #expect(sample.state.healthLedger.pendingActions.isEmpty)
        await engine.startObservers()

        let future = Harness { $0.healthLedger.version = 99; $0.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true) }
        let paused = future.engine(health)
        #expect(await paused.setChoice(.writeCaffeine, enabled: true) == .paused)
        #expect(await paused.readCaffeineChanges() == .skipped)
        future.saveDose("d1", mg: 95, at: base - hourMs)
        #expect(future.state.healthLedger.pendingActions.isEmpty)
        // Only turning stale background wake-ups off reaches Health.
        #expect(health.calls.allSatisfy { $0 == "background" })
        #expect(health.activeObservers.isEmpty && health.background.isEmpty)
    }

    @Test func aNewerLedgerVersionSurvivesARoundTrip() throws {
        var ledger = HealthSyncLedger()
        ledger.version = 99
        let decoded = try JSONDecoder().decode(HealthSyncLedger.self, from: JSONEncoder().encode(ledger))
        #expect(decoded.version == 99 && !decoded.isSupported)
    }

    @Test func olderStatesCarryTheSleepRequestOverAsTheSleepChoice() throws {
        let granted = Data(#"{"schemaVersion":2,"onboarding":{"completed":true,"source":"healthkit","permissionStatus":"granted","appWalkthroughCompleted":true,"appWalkthroughStep":0}}"#.utf8)
        #expect(try JSONDecoder().decode(AppState.self, from: granted).healthChoices == HealthChoices(readSleep: true))
        let manual = Data(#"{"schemaVersion":2}"#.utf8)
        #expect(try JSONDecoder().decode(AppState.self, from: manual).healthChoices == .off)
        var state = AppState()
        state.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true)
        #expect(try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(state)) == state)
        // A pending action stored before `startedAt` existed still decodes.
        let action = Data(#"{"id":"a","kind":"saveCaffeine","doseID":"d","syncIdentifier":"s","syncVersion":1,"createdAt":0,"attempts":0}"#.utf8)
        #expect(try JSONDecoder().decode(HealthPendingAction.self, from: action).startedAt == nil)
    }

    @Test func choiceAndStatusCopyNeverClaimsAccessOrPrescribes() {
        var texts = HealthChoice.allCases.flatMap { [$0.title, $0.detail, $0.requestedNote, $0.requestedInfo ?? ""] }
        let statuses: [HealthExportStatus] = [
            .notExported, .pending(.saveCaffeine), .pending(.deleteCaffeine), .failed(.saveCaffeine, "x"),
            .failed(.deleteCaffeine, nil), .exported, .outdated, .keptInHealth, .removed, .cancelled, .uncertain,
        ]
        texts += statuses.flatMap { [$0.value ?? "", $0.detail] }
        for text in texts {
            #expect(CopyRules.violations(in: text).isEmpty, "\(text)")
            #expect(!text.lowercased().contains("granted") && !text.lowercased().contains("denied"), "\(text)")
            #expect(!text.contains("Saved to Apple Health") && !text.contains("saved to Health"), "\(text)")
        }
    }
}

// MARK: Anchored reads

@MainActor
@Suite struct HealthCaffeineReadTests {
    @Test func anEmptyReadIsJustEmpty() async throws {
        let health = FakeHealth()
        let harness = Harness(reading)
        let engine = harness.engine(health)
        var empty = HealthCaffeineImport.Result()
        empty.pages = 1
        #expect(await engine.readCaffeineChanges() == .applied(empty))
        #expect(harness.state.doses.isEmpty)
        let read = try #require(harness.state.healthLedger.lastCaffeineRead)
        #expect(read.added == 0 && read.failure == nil)
        // Still only "requested": an empty answer proves nothing about access.
        // The status word is visible; why an empty read proves nothing is behind (i).
        #expect(HealthChoice.readCaffeine.requestedNote == "Requested.")
        #expect(HealthChoice.readCaffeine.requestedInfo?.contains("an empty history or read access turned off") == true)
        #expect(HealthChoice.backgroundUpdates.requestedNote == "On.")
        #expect(HealthChoice.backgroundUpdates.requestedInfo?.contains("decide when, or whether") == true)
        // Writing: the same pattern; the general explanation is behind (i).
        #expect(HealthChoice.writeCaffeine.requestedNote == "Requested.")
        #expect(HealthChoice.writeCaffeine.requestedInfo?.contains("listed as not exported") == true)
        #expect(HealthChoice.allCases.map(\.infoTopic) == ["Health Access", "Health Access", "Writing Caffeine to Health", "Background Updates"])
        // A failed entry keeps its own visible status; nothing moved behind (i).
        #expect(HealthExportStatus.failed(.saveCaffeine, nil).value == "Not exported")
        #expect(HealthExportStatus.failed(.saveCaffeine, nil).needsAttention)
        #expect(HealthExportStatus.failed(.saveCaffeine, nil).detail.contains("Aurora’s Apple Health settings"))
        #expect(HealthExportStatus.failed(.deleteCaffeine, nil).detail.contains("Aurora’s Apple Health settings"))
    }

    @Test func firstReadImportsThenIncrementalReadsAddAndDelete() async throws {
        let health = FakeHealth()
        health.add("A", at: base - 3 * hourMs, mg: 80)
        health.add("B", source: "com.example.watch", at: base - 2 * hourMs, mg: 40)
        let harness = Harness(reading)
        let engine = harness.engine(health)
        guard case .applied(let first) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(first.upserted == 2)
        #expect(Set(harness.state.doses.map(\.id)) == ["healthkit:caffeine:a", "healthkit:caffeine:b"])
        #expect(harness.state.doses.allSatisfy { !CaffeineLog.isEditable($0) && CaffeineLog.sourceLabel($0) == "Health" })
        let firstAnchor = try #require(harness.state.healthLedger.anchor(for: .caffeine))

        health.add("C", at: base - hourMs, mg: 60)
        health.delete("A")
        guard case .applied(let second) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(second.upserted == 1 && second.removed == 1)
        #expect(Set(harness.state.doses.map(\.id)) == ["healthkit:caffeine:b", "healthkit:caffeine:c"])
        #expect(harness.state.healthLedger.anchor(for: .caffeine)?.data != firstAnchor.data)
        #expect(harness.state.doses.first { $0.id == "healthkit:caffeine:b" }?.health?.sourceBundleIdentifier == "com.example.watch")
    }

    @Test func sameTimeAndAmountFromDifferentSourcesStayTwoRecords() async {
        let health = FakeHealth()
        health.add("A", source: "com.example.tracker", at: base - hourMs, mg: 95)
        health.add("B", source: "com.example.cafe", at: base - hourMs, mg: 95)
        health.add("C", source: "com.example.cafe", at: base - hourMs, mg: 95)
        let harness = Harness(reading)
        _ = await harness.engine(health).readCaffeineChanges()
        #expect(harness.state.doses.count == 3)
    }

    @Test func aFailedReadOrSaveLeavesTheAnchorAndRepeatsWithoutDuplicates() async throws {
        let health = FakeHealth()
        health.add("A", at: base - hourMs, mg: 80)
        let harness = Harness(reading)
        let engine = harness.engine(health)
        health.fail("read", with: FakeFailure(text: "Health is locked."))
        #expect(await engine.readCaffeineChanges() == .failed("Health is locked."))
        #expect(harness.state.healthLedger.anchor(for: .caffeine) == nil)
        #expect(harness.state.healthLedger.lastCaffeineRead?.failure == "Health is locked.")

        harness.failCommits = true
        #expect(await engine.readCaffeineChanges() == .notSaved)
        #expect(harness.state.healthLedger.anchor(for: .caffeine) == nil && harness.state.doses.isEmpty)

        harness.failCommits = false
        _ = await engine.readCaffeineChanges()
        _ = await engine.readCaffeineChanges()
        #expect(harness.state.doses.map(\.id) == ["healthkit:caffeine:a"])
    }

    @Test func turningReadingOffDiscardsTheReadInFlight() async {
        let health = FakeHealth()
        health.add("A", at: base - hourMs, mg: 80)
        let harness = Harness(reading)
        let engine = harness.engine(health)
        let gate = health.hold("read")
        async let result = engine.readCaffeineChanges()
        await gate.arrival()
        #expect(await engine.setChoice(.readCaffeine, enabled: false) == .turnedOff)
        gate.open()
        #expect(await result == .discarded)
        #expect(harness.state.doses.isEmpty && harness.state.healthLedger.anchor(for: .caffeine) == nil)
    }
}

// MARK: Exports

@MainActor
@Suite struct HealthExportTests {
    @Test func localSaveComesFirstAndHealthReportsSeparately() async throws {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        #expect(harness.saveDose("d1", mg: 95, at: base - hourMs))
        // Saved and queued together before Health is asked.
        #expect(harness.saved.doses.map(\.id) == ["d1"])
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .pending(.saveCaffeine))
        #expect(health.calls.isEmpty)

        await engine.runPendingActions(for: ["d1"])
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .exported)
        let export = try #require(harness.state.healthLedger.ownExport(forDoseID: "d1"))
        #expect(export.syncIdentifier == HealthOrigin.syncIdentifier(forDoseID: "d1") && export.syncVersion == 1)
        #expect(export.sampleUUID == health.ownStored.first?.provenance.sampleUUID)
        #expect(harness.state.healthLedger.outcomes.map(\.result) == [.succeeded])
    }

    @Test func nothingIsQueuedWhileExportIsOff() {
        let harness = Harness()
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        #expect(harness.state.healthLedger.pendingActions.isEmpty)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .notExported)
        #expect(HealthExportStatus.notExported.value == nil)
    }

    @Test func aRefusedExportKeepsTheDoseAndRetryUsesTheSameIdentity() async throws {
        let health = FakeHealth()
        health.fail("save", with: FakeFailure(text: "Aurora can’t write caffeine to Health."))
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions(for: ["d1"])
        #expect(harness.state.doses.map(\.id) == ["d1"])
        let failed = HealthExportStatus.of(doseID: "d1", state: harness.state)
        #expect(failed == .failed(.saveCaffeine, "Aurora can’t write caffeine to Health."))
        #expect(failed.needsAttention && failed.detail.hasPrefix("Saved on this device, not in Apple Health yet."))
        let pending = try #require(harness.state.healthLedger.pendingAction(forDoseID: "d1"))
        #expect(pending.attempts == 1 && pending.startedAt != nil)
        #expect(health.ownStored.isEmpty)

        await engine.runPendingActions()
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .exported)
        #expect(health.ownStored.count == 1)
        #expect(health.ownStored.first?.provenance.syncIdentifier == pending.syncIdentifier)
        #expect(health.ownStored.first?.provenance.syncVersion == pending.syncVersion)
    }

    @Test func anInterruptedWriteIsReconciledAfterRelaunchWithoutASecondSample() async throws {
        let health = FakeHealth()
        health.landThenFailNextSave()
        let harness = Harness(exporting)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await harness.engine(health).runPendingActions(for: ["d1"])
        // Health stored it but the answer was lost.
        #expect(health.ownStored.count == 1)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state).needsAttention)

        // Relaunch from what was saved, then Retry.
        let relaunched = Harness { $0 = harness.saved }
        await relaunched.engine(health).runPendingActions()
        #expect(health.ownStored.count == 1)
        #expect(health.calls.filter { $0 == "save" }.count == 1)
        #expect(relaunched.state.healthLedger.ownExport(forDoseID: "d1")?.sampleUUID == health.ownStored.first?.provenance.sampleUUID)
        #expect(HealthExportStatus.of(doseID: "d1", state: relaunched.state) == .exported)
    }

    @Test func aWriteKilledMidFlightIsCheckedBeforeWritingAgain() async throws {
        let health = FakeHealth()
        let harness = Harness(exporting)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        let engine = harness.engine(health)
        let gate = health.hold("save")
        let run = Task { await engine.runPendingActions(for: ["d1"]) }
        await gate.arrival()
        // The process dies here: only what was saved survives.
        let snapshot = harness.saved
        #expect(snapshot.healthLedger.pendingAction(forDoseID: "d1")?.startedAt != nil)
        engine.invalidateAll()
        gate.open()
        await run.value
        #expect(health.ownStored.count == 1)

        let relaunched = Harness { $0 = snapshot }
        await relaunched.engine(health).runPendingActions()
        #expect(health.calls.filter { $0 == "save" }.count == 1)
        #expect(health.calls.contains("lookup"))
        #expect(HealthExportStatus.of(doseID: "d1", state: relaunched.state) == .exported)
    }

    @Test func aCorrectionReplacesOnlyAurorasSample() async throws {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        health.add("other", at: base - hourMs, mg: 95)
        await engine.runPendingActions()
        #expect(harness.correctDose("d1", mg: 120))
        #expect(harness.state.healthLedger.pendingAction(forDoseID: "d1")?.syncVersion == 2)
        await engine.runPendingActions(for: ["d1"])
        #expect(health.ownStored.map(\.mg) == [120])
        #expect(health.ownStored.first?.provenance.syncVersion == 2)
        #expect(health.stored.contains { $0.provenance.sampleUUID == "other" && $0.mg == 95 })
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .exported)
    }

    @Test func aCorrectionNeverExportsAnEntryForTheFirstTime() {
        let harness = Harness()
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        harness.state.healthChoices.writeCaffeine = true
        harness.correctDose("d1", mg: 120)
        #expect(harness.state.healthLedger.pendingActions.isEmpty)
    }

    @Test func undoRemovesOnlyAurorasSample() async throws {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        health.add("other", at: base - hourMs, mg: 95)
        await engine.runPendingActions()
        #expect(harness.removeDose("d1"))
        #expect(harness.state.doses.isEmpty)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .pending(.deleteCaffeine))
        await engine.runPendingActions(for: ["d1"])
        #expect(health.ownStored.isEmpty)
        #expect(health.stored.map(\.provenance.sampleUUID) == ["other"])
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .removed)
    }

    @Test func aFailedRemovalIsReportedApartFromTheLocalRemoval() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions()
        health.fail("delete", with: FakeFailure(text: "Health is locked."))
        harness.removeDose("d1")
        await engine.runPendingActions(for: ["d1"])
        #expect(harness.state.doses.isEmpty)
        let status = HealthExportStatus.of(doseID: "d1", state: harness.state)
        #expect(status == .failed(.deleteCaffeine, "Health is locked."))
        #expect(status.detail.hasPrefix("Removed on this device."))
        await engine.runPendingActions()
        #expect(health.ownStored.isEmpty)
    }

    @Test func undoBeforeTheExportStartsNeverReachesHealth() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        harness.removeDose("d1")
        #expect(harness.state.healthLedger.pendingActions.isEmpty)
        await harness.engine(health).runPendingActions()
        #expect(health.calls.isEmpty)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .notExported)
    }

    @Test func undoWhileTheExportIsInFlightLeavesNoAuroraSample() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        let gate = health.hold("save")
        let run = Task { await engine.runPendingActions(for: ["d1"]) }
        await gate.arrival()
        harness.removeDose("d1")
        #expect(harness.state.healthLedger.pendingAction(forDoseID: "d1")?.kind == .deleteCaffeine)
        // A second request waits for the save instead of racing it.
        let removal = Task { await engine.runPendingActions(for: ["d1"]) }
        gate.open()
        await run.value
        await removal.value
        #expect(health.ownStored.isEmpty)
        #expect(health.calls.filter { $0 == "save" || $0 == "delete" } == ["save", "delete"])
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .removed)
        // The cancelled save is never reported as succeeded.
        #expect(!harness.state.healthLedger.outcomes.contains { $0.kind == .saveCaffeine && $0.result == .succeeded })
    }

    @Test func revokedWriteAccessKeepsEntriesLocalAndPending() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions()
        health.fail("save", with: FakeFailure(text: "Aurora can’t write caffeine to Health."))
        harness.saveDose("d2", mg: 60, at: base - 30 * minuteMs)
        await engine.runPendingActions(for: ["d2"])
        #expect(harness.state.doses.map(\.id) == ["d1", "d2"])
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .exported)
        #expect(HealthExportStatus.of(doseID: "d2", state: harness.state).needsAttention)
    }

    @Test func turningExportOffCancelsTheQueueAndKeepsHealthCopies() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions()
        harness.saveDose("d2", mg: 60, at: base - 30 * minuteMs)
        #expect(await engine.setChoice(.writeCaffeine, enabled: false) == .turnedOff)
        #expect(harness.state.healthLedger.pendingActions.isEmpty)
        #expect(HealthExportStatus.of(doseID: "d2", state: harness.state) == .cancelled)
        await engine.runPendingActions()
        #expect(health.ownStored.count == 1)
        // Edits and removals while off leave Health as it was, and say so.
        harness.correctDose("d1", mg: 120)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .outdated)
        harness.removeDose("d1")
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .keptInHealth)
        #expect(health.ownStored.map(\.mg) == [95])
    }

    /// An interrupted save: queued and marked started, but never finished.
    private func interrupted(_ harness: Harness) {
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        let id = harness.state.healthLedger.pendingAction(forDoseID: "d1")!.id
        _ = harness.host.commit { $0.healthLedger.markStarted(actionID: id, at: base) }
    }

    @Test func eraseDuringTheInterruptedWriteLookupStartsNoNewWrite() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        interrupted(harness)
        let engine = harness.engine(health)
        let gate = health.hold("lookup")
        let run = Task { await engine.runPendingActions() }
        await gate.arrival()
        harness.erase(engine)
        gate.open()
        await run.value
        #expect(!health.calls.contains("save"))
        #expect(health.ownStored.isEmpty && harness.saved == AppState())
    }

    @Test func turningExportOffDuringTheLookupStartsNoNewWrite() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        interrupted(harness)
        let engine = harness.engine(health)
        let gate = health.hold("lookup")
        let run = Task { await engine.runPendingActions() }
        await gate.arrival()
        #expect(await engine.setChoice(.writeCaffeine, enabled: false) == .turnedOff)
        gate.open()
        await run.value
        #expect(!health.calls.contains("save") && health.ownStored.isEmpty)
        // It may have landed before the interruption, so it isn't called cancelled-clean.
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .uncertain)
    }

    @Test func aCorrectionDuringTheLookupWritesOnlyTheNewVersion() async throws {
        let health = FakeHealth()
        let harness = Harness(exporting)
        interrupted(harness)
        let engine = harness.engine(health)
        let gate = health.hold("lookup")
        let run = Task { await engine.runPendingActions() }
        await gate.arrival()
        harness.correctDose("d1", mg: 120)
        gate.open()
        await run.value
        // The stale version-1 write never starts; the current action does.
        #expect(health.calls.filter { $0 == "save" }.count == 1)
        #expect(health.ownStored.map(\.mg) == [120])
        #expect(health.ownStored.first?.provenance.syncVersion == 2)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .exported)
    }

    @Test func aRemovalDuringTheLookupDeletesInsteadOfWriting() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        interrupted(harness)
        let engine = harness.engine(health)
        let gate = health.hold("lookup")
        let run = Task { await engine.runPendingActions() }
        await gate.arrival()
        harness.removeDose("d1")
        gate.open()
        await run.value
        #expect(!health.calls.contains("save"))
        #expect(health.calls.contains("delete") && health.ownStored.isEmpty)
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .removed)
    }

    @Test func turningExportOffMidWriteNeverClaimsTheOutcome() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        let gate = health.hold("save")
        let run = Task { await engine.runPendingActions(for: ["d1"]) }
        await gate.arrival()
        #expect(await engine.setChoice(.writeCaffeine, enabled: false) == .turnedOff)
        gate.open()
        await run.value
        // The late write landed, but its answer is stale and isn't recorded.
        #expect(health.ownStored.count == 1)
        #expect(harness.state.healthLedger.ownExports.isEmpty && harness.state.healthLedger.pendingActions.isEmpty)
        #expect(!harness.state.healthLedger.outcomes.contains { $0.result == .succeeded })
        #expect(HealthExportStatus.of(doseID: "d1", state: harness.state) == .uncertain)
        // Reading it back still recognises it as Aurora's, with its dose.
        harness.state.healthChoices = HealthChoices(readCaffeine: true)
        guard case .applied(let result) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(result.skippedOwn == 1 && harness.state.doses.map(\.id) == ["d1"])
    }

    @Test func ownExportsReadBackAreNotImportedTwice() async {
        let health = FakeHealth()
        let harness = Harness { $0.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true) }
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions()
        guard case .applied(let result) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(result.skippedOwn == 1 && result.upserted == 0)
        #expect(harness.state.doses.map(\.id) == ["d1"])
    }
}

// MARK: Erase, observers and refresh

@MainActor
@Suite struct HealthEraseAndRefreshTests {
    @Test func eraseDuringAnImportDiscardsItAndStopsObservers() async {
        let health = FakeHealth()
        health.add("A", at: base - hourMs, mg: 80)
        let harness = Harness(reading)
        let engine = harness.engine(health)
        await engine.startObservers()
        #expect(health.activeObservers == [.caffeine])
        let gate = health.hold("read")
        async let result = engine.readCaffeineChanges()
        await gate.arrival()
        harness.erase(engine)
        #expect(health.activeObservers.isEmpty)
        gate.open()
        #expect(await result == .discarded)
        #expect(harness.state == AppState() && harness.saved == AppState())
    }

    @Test func eraseDuringAnExportDropsTheOutboxAndLeavesHealthAlone() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        harness.saveDose("d2", mg: 60, at: base - 30 * minuteMs)
        let gate = health.hold("save")
        let run = Task { await engine.runPendingActions() }
        await gate.arrival()
        harness.erase(engine)
        gate.open()
        await run.value
        #expect(harness.saved == AppState())
        // The write that was already in flight stays in Health; the queued one never started.
        #expect(health.ownStored.count == 1)
        #expect(health.calls.filter { $0 == "save" }.count == 1)
    }

    @Test func afterEraseAndRelaunchNothingRestartsUntilChosenAgain() async {
        let health = FakeHealth()
        let harness = Harness(reading)
        let engine = harness.engine(health)
        await engine.startObservers()
        harness.erase(engine)
        let relaunched = Harness { $0 = harness.saved }
        let fresh = relaunched.engine(health)
        await fresh.startObservers()
        #expect(health.activeObservers.isEmpty)
        #expect(await fresh.readCaffeineChanges() == .skipped)
        await fresh.runPendingActions()
        #expect(relaunched.state.healthLedger == .empty)
        #expect(!health.calls.contains("read"))
    }

    @Test func aurorasExportsAfterEraseComeBackReadOnly() async {
        let health = FakeHealth()
        let harness = Harness { $0.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true) }
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        await engine.runPendingActions()
        harness.erase(engine)
        harness.state.healthChoices = HealthChoices(readCaffeine: true)
        guard case .applied(let result) = await harness.engine(health).readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(result.keptOwnWithoutLocalDose == 1)
        #expect(harness.state.doses.allSatisfy { RecordID.isHealthCaffeine($0.id) && !CaffeineLog.isEditable($0) })
    }

    @Test func observerNotificationsAlwaysComplete() async {
        let health = FakeHealth()
        let harness = Harness { $0.healthChoices = HealthChoices(readSleep: true, readCaffeine: true) }
        let engine = harness.engine(health)
        var seen: [HealthDataKind] = []
        engine.onChange = { seen.append($0) }
        await engine.startObservers()
        #expect(health.activeObservers == [.sleepAnalysis, .caffeine])
        await health.fire(.caffeine)
        await health.fire(.sleepAnalysis)
        #expect(seen == [.caffeine, .sleepAnalysis])
        #expect(health.completions == 2)
        // Starting again doesn't register twice.
        await engine.startObservers()
        await health.fire(.caffeine)
        #expect(health.completions == 3)
        #expect(await engine.setChoice(.readCaffeine, enabled: false) == .turnedOff)
        #expect(health.activeObservers == [.sleepAnalysis])
    }

    @Test func aBurstOfNotificationsCoalescesIntoOneFollowUp() async {
        var batches: [Set<RefreshTrigger>] = []
        let gate = Gate()
        let scheduler = RefreshScheduler { triggers, _ in
            batches.append(triggers)
            if batches.count == 1 { await gate.pass() }
        }
        let first = Task { await scheduler.request(.foreground) }
        await gate.arrival()
        let burst = (0..<5).map { index in
            Task { await scheduler.request(index.isMultiple(of: 2) ? .healthChange(.caffeine) : .healthChange(.sleepAnalysis)) }
        }
        await Task.yield()
        gate.open()
        await first.value
        for task in burst { await task.value }
        #expect(scheduler.runCount == 2)
        #expect(batches == [[.foreground], [.healthChange(.caffeine), .healthChange(.sleepAnalysis)]])
        #expect(!scheduler.isRunning)
    }

    @Test func invalidationReleasesWaitersAndMarksWorkStale() async {
        let gate = Gate()
        var stale: Bool?
        var scheduler: RefreshScheduler!
        scheduler = RefreshScheduler { _, isCurrent in
            await gate.pass()
            stale = !isCurrent()
        }
        let waiting = Task { await scheduler.request(.background) }
        await gate.arrival()
        scheduler.invalidate()
        await waiting.value
        gate.open()
        for _ in 0..<20 where stale == nil { await Task.yield() }
        #expect(stale == true)
        await scheduler.request(.explicit)
        #expect(scheduler.runCount == 2)
    }

    @Test func policyRefreshesOnlyWhatEachTriggerNeeds() {
        let now = base
        let fresh: [RefreshPolicy.Step: Millis] = [.healthSleep: now - minuteMs, .healthCaffeine: now - minuteMs, .calendars: now - minuteMs]
        #expect(RefreshPolicy.steps(for: [.healthChange(.caffeine)], lastRun: fresh, now: now) == [.healthCaffeine])
        #expect(RefreshPolicy.steps(for: [.healthChange(.sleepAnalysis)], lastRun: [:], now: now) == [.healthSleep])
        #expect(RefreshPolicy.steps(for: [.foreground], lastRun: fresh, now: now) == [.suggestions])
        #expect(RefreshPolicy.steps(for: [.background], lastRun: [:], now: now) == RefreshPolicy.Step.allCases)
        #expect(RefreshPolicy.steps(for: [.explicit], lastRun: fresh, now: now) == [.healthSleep, .healthCaffeine, .calendars])
        let stale = fresh.mapValues { $0 - RefreshPolicy.minimumInterval }
        #expect(RefreshPolicy.steps(for: [.foreground], lastRun: stale, now: now) == RefreshPolicy.Step.allCases)
        // A clock set backwards doesn't freeze refresh.
        #expect(RefreshPolicy.steps(for: [.foreground], lastRun: [.calendars: now + hourMs], now: now).contains(.calendars))
    }
}

// MARK: Sleep identity

@MainActor
@Suite struct HealthSleepIdentityTests {
    private let night = (start: base - 9 * hourMs, end: base - hourMs)

    private func sleeping(_ state: inout AppState) {
        state.healthChoices = HealthChoices(readSleep: true)
    }

    @Test func samplesKeepTheirUUIDAndSourceAndEqualIntervalsStaySeparate() async throws {
        let health = FakeHealth()
        health.addSleep("W", source: "com.apple.health.watch", start: night.start, end: night.end)
        health.addSleep("P", source: "com.example.sleepapp", start: night.start, end: night.end)
        let harness = Harness(sleeping)
        guard case .appliedSleep(let result) = await harness.engine(health).readSleepChanges() else { Issue.record("not applied"); return }
        #expect(result.upserted == 2)
        let records = harness.state.sleeps
        #expect(Set(records.map(\.id)) == [RecordID.healthSleepID(sampleUUID: "w"), RecordID.healthSleepID(sampleUUID: "p")])
        #expect(Set(records.compactMap(\.health?.sourceBundleIdentifier)) == ["com.apple.health.watch", "com.example.sleepapp"])
        // Raw records stay two; calculations merge them into one interval.
        let one = [SleepSession(id: "manual:sleep:1:a", start: night.start, end: night.end)]
        #expect(SleepDebt.totalHoursLast24(at: base, sleeps: records) == SleepDebt.totalHoursLast24(at: base, sleeps: one))
        #expect(HealthSleepIdentity.normalize(records).count == 2)
        #expect(harness.state.healthSync.importedCount == 1 && harness.state.healthSync.importStatus == .succeeded)
    }

    @Test func incrementalReadsDeleteExactlyTheRemovedSample() async {
        let health = FakeHealth()
        health.addSleep("W", start: night.start, end: night.end)
        health.addSleep("P", start: night.start, end: night.end)
        let harness = Harness(sleeping)
        let engine = harness.engine(health)
        _ = await engine.readSleepChanges()
        health.deleteSleep("W")
        health.addSleep("N", start: night.start - dayMs, end: night.end - dayMs)
        guard case .appliedSleep(let result) = await engine.readSleepChanges() else { Issue.record("not applied"); return }
        #expect(result.removed == 1 && result.upserted == 1)
        #expect(Set(harness.state.sleeps.map(\.id)) == [RecordID.healthSleepID(sampleUUID: "p"), RecordID.healthSleepID(sampleUUID: "n")])
    }

    @Test func pairedIDsConvertOnlyAtTheirExactIntervalAndOthersAreKept() async {
        let legacyMatched = SleepSession(id: HealthSleepIdentity.id(start: night.start, end: night.end), start: night.start, end: night.end)
        let legacyUnmatched = SleepSession(id: HealthSleepIdentity.id(start: night.start - dayMs, end: night.end - dayMs), start: night.start - dayMs, end: night.end - dayMs)
        let manual = SleepSession(id: "manual:sleep:1:a", start: night.start - dayMs, end: night.end - dayMs)
        let health = FakeHealth()
        health.addSleep("A", start: night.start, end: night.end)
        health.addSleep("B", start: night.start, end: night.end)
        // A sample a minute off the unmatched record is never treated as it.
        health.addSleep("C", start: night.start - dayMs + minuteMs, end: night.end - dayMs)
        let harness = Harness {
            $0.healthChoices = HealthChoices(readSleep: true)
            $0.sleeps = [legacyMatched, legacyUnmatched, manual]
        }
        let engine = harness.engine(health)
        guard case .appliedSleep(let result) = await engine.readSleepChanges() else { Issue.record("not applied"); return }
        #expect(result.legacyReplaced == 1 && result.legacyKept == 1)
        let ids = Set(harness.state.sleeps.map(\.id))
        #expect(ids == [legacyUnmatched.id, manual.id, RecordID.healthSleepID(sampleUUID: "a"), RecordID.healthSleepID(sampleUUID: "b"), RecordID.healthSleepID(sampleUUID: "c")])
        // Later reads never revisit the conversion.
        health.addSleep("D", start: night.start - 2 * dayMs, end: night.end - 2 * dayMs)
        guard case .appliedSleep(let later) = await engine.readSleepChanges() else { Issue.record("not applied"); return }
        #expect(later.legacyReplaced == 0 && later.legacyKept == 1)
        #expect(harness.state.sleeps.contains { $0.id == legacyUnmatched.id })
    }

    @Test func intervalImportsNeverTouchSampleIdentifiedSleep() {
        var state = AppState()
        let sample = SleepSession(id: RecordID.healthSleepID(sampleUUID: "a"), start: night.start, end: night.end,
                                  health: HealthSampleProvenance(sampleUUID: "a", sourceBundleIdentifier: "com.apple.health"))
        state.sleeps = [sample]
        state.replaceHealthSleepWindow([], windowStart: base - 30 * dayMs, windowEnd: base, now: base)
        state.upsertSleepSessions([SleepSession(id: HealthSleepIdentity.id(start: night.start, end: night.end), start: night.start, end: night.end)], now: base)
        #expect(state.sleeps.contains(sample) && state.sleeps.count == 2)
        #expect(HealthSleepIdentity.normalize(sample) == sample)
    }

    @Test func storedSessionsKeepTheirKeysAndProvenanceRoundTrips() throws {
        let manual = SleepSession(id: "manual:sleep:1:a", start: 1000, end: 2000)
        let json = String(decoding: try JSONEncoder().encode(manual), as: UTF8.self)
        #expect(!json.contains("health"))
        let old = Data(#"{"id":"healthkit:sleep:1000:2000","start":1000,"end":2000,"type":"sleep"}"#.utf8)
        #expect(try JSONDecoder().decode(SleepSession.self, from: old).health == nil)
        let sample = SleepSession(id: RecordID.healthSleepID(sampleUUID: "a"), start: 1000, end: 2000,
                                  health: HealthSampleProvenance(sampleUUID: "A", sourceBundleIdentifier: "com.apple.health", sourceName: "Watch"))
        #expect(try JSONDecoder().decode(SleepSession.self, from: JSONEncoder().encode(sample)) == sample)
    }

    @Test func failedOrStaleSleepReadsLeaveRecordsAndAnchor() async {
        let health = FakeHealth()
        health.addSleep("A", start: night.start, end: night.end)
        let harness = Harness(sleeping)
        let engine = harness.engine(health)
        health.fail("sleepRead", with: FakeFailure(text: "Health is locked."))
        #expect(await engine.readSleepChanges() == .failed("Health is locked."))
        #expect(harness.state.healthLedger.anchor(for: .sleepAnalysis) == nil && harness.state.sleeps.isEmpty)
        let gate = health.hold("sleepRead")
        async let late = engine.readSleepChanges()
        await gate.arrival()
        harness.erase(engine)
        gate.open()
        #expect(await late == .discarded)
        #expect(harness.saved == AppState())
    }
}

// MARK: Paging and read positions

@MainActor
@Suite struct HealthPagingTests {
    private func caffeine(_ health: FakeHealth, count: Int) {
        for index in 0..<count { health.add("c\(index)", at: base - Double(index + 1) * minuteMs, mg: 10) }
    }

    @Test func historiesBeyondAPageApplyInBoundedPagesAndContinueLater() async throws {
        let health = FakeHealth()
        health.pageSize = 2
        caffeine(health, count: 5)
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 2)
        guard case .applied(let first) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(first.pages == 2 && first.hasMore && first.upserted == 4)
        #expect(health.count("read") == 2)
        let record = try #require(harness.state.healthLedger.lastCaffeineRead)
        #expect(record.hasMore && record.pages == 2)
        let summary = try #require(harness.state.healthLedger.caffeineReadSummary)
        #expect(summary.contains("partly read") && !summary.contains("no changes"))
        guard case .applied(let second) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(second.pages == 1 && !second.hasMore && second.upserted == 1)
        #expect(harness.state.doses.count == 5 && Set(harness.state.doses.map(\.id)).count == 5)
        #expect(harness.state.healthLedger.lastCaffeineRead?.hasMore == false)
    }

    @Test func deletionsAtPageBoundariesRemoveExactlyTheirSamples() async {
        let health = FakeHealth()
        health.pageSize = 2
        health.add("A", at: base - 3 * hourMs, mg: 80)
        health.add("B", at: base - 2 * hourMs, mg: 80)
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 1)
        _ = await engine.readCaffeineChanges()
        // The deletion is the first event of the next page; C follows it.
        health.delete("A")
        health.add("C", at: base - hourMs, mg: 80)
        health.add("D", at: base - 30 * minuteMs, mg: 80)
        health.delete("C")
        _ = await engine.readCaffeineChanges()
        #expect(Set(harness.state.doses.map(\.id)) == ["healthkit:caffeine:b"])
        _ = await engine.readCaffeineChanges()
        #expect(Set(harness.state.doses.map(\.id)) == ["healthkit:caffeine:b", "healthkit:caffeine:d"])
    }

    @Test func aRedeliveredPageAddsNothingTwice() async {
        let health = FakeHealth()
        health.pageSize = 2
        caffeine(health, count: 4)
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 1)
        _ = await engine.readCaffeineChanges()
        harness.failCommits = true
        #expect(await engine.readCaffeineChanges() == .notSaved)
        harness.failCommits = false
        _ = await engine.readCaffeineChanges()
        _ = await engine.readCaffeineChanges()
        #expect(harness.state.doses.count == 4)
        #expect(health.count("read") == 4)
    }

    @Test func eraseOrTurningOffBetweenPagesStopsThere() async {
        let health = FakeHealth()
        health.pageSize = 2
        caffeine(health, count: 6)
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 3)
        let gate = health.hold("read", onCall: 2)
        async let erased = engine.readCaffeineChanges()
        await gate.arrival()
        #expect(harness.state.doses.count == 2)
        harness.erase(engine)
        gate.open()
        #expect(await erased == .discarded)
        #expect(harness.saved == AppState() && health.count("read") == 2)

        let off = Harness(reading)
        let second = off.engine(health, maxPages: 3)
        let held = health.hold("read", onCall: 4)
        async let stopped = second.readCaffeineChanges()
        await held.arrival()
        #expect(await second.setChoice(.readCaffeine, enabled: false) == .turnedOff)
        held.open()
        #expect(await stopped == .discarded)
        // The page applied before turning off stays, with its anchor.
        #expect(off.state.doses.count == 2 && off.state.healthLedger.anchor(for: .caffeine) != nil)
    }

    @Test func cancellationBetweenPagesRetainsOnlyCommittedData() async {
        let health = FakeHealth()
        health.pageSize = 2
        caffeine(health, count: 6)
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 3)
        let gate = health.hold("read", onCall: 2)
        let read = Task { await engine.readCaffeineChanges() }
        await gate.arrival()
        let checkpoint = harness.saved
        read.cancel()
        gate.open()
        #expect(await read.value == .discarded)
        #expect(harness.saved == checkpoint)
        #expect(harness.state.doses.count == 2 && health.count("read") == 2)
        _ = await engine.readCaffeineChanges()
        #expect(harness.state.doses.count == 6)
    }

    @Test func aLaterPageFailureKeepsEarlierPagesAndResumes() async throws {
        let health = FakeHealth()
        health.pageSize = 2
        caffeine(health, count: 5)
        health.fail("read", onCall: 2, with: FakeFailure(text: "Health is locked."))
        let harness = Harness(reading)
        let engine = harness.engine(health, maxPages: 4)
        #expect(await engine.readCaffeineChanges() == .failed("Health is locked."))
        #expect(harness.state.doses.count == 2)
        let record = try #require(harness.state.healthLedger.lastCaffeineRead)
        #expect(record.failure == "Health is locked." && record.added == 2 && !record.invalidAnchor)
        #expect(harness.state.healthLedger.caffeineReadSummary?.hasPrefix("Last caffeine read failed.") == true)
        guard case .applied(let resumed) = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        #expect(resumed.upserted == 3 && !resumed.hasMore)
        #expect(harness.state.doses.count == 5)
    }

    @Test func anUndecodableAnchorFailsWithoutTouchingRecords() async throws {
        let health = FakeHealth()
        health.add("A", at: base - hourMs, mg: 80)
        let kept = Dose(id: "healthkit:caffeine:old", timestamp: base - dayMs, mg: 50,
                        health: HealthSampleProvenance(sampleUUID: "old", sourceBundleIdentifier: "com.example.tracker"))
        let corrupt = Data("not an anchor".utf8)
        let harness = Harness {
            $0.healthChoices = HealthChoices(readCaffeine: true)
            $0.doses = [kept]
            $0.healthLedger.setAnchor(corrupt, for: .caffeine, at: base - dayMs)
        }
        let engine = harness.engine(health)
        guard case .failed(let message) = await engine.readCaffeineChanges() else { Issue.record("didn't fail"); return }
        #expect(message.contains("Your records here are unchanged") && message.contains("Restart reading"))
        #expect(harness.state.doses == [kept])
        #expect(harness.state.healthLedger.anchor(for: .caffeine)?.data == corrupt)
        #expect(harness.state.healthLedger.lastCaffeineRead?.invalidAnchor == true)
        #expect(harness.state.healthLedger.kindsNeedingRestart == [.caffeine])
        // Nothing reads from the beginning until the person asks.
        #expect(await engine.readCaffeineChanges() == .failed(message))
        #expect(harness.state.doses == [kept])

        #expect(engine.restartReading(.caffeine))
        #expect(harness.state.healthLedger.anchor(for: .caffeine) == nil && harness.state.healthLedger.kindsNeedingRestart.isEmpty)
        guard case .applied = await engine.readCaffeineChanges() else { Issue.record("not applied"); return }
        _ = await engine.readCaffeineChanges()
        #expect(Set(harness.state.doses.map(\.id)) == ["healthkit:caffeine:old", "healthkit:caffeine:a"])
    }

    @Test func partialSleepImportsNeverReadAsCurrentOrEmpty() async throws {
        let health = FakeHealth()
        health.pageSize = 1
        health.addSleep("old", start: base - 60 * dayMs - 8 * hourMs, end: base - 60 * dayMs)
        health.addSleep("new", start: base - 9 * hourMs, end: base - hourMs)
        let harness = Harness { $0.healthChoices = HealthChoices(readSleep: true); $0.onboarding.permissionStatus = .granted; $0.onboarding.completed = true }
        let engine = harness.engine(health, maxPages: 1)
        guard case .appliedSleep(let first) = await engine.readSleepChanges() else { Issue.record("not applied"); return }
        #expect(first.hasMore)
        let sync = harness.state.healthSync
        #expect(sync.importStatus == .partial && sync.importedCount == 0)
        #expect(sync.lastMessage == HealthImport.partialMessage)
        let status = SleepDataStatus.describe(onboarding: harness.state.onboarding, healthSync: sync, demoMode: false, healthAvailable: true)
        #expect(status.state == "Sleep partly imported" && status.detail == HealthImport.partialMessage)
        #expect(HealthImport.shouldRefresh(state: harness.state, now: base))
        #expect(harness.state.healthLedger.lastSleepRead?.hasMore == true)
        guard case .appliedSleep(let second) = await engine.readSleepChanges() else { Issue.record("not applied"); return }
        #expect(!second.hasMore && harness.state.healthSync.importStatus == .succeeded)
        #expect(harness.state.healthSync.importedCount == 1)
        #expect(!HealthImport.shouldRefresh(state: harness.state, now: base))
    }

    @Test func olderReadRecordsDecode() throws {
        let old = Data(#"{"finishedAt":1,"added":2,"removed":0}"#.utf8)
        let record = try JSONDecoder().decode(HealthReadRecord.self, from: old)
        #expect(record.added == 2 && !record.hasMore && record.pages == 0 && !record.invalidAnchor)
    }
}

// MARK: Sleep-change suggestions

@Suite struct SleepChangeSuggestionTests {
    private let utc = LocalClock(timeZone: TimeZone(identifier: "UTC")!)
    private let night = SleepSession(id: RecordID.healthSleepID(sampleUUID: "n"), start: base - 9 * hourMs, end: base - hourMs)

    private var optedIn: ConversationState {
        var state = ConversationState()
        state.preferences.proactive = true
        return state
    }

    @Test func unchangedOrSampleOnlySleepOffersNothing() {
        #expect(SleepChangeSuggestion.afterChange(before: [night], after: [night], conversation: optedIn, now: base, clock: utc) == nil)
        let sample = SleepSession(id: "demo:sleep:1", start: base - 9 * hourMs, end: base - hourMs)
        #expect(SleepChangeSuggestion.afterChange(before: [night], after: [night, sample], conversation: optedIn, now: base, clock: utc) == nil)
        // Older sleep doesn't change what the estimate uses.
        let old = SleepSession(id: "manual:sleep:2:a", start: base - 3 * dayMs, end: base - 3 * dayMs + 7 * hourMs)
        #expect(SleepChangeSuggestion.afterChange(before: [night], after: [night, old], conversation: optedIn, now: base, clock: utc) == nil)
    }

    @Test func aRelevantUpdateIsOfferedOnceUnderTheOptIn() throws {
        let offered = try #require(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: optedIn, now: base, clock: utc))
        #expect(offered.key == "sleep:\(night.id):\(night.end)" && offered.text == SleepChangeSuggestion.text)
        #expect(CopyRules.violations(in: offered.text).isEmpty)
        var delivered = optedIn
        delivered.deliveredSuggestions[offered.key] = base
        #expect(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: delivered, now: base, clock: utc) == nil)
        #expect(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: ConversationState(), now: base, clock: utc) == nil)
    }

    @Test func dismissalsQuietHoursAndTheDailyCapHold() {
        var dismissed = optedIn
        dismissed.dismissedSuggestions = ["sleep:\(night.id):\(night.end)"]
        #expect(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: dismissed, now: base, clock: utc) == nil)
        var quiet = optedIn
        quiet.preferences.quietStartHour = 16
        quiet.preferences.quietEndHour = 17
        #expect(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: quiet, now: base, clock: utc) == nil)
        var capped = optedIn
        capped.deliveredSuggestions = ["brief:x": base - hourMs, "calendar:y": base - 2 * hourMs]
        #expect(SleepChangeSuggestion.afterChange(before: [], after: [night], conversation: capped, now: base, clock: utc) == nil)
    }
}

// MARK: Background delivery

@MainActor
@Suite struct HealthBackgroundDeliveryTests {
    @Test func wakeUpsAreOffUntilChosenAndFollowReadChoices() async {
        let health = FakeHealth()
        let harness = Harness { $0.healthChoices = HealthChoices(readSleep: true, readCaffeine: true) }
        let engine = harness.engine(health)
        await engine.startObservers()
        #expect(health.activeObservers == [.sleepAnalysis, .caffeine] && health.background.isEmpty)
        #expect(await engine.setChoice(.backgroundUpdates, enabled: true) == .requested)
        #expect(health.background == [.sleepAnalysis, .caffeine])
        // It asks for no Health permission.
        #expect(health.authorizations.isEmpty)
        #expect(await engine.setChoice(.readCaffeine, enabled: false) == .turnedOff)
        #expect(health.background == [.sleepAnalysis])
        #expect(await engine.setChoice(.backgroundUpdates, enabled: false) == .turnedOff)
        #expect(health.background.isEmpty && health.activeObservers == [.sleepAnalysis])
    }

    @Test func aRefusedOrUnsupportedRequestLeavesTheChoiceOff() async {
        let health = FakeHealth()
        health.fail("background", with: FakeFailure(text: "Not entitled."))
        let harness = Harness { $0.healthChoices = HealthChoices(readCaffeine: true) }
        let engine = harness.engine(health)
        #expect(await engine.setChoice(.backgroundUpdates, enabled: true) == .failed("Not entitled."))
        #expect(!harness.state.healthChoices.backgroundUpdates)
        health.capabilities.remove(.backgroundDelivery)
        #expect(await engine.setChoice(.backgroundUpdates, enabled: true) == .unsupported)
    }

    @Test func eraseAndLaunchTurnStaleWakeUpsOff() async {
        let health = FakeHealth()
        let harness = Harness { $0.healthChoices = HealthChoices(readCaffeine: true) }
        let engine = harness.engine(health)
        #expect(await engine.setChoice(.backgroundUpdates, enabled: true) == .requested)
        #expect(health.background == [.caffeine])
        harness.erase(engine)
        await engine.waitForReconciliation()
        #expect(health.background.isEmpty)

        // Health remembers wake-ups across launches; a relaunch without the
        // choice turns a leftover one off.
        try? await health.setBackgroundDelivery([.sleepAnalysis], enabled: true)
        let relaunched = Harness { $0.healthChoices = HealthChoices(readSleep: true) }
        await relaunched.engine(health).startObservers()
        #expect(health.background.isEmpty && health.activeObservers.contains(.sleepAnalysis))
    }
}

// MARK: Host lifetime

/// The engine never keeps its host alive. Work that resumes after the host
/// has gone applies nothing and asks Health nothing more.
@MainActor
@Suite struct HealthHostLifetimeTests {
    @Test func reconciliationResumingAfterTheHostIsReleasedStops() async {
        let health = FakeHealth()
        var harness: Harness? = Harness { $0.healthChoices = HealthChoices(readCaffeine: true, backgroundUpdates: true) }
        weak let probe = harness
        let engine = HealthSyncEngine(provider: health, host: harness!.weakHost)
        let gate = health.hold("background")
        engine.invalidateAll()
        await gate.arrival()
        // Released while Health holds the reconciliation's first call.
        harness = nil
        #expect(probe == nil)
        gate.open()
        await engine.waitForReconciliation()
        // Only the held call ran; nothing was turned back on afterwards.
        #expect(health.count("background") == 1)
    }

    @Test func suspendedCallsResumingAfterTheHostIsGoneApplyNothing() async {
        let health = FakeHealth()
        health.add("third-party", at: base - hourMs, mg: 80)
        let harness = Harness { $0.healthChoices = HealthChoices(readCaffeine: true, writeCaffeine: true) }
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)

        // A read held inside Health.
        let read = health.hold("read")
        let reading = Task { await engine.readCaffeineChanges() }
        await read.arrival()
        harness.gone = true
        read.open()
        #expect(await reading.value == .discarded)
        harness.gone = false
        #expect(harness.saved.doses.map(\.id) == ["d1"] && harness.saved.healthLedger.anchor(for: .caffeine) == nil)

        // A write held inside Health: the pending outcome stays as stored,
        // started, so a later retry checks for the landed sample first.
        let save = health.hold("save")
        let writing = Task { await engine.runPendingActions() }
        await save.arrival()
        harness.gone = true
        save.open()
        await writing.value
        harness.gone = false
        let pending = harness.saved.healthLedger.pendingAction(forDoseID: "d1")
        #expect(pending?.startedAt != nil && health.count("save") == 1)

        // An observer registration held inside Health is stopped, not kept.
        let observe = health.hold("observe")
        let observing = Task { await engine.startObservers() }
        await observe.arrival()
        harness.gone = true
        observe.open()
        await observing.value
        #expect(health.activeObservers.isEmpty && engine.observedKinds.isEmpty)

        // A permission sheet answered after the host has gone stores nothing.
        harness.gone = false
        let sheet = health.hold("authorization")
        let choosing = Task { await engine.setChoice(.readSleep, enabled: true) }
        await sheet.arrival()
        harness.gone = true
        sheet.open()
        #expect(await choosing.value == .discarded)
        harness.gone = false
        #expect(!harness.saved.healthChoices.readSleep)
    }

    @Test func eraseThenHostGoneLeavesLateWriteUnapplied() async {
        let health = FakeHealth()
        let harness = Harness(exporting)
        let engine = harness.engine(health)
        harness.saveDose("d1", mg: 95, at: base - hourMs)
        let save = health.hold("save")
        let writing = Task { await engine.runPendingActions() }
        await save.arrival()
        harness.erase(engine)
        harness.gone = true
        save.open()
        await writing.value
        await engine.waitForReconciliation()
        harness.gone = false
        // Erased state stays erased; the late answer and reconciliation
        // touched nothing.
        #expect(harness.saved == AppState())
    }
}

// MARK: Labels

@Suite struct HealthLabelTests {
    private let utc = LocalClock(timeZone: TimeZone(identifier: "UTC")!)

    @Test func healthCaffeineIsNamedAsHealthWherePresentedAndExported() {
        #expect(RecordSource.of(ids: ["d1"]) == .manual)
        #expect(RecordSource.of(ids: ["healthkit:caffeine:a"]) == .health)
        #expect(RecordSource.of(ids: ["d1", "healthkit:caffeine:a"]) == .manualAndHealth)
        #expect(RecordSource.of(ids: ["demo:1", "healthkit:caffeine:a"]) == .healthAndSample)
        #expect(RecordSource.of(ids: ["demo:1", "d1", "healthkit:caffeine:a"]) == .allSources)
        #expect(RecordSource.of(ids: ["demo:1", "d1"]) == .mixed && RecordSource.mixed.includesSample)
        #expect(!RecordSource.manualAndHealth.includesSample)

        let health = Dose(id: "healthkit:caffeine:a", timestamp: base - hourMs, mg: 80,
                          health: HealthSampleProvenance(sampleUUID: "a", sourceBundleIdentifier: "com.example.tracker"))
        let today = CaffeineLog.loggedToday([health], now: base, clock: utc, formatTime: { _ in "9:41" })
        #expect(today.source == "Health" && !today.sample)
        let rows = Export.dailyTotalRows([health], now: base, clock: utc)
        #expect(rows.last?.source == "Health")
    }

    @Test func aurorasEarlierCopiesAreLabeledAndReadOnly() {
        let own = Dose(id: "healthkit:caffeine:x", timestamp: base - hourMs, mg: 95,
                       health: HealthSampleProvenance(sampleUUID: "x", sourceBundleIdentifier: HealthOrigin.appBundleIdentifier))
        let other = Dose(id: "healthkit:caffeine:y", timestamp: base - hourMs, mg: 95,
                         health: HealthSampleProvenance(sampleUUID: "y", sourceBundleIdentifier: "com.example.tracker"))
        #expect(CaffeineLog.isEarlierAuroraCopy(own) && !CaffeineLog.isEditable(own))
        #expect(!CaffeineLog.isEarlierAuroraCopy(other))
        #expect(CaffeineLog.describe(own, formatDateTime: { _ in "" }).contains("Added to Health by Aurora earlier"))
    }

    @Test func outboxAndReadSummariesStayFactual() {
        var ledger = HealthSyncLedger()
        #expect(ledger.outboxSummary == nil && ledger.caffeineReadSummary == nil)
        ledger.enqueue(.saveCaffeine, doseID: "d1", now: base, id: "a1")
        ledger.enqueue(.saveCaffeine, doseID: "d2", now: base, id: "a2")
        ledger.finish(actionID: "a1", result: .failed, message: "Locked.", now: base)
        #expect(ledger.outboxSummary == "1 change not accepted by Apple Health yet · 1 waiting. Saved on this device either way.")
        ledger.lastCaffeineRead = HealthReadRecord(finishedAt: base)
        #expect(ledger.caffeineReadSummary == "Last caffeine read found no changes.")
        ledger.lastCaffeineRead = HealthReadRecord(finishedAt: base, failure: "Locked.")
        let results: [HealthSyncEngine.ChoiceResult] = [.unavailable, .unsupported, .sampleData, .paused, .notSaved]
        let texts = [ledger.outboxSummary ?? "", ledger.caffeineReadSummary ?? ""]
            + results.compactMap(\.message) + [CaffeineLog.earlierAuroraCopyNote]
        for text in texts {
            #expect(CopyRules.violations(in: text).isEmpty)
            #expect(!text.lowercased().contains("granted") && !text.lowercased().contains("denied"))
        }
    }
}
