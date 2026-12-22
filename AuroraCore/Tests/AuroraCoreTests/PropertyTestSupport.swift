import Foundation
import Testing
@testable import AuroraCore

/// Deterministic SplitMix64 PRNG so every property test run is 100% reproducible
/// from its printed 64-bit seed and iteration index.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextBool() -> Bool {
        (next() & 1) == 1
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    mutating func pick<T>(from items: [T]) -> T {
        items[nextInt(in: 0...(items.count - 1))]
    }

    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var copy = items
        guard copy.count > 1 else { return copy }
        for idx in stride(from: copy.count - 1, through: 1, by: -1) {
            let swapIdx = nextInt(in: 0...idx)
            copy.swapAt(idx, swapIdx)
        }
        return copy
    }
}

struct PropertyContext: Sendable {
    let label: String
    let seed: UInt64
    let iteration: Int

    var seedHex: String {
        String(format: "0x%016llX", seed)
    }

    func comment(_ detail: String) -> Comment {
        Comment("[\(label)] seed=\(seedHex) iter=\(iteration): \(detail)")
    }
}

enum PropertyCheck {
    /// Runs `iterations` deterministic trials. Set `AURORA_PROPERTY_SEED` (hex
    /// or decimal UInt64) to probe another deterministic trajectory while
    /// preserving per-property seed separation.
    static func run(
        _ label: String,
        seed baseSeed: UInt64,
        iterations: Int,
        _ body: (inout SplitMix64, PropertyContext) throws -> Void
    ) throws {
        let seed = effectiveSeed(baseSeed)
        var rng = SplitMix64(seed: seed)
        for iter in 0..<iterations {
            let ctx = PropertyContext(label: label, seed: seed, iteration: iter)
            do {
                try body(&rng, ctx)
            } catch {
                Issue.record(error, ctx.comment("threw unexpected error"))
                throw error
            }
        }
    }

    private static func effectiveSeed(_ baseSeed: UInt64) -> UInt64 {
        guard let raw = ProcessInfo.processInfo.environment["AURORA_PROPERTY_SEED"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return baseSeed
        }
        let parsed: UInt64?
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            parsed = UInt64(raw.dropFirst(2), radix: 16)
        } else {
            parsed = UInt64(raw, radix: 10)
        }
        guard let override = parsed else { return baseSeed }
        return baseSeed ^ override
    }
}

enum PropertyGen {
    /// Reference instant: 2026-09-27 16:41:00 UTC.
    static let referenceNow: Millis = 1_790_527_260_000

    static let dstTimeZoneIdentifiers = [
        "UTC",
        "America/Los_Angeles",
        "America/New_York",
        "Europe/London",
        "Australia/Lord_Howe",
    ]

