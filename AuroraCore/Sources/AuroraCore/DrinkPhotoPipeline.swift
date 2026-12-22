import Foundation

/// Pipeline stages measured and orchestrated during on-device drink photo analysis.
public enum DrinkPhotoStage: String, CaseIterable, Codable, Equatable, Sendable {
    case dedup
    case normalization
    case barcode
    case fastOCR
    case accurateOCR
    case classification
    case foundationModel
    case matching
}

/// Reason the staged pipeline stopped early before running heavier stages.
public enum DrinkPhotoEarlyExitReason: String, Codable, Equatable, Sendable {
    case none
    case dedupCache
    case exactBarcode
    case unrecordedBrandOCR
    case highConfidenceOCR
    case nonDrinkClassification
    case cancelled
}

/// Per-stage latency and control-flow telemetry for one photo analysis pass.
public struct DrinkPhotoStageTimings: Codable, Equatable, Sendable {
    public var normalizationMs: Double = 0
    public var barcodeMs: Double = 0
    public var fastOCRMs: Double = 0
    public var accurateOCRMs: Double = 0
    public var classificationMs: Double = 0
    public var foundationModelMs: Double = 0
    public var matchingMs: Double = 0
    public var totalMs: Double = 0

    public var ocrMs: Double { fastOCRMs + accurateOCRMs }

    public var dedupHit: Bool = false
    public var earlyExit: DrinkPhotoEarlyExitReason = .none
    public var foundationModelTimedOut: Bool = false
    public var cancelled: Bool = false
    public var stagesRun: [DrinkPhotoStage] = []

    public init(
        normalizationMs: Double = 0,
        barcodeMs: Double = 0,
        fastOCRMs: Double = 0,
        accurateOCRMs: Double = 0,
        classificationMs: Double = 0,
        foundationModelMs: Double = 0,
        matchingMs: Double = 0,
        totalMs: Double = 0,
        dedupHit: Bool = false,
        earlyExit: DrinkPhotoEarlyExitReason = .none,
        foundationModelTimedOut: Bool = false,
        cancelled: Bool = false,
        stagesRun: [DrinkPhotoStage] = []
    ) {
        self.normalizationMs = normalizationMs
        self.barcodeMs = barcodeMs
        self.fastOCRMs = fastOCRMs
        self.accurateOCRMs = accurateOCRMs
        self.classificationMs = classificationMs
        self.foundationModelMs = foundationModelMs
        self.matchingMs = matchingMs
        self.totalMs = totalMs
        self.dedupHit = dedupHit
        self.earlyExit = earlyExit
        self.foundationModelTimedOut = foundationModelTimedOut
        self.cancelled = cancelled
        self.stagesRun = stagesRun
    }
}

/// Recognized OCR line paired with Vision's line-level confidence (`0...1`).
public struct DrinkPhotoTextLine: Equatable, Sendable {
    public let text: String
    public let confidence: Float

    public init(text: String, confidence: Float) {
        self.text = text
        self.confidence = confidence
    }
}

/// Output of Vision image classification used both for matcher labels and
/// to gate whether an on-device Foundation Model fallback is worth running.
public struct DrinkPhotoClassificationResult: Equatable, Sendable {
    public let labels: [String: Double]
    public let hasDrinkOrContainerCue: Bool
    public let topNonDrinkConfidence: Double

    public init(labels: [String: Double], hasDrinkOrContainerCue: Bool, topNonDrinkConfidence: Double) {
        self.labels = labels
        self.hasDrinkOrContainerCue = hasDrinkOrContainerCue
        self.topNonDrinkConfidence = topNonDrinkConfidence
    }

    public static let drinkOrContainerIdentifiers: Set<String> = Set(DrinkPhotoMatcher.labelWords.keys).union([
        "drink", "beverage", "cup", "mug", "bottle", "can", "glass", "tumbler",
        "coffee_cup", "teacup", "drinkware", "tableware", "liquid", "milk",
        "juice", "water", "alcohol", "beer", "wine", "cocktail", "smoothie",
        "milkshake", "soft_drink", "iced_coffee", "cafe", "pitcher", "thermos",
        "flask", "straw", "tin_can", "aluminum_can", "plastic_bottle",
        "water_bottle", "soda_can",
    ])
}

