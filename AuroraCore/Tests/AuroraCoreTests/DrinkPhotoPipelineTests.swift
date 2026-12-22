import Foundation
import Testing
@testable import AuroraCore
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

@Suite struct DrinkPhotoPipelineTests {
    let now: Millis = 1_800_000_000_000
    var db: CaffeineDatabase { CaffeineDatabase.bundled! }

    // MARK: - Variant, Barcode & Volume Matching Regressions

    @Test func cokeExactBarcodeMatches12OzCanAndRemainsEditableWithNoAutosave() throws {
        #expect(!DrinkPhotoConfirmation.autosaveEnabled)
        let obs = DrinkPhotoObservation(barcodes: ["0049000008739"])
        let result = DrinkPhotoMatcher.match(obs, in: db)
        guard case .candidates(let list, let confident) = result else {
            Issue.record("Expected barcode match for Coke 12oz"); return
        }
        #expect(confident && list.count == 1 && list[0].reason == .barcode)
        #expect(list[0].entry.id == "fdc:2519531")
        var card = DrinkPhotoConfirmation(result: result, observation: obs, timestamp: now - 60_000)
        #expect(card.entry?.id == "fdc:2519531")
        #expect(card.amount(db: db)?.mg == 32)
        // Always editable before explicit Save.
        card.type(mg: "34")
        #expect(card.amount(db: db)?.mg == 34 && card.amount(db: db)?.edited == true)
    }

    @Test func cokeOcrOnlyPrefers12OzOver16OzAndStaysAmbiguousWhenSkusTie() throws {
        let obs = DrinkPhotoObservation(recognizedText: ["Coca-Cola", "ORIGINAL TASTE", "12 FL OZ (355 mL)"])
        let result = DrinkPhotoMatcher.match(obs, in: db)
        guard case .candidates(let list, let confident) = result else {
            Issue.record("Expected candidates for Coke OCR"); return
        }
        #expect(!confident)
        let top = try #require(list.first)
        #expect(top.entry.name.localizedCaseInsensitiveContains("Coca-Cola"))
        #expect(!top.entry.name.localizedCaseInsensitiveContains("Zero"))
        #expect(!top.entry.name.localizedCaseInsensitiveContains("Diet"))
        #expect(DrinkPhotoConfirmation.publishedServing(matching: obs.labelVolumes[0], in: top.entry) != nil)
        // Ambiguous ties must never preselect or allow Save before user choice.
        let card = DrinkPhotoConfirmation(result: result, observation: obs, timestamp: now - 60_000)
        #expect(card.entry == nil && card.draft(db: db, now: now) == nil)
    }

    @Test func zeroSugarVariantSeparatesFromRegularCokeAndNeverInvents12OzMg() throws {
        // 7.5 fl oz (225 mL) matches the bundled Zero Sugar 7.5 oz SKU directly.
        let obs75 = DrinkPhotoObservation(recognizedText: ["Coca-Cola", "ZERO SUGAR", "7.5 FL OZ (225 mL)"])
        guard case .candidates(let list75, _) = DrinkPhotoMatcher.match(obs75, in: db) else {
            Issue.record("Expected candidates for Zero Sugar 7.5 oz"); return
        }
        let first75 = try #require(list75.first)
        #expect(first75.entry.id == "fdc:2705323")
        #expect(first75.entry.name.localizedCaseInsensitiveContains("Zero Sugar"))

        // 12 fl oz (355 mL) has no bundled Zero Sugar 12 oz SKU: Zero Sugar must still
        // outrank regular Coke, remain unconfident, and refuse unverified scaling on selection.
        let obs12 = DrinkPhotoObservation(recognizedText: ["Coca-Cola", "ZERO SUGAR", "12 FL OZ (355 mL)"])
        guard case .candidates(let list12, let confident12) = DrinkPhotoMatcher.match(obs12, in: db) else {
            Issue.record("Expected candidates for Zero Sugar 12 oz"); return
        }
        #expect(!confident12)
        let first12 = try #require(list12.first)
        #expect(first12.entry.name.localizedCaseInsensitiveContains("Zero"))
        var card12 = DrinkPhotoConfirmation(result: .candidates(list12, confident: confident12), observation: obs12, timestamp: now - 60_000)
        #expect(card12.entry == nil)
        card12.select(first12.entry)
        // Selecting a 7.5/8.5 oz Branded SKU with a 12 oz label falls back to manual entry with no invented mg.
        #expect(card12.isNotInDatabase && card12.amount(db: db) == nil && card12.draft(db: db, now: now) == nil)
    }