    static let dstTimeZones: [TimeZone] = dstTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:))

    static let fixedDateText = DateText(
        clockTime: { ms in "t:\(Int64(jsRound(ms)))" },
        shortDate: { ms in "d:\(Int64(jsRound(ms)))" },
        weekdayDate: { ms in "w:\(Int64(jsRound(ms)))" },
        fullDateTime: { ms in "f:\(Int64(jsRound(ms)))" }
    )

    static func extremeDouble(_ rng: inout SplitMix64) -> Double {
        let edgeValues: [Double] = [
            .nan,
            .infinity,
            -.infinity,
            0.0,
            -0.0,
            0.5,
            -0.5,
            2.5,
            -2.5,
            62.5,
            -62.5,
            Double(Int.max),
            Double(Int.min),
            Double(Int64.max),
            Double(Int64.min),
            1e20,
            -1e20,
            maxRecordTime,
            -maxRecordTime,
            maxRecordTime * 10,
            -maxRecordTime * 10,
            .greatestFiniteMagnitude,
            -.greatestFiniteMagnitude,
        ]
        if rng.nextInt(in: 0...2) != 0 {
            return rng.pick(from: edgeValues)
        }
        return rng.nextDouble(in: -1e12...1e12)
    }

    static func validRecordTime(_ rng: inout SplitMix64) -> Millis {
        switch rng.nextInt(in: 0...4) {
        case 0:
            return Millis(rng.nextInt(in: -8_640_000_000...8_640_000_000)) * 1_000_000
        case 1:
            // BC / early AD boundary (-62_135_596_800_000 is 0001-01-01T00:00:00Z).
            let bcOffset = Double(rng.nextInt(in: 1...365_000)) * dayMs
            return -62_135_596_800_000 - bcOffset
        case 2:
            return rng.nextBool() ? maxRecordTime : -maxRecordTime
        default:
            return referenceNow + Double(rng.nextInt(in: -30 * 24 * 60...30 * 24 * 60)) * minuteMs
        }
    }

    static func invalidRecordTime(_ rng: inout SplitMix64) -> Millis {
        let cases: [Millis] = [
            .nan,
            .infinity,
            -.infinity,
            maxRecordTime + 1_000,
            -maxRecordTime - 1_000,
            1e18,
            -1e18,
        ]
        return rng.pick(from: cases)
    }

    static func dose(
        _ rng: inout SplitMix64,
        around now: Millis = referenceNow,
        index: Int,
        allowSample: Bool = true,
        allowHealth: Bool = true,
        allowFuture: Bool = true
    ) -> Dose {
        var kinds = ["manual"]
        if allowSample { kinds.append("sample") }
        if allowHealth { kinds.append("health") }
        let kind = rng.pick(from: kinds)
        let id: String
        let provenance: HealthSampleProvenance?
        switch kind {
        case "sample":
            id = "demo:dose:\(index)"
            provenance = nil
        case "health":
            let uuid = "00000000-0000-4000-8000-\(String(format: "%012x", index + 1))"
            id = RecordID.healthCaffeineID(sampleUUID: uuid)
            provenance = HealthSampleProvenance(sampleUUID: uuid, sourceBundleIdentifier: "com.example.other")
        default:
            id = RecordID.newDoseID(now: now, entropy: "p\(index)abc")
            provenance = nil
        }
        let maxOffsetMin = allowFuture ? 72 * 60 : 0
        let minOffsetMin = -72 * 60
        let ts = now + Double(rng.nextInt(in: minOffsetMin...maxOffsetMin)) * minuteMs
        let mg = Double(rng.nextInt(in: 1...400))
        let source = rng.pick(from: ["Drip", "Espresso", "Tea", "Cold Brew", "Matcha", "Energy"])
        return Dose(id: id, timestamp: ts, mg: mg, source: source, note: nil, health: provenance)
    }

    static func sleepSession(
        _ rng: inout SplitMix64,
        around now: Millis = referenceNow,
        index: Int,
        allowSample: Bool = true,
        allowHealth: Bool = true
    ) -> SleepSession {
        var kinds = ["manual"]
        if allowSample { kinds.append("sample") }
        if allowHealth { kinds.append("health") }
        let kind = rng.pick(from: kinds)
        let id: String
        let provenance: HealthSampleProvenance?
        switch kind {
        case "sample":
            id = "demo:sleep:\(index)"
            provenance = nil
        case "health":
            let uuid = "11111111-1111-4000-8000-\(String(format: "%012x", index + 1))"
            id = RecordID.healthSleepID(sampleUUID: uuid)
            provenance = HealthSampleProvenance(sampleUUID: uuid, sourceBundleIdentifier: "com.apple.health")
        default:
            id = RecordID.newManualSleepID(now: now, entropy: "s\(index)xyz")
            provenance = nil
        }
        let endOffsetHours = rng.nextInt(in: -36...6)
        let durationMinutes = rng.nextInt(in: 15...660)
        let end = now + Double(endOffsetHours) * hourMs
        let start = end - Double(durationMinutes) * minuteMs
        let type: SleepType = rng.nextInt(in: 0...4) == 0 ? .nap : .sleep
        return SleepSession(id: id, start: start, end: end, type: type, note: nil, health: provenance)
    }
}