/// Tunable thresholds and time budgets for `DrinkPhotoPipeline`.
public struct DrinkPhotoPipelinePolicy: Equatable, Sendable {
    public var maxNormalizationSide: Int
    public var foundationModelMaxSide: Int
    public var enableFastOCRFirst: Bool
    public var fastOCRMinLineConfidence: Float
    public var ocrEarlyExitMinScore: Double
    public var nonDrinkConfidenceThreshold: Double
    public var foundationModelTimeoutSeconds: Double
    public var allowFoundationModelFallback: Bool
    public var dedupCacheCapacity: Int
    public var dedupCacheTTLSeconds: Double

    public init(
        maxNormalizationSide: Int = 1280,
        foundationModelMaxSide: Int = 768,
        enableFastOCRFirst: Bool = true,
        fastOCRMinLineConfidence: Float = 0.50,
        ocrEarlyExitMinScore: Double = 0.80,
        nonDrinkConfidenceThreshold: Double = 0.35,
        foundationModelTimeoutSeconds: Double = 1.5,
        allowFoundationModelFallback: Bool = true,
        dedupCacheCapacity: Int = 16,
        dedupCacheTTLSeconds: Double = 300
    ) {
        self.maxNormalizationSide = maxNormalizationSide
        self.foundationModelMaxSide = foundationModelMaxSide
        self.enableFastOCRFirst = enableFastOCRFirst
        self.fastOCRMinLineConfidence = fastOCRMinLineConfidence
        self.ocrEarlyExitMinScore = ocrEarlyExitMinScore
        self.nonDrinkConfidenceThreshold = nonDrinkConfidenceThreshold
        self.foundationModelTimeoutSeconds = foundationModelTimeoutSeconds
        self.allowFoundationModelFallback = allowFoundationModelFallback
        self.dedupCacheCapacity = dedupCacheCapacity
        self.dedupCacheTTLSeconds = dedupCacheTTLSeconds
    }

    public static let `default` = DrinkPhotoPipelinePolicy()
}

/// Combined observation, match result, and stage timings from one analysis run.
public struct DrinkPhotoAnalysisOutcome: Equatable, Sendable {
    public let observation: DrinkPhotoObservation
    public let match: DrinkPhotoMatcher.Result
    public let timings: DrinkPhotoStageTimings

    public init(observation: DrinkPhotoObservation, match: DrinkPhotoMatcher.Result, timings: DrinkPhotoStageTimings) {
        self.observation = observation
        self.match = match
        self.timings = timings
    }
}

/// Bounded in-memory LRU cache keyed by SHA-256 content digest.
/// Never writes to disk and never retains image pixels or raw image data.
public actor DrinkPhotoDedupCache {
    private struct Entry {
        let observation: DrinkPhotoObservation
        let storedAt: ContinuousClock.Instant
    }

    private let capacity: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let clock = ContinuousClock()

    public init(capacity: Int = 16) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public func lookup(_ digest: String, ttlSeconds: Double) -> DrinkPhotoObservation? {
        guard !digest.isEmpty, let entry = entries[digest] else { return nil }
        let elapsed = entry.storedAt.duration(to: clock.now)
        if ttlSeconds > 0, elapsed > .seconds(ttlSeconds) {
            entries.removeValue(forKey: digest)
            order.removeAll { $0 == digest }
            return nil
        }
        order.removeAll { $0 == digest }
        order.append(digest)
        return entry.observation
    }

    public func store(_ observation: DrinkPhotoObservation, for digest: String) {
        guard !digest.isEmpty else { return }
        if entries[digest] != nil {
            order.removeAll { $0 == digest }
        } else if order.count >= capacity, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        entries[digest] = Entry(observation: observation, storedAt: clock.now)
        order.append(digest)
    }

    public func clear() {
        entries.removeAll()
        order.removeAll()
    }
}

/// Pluggable stage backends so the pipeline runs identically on real Apple
/// Vision / FoundationModels on iOS/macOS and deterministic fakes in tests.
public struct DrinkPhotoBackends<RawImage: Sendable, NormalizedImage: Sendable>: Sendable {
    public let preDigest: @Sendable (RawImage) -> String?
    public let normalize: @Sendable (RawImage, Int) async throws -> NormalizedImage
    public let postDigest: @Sendable (NormalizedImage) -> String
    public let detectBarcodes: @Sendable (NormalizedImage) async throws -> [String]
    public let recognizeTextFast: @Sendable (NormalizedImage) async throws -> [DrinkPhotoTextLine]
    public let recognizeTextAccurate: @Sendable (NormalizedImage) async throws -> [DrinkPhotoTextLine]
    public let classifyImage: @Sendable (NormalizedImage) async throws -> DrinkPhotoClassificationResult
    public let modelWords: @Sendable (NormalizedImage, Int) async -> (drink: String, brand: String)?

