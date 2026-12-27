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
}
