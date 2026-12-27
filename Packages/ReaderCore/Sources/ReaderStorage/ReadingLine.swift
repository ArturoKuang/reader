import Foundation
import ReaderModels

/// The sentence at the top of the page, which is how a reader recognises where they were.
public enum ReadingLine {
    /// `offset` is where the visible text starts, in UTF-16 units.
    public static func at(_ offset: Int, in text: String) -> String? {
        var fallback: String?
        var found: String?
        let whole = text as NSString
        whole.enumerateSubstrings(in: NSRange(location: 0, length: whole.length), options: .bySentences) { sentence, range, _, stop in
            // With only its last words on the page, a sentence is behind the reader.
            guard NSMaxRange(range) - max(offset, range.location) > range.length / 3 else { return }
            let line = NoteLibrary.flowing(sentence ?? "")
            let words = line.split(separator: " ").count
            if words > 3, line.last.map({ ".!?…”\"’')".contains($0) }) == true {
                found = line
                stop.pointee = true
            } else if fallback == nil, words > 1 {
                fallback = line
            }
        }
        return found ?? fallback
    }

    /// The same for a printed page, whose text breaks at every line.
    public static func at(_ offset: Int, onPrintedPage text: String) -> String? {
        let raw = text as NSString
        let joined = NoteEchoes.unwrapped(text)
        // Joining lines adds and drops only spaces and hyphens, so the letters still agree.
        var left = letters(raw.substring(to: min(max(offset, 0), raw.length))).count
        let start = joined.firstIndex { letter in
            guard !letter.isWhitespace, letter != "-" else { return false }
            left -= 1
            return left < 0
        }
        return at((start ?? joined.endIndex).utf16Offset(in: joined), in: joined)
    }

    private static func letters(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "-" } }

    /// Where a line that another device remembers is in this text. Two devices agree on the letters of a page
    /// but not on its spaces, hyphens and ligatures. The start of a long line is enough.
    public static func find(_ line: String, in text: String) -> NSRange? {
        let (letters, at) = spelled(text)
        // The large first letter of a chapter can be somewhere else in the text of one of them.
        for words in [line, String(line.drop { $0.isWhitespace }.drop { !$0.isWhitespace })] {
            let wanted = spelled(words).letters.prefix(80)
            guard let first = wanted.first, letters.count >= wanted.count else { continue }
            for start in 0...(letters.count - wanted.count) where letters[start] == first && letters[start..<(start + wanted.count)] == wanted {
                return NSRange(location: at[start], length: at[start + wanted.count - 1] + 1 - at[start])
            }
        }
        return nil
    }

    /// The UTF-16 letters of a text and where each one is, without what breaks its lines.
    private static func spelled(_ text: String) -> (letters: [UInt16], at: [Int]) {
        var letters: [UInt16] = [], at: [Int] = []
        for (index, unit) in text.utf16.enumerated() {
            if unit == 0x2D || unit == 0xAD || Unicode.Scalar(unit)?.properties.isWhitespace == true { continue }
            // Only the Latin ligatures, such as the single letter "ﬁ", come apart.
            let plain = (0xFB00...0xFB06).contains(unit) ? Array(String(decoding: [unit], as: UTF16.self).precomposedStringWithCompatibilityMapping.utf16) : [unit]
            letters += plain
            at += plain.map { _ in index }
        }
        return (letters, at)
    }
}