    public init(
        preDigest: @escaping @Sendable (RawImage) -> String?,
        normalize: @escaping @Sendable (RawImage, Int) async throws -> NormalizedImage,
        postDigest: @escaping @Sendable (NormalizedImage) -> String,
        detectBarcodes: @escaping @Sendable (NormalizedImage) async throws -> [String],
        recognizeTextFast: @escaping @Sendable (NormalizedImage) async throws -> [DrinkPhotoTextLine],
        recognizeTextAccurate: @escaping @Sendable (NormalizedImage) async throws -> [DrinkPhotoTextLine],
        classifyImage: @escaping @Sendable (NormalizedImage) async throws -> DrinkPhotoClassificationResult,
        modelWords: @escaping @Sendable (NormalizedImage, Int) async -> (drink: String, brand: String)?
    ) {
        self.preDigest = preDigest
        self.normalize = normalize
        self.postDigest = postDigest
        self.detectBarcodes = detectBarcodes
        self.recognizeTextFast = recognizeTextFast
        self.recognizeTextAccurate = recognizeTextAccurate
        self.classifyImage = classifyImage
        self.modelWords = modelWords
    }
}

/// Staged on-device drink photo pipeline with exact-barcode and
/// high-confidence OCR early exits, bounded Foundation Model fallback,
/// cooperative cancellation, and in-memory content-digest deduplication.
public enum DrinkPhotoPipeline {
    private static func ms(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }

    private static func cancelledOutcome(start: ContinuousClock.Instant, timings: DrinkPhotoStageTimings, db: CaffeineDatabase) -> DrinkPhotoAnalysisOutcome {
        var t = timings
        t.cancelled = true
        t.earlyExit = .cancelled
        t.totalMs = ms(start.duration(to: ContinuousClock.now))
        let obs = DrinkPhotoObservation()
        return DrinkPhotoAnalysisOutcome(observation: obs, match: DrinkPhotoMatcher.match(obs, in: db), timings: t)
    }

