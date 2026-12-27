import Foundation

/// The macOS dictionary returns a whole entry as one run of text: headword, pronunciation,
/// inflections, every sense, examples and origin. A reader who stopped at a word needs one line.
public enum DictionaryEntry {
    private static let kinds = "plural noun|proper noun|noun|phrasal verb|verb|adjective|adverb|pronoun|preposition|conjunction|determiner|exclamation|abbreviation|combining form|prefix|suffix"
    private static let labels = "informal|formal|archaic|literary|dated|historical|technical|humorous|derogatory|Logic|Philosophy|Law|Medicine|Zoology|Botany|Biology|Chemistry|Physics|Mathematics|Music|Grammar|Computing|Geology|Anatomy|Linguistics|Architecture|Military|Nautical"

    /// The first sense in plain words, or nil for a name or an entry this cannot read.
    public static func firstMeaning(_ entry: String) -> String? {
        let text = entry.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let kind = text.range(of: "(?<![\\w’'-])(?:\(kinds))(?![\\w’'-])", options: .regularExpression) else { return nil }
        var sense = String(text[kind.upperBound...])
        // Inflections, usage and pronunciation stand between the part of speech and the meaning.
        strip(#"^\s*(?:\([^)]*\)|\[[^\]]*\]|\|[^|]*\|)"#, from: &sense)
        strip(#"^\s*1\s"#, from: &sense)
        strip(#"^\s*(?:\[[^\]]*\]|(?:\#(labels))\s)"#, from: &sense)
        // The meaning ends at its first example, the next sense, or the next section.
        if let end = sense.range(of: #":\s|\s•|\s\||\s\d+\s|\.\s|\.$|\sORIGIN\b|\sPHRASES\b|\sDERIVATIVES\b"#, options: .regularExpression) {
            sense = String(sense[..<end.lowerBound])
        }
        sense = sense.trimmingCharacters(in: CharacterSet(charactersIn: " ;,.:"))
        return sense.contains(where: \.isLetter) ? sense : nil
    }

    private static func strip(_ pattern: String, from text: inout String) {
        while let range = text.range(of: pattern, options: .regularExpression), !range.isEmpty { text.removeSubrange(range) }
    }
}
