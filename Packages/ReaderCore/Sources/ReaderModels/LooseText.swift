import Foundation

/// Finds a phrase copied from a book even when the copy lost a line break, a hyphen at the
/// end of a line, or the shape of a quotation mark. Letters and digits must still agree, in
/// order, so a phrase the book does not contain is never matched to a line that is close.
public enum LooseText {
    /// The letters and digits of `text`, folded, each with the UTF-16 range it came from.
    private static func letters(of text: String) -> (units: [Character], ranges: [NSRange]) {
        var units: [Character] = []
        var ranges: [NSRange] = []
        var offset = 0
        for character in text {
            let length = character.utf16.count
            defer { offset += length }
            guard character.isLetter || character.isNumber else { continue }
            // Folding can produce several characters ("ﬁ" becomes "fi").
            let folded = String(character)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .precomposedStringWithCompatibilityMapping
            for unit in folded {
                units.append(unit)
                ranges.append(NSRange(location: offset, length: length))
            }
        }
        return (units, ranges)
    }

    /// The UTF-16 range of `phrase` in `text`, or nil. `from` skips earlier occurrences.
    public static func range(of phrase: String, in text: String, from: Int = 0) -> NSRange? {
        let needle = letters(of: phrase).units
        guard !needle.isEmpty else { return nil }
        let haystack = letters(of: text)
        guard haystack.units.count >= needle.count else { return nil }
        for start in 0...(haystack.units.count - needle.count) where haystack.ranges[start].location >= from {
            if haystack.units[start] == needle[0], haystack.units[start..<(start + needle.count)].elementsEqual(needle) {
                let first = haystack.ranges[start]
                let last = haystack.ranges[start + needle.count - 1]
                return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
            }
        }
        return nil
    }

    /// The copy of `phrase` whose surroundings agree most with the text that was around it when it was saved.
    public static func range(of phrase: String, in text: String, before: String, after: String) -> NSRange? {
        guard var best = range(of: phrase, in: text) else { return nil }
        let lead = Array(letters(of: before).units.reversed()), trail = letters(of: after).units
        guard !lead.isEmpty || !trail.isEmpty else { return best }
        let whole = text as NSString
        func agreement(_ found: NSRange) -> Int {
            let start = max(0, found.location - 160), end = NSMaxRange(found)
            let left = letters(of: whole.substring(with: NSRange(location: start, length: found.location - start))).units.reversed()
            let right = letters(of: whole.substring(with: NSRange(location: end, length: min(160, whole.length - end)))).units
            return zip(left, lead).prefix { $0 == $1 }.count + zip(right, trail).prefix { $0 == $1 }.count
        }
        var score = agreement(best), next = best
        while let found = range(of: phrase, in: text, from: next.location + 1) {
            let value = agreement(found)
            if value > score { (best, score) = (found, value) }
            next = found
        }
        return best
    }

    /// A quote may skip words with an ellipsis. The range runs from its first part to its last.
    public static func range(ofQuote quote: String, in text: String, from: Int = 0) -> NSRange? {
        let parts = quote.replacingOccurrences(of: "...", with: "…")
            .components(separatedBy: "…")
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
        guard let first = parts.first, var found = range(of: first, in: text, from: from) else { return nil }
        for part in parts.dropFirst() {
            guard let next = range(of: part, in: text, from: NSMaxRange(found)) else { return nil }
            found = NSUnionRange(found, next)
        }
        return found
    }
}