    @Test func shorthandCokeAndVariantQueriesSeparateCleanly() throws {
        guard case .candidates(let cokeList, _) = DrinkPhotoMatcher.match(.init(recognizedText: ["Coke", "12 FL OZ"]), in: db) else {
            Issue.record("Expected Coke matches"); return
        }
        #expect(cokeList.first?.entry.name.localizedCaseInsensitiveContains("Coca-Cola") == true)

        guard case .candidates(let cokeZeroList, _) = DrinkPhotoMatcher.match(.init(recognizedText: ["Coke Zero"]), in: db) else {
            Issue.record("Expected Coke Zero matches"); return
        }
        #expect(cokeZeroList.first?.entry.name.localizedCaseInsensitiveContains("Zero") == true)

        guard case .candidates(let dietList, _) = DrinkPhotoMatcher.match(.init(recognizedText: ["Diet Coke", "12 FL OZ"]), in: db) else {
            Issue.record("Expected Diet Coke matches"); return
        }
        #expect(dietList.first?.entry.name.localizedCaseInsensitiveContains("Diet Coke") == true)

        guard case .candidates(let rbSfList, _) = DrinkPhotoMatcher.match(.init(recognizedText: ["Red Bull", "SUGAR FREE"]), in: db) else {
            Issue.record("Expected Red Bull Sugar Free matches"); return
        }
        #expect(rbSfList.first?.entry.name.localizedCaseInsensitiveContains("sugar-free") == true)
    }

    @Test func noMatchAndNonDrinkDoNotGuessAmounts() {
        let unknown = DrinkPhotoMatcher.match(.init(recognizedText: ["SOLARIS BOTANICAL", "12 FL OZ"]), in: db)
        guard case .noMatch = unknown else { Issue.record("Expected noMatch for unknown brand"); return }

        let nonDrink = DrinkPhotoMatcher.match(.init(recognizedText: ["QUARTERLY BUDGET REPORT"], labels: ["document": 0.9]), in: db)
        guard case .noMatch = nonDrink else { Issue.record("Expected noMatch for non-drink"); return }
    }

    // MARK: - Staged Pipeline Orchestration, Early Exits, Timeout, Cancellation & Dedup

    private final class StageCounter: @unchecked Sendable {
        private let lock = NSLock()
        var normalizeCalls = 0
        var barcodeCalls = 0
        var fastOCRCalls = 0
        var accurateOCRCalls = 0
        var classifyCalls = 0
        var fmCalls = 0
        var fmCancelledCalls = 0

        func record(_ keyPath: ReferenceWritableKeyPath<StageCounter, Int>) {
            lock.lock()
            self[keyPath: keyPath] += 1
            lock.unlock()
        }
    }

