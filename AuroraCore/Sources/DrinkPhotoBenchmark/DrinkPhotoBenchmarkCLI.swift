import AuroraCore
import Foundation

#if canImport(CoreGraphics) && canImport(CoreImage) && canImport(CoreText) && canImport(ImageIO) && canImport(Vision)
import CoreGraphics
import ImageIO
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

@main
struct DrinkPhotoBenchmark {
    struct Args {
        var cpuOnly = false
        var verify = false
        var enableFM = false
        var iterations = 9
        var warmup = 1
    }

    static func parseArgs() -> Args {
        var args = Args()
        let raw = Array(CommandLine.arguments.dropFirst())
        var i = 0
        while i < raw.count {
            switch raw[i] {
            case "--cpu-only": args.cpuOnly = true
            case "--verify": args.verify = true
            case "--fm": args.enableFM = true
            case "--iterations":
                if i + 1 < raw.count, let v = Int(raw[i + 1]), v > 0 { args.iterations = v; i += 1 }
            case "--warmup":
                if i + 1 < raw.count, let v = Int(raw[i + 1]), v >= 0 { args.warmup = v; i += 1 }
            default: break
            }
            i += 1
        }
        return args
    }

    static func ms(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }

    static func percentile(_ values: [Double], p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int(ceil(p * Double(sorted.count))) - 1
        return sorted[max(0, min(sorted.count - 1, rank))]
    }

    static func fmt(_ v: Double) -> String { String(format: "%.2f", v) }

    static func main() async {
        let args = parseArgs()
        guard let db = CaffeineDatabase.bundled else {
            fputs("Failed to load bundled CaffeineDatabase\n", stderr)
            Foundation.exit(1)
        }
        let fixtures = SyntheticFixtures.generateAll()

        if args.cpuOnly {
            await runCPUOnlyBenchmark(fixtures: fixtures, db: db, args: args)
            return
        }

        if args.verify {
            let ok = await runVerification(fixtures: fixtures, db: db, enableFM: args.enableFM)
            if !ok { Foundation.exit(2) }
        }

        await runFullVisionBenchmark(fixtures: fixtures, db: db, args: args)
    }

    // MARK: - Limited CPU-Only Benchmark (Sandbox-Safe)

