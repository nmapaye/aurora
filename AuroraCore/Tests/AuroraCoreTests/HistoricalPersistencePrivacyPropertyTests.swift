import Foundation
import Testing
@testable import AuroraCore

private final class InMemoryMigrationFiles: @unchecked Sendable {
    private let lock = NSLock()
    var storage: [String: Data] = [:]
    var writeCount = 0
    var failWriteOnNames: Set<String> = []
    var failNthWrite: Int?

    func files() -> StateMigration.Files {
        StateMigration.Files(
            read: { [self] url in
                lock.lock()
                defer { lock.unlock() }
                guard let data = storage[url.lastPathComponent] else {
                    throw NSError(domain: "InMemoryMigrationFiles", code: 1)
                }
                return data
            },
            write: { [self] data, url in
                lock.lock()
                defer { lock.unlock() }
                writeCount += 1
                let name = url.lastPathComponent
                if failWriteOnNames.contains(name) || failNthWrite == writeCount {
                    throw NSError(domain: "InMemoryMigrationFiles", code: 2)
                }
                storage[name] = data
            },
            exists: { [self] url in
                lock.lock()
                defer { lock.unlock() }
                return storage[url.lastPathComponent] != nil
            }
        )
    }
}

@Suite("Historical Bug Properties: Persistence & Privacy")
struct HistoricalPersistencePrivacyPropertyTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// HBP-016a (3fa8369b, 39755ff3 #20): Arbitrary, truncated, oversized-varint, padded-varint, and empty-key MMKV payloads never trap.
    @Test func mmkvArbitraryBytesNeverTrap() throws {
        let adversarialInputs: [Data] = [
            Data(),
            Data([0x01, 0x00, 0x00]),
            Data([0xFF, 0x00, 0x00, 0x00]), // badLength
            Data([0x06, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x00]), // > UInt32.max varint
            Data([0x04, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00]), // padded varint 80 00
            Data([0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x61]), // empty key
            Data([0x05, 0x00, 0x00, 0x00, 0x01, 0x01, 0xFF, 0x01, 0x61]), // invalid UTF-8 key
        ]

        try PropertyCheck.run("HBP-016a", seed: 0x48425012, iterations: 300) { rng, ctx in
            let data: Data
            if ctx.iteration < adversarialInputs.count {
                data = adversarialInputs[ctx.iteration]
            } else if rng.nextBool() {
                let len = rng.nextInt(in: 0...160)
                let bytes = (0..<len).map { _ in UInt8(rng.nextInt(in: 0...255)) }
                data = Data(bytes)
            } else {
                // Truncate a valid encoded store at a random byte offset
                let valid = MMKVReader.encode([("aurora/state", #"{"state":{},"version":6}"#)], valuePrefixes: 1)
                let cut = rng.nextInt(in: 0...max(0, valid.count - 1))
                data = valid.prefix(cut)
            }

            do {
                let reader = try MMKVReader(data: data)
                for key in reader.values.keys {
                    #expect(!key.isEmpty, ctx.comment("empty key decoded"))
                    _ = reader.string(forKey: key)
                }
            } catch let failure as MMKVReader.Failure {
                #expect([.tooShort, .badLength, .malformed].contains(failure), ctx.comment("unexpected failure \(failure)"))
            }
        }
    }

    /// HBP-016b (3fa8369b, f9897fba #20): MMKV overwrite/delete ordering, 124-byte `{` JSON disambiguation, and LegacyState tz propagation.
    @Test func mmkvEncodeDecodeOverwriteDeleteAndJsonDisambiguation() throws {
        try PropertyCheck.run("HBP-016b", seed: 0x48425013, iterations: 150) { rng, ctx in
            let prefixes = rng.pick(from: [0, 1, 2])
            let padLen = rng.nextInt(in: 80...130)
            let json124 = #"{"pad":""# + String(repeating: "a", count: max(1, 114)) + #""}"# // 124 bytes starting with '{' (123)
            let samplePairs: [(key: String, value: String)] = [
                ("k1", #"{"state":{"prefs":{"halfLife":6,"targetSleep":8,"tz":"Europe/London"}},"version":6}"#),
                ("k2", json124),
                ("k1", #"{"state":{"prefs":{"halfLife":4,"targetSleep":7,"tz":"America/New_York"}},"version":6}"#),
                ("k3", #"{"p":""# + String(repeating: "z", count: padLen) + #""}"#),
            ]

            var expected: [String: String] = [:]
            var encodedPairs: [(key: String, value: String)] = []
            let count = rng.nextInt(in: 1...6)
            for _ in 0..<count {
                let pair = rng.pick(from: samplePairs)
                encodedPairs.append(pair)
                expected[pair.key] = pair.value
            }

            let data = MMKVReader.encode(encodedPairs, valuePrefixes: prefixes)
            let reader = try MMKVReader(data: data)
            for (k, v) in expected {
                #expect(reader.string(forKey: k) == v, ctx.comment("key '\(k)' with prefixes=\(prefixes) mismatch"))
            }

            if prefixes == 0 {
                // Empty value with 0 prefixes acts as MMKV key deletion
                var withDelete = encodedPairs
                withDelete.append(("k1", ""))
                let deletedReader = try MMKVReader(data: MMKVReader.encode(withDelete, valuePrefixes: 0))
                #expect(deletedReader.string(forKey: "k1") == nil, ctx.comment("empty value did not delete key"))
            }

            // LegacyState.decode preserves prefs.tz into EstimateInputs and never traps on garbage
            let garbage = String((0..<rng.nextInt(in: 0...40)).map { _ in Character(UnicodeScalar(rng.nextInt(in: 32...122))!) })
            _ = try? LegacyState.decode(garbage, now: PropertyGen.referenceNow)

            let tzName = rng.pick(from: PropertyGen.dstTimeZoneIdentifiers)
            let raw = #"{"state":{"prefs":{"halfLife":5,"targetSleep":8,"tz":"\#(tzName)"}},"version":6}"#
            let decoded = try LegacyState.decode(raw, now: PropertyGen.referenceNow)
            let estInputs = EstimateInputs(prefs: decoded.prefs, clock: LocalClock(timeZone: TimeZone(identifier: "UTC")!))
            #expect(estInputs.clock.timeZone == TimeZone(identifier: tzName)!, ctx.comment("stored prefs.tz '\(tzName)' ignored"))
        }
    }

    /// HBP-017a (3952667a #34, de46a2b5, 2ad45b5b #27): StateMigration preserves v1 records atomically, rejects newer schemas, and restores on failure.
    @Test func stateMigrationAtomicSafetyAndRestoreInvariants() throws {
        let dir = URL(fileURLWithPath: "/tmp/aurora-inmemory-migration")
        try PropertyCheck.run("HBP-017a", seed: 0x48425014, iterations: 100) { rng, ctx in
            let now = PropertyGen.referenceNow
            var base = AppState()
            base.prefs.halfLife = rng.nextDouble(in: 3...8)
            base.prefs.cutoffHour = rng.nextBool() ? Double(rng.nextInt(in: 12...21)) : nil
            base.appearanceMode = rng.pick(from: AppearanceMode.allCases)
            for i in 0..<rng.nextInt(in: 0...4) {
                base.addDose(PropertyGen.dose(&rng, around: now, index: i, allowFuture: false))
            }
            for i in 0..<rng.nextInt(in: 0...3) {
                base.sleeps.append(PropertyGen.sleepSession(&rng, around: now, index: i))
            }

            // Build v1 bytes by stripping or setting schemaVersion = 1
            let fullData = try StateMigration.encode(base)
            var jsonObj = try #require(JSONSerialization.jsonObject(with: fullData) as? [String: Any])
            if rng.nextBool() {
                jsonObj["schemaVersion"] = 1
            } else {
                jsonObj.removeValue(forKey: "schemaVersion")
            }
            let v1Bytes = try JSONSerialization.data(withJSONObject: jsonObj, options: [.sortedKeys])

            // 1. Clean migration preserves records, keeps v1-source, and second load is idempotent
            let mem = InMemoryMigrationFiles()
            mem.storage[StateMigration.stateFileName] = v1Bytes
            let loaded = try #require(try StateMigration.load(directory: dir, files: mem.files()))
            #expect(loaded.migratedFrom == 1, ctx.comment("expected migration from v1"))
            #expect(loaded.state.schemaVersion == AppState.schemaVersion, ctx.comment("schemaVersion not updated"))
            #expect(mem.storage[StateMigration.v1SourceFileName] == v1Bytes, ctx.comment("v1-source bytes altered"))
            #expect(StateMigration.carriesOver(base, to: loaded.state), ctx.comment("records lost during migration"))

            let second = try #require(try StateMigration.load(directory: dir, files: mem.files()))
            #expect(second.migratedFrom == nil && second.state == loaded.state, ctx.comment("second load not idempotent"))

            // 2. Newer schemaVersion throws unsupportedVersion without writing anything
            let futureVersion = rng.nextInt(in: 3...50)
            var futureObj = jsonObj
            futureObj["schemaVersion"] = futureVersion
            let futureBytes = try JSONSerialization.data(withJSONObject: futureObj, options: [.sortedKeys])
            let futureMem = InMemoryMigrationFiles()
            futureMem.storage[StateMigration.stateFileName] = futureBytes
            do {
                _ = try StateMigration.load(directory: dir, files: futureMem.files())
                Issue.record(ctx.comment("newer schema \(futureVersion) did not fail"))
            } catch let failure as StateMigration.Failure {
                #expect(failure == .unsupportedVersion(futureVersion), ctx.comment("wrong failure \(failure)"))
            }
            #expect(futureMem.writeCount == 0 && futureMem.storage[StateMigration.stateFileName] == futureBytes,
                    ctx.comment("newer schema file was modified"))

            // 3. Retained source mismatch refuses migration without writing
            let mismatchMem = InMemoryMigrationFiles()
            mismatchMem.storage[StateMigration.stateFileName] = v1Bytes
            mismatchMem.storage[StateMigration.v1SourceFileName] = Data("{\"different\":true}".utf8)
            do {
                _ = try StateMigration.load(directory: dir, files: mismatchMem.files())
                Issue.record(ctx.comment("retainedSourceMismatch did not throw"))
            } catch let failure as StateMigration.Failure {
                #expect(failure == .retainedSourceMismatch, ctx.comment("wrong mismatch failure \(failure)"))
            }
            #expect(mismatchMem.writeCount == 0, ctx.comment("mismatch wrote files"))

            // 4. Write failure on state.json restores original v1Bytes cleanly
            let failMem = InMemoryMigrationFiles()
            failMem.storage[StateMigration.stateFileName] = v1Bytes
            failMem.failNthWrite = 2 // 1st write is v1-source, 2nd is migrated state.json
            do {
                _ = try StateMigration.load(directory: dir, files: failMem.files())
                Issue.record(ctx.comment("write failure did not throw"))
            } catch {
                #expect(failMem.storage[StateMigration.stateFileName] == v1Bytes,
                        ctx.comment("failed migration did not restore original state.json"))
                #expect(failMem.storage[StateMigration.v1SourceFileName] == v1Bytes,
                        ctx.comment("v1-source missing after failed write"))
            }
        }
    }

    /// HBP-017b (660c43bd #38): Prefs round-trips cleanly and emits safe legacy placeholders when cutoffHour is nil.
    @Test func prefsDowngradePlaceholderCompatibilityInvariants() throws {
        try PropertyCheck.run("HBP-017b", seed: 0x48425015, iterations: 150) { rng, ctx in
            let cutoff: Double? = rng.nextBool() ? Double(rng.nextInt(in: 0...23)) : nil
            let notify = rng.nextBool()
            let prefs = Prefs(
                halfLife: rng.nextDouble(in: 2...10),
                targetSleep: rng.nextDouble(in: 5...10),
                tz: rng.nextBool() ? rng.pick(from: PropertyGen.dstTimeZoneIdentifiers) : nil,
                cutoffHour: cutoff,
                notifyCutoff: notify,
                displayName: rng.nextBool() ? "Alex" : nil
            )

            let encoded = try JSONEncoder().encode(prefs)
            let decoded = try JSONDecoder().decode(Prefs.self, from: encoded)
            #expect(decoded.cutoffHour == prefs.cutoffHour, ctx.comment("cutoffHour did not round-trip"))
            #expect(decoded.cutoffReminderOn == (cutoff != nil && notify), ctx.comment("cutoffReminderOn mismatch"))

            let raw = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let placeholders = raw["legacyPlaceholders"] as? [String] ?? []
            #expect(placeholders.contains("cutoffHour") && placeholders.contains("dailyLimitMg"),
                    ctx.comment("missing legacyPlaceholders"))
            #expect((raw["dailyLimitMg"] as? Double) == Prefs.LegacyPlaceholder.dailyLimitMg,
                    ctx.comment("missing legacy dailyLimitMg placeholder"))

            if cutoff == nil {
                #expect((raw["cutoffHour"] as? Double) == Prefs.LegacyPlaceholder.cutoffHour,
                        ctx.comment("unset cutoff must write legacy 16 placeholder"))
                #expect((raw["notifyCutoff"] as? Bool) == false,
                        ctx.comment("unset cutoff must write notifyCutoff=false so downgraded builds never notify"))
            }
        }
    }

    /// HBP-018a (3952667a, 7eff4d82, e589df67 #34): Health caffeine ownership rejects forged metadata and anchored reads are idempotent.
    @Test func healthCaffeineOwnershipAndAnchorIdempotenceInvariants() throws {
        try PropertyCheck.run("HBP-018a", seed: 0x48425016, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            var state = AppState()
            let localDose = Dose(id: "local-1", timestamp: now - 2 * hourMs, mg: 95, source: "Drip")
            state.addDose(localDose)

            // Spoofed syncIdentifier from third-party bundle ID must remain .thirdParty
            let thirdPartyBundle = rng.pick(from: ["com.other.app", "com.apple.shortcuts", "org.fake.aurora"])
            let spoofedUUID = "aaaaaaaa-0000-4000-8000-\(String(format: "%012x", ctx.iteration + 1))"
            let spoofedProv = HealthSampleProvenance(
                sampleUUID: spoofedUUID,
                sourceBundleIdentifier: thirdPartyBundle,
                syncIdentifier: HealthOrigin.syncIdentifier(forDoseID: localDose.id)
            )
            #expect(HealthOrigin.ownership(of: spoofedProv, ledger: state.healthLedger, doses: state.doses) == .thirdParty,
                    ctx.comment("spoofed third-party sample misclassified as own"))

            // Own bundle ID with matching local dose -> .ownWithLocalDose -> skipped
            let ownUUID = "bbbbbbbb-0000-4000-8000-\(String(format: "%012x", ctx.iteration + 1))"
            let ownProv = HealthSampleProvenance(
                sampleUUID: ownUUID,
                sourceBundleIdentifier: HealthOrigin.appBundleIdentifier,
                syncIdentifier: HealthOrigin.syncIdentifier(forDoseID: localDose.id)
            )
            #expect(HealthOrigin.ownership(of: ownProv, ledger: state.healthLedger, doses: state.doses) == .ownWithLocalDose(doseID: localDose.id),
                    ctx.comment("own sample with local dose misclassified"))

            let thirdSample = HealthCaffeineSample(provenance: spoofedProv, timestamp: now - hourMs, mg: Double(rng.nextInt(in: 20...200)))
            let ownSample = HealthCaffeineSample(provenance: ownProv, timestamp: now - 2 * hourMs, mg: 95)
            let invalidSample = HealthCaffeineSample(
                provenance: HealthSampleProvenance(sampleUUID: rng.nextBool() ? "" : "cccc", sourceBundleIdentifier: thirdPartyBundle),
                timestamp: rng.nextBool() ? .nan : now,
                mg: rng.nextBool() ? 0 : -10
            )
            let invalidActual = HealthCaffeineSample(
                provenance: HealthSampleProvenance(sampleUUID: "", sourceBundleIdentifier: thirdPartyBundle),
                timestamp: now,
                mg: 50
            )

            let anchor = Data([UInt8(ctx.iteration & 0xFF), 0x01])
            let page = HealthCaffeineChanges(
                added: [thirdSample, ownSample, invalidSample, invalidActual],
                deletedSampleUUIDs: [],
                anchor: anchor
            )

            let firstResult = state.applyHealthCaffeine(page, now: now)
            #expect(firstResult.skippedOwn == 1, ctx.comment("own sample with local dose not skipped"))
            #expect(firstResult.upserted == 1, ctx.comment("third-party sample not upserted"))
            #expect(firstResult.rejected >= 1, ctx.comment("invalid sample not rejected"))

            let dosesAfterFirst = state.doses
            _ = state.applyHealthCaffeine(page, now: now)
            #expect(state.doses == dosesAfterFirst, ctx.comment("re-applying identical Health caffeine page created duplicates"))

            // Deletion by UUID removes only that UUID
            let delPage = HealthCaffeineChanges(added: [], deletedSampleUUIDs: [spoofedUUID], anchor: anchor)
            let delResult = state.applyHealthCaffeine(delPage, now: now)
            #expect(delResult.removed == 1 && !state.doses.contains(where: { $0.id == thirdSample.recordID }),
                    ctx.comment("UUID deletion failed"))
            #expect(state.doses.contains(where: { $0.id == localDose.id }), ctx.comment("UUID deletion removed local dose"))

            // Removing local dose switches own sample to .ownWithoutLocalDose (read-only Health copy)
            state.removeDose(id: localDose.id)
            #expect(HealthOrigin.ownership(of: ownProv, ledger: state.healthLedger, doses: state.doses) == .ownWithoutLocalDose,
                    ctx.comment("own sample without local dose misclassified"))
        }
    }

    /// HBP-018b (7eff4d82 #34, bef45074 #92): HealthSleepIdentity normalization and HealthSleepReadFilter window/value guards.
    @Test func healthSleepIdentityAndReadFilterInvariants() throws {
        try PropertyCheck.run("HBP-018b", seed: 0x48425017, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            let start = now - Double(rng.nextInt(in: 5...20)) * hourMs
            let end = start + Double(rng.nextInt(in: 1...9)) * hourMs

            let sampleUUID = "dddddddd-0000-4000-8000-\(String(format: "%012x", ctx.iteration + 1))"
            let sampleSession = SleepSession(id: RecordID.healthSleepID(sampleUUID: sampleUUID), start: start, end: end)
            let manualSession = SleepSession(id: "manual:sleep:1:abc", start: start, end: end)
            let demoSession = SleepSession(id: "demo:sleep:1", start: start, end: end)
            let matchingLegacy = SleepSession(id: "sleep:\(Int64(start)):\(Int64(end))", start: start, end: end)
            let mismatchedLegacy = SleepSession(id: "sleep:\(Int64(start) - 1000):\(Int64(end))", start: start, end: end)

            #expect(HealthSleepIdentity.normalize(sampleSession) == sampleSession, ctx.comment("sample UUID session mutated"))
            #expect(HealthSleepIdentity.normalize(manualSession) == manualSession, ctx.comment("manual session mutated"))
            #expect(HealthSleepIdentity.normalize(demoSession) == demoSession, ctx.comment("demo session mutated"))
            #expect(HealthSleepIdentity.normalize(mismatchedLegacy) == mismatchedLegacy, ctx.comment("mismatched legacy sleep rewritten"))
            #expect(HealthSleepIdentity.normalize(matchingLegacy).id == HealthSleepIdentity.id(start: start, end: end),
                    ctx.comment("boundary-equivalent legacy sleep not normalized"))

            let list = [matchingLegacy, sampleSession, manualSession, matchingLegacy]
            let normList = HealthSleepIdentity.normalize(list)
            #expect(HealthSleepIdentity.normalize(normList) == normList, ctx.comment("normalize([SleepSession]) not idempotent"))
            #expect(normList.count == 3, ctx.comment("duplicate legacy sleep not deduplicated"))

            // HealthSleepReadFilter window & asleep value invariants
            let filter = HealthSleepReadFilter.anchored(now: now)
            let windowStart = HealthSleepImport.anchoredReadStart(now: now)
            let asleepVal = rng.pick(from: Array(HealthImport.asleepValues))
            let nonAsleepVal = rng.pick(from: [0, 2, 99, -1].filter { !HealthImport.asleepValues.contains($0) })

            #expect(!filter.matches(start: windowStart - 5 * hourMs, end: windowStart, value: asleepVal),
                    ctx.comment("sample ending exactly at windowStart must not match"))
            #expect(filter.matches(start: windowStart - 5 * hourMs, end: windowStart + minuteMs, value: asleepVal),
                    ctx.comment("sample overlapping windowStart must match"))
            #expect(!filter.matches(start: now - 4 * hourMs, end: now, value: nonAsleepVal),
                    ctx.comment("non-asleep value \(nonAsleepVal) matched"))
            #expect(!filter.matches(start: .nan, end: now, value: asleepVal),
                    ctx.comment("NaN start matched"))
        }
    }

    /// HBP-021 (ef7fb1ce, 55fbdc24 #92/#95, 8503d4e6 #53): CopyRules rejects forbidden phrasing regardless of case/context and allows explicit disclaimer.
    @Test func copyRulesRejectsForbiddenPhrasesAndAllowsExplicitDisclaimer() throws {
        let forbiddenPhrases = [
            "safe amount", "safe dose", "safe limit", "safe level", "safe intake",
            "can diagnose", "will diagnose", "may diagnose", "diagnoses sleep",
            "treats insomnia", "treat sleep disorder", "cures insomnia", "cure fatigue",
            "PVT", "pvts", "psychomotor vigilance",
        ]
        try PropertyCheck.run("HBP-021", seed: 0x48425018, iterations: 150) { rng, ctx in
            let phrase = rng.pick(from: forbiddenPhrases)
            let cased = rng.nextBool() ? phrase.uppercased() : phrase.capitalized
            let text = "Your modeled note: \(cased) today."
            #expect(!CopyRules.violations(in: text).isEmpty,
                    ctx.comment("CopyRules missed forbidden phrase '\(text)'"))

            let allowed = "Estimated alertness 74 out of 100. \(CopyRules.allowedSentences[0])"
            #expect(CopyRules.violations(in: allowed).isEmpty,
                    ctx.comment("CopyRules flagged explicit allowed disclaimer"))
        }
    }

    /// HBP-019 (43b4299d #63, a849abeb #38): Device Info.plist excludes NSAllowsLocalNetworking and matches Info-Simulator.plist parity.
    @Test func deviceInfoPlistExcludesLocalNetworkingAndMatchesSimulatorParity() throws {
        let deviceURL = Self.repoRoot.appendingPathComponent("Aurora/Info.plist")
        let simURL = Self.repoRoot.appendingPathComponent("Aurora/Info-Simulator.plist")

        let deviceData = try Data(contentsOf: deviceURL)
        let simData = try Data(contentsOf: simURL)

        let devicePlist = try #require(PropertyListSerialization.propertyList(from: deviceData, format: nil) as? [String: Any])
        var simPlist = try #require(PropertyListSerialization.propertyList(from: simData, format: nil) as? [String: Any])

        #expect(devicePlist["NSAppTransportSecurity"] == nil)
        let ats = try #require(simPlist["NSAppTransportSecurity"] as? [String: Any])
        #expect((ats["NSAllowsLocalNetworking"] as? Bool) == true)

        simPlist.removeValue(forKey: "NSAppTransportSecurity")
        #expect(NSDictionary(dictionary: devicePlist).isEqual(to: simPlist))
    }

    /// HBP-020 (196fe1be #38, d3a0b476 #63): PrivacyInfo.xcprivacy declares SystemBootTime and UserDefaults reasons, Data Not Collected, and no tracking.
    @Test func privacyManifestDeclaresRequiredReasonAPIsAndNoTracking() throws {
        let manifestURL = Self.repoRoot.appendingPathComponent("Aurora/PrivacyInfo.xcprivacy")
        let data = try Data(contentsOf: manifestURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

        #expect((plist["NSPrivacyTracking"] as? Bool) == false)
        #expect((plist["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)

        let apis = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var byCategory: [String: Set<String>] = [:]
        for entry in apis {
            if let cat = entry["NSPrivacyAccessedAPIType"] as? String,
               let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String] {
                byCategory[cat] = Set(reasons)
            }
        }
        #expect(byCategory["NSPrivacyAccessedAPICategoryUserDefaults"]?.contains("CA92.1") == true)
        #expect(byCategory["NSPrivacyAccessedAPICategorySystemBootTime"]?.isSuperset(of: ["35F9.1", "8FFB.1"]) == true)
    }

    /// HBP-022 (7a0e8c1d, 57fee840 #92, 1e584d95, 3b536eb7 #63): LegalCopy, SampleData provenance, and secret-key .gitignore guards.
    @Test func legalCopySampleDataAndIgnoreGuardRegressions() throws {
        let allLegalText = (LegalCopy.updateSummary + LegalCopy.terms.flatMap { [$0.title, $0.body] } + LegalCopy.privacy.flatMap { [$0.title, $0.body] })
            .joined(separator: "\n")
        #expect(!allLegalText.localizedCaseInsensitiveContains("Caffeine Informer"))

        let sample = SampleData.snapshot(now: PropertyGen.referenceNow, clock: LocalClock(timeZone: TimeZone(identifier: "UTC")!))
        #expect(!sample.doses.contains { ($0.source ?? "").localizedCaseInsensitiveContains("matcha") })

        let gitignore = try String(contentsOf: Self.repoRoot.appendingPathComponent(".gitignore"), encoding: .utf8)
        let lines = Set(gitignore.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        #expect(lines.contains("**/*.p8"))
        #expect(lines.contains("**/AuthKey_*.p8"))
        #expect(lines.contains("**/*.pem"))
        #expect(lines.contains("**/*.p12"))
    }
}
