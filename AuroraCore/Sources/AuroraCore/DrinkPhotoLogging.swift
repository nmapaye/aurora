import Foundation

/// What Apple's on-device frameworks saw in one drink photo. Built by the app
/// from Vision text recognition, barcode detection and image classification,
/// plus, on iOS 27, the on-device Foundation Model's short description.
/// Everything here is search evidence only: no number in it ever becomes a
/// caffeine amount. Amounts come from `CaffeineDatabase` entries.
public struct DrinkPhotoObservation: Equatable, Sendable {
    /// Lines of text Vision read from the label or cup.
    public var recognizedText: [String]
    /// Barcode payloads (UPC/EAN) Vision decoded.
    public var barcodes: [String]
    /// Vision image-classification identifiers with confidence 0...1.
    public var labels: [String: Double]
    /// Search words from Apple's on-device model (iOS 27 image input).
    /// Untrusted: search evidence only, never a size or amount.
    public var modelDrink: String
    public var modelBrand: String

    public init(recognizedText: [String] = [], barcodes: [String] = [], labels: [String: Double] = [:],
                modelDrink: String = "", modelBrand: String = "") {
        self.recognizedText = recognizedText; self.barcodes = barcodes; self.labels = labels
        self.modelDrink = modelDrink; self.modelBrand = modelBrand
    }

    public var isEmpty: Bool {
        recognizedText.isEmpty && barcodes.isEmpty && labels.isEmpty && modelDrink.isEmpty && modelBrand.isEmpty
    }
    /// Only text Vision actually read from the photo can supply a container
    /// size. The model's words never do.
    public var labelVolumes: [Volume] { Volume.parse(recognizedText.joined(separator: "\n")) }
}

public enum DrinkPhotoMatcher {
    public enum Reason: String, Equatable, Sendable { case barcode, text }
    public struct Candidate: Equatable, Sendable, Identifiable {
        public let entry: CaffeineDatabase.Entry
        public let score: Double
        public let reason: Reason
        public var id: String { entry.id }

        public init(entry: CaffeineDatabase.Entry, score: Double, reason: Reason) {
            self.entry = entry; self.score = score; self.reason = reason
        }
    }
    public enum Result: Equatable, Sendable {
        /// Ranked candidates. The person always confirms one; `confident`
        /// only decides whether the first is preselected.
        case candidates([Candidate], confident: Bool)
        /// Nothing in the database matched well enough to suggest.
        case noMatch(String)
    }

    public static let minimumScore = 0.34
    public static let confidentScore = 0.7
    public static let confidentMargin = 0.15
    public static let limit = 5

    /// Vision classifier identifiers that name a drink kind. Other labels
    /// (cup, bottle, table...) are not drink evidence.
    static let labelWords: [String: String] = [
        "coffee": "coffee", "espresso": "espresso", "cappuccino": "cappuccino", "latte": "latte",
        "tea": "tea", "green_tea": "green tea", "matcha": "matcha", "iced_tea": "iced tea",
        "soda": "soda", "cola": "cola", "energy_drink": "energy drink", "hot_chocolate": "chocolate",
    ]