    static func runCPUOnlyBenchmark(fixtures: [GeneratedFixture], db: CaffeineDatabase, args: Args) async {
        print("MODE: cpu-only (ImageIO/CoreGraphics normalization, SHA-256 dedup, DrinkPhotoMatcher indexing & scoring)")
        print("NOTE: Vision (VNRecognizeTextRequest/VNDetectBarcodesRequest/VNClassifyImageRequest) and FoundationModels skipped in --cpu-only mode.\n")

        let cache = DrinkPhotoDedupCache(capacity: 16)
        let sampleObservations: [FixtureCase: DrinkPhotoObservation] = [
            .coke: DrinkPhotoObservation(barcodes: [SyntheticFixtures.cokeGTIN]),
            .cokeOCR: DrinkPhotoObservation(recognizedText: ["Coca-Cola", "ORIGINAL TASTE", "12 FL OZ (355 mL)"]),
            .zeroSugar: DrinkPhotoObservation(recognizedText: ["Coca-Cola", "ZERO SUGAR", "7.5 FL OZ (225 mL)"]),
            .blurred: DrinkPhotoObservation(recognizedText: ["Red Bull", "ENERGY DRINK", "8.4 FL OZ (250 mL)"]),
            .glare: DrinkPhotoObservation(recognizedText: ["CELSIUS", "SPARKLING", "12 FL OZ (355 mL)"]),
            .rotation: DrinkPhotoObservation(recognizedText: ["CELSIUS", "ENERGY DRINK", "12 FL OZ (355 mL)"]),
            .noMatch: DrinkPhotoObservation(recognizedText: ["SOLARIS BOTANICAL", "SPARKLING TONIC", "12 FL OZ (355 mL)"]),
            .nonDrink: DrinkPhotoObservation(recognizedText: ["QUARTERLY BUDGET REPORT"], labels: ["document": 0.9]),
            .duplicate: DrinkPhotoObservation(barcodes: [SyntheticFixtures.cokeGTIN]),
        ]

        // Pre-seed duplicate fixture's digest so duplicate measures a warm cache hit.
        if let cokeFix = fixtures.first(where: { $0.fixture == .coke }),
           let cokeDigest = DrinkPhotoVisionBackend.preDigest(.imageData(cokeFix.jpegData)),
           let cokeObs = sampleObservations[.coke] {
            await cache.store(cokeObs, for: cokeDigest)
        }

        print("| Fixture | Base Norm 2048 p50/p95 (ms) | Opt Norm 1280 p50/p95 (ms) | Opt Dedup+Match p50/p95 (ms) | CPU Total Base p50 (ms) | CPU Total Opt p50 (ms) | Speedup |")
        print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")

        for item in fixtures {
            let obs = sampleObservations[item.fixture] ?? DrinkPhotoObservation()
            var baseNorm: [Double] = []
            var baseMatch: [Double] = []
            var optNorm: [Double] = []
            var optMatch: [Double] = []

            for iter in 0..<(args.warmup + args.iterations) {
                // Baseline: 2048px normalization + linear DB scan / fresh IDF build simulation.
                let t0 = ContinuousClock.now
                _ = try? DrinkPhotoVisionBackend.normalize(.imageData(item.jpegData), maxSide: 2048)
                let t1 = ContinuousClock.now
                _ = DrinkPhotoMatcher.match(obs, in: db)
                let t2 = ContinuousClock.now

                // Optimized: dedup check or 1280px normalization + cached-index match.
                let o0 = ContinuousClock.now
                var normMs = 0.0
                if item.fixture == .duplicate,
                   let digest = DrinkPhotoVisionBackend.preDigest(.imageData(item.jpegData)),
                   let hit = await cache.lookup(digest, ttlSeconds: 300) {
                    let o1 = ContinuousClock.now
                    _ = DrinkPhotoMatcher.match(hit, in: db)
                    let o2 = ContinuousClock.now
                    if iter >= args.warmup {
                        optNorm.append(0)
                        optMatch.append(ms(o0.duration(to: o1)) + ms(o1.duration(to: o2)))
                    }
                } else {
                    let digestStart = ContinuousClock.now
                    _ = DrinkPhotoVisionBackend.preDigest(.imageData(item.jpegData))
                    let normStart = ContinuousClock.now
                    _ = try? DrinkPhotoVisionBackend.normalize(.imageData(item.jpegData), maxSide: 1280)
                    let normEnd = ContinuousClock.now
                    normMs = ms(normStart.duration(to: normEnd))
                    _ = DrinkPhotoMatcher.match(obs, in: db)
                    let matchEnd = ContinuousClock.now
                    if iter >= args.warmup {
                        optNorm.append(normMs)
                        optMatch.append(ms(digestStart.duration(to: normStart)) + ms(normEnd.duration(to: matchEnd)))
                    }
                }

                if iter >= args.warmup {
                    baseNorm.append(ms(t0.duration(to: t1)))
                    baseMatch.append(ms(t1.duration(to: t2)))
                }
            }

            let bNorm50 = percentile(baseNorm, p: 0.50), bNorm95 = percentile(baseNorm, p: 0.95)
            let oNorm50 = percentile(optNorm, p: 0.50), oNorm95 = percentile(optNorm, p: 0.95)
            let oMatch50 = percentile(optMatch, p: 0.50), oMatch95 = percentile(optMatch, p: 0.95)
            let bTotal50 = bNorm50 + percentile(baseMatch, p: 0.50)
            let oTotal50 = oNorm50 + oMatch50
            let speedup = oTotal50 > 0 ? bTotal50 / oTotal50 : 0
            print("| \(item.fixture.rawValue) | \(fmt(bNorm50)) / \(fmt(bNorm95)) | \(fmt(oNorm50)) / \(fmt(oNorm95)) | \(fmt(oMatch50)) / \(fmt(oMatch95)) | \(fmt(bTotal50)) | \(fmt(oTotal50)) | \(String(format: "%.2fx", speedup)) |")
        }
    }

    // MARK: - Full Vision (+ Optional FM) Verification & Benchmark

