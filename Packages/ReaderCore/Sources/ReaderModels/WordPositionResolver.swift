import Foundation

public struct OutlineRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var page: Int?
    public var cfi: String?
    public var depth: Int

    public init(id: String, title: String, page: Int? = nil, cfi: String? = nil, depth: Int) {
        self.id = id
        self.title = title
        self.page = page
        self.cfi = cfi
        self.depth = depth
    }
}

public extension Array where Element == OutlineRow {
    /// The last entry at or before 1-based `number`. Entries without a page never match.
    func outlineTitle(atPage number: Int) -> String? {
        last { row in row.page.map { $0 <= number } ?? false }?.title
    }
}

public enum WordPositionResolver {
    /// Resolves a word's reading position, using its stored page/CFI when available
    /// and falling back to searching the book text for its context sentence or word.
    public static func resolve(
        _ word: WordEntry,
        bookText: BookText?,
        outline: [OutlineRow]
    ) -> ReadingPosition? {
        let lookup = word.lookups.first
        if let lookup, (lookup.page != nil || (lookup.cfi?.isEmpty == false)) {
            let quote = lookup.sentence.isEmpty ? (lookup.quote.isEmpty ? word.word : lookup.quote) : lookup.sentence
            return ReadingPosition(page: lookup.page, cfi: lookup.cfi, section: lookup.section, quote: quote)
        }

        let targetChapter = lookup?.section.flatMap { ChapterFiles.number(in: $0) }
        let candidates = searchCandidates(for: word, lookup: lookup)

        if let pages = bookText?.pages, !pages.isEmpty {
            let chapterPages: [BookPage]
            if let targetChapter {
                chapterPages = pages.filter { page in
                    page.section.flatMap { ChapterFiles.number(in: $0) } == targetChapter
                }
            } else {
                chapterPages = []
            }
            let searchOrder = chapterPages.isEmpty ? [pages] : [chapterPages, pages]
            for scope in searchOrder {
                for candidate in candidates {
                    if let hit = findCandidate(candidate.needle, wholeWord: candidate.wholeWord, in: scope) {
                        return ReadingPosition(
                            page: hit.page.page ?? (pages.firstIndex(of: hit.page).map { $0 + 1 }),
                            section: hit.page.section ?? lookup?.section,
                            quote: hit.matchedText
                        )
                    }
                }
            }
            if let firstInChapter = chapterPages.first {
                return ReadingPosition(
                    page: firstInChapter.page,
                    section: firstInChapter.section ?? lookup?.section,
                    quote: word.word
                )
            }
        }

        if let targetChapter,
           let outlineRow = outline.first(where: { ChapterFiles.number(in: $0.title) == targetChapter }),
           (outlineRow.page != nil || outlineRow.cfi != nil) {
            return ReadingPosition(page: outlineRow.page, cfi: outlineRow.cfi, section: outlineRow.title, quote: word.word)
        }
        return nil
    }

    public static func sectionByPage(outline: [OutlineRow], count: Int) -> [String?] {
        var sections = [String?](repeating: nil, count: count)
        var current: String?
        var cursor = 0
        let sorted = outline.compactMap { row -> (Int, String)? in
            guard let page = row.page else { return nil }
            return (page, row.title)
        }.sorted { $0.0 < $1.0 }
        for (page, title) in sorted {
            let start = max(page - 1, 0)
            while cursor < start && cursor < count {
                sections[cursor] = current
                cursor += 1
            }
            current = title
        }
        while cursor < count {
            sections[cursor] = current
            cursor += 1
        }
        return sections
    }

    private static func searchCandidates(for word: WordEntry, lookup: LookupEntry?) -> [(needle: String, wholeWord: Bool)] {
        var result: [(String, Bool)] = []
        if let sentence = lookup?.sentence {
            let rawParts = sentence.components(separatedBy: ";")
            let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'‘’"))
            for part in rawParts {
                let cleaned = part.trimmingCharacters(in: trimSet)
                if cleaned.count >= 4 {
                    result.append((cleaned, false))
                }
            }
        }
        let term = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            result.append((term, true))
            result.append((term, false))
        }
        return result
    }

    private static func findCandidate(
        _ needle: String,
        wholeWord: Bool,
        in pages: [BookPage]
    ) -> (page: BookPage, matchedText: String)? {
        let normalizedNeedle = collapseWhitespace(needle).lowercased()
        guard !normalizedNeedle.isEmpty else { return nil }
        let wholeWordRegex: NSRegularExpression?
        if wholeWord {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: needle) + "\\b"
            wholeWordRegex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } else {
            wholeWordRegex = nil
        }
        for page in pages {
            let raw = page.text
            if !wholeWord, let range = raw.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
                return (page, String(raw[range]))
            }
            if let regex = wholeWordRegex,
               let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let range = Range(match.range, in: raw) {
                return (page, String(raw[range]))
            }
            if !wholeWord {
                let collapsed = collapseWhitespace(raw)
                if collapsed.range(of: normalizedNeedle, options: [.caseInsensitive]) != nil {
                    return (page, needle)
                }
            }
        }
        return nil
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
