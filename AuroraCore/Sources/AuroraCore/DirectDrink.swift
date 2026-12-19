import Foundation

extension TypedDrinkEntry {
    /// A complete single-drink statement, before model classification. The
    /// permissive review parser alone is not permission to write a record.
    public static func direct(_ input: String, db: CaffeineDatabase?, now: Millis, clock: LocalClock) -> Entry? {
        let text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "fl. oz", with: "fl oz")
            .replacingOccurrences(of: #" + "#, with: " ", options: .regularExpression)
        guard !text.isEmpty, text.count <= 160,
              !matches(#"[^\p{L}\d .,!:]|[.!].*\s+[a-z]|\d[.,]\s+\d"#, text)
        else { return nil }
        let prefix = #"^(?:(?:i )?(?:just )?(?:had|drank|log|got|add) )?(?:1 (?!mg\b|oz\b|ml\b|l\b|fl\b)|one |a |an |my )?(?:cup of )?"#
        let single = text.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
        // Keep the parser responsible for all quantities, dates and DST.
        guard case .entry(let entry) = parse(single, db: db, now: now, clock: clock),
              !entry.draft.mg.isEmpty else { return nil }
        var name = single.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        for pattern in [
            #"\s+(?:(?:yesterday|today) )?(?:at )?\d{1,2}(?::\d{2})?\s*(?:am|pm)$|\s+(?:right )?now$"#,
            #"\b\d{1,4}\s*mg\b"#,
            #"\b\d{1,4}(?:[.,]\d{1,2})?\s*(?:fl ?oz|oz|ml|l)\b"#
        ] {
            name = name.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let known = presetPhrases[name] != nil || genericPhrases[name] != nil || unsourcedPhrases[name] != nil
        guard known || db?.entries.contains(where: {
            $0.displayName.lowercased() == name || $0.name.lowercased() == name || $0.brand?.lowercased() == name
        }) == true else { return nil }
        return entry
    }

    public static func receiptDescription(_ entry: Entry) -> String {
        switch entry.amountSource {
        case .typedMg: return "Amount you entered"
        case .quickAddDefault(_, let serving), .database(_, let serving):
            return "Estimated for \(serving)"
        case .chipSize(let id): return "Estimated for " + (presetServings[id]?.serving ?? "one serving")
        case .scaled(_, let volume): return "Estimated for \(volume)"
        case .none: return ""
        }
    }
}