    public static func match(_ observation: DrinkPhotoObservation, in db: CaffeineDatabase) -> Result {
        let index = self.index(for: db)
        for code in observation.barcodes {
            if let entry = index.entry(gtin: code) {
                return .candidates([Candidate(entry: entry, score: 1, reason: .barcode)], confident: true)
            }
        }
        var words = observation.recognizedText + [observation.modelDrink, observation.modelBrand]
        for (label, confidence) in observation.labels where confidence >= 0.3 {
            if let word = labelWords[label.lowercased()] { words.append(word) }
        }
        let joined = words.joined(separator: " ")
        // A brand Aurora deliberately has no record for: no generic stand-in.
        if unrecordedBrand(in: joined) != nil { return .noMatch(unrecordedBrandMessage) }
        let query = queryTokens(joined)
        guard !query.isEmpty else {
            return .noMatch("Aurora couldn't read a drink name in this photo. Try a closer photo of the label, or choose the drink yourself.")
        }
        let joinedWords = joined
        let labelVolumes = observation.labelVolumes
        let nonUSMarket = hasNonUSMarketCue(in: joinedWords)
        var rawScored: [(entry: CaffeineDatabase.Entry, score: Double, hasConflict: Bool, matchesVolume: Bool)] = []
        for entry in db.entries {
            var score = self.score(query: query, entry: entry, entryWords: index.entryTokens[entry.id] ?? entryTokens(entry), idf: index.idf)
            let conflict = hasVariantConflict(text: joinedWords, entry: entry)
            if conflict {
                score = max(0, score - 0.35)
            }
            let matchesVolume = entry.publishedServingsOnly && !labelVolumes.isEmpty && labelVolumes.contains {
                DrinkPhotoConfirmation.publishedServing(matching: $0, in: entry) != nil
            }
            if matchesVolume && !conflict {
                score = min(1, score + 0.08)
            }
            if score >= minimumScore {
                rawScored.append((entry, score, conflict, matchesVolume))
            }
        }
        // When a published-serving brand matches the label's container size,
        // demote other published-serving entries of the same brand whose size
        // differs so generic USDA fallbacks remain visible in the list.
        let brandsWithMatchedVolume = Set(rawScored.filter(\.matchesVolume).compactMap { $0.entry.brand?.lowercased() })
        var scored: [(candidate: Candidate, hasConflict: Bool, matchesVolume: Bool)] = []
        for item in rawScored {
            var adjusted = item.score
            if item.entry.publishedServingsOnly, !item.matchesVolume,
               let brand = item.entry.brand?.lowercased(), brandsWithMatchedVolume.contains(brand) {
                adjusted = max(0, adjusted - 0.25)
            }
            if adjusted >= minimumScore {
                scored.append((Candidate(entry: item.entry, score: adjusted, reason: .text), item.hasConflict, item.matchesVolume))
            }
        }
        scored.sort {
            if $0.candidate.score != $1.candidate.score { return $0.candidate.score > $1.candidate.score }
            let lhsExactVol = $0.matchesVolume && !$0.hasConflict
            let rhsExactVol = $1.matchesVolume && !$1.hasConflict
            if lhsExactVol != rhsExactVol { return lhsExactVol }
            let lhsMfr = $0.candidate.entry.source == "manufacturer" && !$0.hasConflict
            let rhsMfr = $1.candidate.entry.source == "manufacturer" && !$1.hasConflict
            if lhsMfr != rhsMfr { return lhsMfr }
            return $0.candidate.entry.id < $1.candidate.entry.id
        }
        let topEntries = Array(scored.prefix(limit))
        let top = topEntries.map(\.candidate)
        guard let first = topEntries.first else {
            return .noMatch("No drink in Aurora's caffeine database matched this photo. Search the database or enter the amount yourself.")
        }
        let margin = first.candidate.score - (top.dropFirst().first?.score ?? 0)
        let firstConflicts = first.hasConflict
        let marketAmbiguous = nonUSMarket && (first.candidate.entry.market != nil || first.candidate.entry.publishedServingsOnly)
        let confident = !firstConflicts && !marketAmbiguous && first.candidate.score >= confidentScore && margin >= confidentMargin
        return .candidates(top, confident: confident)
    }

    static let variantConflictTerms: [(phrase: String, allowedInEntry: [String])] = [
        ("caffeine free", ["caffeine free", "caffeine-free"]),
        ("caffeine-free", ["caffeine free", "caffeine-free"]),
        ("zero caffeine", ["zero caffeine", "caffeine free", "caffeine-free"]),
        ("decaf", ["decaf", "decaffeinated"]),
        ("hydration", ["hydration"]),
        ("essentials", ["essentials"]),
        ("ultimate", ["ultimate"]),
        ("smart", ["smart"]),
        ("zero sugar", ["zero sugar", "sugar free", "sugar-free", "zero"]),
        ("sugarfree", ["sugarfree", "sugar free", "sugar-free"]),
        ("sugar free", ["sugar free", "sugar-free", "sugarfree"]),
        ("zero", ["zero", "zero sugar"]),
        ("diet", ["diet", "light"]),
        ("cherry", ["cherry"]),
        ("vanilla", ["vanilla"]),
        ("editions", ["editions", "edition"]),
    ]

    static let nonUSMarketTokens: Set<String> = ["uk", "eu", "europe", "canada", "canadian", "australia", "japan", "austria", "germany", "france", "gb"]