    static func makeModelClosure(enableFM: Bool) -> (@Sendable (CGImage, Int) async -> (drink: String, brand: String)?) {
        guard enableFM else {
            return { _, _ in nil }
        }
        return { cgImage, _ in
            #if canImport(FoundationModels) && compiler(>=6.4)
            if #available(macOS 27.0, *) {
                guard case .available = SystemLanguageModel.default.availability else { return nil }
                do {
                    let session = LanguageModelSession {
                        "Identify the drink type (e.g. cola, coffee, energy drink, matcha latte) and brand printed on the drink in 2-5 words. Format: drink | brand"
                    }
                    let response = try await session.respond(options: GenerationOptions(temperature: 0, maximumResponseTokens: 30)) {
                        "What drink and brand is in this photo?"
                        Attachment(cgImage)
                    }
                    let parts = response.content.split(separator: "|", maxSplits: 1).map {
                        String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    let drink = parts.first ?? ""
                    let brand = parts.count > 1 ? parts[1] : ""
                    return drink.isEmpty && brand.isEmpty ? nil : (drink, brand)
                } catch {
                    return nil
                }
            }
            #endif
            return nil
        }
    }

    static func runVerification(fixtures: [GeneratedFixture], db: CaffeineDatabase, enableFM: Bool) async -> Bool {
        print("VERIFY: running all \(fixtures.count) synthetic fixtures (fm=\(enableFM))")
        let cache = DrinkPhotoDedupCache(capacity: 16)
        let backends = DrinkPhotoVisionBackend.makeBackends(modelWords: makeModelClosure(enableFM: enableFM))
        var passed = true

        for item in fixtures {
            let outcome = await DrinkPhotoPipeline.analyze(
                .imageData(item.jpegData),
                db: db,
                policy: .default,
                cache: cache,
                backends: backends
            )
            let card = DrinkPhotoConfirmation(result: outcome.match, observation: outcome.observation, timestamp: 1_800_000_000_000)
            let ok: Bool
            switch item.fixture {
            case .coke:
                if case .candidates(let list, let confident) = outcome.match {
                    ok = confident && list.first?.entry.id == "fdc:2519531" && outcome.timings.earlyExit == .exactBarcode
                } else { ok = false }
            case .cokeOCR:
                if case .candidates(let list, let confident) = outcome.match {
                    ok = !confident && list.first?.entry.name.localizedCaseInsensitiveContains("Coca-Cola") == true
                        && !(list.first?.entry.name.localizedCaseInsensitiveContains("Zero") ?? false)
                        && card.entry == nil
                } else { ok = false }
            case .zeroSugar:
                if case .candidates(let list, _) = outcome.match {
                    ok = list.first?.entry.id == "fdc:2705323"
                } else { ok = false }
            case .blurred:
                // Blurred fixture should NOT exit on Fast OCR; must exercise fallback path cleanly.
                ok = outcome.timings.earlyExit != .highConfidenceOCR && outcome.timings.earlyExit != .exactBarcode
            case .glare, .rotation:
                if case .candidates(let list, _) = outcome.match {
                    ok = list.first?.entry.id == "mfr:celsius"
                } else { ok = false }
            case .noMatch, .nonDrink:
                if case .noMatch = outcome.match {
                    ok = card.isNotInDatabase && card.draft(db: db, now: 1_800_000_000_000) == nil
                } else { ok = false }
            case .duplicate:
                ok = outcome.timings.dedupHit && outcome.timings.earlyExit == .dedupCache
            }
            if !ok { passed = false }
            print("  [\(ok ? "PASS" : "FAIL")] \(item.fixture.rawValue) earlyExit=\(outcome.timings.earlyExit.rawValue) dedup=\(outcome.timings.dedupHit) match=\(summarize(outcome.match))")
        }
        return passed
    }

    static func summarize(_ match: DrinkPhotoMatcher.Result) -> String {
        switch match {
        case .candidates(let list, let confident):
            let top = list.first.map { "\($0.entry.id)(\(String(format: "%.2f", $0.score)))" } ?? "none"
            return "candidates(\(list.count), confident=\(confident), top=\(top))"
        case .noMatch:
            return "noMatch"
        }
    }