    public static func analyze<RawImage: Sendable, NormalizedImage: Sendable>(
        _ input: RawImage,
        db: CaffeineDatabase,
        policy: DrinkPhotoPipelinePolicy = .default,
        cache: DrinkPhotoDedupCache? = nil,
        backends: DrinkPhotoBackends<RawImage, NormalizedImage>
    ) async -> DrinkPhotoAnalysisOutcome {
        let clock = ContinuousClock()
        let totalStart = clock.now
        var timings = DrinkPhotoStageTimings()

        if Task.isCancelled {
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        }

        // Stage 1: Pre-decode content digest dedup.
        var digest = backends.preDigest(input)
        if let cache, let d = digest, let cached = await cache.lookup(d, ttlSeconds: policy.dedupCacheTTLSeconds) {
            timings.stagesRun.append(.dedup)
            timings.dedupHit = true
            timings.earlyExit = .dedupCache
            let matchStart = clock.now
            let match = DrinkPhotoMatcher.match(cached, in: db)
            timings.matchingMs = ms(matchStart.duration(to: clock.now))
            timings.stagesRun.append(.matching)
            timings.totalMs = ms(totalStart.duration(to: clock.now))
            return DrinkPhotoAnalysisOutcome(observation: cached, match: match, timings: timings)
        }

        // Stage 2: Normalization (EXIF upright + bounded maxSide).
        let normStart = clock.now
        let normalized: NormalizedImage
        do {
            normalized = try await backends.normalize(input, policy.maxNormalizationSide)
        } catch is CancellationError {
            timings.normalizationMs = ms(normStart.duration(to: clock.now))
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        } catch {
            timings.normalizationMs = ms(normStart.duration(to: clock.now))
            timings.totalMs = ms(totalStart.duration(to: clock.now))
            let obs = DrinkPhotoObservation()
            return DrinkPhotoAnalysisOutcome(observation: obs, match: DrinkPhotoMatcher.match(obs, in: db), timings: timings)
        }
        timings.normalizationMs = ms(normStart.duration(to: clock.now))
        timings.stagesRun.append(.normalization)

        if Task.isCancelled {
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        }

        // Post-normalization dedup check if pre-digest was unavailable.
        if digest == nil {
            let computed = backends.postDigest(normalized)
            digest = computed
            if let cache, let cached = await cache.lookup(computed, ttlSeconds: policy.dedupCacheTTLSeconds) {
                timings.stagesRun.append(.dedup)
                timings.dedupHit = true
                timings.earlyExit = .dedupCache
                let matchStart = clock.now
                let match = DrinkPhotoMatcher.match(cached, in: db)
                timings.matchingMs = ms(matchStart.duration(to: clock.now))
                timings.stagesRun.append(.matching)
                timings.totalMs = ms(totalStart.duration(to: clock.now))
                return DrinkPhotoAnalysisOutcome(observation: cached, match: match, timings: timings)
            }
        }

        var observation = DrinkPhotoObservation()

        // Stage 3: Barcode detection -> exact GTIN early exit.
        let barcodeStart = clock.now
        do {
            observation.barcodes = try await backends.detectBarcodes(normalized)
        } catch is CancellationError {
            timings.barcodeMs = ms(barcodeStart.duration(to: clock.now))
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        } catch {
            observation.barcodes = []
        }
        timings.barcodeMs = ms(barcodeStart.duration(to: clock.now))
        timings.stagesRun.append(.barcode)

        if Task.isCancelled {
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        }

        if !observation.barcodes.isEmpty {
            let matchStart = clock.now
            let index = DrinkPhotoMatcher.index(for: db)
            if let hitCode = observation.barcodes.first(where: { index.entry(gtin: $0) != nil }),
               let entry = index.entry(gtin: hitCode) {
                let match = DrinkPhotoMatcher.Result.candidates(
                    [DrinkPhotoMatcher.Candidate(entry: entry, score: 1, reason: .barcode)],
                    confident: true
                )
                timings.matchingMs += ms(matchStart.duration(to: clock.now))
                timings.stagesRun.append(.matching)
                timings.earlyExit = .exactBarcode
                if let cache, let d = digest {
                    await cache.store(observation, for: d)
                }
                timings.totalMs = ms(totalStart.duration(to: clock.now))
                return DrinkPhotoAnalysisOutcome(observation: observation, match: match, timings: timings)
            }
            timings.matchingMs += ms(matchStart.duration(to: clock.now))
        }

        // Stage 4: Fast OCR -> early exit on unrecorded brand or confident specific match.
        var fastLines: [DrinkPhotoTextLine] = []
        if policy.enableFastOCRFirst {
            let fastStart = clock.now
            do {
                fastLines = try await backends.recognizeTextFast(normalized)
            } catch is CancellationError {
                timings.fastOCRMs = ms(fastStart.duration(to: clock.now))
                return cancelledOutcome(start: totalStart, timings: timings, db: db)
            } catch {
                fastLines = []
            }
            timings.fastOCRMs = ms(fastStart.duration(to: clock.now))
            timings.stagesRun.append(.fastOCR)

            if Task.isCancelled {
                return cancelledOutcome(start: totalStart, timings: timings, db: db)
            }

            if !fastLines.isEmpty {
                observation.recognizedText = fastLines.map(\.text)
                let matchStart = clock.now
                let result = DrinkPhotoMatcher.match(observation, in: db)
                timings.matchingMs += ms(matchStart.duration(to: clock.now))

                if DrinkPhotoMatcher.unrecordedBrand(in: observation.recognizedText.joined(separator: " ")) != nil {
                    timings.stagesRun.append(.matching)
                    timings.earlyExit = .unrecordedBrandOCR
                    if let cache, let d = digest {
                        await cache.store(observation, for: d)
                    }
                    timings.totalMs = ms(totalStart.duration(to: clock.now))
                    return DrinkPhotoAnalysisOutcome(observation: observation, match: result, timings: timings)
                }

                if DrinkPhotoMatcher.canEarlyExitOnOCR(
                    lines: fastLines,
                    result: result,
                    in: db,
                    minScore: policy.ocrEarlyExitMinScore,
                    minMeanConfidence: policy.fastOCRMinLineConfidence,
                    requireAllLinesConfident: true
                ) {
                    timings.stagesRun.append(.matching)
                    timings.earlyExit = .highConfidenceOCR
                    if let cache, let d = digest {
                        await cache.store(observation, for: d)
                    }
                    timings.totalMs = ms(totalStart.duration(to: clock.now))
                    return DrinkPhotoAnalysisOutcome(observation: observation, match: result, timings: timings)
                }
            }
        }

        // Stage 5: Accurate OCR escalation.
        let accurateStart = clock.now
        let accurateLines: [DrinkPhotoTextLine]
        do {
            accurateLines = try await backends.recognizeTextAccurate(normalized)
        } catch is CancellationError {
            timings.accurateOCRMs = ms(accurateStart.duration(to: clock.now))
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        } catch {
            accurateLines = []
        }
        timings.accurateOCRMs = ms(accurateStart.duration(to: clock.now))
        timings.stagesRun.append(.accurateOCR)

        if Task.isCancelled {
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        }

        let chosenLines = accurateLines.isEmpty ? fastLines : accurateLines
        if !chosenLines.isEmpty {
            observation.recognizedText = chosenLines.map(\.text)
        }

        let ocrMatchStart = clock.now
        let ocrResult = DrinkPhotoMatcher.match(observation, in: db)
        timings.matchingMs += ms(ocrMatchStart.duration(to: clock.now))

        if !chosenLines.isEmpty {
            if DrinkPhotoMatcher.unrecordedBrand(in: observation.recognizedText.joined(separator: " ")) != nil {
                timings.stagesRun.append(.matching)
                timings.earlyExit = .unrecordedBrandOCR
                if let cache, let d = digest {
                    await cache.store(observation, for: d)
                }
                timings.totalMs = ms(totalStart.duration(to: clock.now))
                return DrinkPhotoAnalysisOutcome(observation: observation, match: ocrResult, timings: timings)
            }

            if DrinkPhotoMatcher.canEarlyExitOnOCR(
                lines: chosenLines,
                result: ocrResult,
                in: db,
                minScore: policy.ocrEarlyExitMinScore,
                minMeanConfidence: policy.fastOCRMinLineConfidence,
                requireAllLinesConfident: false
            ) {
                timings.stagesRun.append(.matching)
                timings.earlyExit = .highConfidenceOCR
                if let cache, let d = digest {
                    await cache.store(observation, for: d)
                }
                timings.totalMs = ms(totalStart.duration(to: clock.now))
                return DrinkPhotoAnalysisOutcome(observation: observation, match: ocrResult, timings: timings)
            }
        }

        // Stage 6: Vision Image Classification -> non-drink early exit.
        let classifyStart = clock.now
        let classification: DrinkPhotoClassificationResult
        do {
            classification = try await backends.classifyImage(normalized)
        } catch is CancellationError {
            timings.classificationMs = ms(classifyStart.duration(to: clock.now))
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        } catch {
            classification = DrinkPhotoClassificationResult(labels: [:], hasDrinkOrContainerCue: true, topNonDrinkConfidence: 0)
        }
        timings.classificationMs = ms(classifyStart.duration(to: clock.now))
        timings.stagesRun.append(.classification)

        if Task.isCancelled {
            return cancelledOutcome(start: totalStart, timings: timings, db: db)
        }

        observation.labels = classification.labels

        if case .noMatch = ocrResult,
           !classification.hasDrinkOrContainerCue,
           classification.topNonDrinkConfidence >= policy.nonDrinkConfidenceThreshold {
            let finalMatchStart = clock.now
            let finalResult = DrinkPhotoMatcher.match(observation, in: db)
            timings.matchingMs += ms(finalMatchStart.duration(to: clock.now))
            timings.stagesRun.append(.matching)
            timings.earlyExit = .nonDrinkClassification
            if let cache, let d = digest {
                await cache.store(observation, for: d)
            }
            timings.totalMs = ms(totalStart.duration(to: clock.now))
            return DrinkPhotoAnalysisOutcome(observation: observation, match: finalResult, timings: timings)
        }

        // Stage 7: Bounded Foundation Model fallback.
        if policy.allowFoundationModelFallback, policy.foundationModelTimeoutSeconds > 0 {
            let fmStart = clock.now
            let (words, timedOut) = await runBoundedModelWords(
                normalized: normalized,
                maxSide: policy.foundationModelMaxSide,
                timeoutSeconds: policy.foundationModelTimeoutSeconds,
                modelWords: backends.modelWords
            )
            timings.foundationModelMs = ms(fmStart.duration(to: clock.now))
            timings.foundationModelTimedOut = timedOut
            timings.stagesRun.append(.foundationModel)

            if Task.isCancelled {
                return cancelledOutcome(start: totalStart, timings: timings, db: db)
            }
            if let (drink, brand) = words {
                observation.modelDrink = drink
                observation.modelBrand = brand
            }
        }

        // Stage 8: Final matching.
        let finalStart = clock.now
        let finalResult = DrinkPhotoMatcher.match(observation, in: db)
        timings.matchingMs += ms(finalStart.duration(to: clock.now))
        timings.stagesRun.append(.matching)

        if !Task.isCancelled, !timings.foundationModelTimedOut, let cache, let d = digest {
            await cache.store(observation, for: d)
        }
        timings.totalMs = ms(totalStart.duration(to: clock.now))
        return DrinkPhotoAnalysisOutcome(observation: observation, match: finalResult, timings: timings)
    }

