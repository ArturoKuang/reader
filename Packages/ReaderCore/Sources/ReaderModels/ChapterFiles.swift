import Foundation

public enum ChapterFiles {
    public static func number(in heading: String) -> Int? {
        let lowered = heading.lowercased()
        let markers = ["chapter ", "ch. ", "ch "]
        for marker in markers {
            guard let range = lowered.range(of: marker) else { continue }
            let rest = lowered[range.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            if let value = Int(digits), !digits.isEmpty { return value }
        }
        let trimmed = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLower = trimmed.lowercased()
        if trimmedLower == "introduction" || trimmedLower.hasPrefix("introduction ") || trimmedLower.hasPrefix("introduction:") || trimmedLower == "intro" || trimmedLower.hasPrefix("preface") {
            return 0
        }
        // Numbered chapter headings in PDF outlines, e.g. "10 A Dream of Socrates" or "4. Creation".
        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, let value = Int(digits), value > 0 {
            let afterDigits = trimmed[digits.endIndex...]
            if let first = afterDigits.first, first == " " || first == "." || first == ":" || first == "-" || first == "—" || first == "–" {
                let remainder = afterDigits.drop { $0 == " " || $0 == "." || $0 == ":" || $0 == "-" || $0 == "—" || $0 == "–" || $0 == "·" }
                if remainder.contains(where: \.isLetter) {
                    return value
                }
            }
        }
        return nil
    }

    public static func notesFile(chapter: Int?, bookTitle: String) -> String {
        if let chapter {
            return "Chapter \(chapter).md"
        }
        let trimmed = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Notes" : trimmed
        return title.hasSuffix(".md") ? title : title + ".md"
    }

    /// `book/00-introduction.md` or the first `book/NN*.md` for that chapter.
    public static func chapterTextFile(bookFolder: String, chapter: Int, fs: FileSystem) -> String? {
        let directory = Paths.join(bookFolder, "book")
        guard let names = try? fs.list(directory) else { return nil }
        if chapter == 0 {
            return names.first { $0.hasPrefix("00") }.map { Paths.join("book", $0) }
        }
        let prefix = String(format: "%02d", chapter)
        return names.first { $0.hasPrefix(prefix) }.map { Paths.join("book", $0) }
    }
}