    private func mockBackends(
        counter: StageCounter,
        barcodes: [String] = [],
        fastLines: [DrinkPhotoTextLine] = [],
        accurateLines: [DrinkPhotoTextLine] = [],
        classification: DrinkPhotoClassificationResult = .init(labels: [:], hasDrinkOrContainerCue: true, topNonDrinkConfidence: 0),
        fmDelaySeconds: Double = 0,
        fmResult: (String, String)? = nil,
        stageDelaySeconds: Double = 0
    ) -> DrinkPhotoBackends<String, String> {
        DrinkPhotoBackends(
            preDigest: { "digest:\($0)" },
            normalize: { raw, _ in
                if stageDelaySeconds > 0 { try await Task.sleep(for: .seconds(stageDelaySeconds)) }
                counter.record(\.normalizeCalls)
                return raw
            },
            postDigest: { "digest:\($0)" },
            detectBarcodes: { _ in
                if stageDelaySeconds > 0 { try await Task.sleep(for: .seconds(stageDelaySeconds)) }
                counter.record(\.barcodeCalls)
                return barcodes
            },
            recognizeTextFast: { _ in
                if stageDelaySeconds > 0 { try await Task.sleep(for: .seconds(stageDelaySeconds)) }
                counter.record(\.fastOCRCalls)
                return fastLines
            },
            recognizeTextAccurate: { _ in
                if stageDelaySeconds > 0 { try await Task.sleep(for: .seconds(stageDelaySeconds)) }
                counter.record(\.accurateOCRCalls)
                return accurateLines
            },
            classifyImage: { _ in
                if stageDelaySeconds > 0 { try await Task.sleep(for: .seconds(stageDelaySeconds)) }
                counter.record(\.classifyCalls)
                return classification
            },
            modelWords: { _, _ in
                counter.record(\.fmCalls)
                if fmDelaySeconds > 0 {
                    try? await Task.sleep(for: .seconds(fmDelaySeconds))
                }
                if Task.isCancelled {
                    counter.record(\.fmCancelledCalls)
                    return nil
                }
                return fmResult
            }
        )
    }

    @Test func exactBarcodeEarlyExitSkipsOcrClassificationAndFoundationModel() async {
        let counter = StageCounter()
        let backends = mockBackends(
            counter: counter,
            barcodes: ["0049000008739"],
            fastLines: [DrinkPhotoTextLine(text: "Coca-Cola", confidence: 0.9)],
            fmResult: ("cola", "Coca-Cola")
        )
        let outcome = await DrinkPhotoPipeline.analyze("coke-can", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .exactBarcode)
        #expect(counter.normalizeCalls == 1 && counter.barcodeCalls == 1)
        #expect(counter.fastOCRCalls == 0 && counter.accurateOCRCalls == 0 && counter.classifyCalls == 0 && counter.fmCalls == 0)
        if case .candidates(let list, let confident) = outcome.match {
            #expect(confident && list.first?.entry.id == "fdc:2519531")
        } else {
            Issue.record("Expected barcode candidate")
        }
    }

    @Test func unknownBarcodeContinuesToFastOcrEarlyExit() async {
        let counter = StageCounter()
        let backends = mockBackends(
            counter: counter,
            barcodes: ["9999999999999"],
            fastLines: [
                DrinkPhotoTextLine(text: "CELSIUS", confidence: 0.92),
                DrinkPhotoTextLine(text: "12 FL OZ (355 mL)", confidence: 0.89),
            ]
        )
        let outcome = await DrinkPhotoPipeline.analyze("celsius-unknown-upc", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .highConfidenceOCR)
        #expect(counter.barcodeCalls == 1 && counter.fastOCRCalls == 1)
        #expect(counter.accurateOCRCalls == 0 && counter.classifyCalls == 0 && counter.fmCalls == 0)
        if case .candidates(let list, _) = outcome.match {
            #expect(list.first?.entry.id == "mfr:celsius")
        } else {
            Issue.record("Expected Celsius candidate")
        }
    }

    @Test func unrecordedBrandOcrEarlyExitsWithoutFallback() async {
        let counter = StageCounter()
        let backends = mockBackends(
            counter: counter,
            fastLines: [DrinkPhotoTextLine(text: "DR PEPPER", confidence: 0.90)]
        )
        let outcome = await DrinkPhotoPipeline.analyze("dr-pepper", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .unrecordedBrandOCR)
        #expect(outcome.match == .noMatch(DrinkPhotoMatcher.unrecordedBrandMessage))
        #expect(counter.accurateOCRCalls == 0 && counter.classifyCalls == 0 && counter.fmCalls == 0)
    }