    private enum ModelRaceOutcome: Sendable {
        case result((drink: String, brand: String)?)
        case timedOut
    }

    private static func runBoundedModelWords<NormalizedImage: Sendable>(
        normalized: NormalizedImage,
        maxSide: Int,
        timeoutSeconds: Double,
        modelWords: @escaping @Sendable (NormalizedImage, Int) async -> (drink: String, brand: String)?
    ) async -> ((drink: String, brand: String)?, Bool) {
        await withTaskGroup(of: ModelRaceOutcome.self) { group in
            group.addTask {
                let value = await modelWords(normalized, maxSide)
                return .result(value)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return .timedOut
            }
            guard let first = await group.next() else {
                return (nil, false)
            }
            group.cancelAll()
            switch first {
            case .result(let words):
                return (words, false)
            case .timedOut:
                return (nil, true)
            }
        }
    }

    /// Unoptimized baseline pipeline reproducing the prior behavior:
    /// 2048px normalization, unconditional Barcode + Accurate OCR + Classification,
    /// unconditional Foundation Model call, and final matching.
    public static func analyzeBaseline<RawImage: Sendable, NormalizedImage: Sendable>(
        _ input: RawImage,
        db: CaffeineDatabase,
        maxSide: Int = 2048,
        runFoundationModel: Bool = true,
        backends: DrinkPhotoBackends<RawImage, NormalizedImage>
    ) async -> DrinkPhotoAnalysisOutcome {
        let clock = ContinuousClock()
        let totalStart = clock.now
        var timings = DrinkPhotoStageTimings()

        let normStart = clock.now
        guard let normalized = try? await backends.normalize(input, maxSide) else {
            timings.normalizationMs = ms(normStart.duration(to: clock.now))
            timings.totalMs = ms(totalStart.duration(to: clock.now))
            let obs = DrinkPhotoObservation()
            return DrinkPhotoAnalysisOutcome(observation: obs, match: DrinkPhotoMatcher.match(obs, in: db), timings: timings)
        }
        timings.normalizationMs = ms(normStart.duration(to: clock.now))
        timings.stagesRun.append(.normalization)

        var observation = DrinkPhotoObservation()

        let bStart = clock.now
        observation.barcodes = (try? await backends.detectBarcodes(normalized)) ?? []
        timings.barcodeMs = ms(bStart.duration(to: clock.now))
        timings.stagesRun.append(.barcode)

        let tStart = clock.now
        let lines = (try? await backends.recognizeTextAccurate(normalized)) ?? []
        observation.recognizedText = lines.map(\.text)
        timings.accurateOCRMs = ms(tStart.duration(to: clock.now))
        timings.stagesRun.append(.accurateOCR)

        let cStart = clock.now
        let classification = (try? await backends.classifyImage(normalized))
            ?? DrinkPhotoClassificationResult(labels: [:], hasDrinkOrContainerCue: false, topNonDrinkConfidence: 0)
        observation.labels = classification.labels
        timings.classificationMs = ms(cStart.duration(to: clock.now))
        timings.stagesRun.append(.classification)

        if runFoundationModel {
            let fStart = clock.now
            if let (drink, brand) = await backends.modelWords(normalized, maxSide) {
                observation.modelDrink = drink
                observation.modelBrand = brand
            }
            timings.foundationModelMs = ms(fStart.duration(to: clock.now))
            timings.stagesRun.append(.foundationModel)
        }

        let mStart = clock.now
        let match = DrinkPhotoMatcher.match(observation, in: db)
        timings.matchingMs = ms(mStart.duration(to: clock.now))
        timings.stagesRun.append(.matching)
        timings.totalMs = ms(totalStart.duration(to: clock.now))
        return DrinkPhotoAnalysisOutcome(observation: observation, match: match, timings: timings)
    }
}