    static func runFullVisionBenchmark(fixtures: [GeneratedFixture], db: CaffeineDatabase, args: Args) async {
        print("\nBENCHMARK: iterations=\(args.iterations) warmup=\(args.warmup) fm=\(args.enableFM)")
        let fmClosure = makeModelClosure(enableFM: args.enableFM)
        let backends = DrinkPhotoVisionBackend.makeBackends(modelWords: fmClosure)
        let cache = DrinkPhotoDedupCache(capacity: 16)

        print("| Fixture | Path | Norm Base/Opt p50 (p95) | Barcode Base/Opt p50 (p95) | OCR Base/Opt p50 (p95) | Classify Base/Opt p50 (p95) | FM Base/Opt p50 (p95) | Match Base/Opt p50 (p95) | Total Base p50/p95 | Total Opt p50/p95 | Speedup |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | ---: |")

        for item in fixtures {
            var bNorm: [Double] = [], bBar: [Double] = [], bOCR: [Double] = [], bCls: [Double] = [], bFM: [Double] = [], bMat: [Double] = [], bTot: [Double] = []
            var oNorm: [Double] = [], oBar: [Double] = [], oOCR: [Double] = [], oCls: [Double] = [], oFM: [Double] = [], oMat: [Double] = [], oTot: [Double] = []
            var lastExit: DrinkPhotoEarlyExitReason = .none

            if item.fixture == .duplicate {
                await cache.clear()
                _ = await DrinkPhotoPipeline.analyze(
                    .imageData(item.jpegData),
                    db: db,
                    policy: .default,
                    cache: cache,
                    backends: backends
                )
            }

            for iter in 0..<(args.warmup + args.iterations) {
                // Baseline staged measurement (2048px, accurate OCR, barcode, classify, optional FM)
                let baseOutcome = await DrinkPhotoPipeline.analyzeBaseline(
                    .imageData(item.jpegData),
                    db: db,
                    maxSide: 2048,
                    runFoundationModel: args.enableFM,
                    backends: backends
                )

                // Optimized staged pipeline (reset cache before non-duplicate fixtures; keep warm for duplicate)
                if item.fixture != .duplicate {
                    await cache.clear()
                }
                let optOutcome = await DrinkPhotoPipeline.analyze(
                    .imageData(item.jpegData),
                    db: db,
                    policy: .default,
                    cache: cache,
                    backends: backends
                )
                lastExit = optOutcome.timings.earlyExit

                if iter >= args.warmup {
                    let bt = baseOutcome.timings
                    bNorm.append(bt.normalizationMs)
                    bBar.append(bt.barcodeMs)
                    bOCR.append(bt.ocrMs)
                    bCls.append(bt.classificationMs)
                    bFM.append(bt.foundationModelMs)
                    bMat.append(bt.matchingMs)
                    bTot.append(bt.totalMs)

                    let ot = optOutcome.timings
                    oNorm.append(ot.normalizationMs)
                    oBar.append(ot.barcodeMs)
                    oOCR.append(ot.ocrMs)
                    oCls.append(ot.classificationMs)
                    oFM.append(ot.foundationModelMs)
                    oMat.append(ot.matchingMs)
                    oTot.append(ot.totalMs)
                }
            }

            let bTot50 = percentile(bTot, p: 0.50), bTot95 = percentile(bTot, p: 0.95)
            let oTot50 = percentile(oTot, p: 0.50), oTot95 = percentile(oTot, p: 0.95)
            let speedup = oTot50 > 0 ? bTot50 / oTot50 : 0
            func pair(_ b: [Double], _ o: [Double]) -> String {
                "\(fmt(percentile(b, p: 0.50))) (\(fmt(percentile(b, p: 0.95)))) / \(fmt(percentile(o, p: 0.50))) (\(fmt(percentile(o, p: 0.95))))"
            }
            print("| \(item.fixture.rawValue) | \(lastExit.rawValue) | \(pair(bNorm, oNorm)) | \(pair(bBar, oBar)) | \(pair(bOCR, oOCR)) | \(pair(bCls, oCls)) | \(pair(bFM, oFM)) | \(pair(bMat, oMat)) | \(fmt(bTot50)) / \(fmt(bTot95)) | \(fmt(oTot50)) / \(fmt(oTot95)) | \(String(format: "%.2fx", speedup)) |")
        }
    }
}
#else
@main
struct DrinkPhotoBenchmark {
    static func main() {
        print("DrinkPhotoBenchmark requires Apple CoreGraphics, CoreImage, CoreText, ImageIO, and Vision.")
    }
}
#endif