    @Test func lowConfidenceGlareOrRotatedFastOcrEscalatesToAccurateOcr() async {
        let counter = StageCounter()
        // Low-confidence Fast OCR might hide "ZERO SUGAR" or misread brand -> must escalate.
        let backends = mockBackends(
            counter: counter,
            fastLines: [DrinkPhotoTextLine(text: "CELSIUS", confidence: 0.28)],
            accurateLines: [
                DrinkPhotoTextLine(text: "CELSIUS", confidence: 0.94),
                DrinkPhotoTextLine(text: "12 FL OZ (355 mL)", confidence: 0.91),
            ]
        )
        let outcome = await DrinkPhotoPipeline.analyze("glare-celsius", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .highConfidenceOCR)
        #expect(counter.fastOCRCalls == 1 && counter.accurateOCRCalls == 1)
        #expect(counter.classifyCalls == 0 && counter.fmCalls == 0)
        if case .candidates(let list, _) = outcome.match {
            #expect(list.first?.entry.id == "mfr:celsius")
        } else {
            Issue.record("Expected Celsius candidate after Accurate OCR escalation")
        }
    }

    @Test func blurredUnreadableDrinkWithContainerCueUsesBoundedFmFallback() async {
        let counter = StageCounter()
        let backends = mockBackends(
            counter: counter,
            fastLines: [],
            accurateLines: [],
            classification: .init(labels: ["coffee": 0.5, "cup": 0.8], hasDrinkOrContainerCue: true, topNonDrinkConfidence: 0.1),
            fmResult: ("matcha latte", "")
        )
        let outcome = await DrinkPhotoPipeline.analyze("matcha-mug", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .none)
        #expect(counter.fmCalls == 1)
        #expect(outcome.match == .noMatch(DrinkPhotoMatcher.unrecordedBrandMessage))
    }

    @Test func nonDrinkClassificationSkipsFoundationModel() async {
        let counter = StageCounter()
        let backends = mockBackends(
            counter: counter,
            fastLines: [DrinkPhotoTextLine(text: "QUARTERLY BUDGET REPORT", confidence: 0.92)],
            accurateLines: [DrinkPhotoTextLine(text: "QUARTERLY BUDGET REPORT", confidence: 0.95)],
            classification: .init(labels: ["document": 0.82], hasDrinkOrContainerCue: false, topNonDrinkConfidence: 0.82),
            fmResult: ("coffee", "")
        )
        let outcome = await DrinkPhotoPipeline.analyze("budget-sheet", db: db, backends: backends)
        #expect(outcome.timings.earlyExit == .nonDrinkClassification)
        #expect(counter.classifyCalls == 1 && counter.fmCalls == 0)
        guard case .noMatch = outcome.match else {
            Issue.record("Expected noMatch for non-drink"); return
        }
    }

    @Test func slowFoundationModelHitsTimeoutAndIsNotCached() async {
        let counter = StageCounter()
        let cache = DrinkPhotoDedupCache(capacity: 4)
        let policy = DrinkPhotoPipelinePolicy(foundationModelTimeoutSeconds: 0.05)
        let backends = mockBackends(
            counter: counter,
            fastLines: [],
            accurateLines: [],
            classification: .init(labels: ["coffee": 0.72], hasDrinkOrContainerCue: true, topNonDrinkConfidence: 0.1),
            fmDelaySeconds: 10,
            fmResult: ("espresso", "")
        )
        let outcome = await DrinkPhotoPipeline.analyze("slow-fm", db: db, policy: policy, cache: cache, backends: backends)
        #expect(outcome.timings.foundationModelTimedOut)
        // The timeout cancels the model call instead of waiting out its 10 s
        // delay. Checking the cancellation, not a wall-clock bound, keeps this
        // reliable when a parallel test run saturates the runner's cores.
        #expect(counter.fmCalls == 1 && counter.fmCancelledCalls == 1)
        #expect(outcome.timings.foundationModelMs < 10_000)
        #expect(await cache.count == 0)
        // Vision fallback ("coffee") still yields candidates without hanging.
        if case .candidates(let list, _) = outcome.match {
            #expect(!list.isEmpty)
        } else {
            Issue.record("Expected Vision coffee fallback after FM timeout")
        }
    }