    /// True when the label text includes a variant or formulation modifier
    /// (such as "Essentials", "Zero Sugar", "Diet", "Decaf", "Caffeine Free")
    /// that the candidate record does not carry.
    static func hasVariantConflict(text: String, entry: CaffeineDatabase.Entry) -> Bool {
        let foldedInput = foldWords(text)
        let entryText = foldWords([entry.name, entry.brand, entry.variant].compactMap { $0 }.joined(separator: " "))
        for rule in variantConflictTerms {
            if foldedInput.contains(" " + rule.phrase + " ") {
                let entryMatches = rule.allowedInEntry.contains { entryText.contains(" " + $0 + " ") }
                if !entryMatches { return true }
            }
        }
        return false
    }

    /// True when OCR or model text points to a non-US market (explicit country
    /// or metric-only 330/500 mL containers without US fl oz markings).
    static func hasNonUSMarketCue(in text: String) -> Bool {
        let folded = foldWords(text)
        let words = Set(folded.split(separator: " ").map(String.init))
        if !words.isDisjoint(with: nonUSMarketTokens) { return true }
        let hasUSFluidOz = text.range(of: #"(?i)\bfl\.?\s*oz\b|\bfluid\s+ounces?\b|\boz\b"#, options: .regularExpression) != nil
        if !hasUSFluidOz {
            let metricNonUS = text.range(of: #"(?i)\b(330|500)\s*m[lL]\b"#, options: .regularExpression) != nil
            if metricNonUS { return true }
        }
        return false
    }

    private static func foldWords(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let cleaned = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        return " " + cleaned + " "
    }

    /// Brands on the Not in Database list (docs/caffeine-brands-provenance.json
    /// `notInDatabase`): their makers publish no single number for the drink,
    /// or (matcha) it's manual entry only. A photo or search naming one shows
    /// Not in Database with empty fields, never a generic USDA record
    /// (CPO, Nov 10). Phrases are matched on whole words of the folded text.
    public static let unrecordedBrands: [(name: String, phrases: [String])] = [
        ("Dr Pepper", ["dr pepper", "drpepper", "doctor pepper"]),
        ("5-hour Energy", ["5 hour", "5hour", "five hour"]),
        ("Ghost", ["ghost"]),
        ("Starbucks", ["starbucks"]),
        ("Matcha", ["matcha"]),
    ]
    public static let unrecordedBrandMessage = "Not in Aurora’s caffeine database. Enter the caffeine amount from the label or menu."

    /// The Not in Database brand this text names, if any.
    public static func unrecordedBrand(in text: String) -> String? {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        let padded = " " + words + " "
        return unrecordedBrands.first { brand in brand.phrases.contains { padded.contains(" " + $0 + " ") } }?.name
    }

    /// Text search used when the person types a drink name on the card.
    public static func search(_ text: String, in db: CaffeineDatabase) -> [Candidate] {
        if unrecordedBrand(in: text) != nil { return [] }
        let query = queryTokens(text)
        guard !query.isEmpty else { return [] }
        let index = self.index(for: db)
        return rank(query: query, labelVolumes: Volume.parse(text), index: index, db: db, limit: limit * 2)
    }

    struct Index: Sendable {
        let version: String
        let entryCount: Int
        let firstID: String?
        let lastID: String?
        let gtinMap: [String: CaffeineDatabase.Entry]
        let entryTokens: [String: Set<String>]
        let idf: [String: Double]

        init(_ db: CaffeineDatabase) {
            version = db.version
            entryCount = db.entries.count
            firstID = db.entries.first?.id
            lastID = db.entries.last?.id
            var gtin: [String: CaffeineDatabase.Entry] = [:]
            gtin.reserveCapacity(db.entries.count / 2)
            var tokMap: [String: Set<String>] = [:]
            tokMap.reserveCapacity(db.entries.count)
            var counts: [String: Int] = [:]
            for entry in db.entries {
                if let code = entry.gtin {
                    let key = CaffeineDatabase.gtinKey(code)
                    if !key.isEmpty, gtin[key] == nil { gtin[key] = entry }
                }
                let toks = DrinkPhotoMatcher.entryTokens(entry)
                tokMap[entry.id] = toks
                for token in toks { counts[token, default: 0] += 1 }
            }
            let n = Double(max(db.entries.count, 1))
            gtinMap = gtin
            entryTokens = tokMap
            idf = counts.mapValues { log(1 + n / Double($0)) }
        }

        func matches(_ db: CaffeineDatabase) -> Bool {
            version == db.version && entryCount == db.entries.count && firstID == db.entries.first?.id && lastID == db.entries.last?.id
        }

        func entry(gtin code: String) -> CaffeineDatabase.Entry? {
            let key = CaffeineDatabase.gtinKey(code)
            guard !key.isEmpty else { return nil }
            return gtinMap[key]
        }
    }

    private static let bundledIndex: Index? = CaffeineDatabase.bundled.map(Index.init)

    static func index(for db: CaffeineDatabase) -> Index {
        if let bundledIndex, bundledIndex.matches(db) { return bundledIndex }
        return Index(db)
    }

    static let stopWords: Set<String> = ["the", "and", "with", "of", "a", "an", "in", "to", "for", "or", "ns", "as",
                                         "type", "beverages", "beverage", "bottle", "bottles", "can", "cans",
                                         "fl", "oz", "ml", "pack", "ready", "drink", "net", "contains", "company",
                                         "inc", "llc", "co"]

    static let flavorVariants: Set<String> = [
        "cherry", "vanilla", "lime", "lemon", "orange", "peach", "raspberry",
        "mango", "ginger", "mint", "mocha", "caramel", "toffee", "chai",
    ]

    static func tokens(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // Letters only, except a letter-digit brand word such as "C4" stays whole.
        var parts: [String] = []
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if word.contains(where: \.isLetter), word.contains(where: \.isNumber), word.count <= 3 { parts.append(String(word)) }
            else { parts += word.split { !$0.isLetter }.map(String.init) }
        }
        return Set(parts.filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    /// Expands common shorthand like "Coke" into "coca" + "cola" for query matching.
    static func queryTokens(_ text: String) -> Set<String> {
        var result = tokens(text)
        if result.contains("coke") {
            result.insert("coca")
            result.insert("cola")
        }
        return result
    }

    static func entryTokens(_ entry: CaffeineDatabase.Entry) -> Set<String> {
        tokens(entry.name + " " + (entry.brand ?? ""))
    }

    static func inverseFrequency(_ db: CaffeineDatabase) -> [String: Double] {
        index(for: db).idf
    }

    /// How much of the entry's distinctive vocabulary the photo shows. OCR
    /// often drops or swaps one letter, so long tokens also match at edit
    /// distance one, at a discount. Variant qualifiers (zero, diet, decaf,
    /// sugar-free, flavors) keep distinct SKUs separated.
    static func score(query: Set<String>, entry: CaffeineDatabase.Entry, idf: [String: Double]) -> Double {
        score(query: query, entry: entry, entryWords: entryTokens(entry), idf: idf)
    }

    static func score(query: Set<String>, entry: CaffeineDatabase.Entry, entryWords words: Set<String>, idf: [String: Double]) -> Double {
        scoreDetail(query: query, entry: entry, entryWords: words, idf: idf).score
    }

    private static func scoreDetail(query: Set<String>, entry: CaffeineDatabase.Entry, entryWords words: Set<String>, idf: [String: Double]) -> (score: Double, matchedWeight: Double, matchedCount: Int) {
        guard !words.isEmpty else { return (0, 0, 0) }
        var total = 0.0, matched = 0.0
        var matchedCount = 0
        for word in words {
            let weight = idf[word] ?? 1
            total += weight
            if query.contains(word) {
                matched += weight
                matchedCount += 1
            } else if word.count >= 5, query.contains(where: { $0.count >= 5 && editDistanceAtMostOne($0, word) }) {
                matched += weight * 0.8
                matchedCount += 1
            }
        }
        var score = matched / total
        let querySugarFree = query.contains("zero") || query.contains("diet") || query.contains("sugarfree") || (query.contains("sugar") && query.contains("free"))
        let queryDecaf = query.contains("decaf") || query.contains("decaffeinated")
        let entrySugarFree = words.contains("zero") || words.contains("diet") || words.contains("sugarfree") || (words.contains("sugar") && words.contains("free")) || words.contains("light")
        let entryDecaf = words.contains("decaf") || words.contains("decaffeinated")
        let zeroDietMismatch = (query.contains("zero") && words.contains("diet") && !words.contains("zero"))
            || (query.contains("diet") && words.contains("zero") && !words.contains("diet"))
        let variantConflict = (querySugarFree && !entrySugarFree)
            || (queryDecaf && !entryDecaf)
            || zeroDietMismatch
        let unmentionedSugarOrDecaf = (!querySugarFree && (words.contains("zero") || words.contains("diet")))
            || (!queryDecaf && entryDecaf)
        let unmentionedFlavor = !flavorVariants.intersection(words).subtracting(query).isEmpty

        // A brand printed on the label is the strongest text evidence unless the variant disagrees.
        if !variantConflict, let brand = entry.brand {
            let brandWords = tokens(brand)
            if !brandWords.isEmpty, brandWords.isSubset(of: query) { score = min(1, score + 0.15) }
        }
        if variantConflict {
            score *= 0.55
        } else if unmentionedSugarOrDecaf {
            score *= 0.80
        }
        if unmentionedFlavor {
            score *= 0.85
        }
        return (score, matched, matchedCount)
    }

    private static func rank(query: Set<String>, labelVolumes: [Volume], index: Index, db: CaffeineDatabase, limit: Int) -> [Candidate] {
        struct Ranked {
            let candidate: Candidate
            let volumeMatch: Bool
            let matchedWeight: Double
        }
        var ranked: [Ranked] = []
        for entry in db.entries {
            let words = index.entryTokens[entry.id] ?? entryTokens(entry)
            let detail = scoreDetail(query: query, entry: entry, entryWords: words, idf: index.idf)
            guard detail.score >= minimumScore else { continue }
            let volumeMatch = !labelVolumes.isEmpty && labelVolumes.contains {
                DrinkPhotoConfirmation.publishedServing(matching: $0, in: entry) != nil
            }
            let boostedScore = volumeMatch ? min(1.0, detail.score + 0.04) : detail.score
            ranked.append(Ranked(
                candidate: Candidate(entry: entry, score: boostedScore, reason: .text),
                volumeMatch: volumeMatch,
                matchedWeight: detail.matchedWeight
            ))
        }
        ranked.sort { lhs, rhs in
            if lhs.candidate.score != rhs.candidate.score { return lhs.candidate.score > rhs.candidate.score }
            if lhs.volumeMatch != rhs.volumeMatch { return lhs.volumeMatch }
            if lhs.matchedWeight != rhs.matchedWeight { return lhs.matchedWeight > rhs.matchedWeight }
            return lhs.candidate.entry.id < rhs.candidate.entry.id
        }
        return ranked.prefix(limit).map(\.candidate)
    }

    /// Whether OCR text alone is confident and specific enough to skip
    /// downstream Vision classification and Foundation Model inference.
    public static func canEarlyExitOnOCR(
        lines: [DrinkPhotoTextLine],
        result: Result,
        in db: CaffeineDatabase,
        minScore: Double = 0.80,
        minMeanConfidence: Float = 0.50,
        minLineConfidence: Float = 0.35,
        requireAllLinesConfident: Bool
    ) -> Bool {
        guard !lines.isEmpty, case .candidates(let list, let confident) = result, let first = list.first else {
            return false
        }
        guard first.score >= minScore else { return false }
        if requireAllLinesConfident {
            let sum = lines.reduce(Float(0)) { $0 + $1.confidence }
            let mean = sum / Float(lines.count)
            let lowest = lines.map(\.confidence).min() ?? 0
            guard mean >= minMeanConfidence, lowest >= minLineConfidence else { return false }
        }
        if confident { return true }
        let query = queryTokens(lines.map(\.text).joined(separator: " "))
        if let brand = first.entry.brand {
            let brandWords = tokens(brand)
            if !brandWords.isEmpty, brandWords.isSubset(of: query) { return true }
        }
        let words = index(for: db).entryTokens[first.entry.id] ?? entryTokens(first.entry)
        let overlap = words.intersection(query)
        return first.score >= 0.95 && overlap.count >= 2
    }

    static func editDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count && j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if y.count > x.count { j += 1 } else { i += 1; j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) <= 1
    }
}

/// The editable confirmation card behind photo logging. Nothing is saved
/// until the person taps Save on a card that names a database entry and a
/// serving (or types their own amount). Autosave does not exist here.
public struct DrinkPhotoConfirmation: Equatable, Sendable {
    public static let autosaveEnabled = false
    /// Shown when no database record is chosen or found.
    public static let notInDatabaseTitle = "Not in Database"
    /// The line under Not in Database while the person types the drink in.
    public static let manualEntryLine = "Enter the caffeine amount from the label or menu."

    public enum ServingChoice: Equatable, Sendable {
        /// One of the entry's listed servings.
        case listed(Int)
        /// A container size Vision read from the label.
        case label(Volume)
    }
    public struct Amount: Equatable, Sendable {
        public let mg: Int
        /// Where the number came from in full (source, FDC id or page,
        /// serving). Behind the (i) button and kept in the saved note.
        public let provenance: String
        public let edited: Bool
        /// The one short line under the amount: source and serving only,
        /// e.g. "Manufacturer · 1 Can (12 fl oz)" or "USDA · 1 Cup (8 fl oz)".
        public let summary: String
    }

    public private(set) var candidates: [DrinkPhotoMatcher.Candidate]
    public private(set) var labelVolumes: [Volume]
    public private(set) var entry: CaffeineDatabase.Entry?
    public private(set) var serving: ServingChoice?
    /// A whole-mg amount the person typed over the database value.
    public private(set) var typedMg: String?
    /// Set while the person enters a drink the database doesn't have; the
    /// name they type. Nil when a database record is in use.
    public private(set) var manualName: String?
    public var timestamp: Millis
    public let noMatchMessage: String?
    public let ambiguityNotice: String?

    public init(result: DrinkPhotoMatcher.Result, observation: DrinkPhotoObservation, timestamp: Millis) {
        self.timestamp = timestamp
        labelVolumes = observation.labelVolumes
        let joinedWords = (observation.recognizedText + [observation.modelDrink, observation.modelBrand]).joined(separator: " ")
        switch result {
        case .candidates(let list, let confident):
            candidates = list; noMatchMessage = nil
            if confident, let first = list.first {
                entry = first.entry
                ambiguityNotice = nil
            } else if DrinkPhotoMatcher.hasNonUSMarketCue(in: joinedWords) && list.contains(where: { $0.entry.market != nil || $0.entry.publishedServingsOnly }) {
                ambiguityNotice = "Market or regional recipe may differ. Verify the label or enter the amount yourself."
            } else if list.contains(where: { DrinkPhotoMatcher.hasVariantConflict(text: joinedWords, entry: $0.entry) }) {
                ambiguityNotice = "Exact variant isn’t verified in Aurora’s database. Confirm the drink or enter the amount from the label."
            } else if list.count > 1 {
                ambiguityNotice = "Multiple sizes or variants matched. Confirm the exact drink below."
            } else {
                ambiguityNotice = nil
            }
        case .noMatch(let message):
            candidates = []; noMatchMessage = message; ambiguityNotice = nil
            // A Not in Database brand opens straight to empty manual fields.
            if message == DrinkPhotoMatcher.unrecordedBrandMessage { manualName = ""; typedMg = "" }
        }
        if let entry { serving = Self.defaultServing(entry, volumes: labelVolumes) }
        if let entry, Self.otherSizeThanPublished(entry, volumes: labelVolumes) { fallBackToManualEntry() }
    }

    /// Choosing a different drink clears any amount the person typed.
    public mutating func select(_ entry: CaffeineDatabase.Entry) {
        self.entry = entry
        typedMg = nil
        manualName = nil
        serving = Self.defaultServing(entry, volumes: labelVolumes)
        if !candidates.contains(where: { $0.entry.id == entry.id }) {
            candidates.insert(.init(entry: entry, score: 0, reason: .text), at: 0)
        }
        if Self.otherSizeThanPublished(entry, volumes: labelVolumes) { fallBackToManualEntry() }
    }
    /// A maker's or USDA Branded record keeps its published serving: a label
    /// size that is that serving selects it, any other size falls back to Not
    /// in Database and manual entry instead of scaling the number.
    public mutating func choose(_ choice: ServingChoice) {
        typedMg = nil
        if let entry, entry.publishedServingsOnly, case .label(let volume) = choice {
            if let index = Self.publishedServing(matching: volume, in: entry) { serving = .listed(index) } else { fallBackToManualEntry() }
            return
        }
        serving = choice
    }
    /// A one-serving record (maker or USDA Branded) can't be used: the photo
    /// shows a size that isn't its published serving, or it lists none.
    static func otherSizeThanPublished(_ entry: CaffeineDatabase.Entry, volumes: [Volume]) -> Bool {
        entry.publishedServingsOnly && (entry.servings.isEmpty || volumes.contains { publishedServing(matching: $0, in: entry) == nil })
    }
    /// The listed serving within 3% of `volume`, read from its label text
    /// ("1 can (8.4 fl oz)") or its mL amount.
    static func publishedServing(matching volume: Volume, in entry: CaffeineDatabase.Entry) -> Int? {
        entry.servings.firstIndex { serving in
            var sizes = Volume.parse(serving.label).map(\.milliliters)
            if serving.unit == "mL" { sizes.append(serving.amount) }
            return sizes.contains { abs($0 - volume.milliliters) / volume.milliliters < 0.03 }
        }
    }
    private mutating func fallBackToManualEntry() {
        entry = nil; serving = nil
        manualName = ""
        typedMg = ""
    }
    public mutating func type(mg text: String) { typedMg = text }
    public mutating func clearTypedAmount() { typedMg = nil }

    /// Nothing in the database matched, or the person chose to: they name
    /// the drink and type the amount. No database number is used or shown.
    public mutating func enterManually() {
        entry = nil; serving = nil
        manualName = manualName ?? ""
        typedMg = typedMg ?? ""
    }
    /// Back to the photo's matches; the typed name and amount are dropped.
    public mutating func leaveManualEntry() { manualName = nil; typedMg = nil }
    public mutating func name(_ text: String) { if manualName != nil { manualName = text } }

    /// No database record is in use: nothing matched, or the person is
    /// entering the drink themselves.
    public var isNotInDatabase: Bool { manualName != nil || (entry == nil && candidates.isEmpty) }

    /// A label volume is preselected only when the entry can convert it and
    /// one of the entry's own listed servings is the same size, so a misread
    /// label ("71 FL OZ" for "12 FL OZ") is never picked for the person. One
    /// listed serving is preselected only when the photo showed no size.
    /// Otherwise the person picks.
    static func defaultServing(_ entry: CaffeineDatabase.Entry, volumes: [Volume]) -> ServingChoice? {
        if entry.publishedServingsOnly {
            // Only the published serving, never a scaled label size.
            let matches = Set(volumes.compactMap { publishedServing(matching: $0, in: entry) })
            if volumes.isEmpty, entry.servings.count == 1 { return .listed(0) }
            if !volumes.isEmpty, matches.count == 1, volumes.allSatisfy({ publishedServing(matching: $0, in: entry) != nil }) { return .listed(matches.first!) }
            return nil
        }
        if volumes.count == 1, let volume = volumes.first, convertible(entry), corroborated(volume, by: entry) { return .label(volume) }
        if volumes.isEmpty, entry.servings.count == 1 { return .listed(0) }
        return nil
    }
    /// Whether a listed serving names a container within 3% of `volume`,
    /// read from its label text ("1 can (8.4 fl oz)") or its mL amount.
    static func corroborated(_ volume: Volume, by entry: CaffeineDatabase.Entry) -> Bool {
        publishedServing(matching: volume, in: entry) != nil
    }
    static func convertible(_ entry: CaffeineDatabase.Entry) -> Bool {
        !entry.publishedServingsOnly && (entry.basis == "mL" || entry.gramsPerFlOz != nil)
    }

    /// Label sizes this entry can convert. Others are hidden, not guessed.
    public var usableLabelVolumes: [Volume] {
        guard let entry else { return [] }
        return Self.convertible(entry) ? labelVolumes : []
    }

    public func amount(db: CaffeineDatabase) -> Amount? {
        if let typedMg {
            guard let value = Int(typedMg.trimmingCharacters(in: .whitespaces)), (1...1999).contains(value) else { return nil }
            if manualName != nil { return Amount(mg: value, provenance: "Typed by you · not in Aurora’s database", edited: true, summary: "Typed by You") }
            let original = databaseAmount(db: db).map { " (database: \($0.mg) mg)" } ?? ""
            return Amount(mg: value, provenance: "Typed by you" + original, edited: true, summary: "Typed by You")
        }
        return databaseAmount(db: db)
    }

    func databaseAmount(db: CaffeineDatabase) -> Amount? {
        guard let entry, let serving, let source = db.source(for: entry) else { return nil }
        switch serving {
        case .listed(let index):
            guard entry.servings.indices.contains(index) else { return nil }
            let s = entry.servings[index]
            return Amount(mg: s.mg, provenance: "\(source.name) · \(entry.reference) · \(s.label)", edited: false,
                          summary: "\(source.shortName) · \(Self.titleCase(s.label))")
        case .label(let volume):
            guard Self.convertible(entry), let mg = db.mg(for: entry, volume: volume) else { return nil }
            return Amount(mg: mg, provenance: "\(source.name) · \(entry.reference) · \(volume.label) from label \"\(volume.text)\"", edited: false,
                          summary: "\(source.shortName) · \(volume.label) From Label")
        }
    }

    /// Serving labels in title case for the short line: "1 can or bottle
    /// (12 fl oz)" -> "1 Can or Bottle (12 fl oz)". Units and short joining
    /// words stay lowercase; anything already capitalized is left alone.
    public static func titleCase(_ label: String) -> String {
        let keep: Set<String> = ["fl", "oz", "ml", "g", "l", "or", "and", "of", "with", "from"]
        return label.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let lead = word.prefix { !$0.isLetter }
            let rest = word.dropFirst(lead.count)
            let letters = rest.prefix { $0.isLetter }
            guard let first = rest.first, first.isLowercase, !keep.contains(String(letters).lowercased()) else { return String(word) }
            return String(lead) + first.uppercased() + rest.dropFirst()
        }.joined(separator: " ")
    }

    /// Compact provenance, variant/market, and serving line for candidate rows.
    public static func candidateDetail(for candidate: DrinkPhotoMatcher.Candidate, db: CaffeineDatabase) -> String {
        var parts: [String] = []
        if candidate.reason == .barcode { parts.append("Barcode match") }
        if let source = db.source(for: candidate.entry) {
            parts.append(source.shortName)
        }
        if let variantMarket = candidate.entry.variantMarketLabel {
            parts.append(variantMarket)
        }
        if candidate.entry.servings.count == 1, let serving = candidate.entry.servings.first {
            parts.append("\(titleCase(serving.label)) · \(serving.mg) mg")
        } else if candidate.entry.servings.count > 1 {
            parts.append("\(candidate.entry.servings.count) sizes")
        }
        return parts.joined(separator: " · ")
    }

    /// Everything behind the (i) button under the amount: where this amount
    /// came from ("Source: …"), then the database source's credit and links.
    /// The card itself shows only the button. `nil` when there's nothing yet.
    public func sourceInfo(db: CaffeineDatabase) -> CaffeineDatabase.Credit? {
        let amountLine = amount(db: db).map { "Source: " + $0.provenance }
        let credit = entry.flatMap { db.credit(for: $0) }
        let variantLine = entry?.variantMarketLabel.map { "Variant: \($0)" }
        guard amountLine != nil || credit != nil else { return nil }
        return CaffeineDatabase.Credit(title: CaffeineDatabase.creditTitle,
                                       lines: [amountLine].compactMap { $0 } + (credit?.lines ?? []) + [variantLine].compactMap { $0 },
                                       links: credit?.links ?? [])
    }

    /// What the card asks when it cannot offer Save yet. `nil` means ready.
    public func clarification(db: CaffeineDatabase) -> String? {
        if let manualName {
            if manualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "What is the drink called?" }
            if amount(db: db) == nil { return "Enter a whole amount between 1 and 1999 mg." }
            return nil
        }
        if entry == nil {
            if let noMatchMessage, candidates.isEmpty { return noMatchMessage }
            return "Which drink is this? Pick the closest match."
        }
        if typedMg != nil, amount(db: db) == nil {
            return "Enter a whole amount between 1 and 1999 mg."
        }
        if serving == nil, typedMg == nil { return "What size was it? Pick a serving." }
        if amount(db: db) == nil { return "This size can't be converted from the database entry. Pick a listed serving." }
        return nil
    }

    /// The draft the person explicitly saves. `nil` until the card is
    /// complete and valid; there is no path that saves without this call.
    public func draft(db: CaffeineDatabase, now: Millis) -> CustomDoseDraft? {
        guard clarification(db: db) == nil, let amount = amount(db: db) else { return nil }
        let typedName = manualName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name = typedName ?? entry?.displayName else { return nil }
        let source = name.count > 60 ? String(name.prefix(59)) + "…" : name
        let draft = CustomDoseDraft(mg: String(amount.mg), source: source, timestamp: timestamp, note: "Photo · " + amount.provenance)
        return CaffeineLog.validate(draft, now: now) == .valid ? draft : nil
    }
}