    @Test func cancellationHaltsPipelineAndDoesNotPolluteCache() async {
        let counter = StageCounter()
        let cache = DrinkPhotoDedupCache(capacity: 4)
        let backends = mockBackends(counter: counter, stageDelaySeconds: 0.08)
        let db = self.db
        let task = Task {
            await DrinkPhotoPipeline.analyze("cancelled-img", db: db, cache: cache, backends: backends)
        }
        try? await Task.sleep(for: .milliseconds(25))
        task.cancel()
        let outcome = await task.value
        #expect(outcome.timings.cancelled && outcome.timings.earlyExit == .cancelled)
        #expect(await cache.count == 0)
    }

    @Test func dedupCacheHitsForDuplicatesEvictsLruAndNeverMixesVariants() async {
        let counter = StageCounter()
        let cache = DrinkPhotoDedupCache(capacity: 2)
        let cokeBackends = mockBackends(counter: counter, barcodes: ["0049000008739"])
        let first = await DrinkPhotoPipeline.analyze("coke", db: db, cache: cache, backends: cokeBackends)
        let second = await DrinkPhotoPipeline.analyze("coke", db: db, cache: cache, backends: cokeBackends)
        #expect(!first.timings.dedupHit && second.timings.dedupHit && second.timings.earlyExit == .dedupCache)
        #expect(counter.normalizeCalls == 1 && counter.barcodeCalls == 1)

        // Distinct Zero Sugar variant never collides with Coke cache entry.
        let zeroBackends = mockBackends(
            counter: counter,
            fastLines: [
                DrinkPhotoTextLine(text: "Coca-Cola", confidence: 0.95),
                DrinkPhotoTextLine(text: "ZERO SUGAR", confidence: 0.95),
                DrinkPhotoTextLine(text: "7.5 FL OZ (225 mL)", confidence: 0.95),
            ]
        )
        let zero = await DrinkPhotoPipeline.analyze("zero-sugar", db: db, cache: cache, backends: zeroBackends)
        #expect(!zero.timings.dedupHit)
        if case .candidates(let list, _) = zero.match {
            #expect(list.first?.entry.id == "fdc:2705323")
        } else {
            Issue.record("Expected Zero Sugar candidate")
        }

        // Adding a 3rd entry evicts the LRU entry ("coke", since "zero-sugar" was touched after it).
        _ = await DrinkPhotoPipeline.analyze("third", db: db, cache: cache, backends: cokeBackends)
        #expect(await cache.count == 2)
        let afterEvict = await DrinkPhotoPipeline.analyze("coke", db: db, cache: cache, backends: cokeBackends)
        #expect(!afterEvict.timings.dedupHit)

        await cache.clear()
        #expect(await cache.count == 0)
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    @Test func coreGraphicsAndImageIONormalizationAndDigestsWork() throws {
        let width = 2400, height = 3200
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: bitmapInfo))
        ctx.setFillColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try #require(ctx.makeImage())

        let normalized = try DrinkPhotoVisionBackend.normalize(.cgImage(cg, orientation: .right), maxSide: 1280)
        // .right swaps 2400x3200 -> 3200x2400, scaled to maxSide 1280 -> 1280x960.
        #expect(max(normalized.cgImage.width, normalized.cgImage.height) == 1280)
        #expect(normalized.cgImage.width > normalized.cgImage.height)

        let data1 = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data1, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let jpegNorm = try DrinkPhotoVisionBackend.normalize(.imageData(data1 as Data), maxSide: 1280)
        #expect(max(jpegNorm.cgImage.width, jpegNorm.cgImage.height) == 1280)

        let d1 = DrinkPhotoVisionBackend.preDigest(.imageData(data1 as Data))
        let d2 = DrinkPhotoVisionBackend.preDigest(.imageData(data1 as Data))
        let dOther = DrinkPhotoVisionBackend.preDigest(.imageData(Data([1, 2, 3, 4])))
        #expect(d1 != nil && d1 == d2 && d1 != dOther)
    }
    #endif
}
