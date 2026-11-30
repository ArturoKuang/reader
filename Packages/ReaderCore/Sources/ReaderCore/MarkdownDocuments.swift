import Foundation

enum MarkdownText {
    struct RawLine {
        let text: String
        let lineEnding: String
    }

    static func rawLines(_ text: String) -> [RawLine] {
        var result: [RawLine] = []
        let scalars = text.unicodeScalars
        var lineStart = scalars.startIndex
        var idx = scalars.startIndex
        while idx < scalars.endIndex {
            let scalar = scalars[idx]
            if scalar == "\r" {
                let next = scalars.index(after: idx)
                if next < scalars.endIndex, scalars[next] == "\n" {
                    let afterCRLF = scalars.index(after: next)
                    result.append(RawLine(text: String(scalars[lineStart..<idx]), lineEnding: "\r\n"))
                    lineStart = afterCRLF
                    idx = afterCRLF
                } else {
                    result.append(RawLine(text: String(scalars[lineStart..<idx]), lineEnding: "\r"))
                    lineStart = next
                    idx = next
                }
            } else if scalar == "\n" {
                let next = scalars.index(after: idx)
                result.append(RawLine(text: String(scalars[lineStart..<idx]), lineEnding: "\n"))
                lineStart = next
                idx = next
            } else {
                idx = scalars.index(after: idx)
            }
        }
        result.append(RawLine(text: String(scalars[lineStart..<scalars.endIndex]), lineEnding: ""))
        return result
    }

    static func lines(_ text: String) -> [String] {
        rawLines(text).map(\.text)
    }

    static func splitFrontMatterRaw(_ text: String) -> (FrontMatter?, [RawLine], [String]) {
        let all = rawLines(text)
        guard all.first?.text == "---" else {
            return (nil, all, ["Missing front matter"])
        }
        var index = 1
        var fields: [String: String] = [:]
        while index < all.count, all[index].text != "---" {
            let line = all[index].text
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { fields[key] = value }
            }
            index += 1
        }
        if index < all.count, all[index].text == "---" { index += 1 }
        let matter = FrontMatter(
            kind: fields["reader"] ?? "",
            version: Int(fields["version"] ?? "") ?? 1,
            document: fields["document"] ?? "",
            fingerprint: fields["fingerprint"] ?? "",
            pdfID: fields["pdf-id"],
            epubID: fields["epub-id"]
        )
        return (matter, Array(all.dropFirst(index)), [])
    }

    static func splitFrontMatter(_ text: String) -> (FrontMatter?, [String], [String]) {
        let (matter, rawBody, warnings) = splitFrontMatterRaw(text)
        return (matter, rawBody.map(\.text), warnings)
    }

    /// Trims only truly empty (`text.isEmpty`) structural separator lines at the start and end.
    /// Lines containing spaces, tabs, or any other characters are never trimmed.
    static func trimEmptyRawEdges(_ lines: [RawLine]) -> [RawLine] {
        var result = lines
        while let first = result.first, first.text.isEmpty {
            result.removeFirst()
        }
        while let last = result.last, last.text.isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Trims only trailing truly empty (`text.isEmpty`) separator lines while keeping leading blank lines verbatim.
    static func trimTrailingEmptyRawLines(_ lines: [RawLine]) -> [RawLine] {
        var result = lines
        while let last = result.last, last.text.isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Reconstructs raw lines verbatim with zero trimming.
    static func joinRawVerbatim(_ lines: [RawLine]) -> String {
        guard !lines.isEmpty else { return "" }
        var out = ""
        for line in lines {
            out += line.text
            out += line.lineEnding
        }
        return out
    }

    /// Reconstructs raw lines verbatim with structural edge trimming.
    /// When `atEOF` is true, trailing truly-empty lines (such as `\r\n\r\n` at EOF) are preserved
    /// verbatim and only the synthetic final `RawLine("", "")` sentinel is dropped.
    static func joinRawPreserved(_ lines: [RawLine], preserveLeading: Bool = false, atEOF: Bool = false) -> String {
        var result = lines
        if !preserveLeading {
            while let first = result.first, first.text.isEmpty {
                result.removeFirst()
            }
        }
        if atEOF {
            while let last = result.last, last.text.isEmpty && last.lineEnding.isEmpty {
                result.removeLast()
            }
        } else {
            while let last = result.last, last.text.isEmpty {
                result.removeLast()
            }
        }
        return joinRawVerbatim(result)
    }

    /// Reconstructs the original byte range (exact text and line endings) verbatim, trimming empty edges.
    static func joinRawPreservingEndings(_ lines: [RawLine]) -> String {
        joinRawPreserved(lines, preserveLeading: false, atEOF: false)
    }

    /// Reconstructs the original byte range verbatim while preserving leading blank lines after a heading.
    static func joinRawPreservingLeading(_ lines: [RawLine]) -> String {
        joinRawPreserved(lines, preserveLeading: true, atEOF: false)
    }

    /// Consumes trailing lines belonging to a damaged block that contain horizontal whitespace
    /// (such as `" \t\r\n"`), including any intermediate truly-empty lines before them, without
    /// consuming trailing truly-empty separator lines that precede another block or EOF.
    static func consumeTrailingWhitespaceOnlyLines(_ body: [String], index: inout Int) {
        while index < body.count {
            var peek = index
            while peek < body.count, body[peek].isEmpty {
                peek += 1
            }
            if peek < body.count,
               !body[peek].isEmpty,
               body[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                index = peek + 1
            } else {
                break
            }
        }
    }

    /// Consumes trailing horizontal-whitespace lines of a damaged block and, if only truly-empty
    /// lines remain until EOF, consumes those EOF trailing blank lines verbatim as well.
    static func consumeTrailingDamagedLines(_ body: [String], index: inout Int) {
        consumeTrailingWhitespaceOnlyLines(body, index: &index)
        if index < body.count, body[index...].allSatisfy(\.isEmpty) {
            index = body.count
        }
    }

    static func normalizedHeadingEnding(_ ending: String) -> String {
        ending.isEmpty ? "\n" : ending
    }

    static func endsWithLineBreak(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last else { return false }
        return last == "\n" || last == "\r"
    }

    static func renderFrontMatter(_ matter: FrontMatter) -> String {
        var lines = [
            "---",
            "reader: \(matter.kind)",
            "version: \(matter.version)",
            "document: \(matter.document)",
            "fingerprint: \(matter.fingerprint)",
        ]
        if let pdfID = matter.pdfID, !pdfID.isEmpty { lines.append("pdf-id: \(pdfID)") }
        if let epubID = matter.epubID, !epubID.isEmpty { lines.append("epub-id: \(epubID)") }
        lines.append("---")
        return lines.joined(separator: "\n")
    }

    static func blockquote(_ text: String) -> String {
        if text.isEmpty { return ">" }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
    }

    static func headingLocation(page: Int?, section: String?) -> String {
        switch (page, section) {
        case let (page?, section?) where !section.isEmpty:
            return "p. \(page) · \(section)"
        case let (page?, _):
            return "p. \(page)"
        case let (_, section?) where !section.isEmpty:
            return section
        default:
            return "Untitled"
        }
    }

    static func parseHeading(_ heading: String) -> (page: Int?, section: String?) {
        var text = heading
        if text.hasPrefix("## ") { text.removeFirst(3) }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("p. ") {
            let rest = text.dropFirst(3)
            let digits = rest.prefix { $0.isNumber }
            let page = Int(digits)
            var section = rest.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
            if section.hasPrefix("·") {
                section = section.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            return (page, section.isEmpty ? nil : String(section))
        }
        return (nil, text.isEmpty ? nil : text)
    }

    static func knownKeys(_ object: [String: JSONValue], drop: Set<String>) -> [String: JSONValue] {
        object.filter { !drop.contains($0.key) }
    }

    static func trimBlankEdges(_ lines: [String]) -> [String] {
        var result = lines
        while result.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            result.removeFirst()
        }
        while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            result.removeLast()
        }
        return result
    }
}

/// An unreadable or unanchored block from a sidecar Markdown file, kept verbatim across saves.
public struct PreservedSidecarBlock: Equatable, Sendable {
    public var heading: String?
    public var raw: String
    public var headingEnding: String
    public var headingGap: String

    public init(heading: String? = nil, raw: String, headingEnding: String = "\n", headingGap: String = "") {
        self.heading = heading
        self.raw = raw
        self.headingEnding = headingEnding
        self.headingGap = headingGap
    }
}

public struct NotesDocument: Equatable, Sendable {
    public var frontMatter: FrontMatter
    public var notes: [NoteEntry]
    public var warnings: [String]
    public var preservedBlocks: [PreservedSidecarBlock]

    public init(
        frontMatter: FrontMatter,
        notes: [NoteEntry],
        warnings: [String] = [],
        preservedBlocks: [PreservedSidecarBlock] = []
    ) {
        self.frontMatter = frontMatter
        self.notes = notes
        self.warnings = warnings
        self.preservedBlocks = preservedBlocks
    }

    public static func parse(_ text: String) -> NotesDocument {
        let (matter, rawBody, warnings) = MarkdownText.splitFrontMatterRaw(text)
        let body = rawBody.map(\.text)
        var notes: [NoteEntry] = []
        var extraWarnings = warnings
        var preserved: [PreservedSidecarBlock] = []
        var sectionFromHeading: String?
        var pageFromHeading: Int?
        var currentHeadingLine: String?
        var currentHeadingEnding = "\n"
        var headingHasEntry = false
        var headingGapLines: [MarkdownText.RawLine] = []
        var index = 0
        while index < body.count {
            let line = body[index]
            if line.hasPrefix("## ") {
                let parsed = MarkdownText.parseHeading(line)
                pageFromHeading = parsed.page
                sectionFromHeading = parsed.section
                currentHeadingLine = line
                currentHeadingEnding = MarkdownText.normalizedHeadingEnding(rawBody[index].lineEnding)
                headingHasEntry = false
                headingGapLines = []
                index += 1
                continue
            }
            if line.hasPrefix("# ") {
                currentHeadingLine = nil
                headingHasEntry = false
                headingGapLines = []
                index += 1
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if currentHeadingLine != nil && !headingHasEntry {
                    headingGapLines.append(rawBody[index])
                }
                index += 1
                continue
            }
            guard let object = ReaderComment.parse(line: line)?.object else {
                let start = index
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("<!--") {
                    extraWarnings.append("Ignored a note block with no readable reader anchor.")
                    index += 1
                    consumeNoteBlockBody(body, index: &index, afterComment: true)
                } else {
                    extraWarnings.append("Ignored a note block with no reader anchor.")
                    consumeNoteBlockBody(body, index: &index, afterComment: false)
                }
                MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                let preserveEOF = index == rawBody.count && (currentHeadingLine != nil || (notes.isEmpty && preserved.allSatisfy { $0.heading == nil }))
                let raw = MarkdownText.joinRawPreserved(Array(rawBody[start..<index]), atEOF: preserveEOF)
                let gap = headingHasEntry ? "" : MarkdownText.joinRawVerbatim(headingGapLines)
                headingHasEntry = true
                headingGapLines = []
                if !raw.isEmpty {
                    preserved.append(PreservedSidecarBlock(
                        heading: currentHeadingLine,
                        raw: raw,
                        headingEnding: currentHeadingEnding,
                        headingGap: gap
                    ))
                }
                continue
            }
            headingHasEntry = true
            headingGapLines = []
            index += 1
            var quoteLines: [String] = []
            while index < body.count, body[index].hasPrefix(">") {
                var quote = String(body[index].dropFirst())
                if quote.hasPrefix(" ") { quote.removeFirst() }
                quoteLines.append(quote)
                index += 1
            }
            if index < body.count, body[index].trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
            }
            var prose: [String] = []
            while index < body.count {
                let next = body[index]
                let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                if next.hasPrefix("## ") || next.hasPrefix("# ") || nextTrimmed.hasPrefix("<!--") || ReaderComment.parse(line: next) != nil {
                    break
                }
                prose.append(next)
                index += 1
            }
            while prose.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                prose.removeLast()
            }
            notes.append(note(from: object, quoteLines: quoteLines, body: prose.joined(separator: "\n"), headingPage: pageFromHeading, headingSection: sectionFromHeading))
        }
        let front = matter ?? FrontMatter(kind: "notes", document: "", fingerprint: "")
        return NotesDocument(frontMatter: front, notes: notes, warnings: extraWarnings, preservedBlocks: preserved)
    }

    private static func consumeNoteBlockBody(_ body: [String], index: inout Int, afterComment: Bool = false) {
        if afterComment {
            var peek = index
            while peek < body.count, body[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                peek += 1
            }
            if peek < body.count, body[peek].hasPrefix(">") {
                index = peek
            }
        }
        var consumedQuote = false
        while index < body.count, body[index].hasPrefix(">") {
            consumedQuote = true
            index += 1
        }
        if consumedQuote, index < body.count, body[index].isEmpty {
            index += 1
        }
        while index < body.count {
            let next = body[index]
            let trimmed = next.trimmingCharacters(in: .whitespaces)
            if next.hasPrefix("## ") || next.hasPrefix("# ") || trimmed.hasPrefix("<!--") {
                break
            }
            if next.isEmpty {
                var peek = index + 1
                while peek < body.count, body[peek].isEmpty {
                    peek += 1
                }
                if peek >= body.count
                    || body[peek].hasPrefix(">")
                    || body[peek].hasPrefix("## ")
                    || body[peek].hasPrefix("# ")
                    || body[peek].trimmingCharacters(in: .whitespaces).hasPrefix("<!--") {
                    break
                }
            }
            index += 1
        }
    }

    public func render() -> String {
        var out = MarkdownText.renderFrontMatter(frontMatter.withKind("notes"))
        out += "\n\n# Notes · \(frontMatter.displayTitle)\n"
        let headingless = preservedBlocks.filter { $0.heading == nil }
        let headed = preservedBlocks.filter { $0.heading != nil }
        let sorted = notes.sorted { lhs, rhs in
            let lp = lhs.page ?? Int.max
            let rp = rhs.page ?? Int.max
            if lp != rp { return lp < rp }
            return lhs.id < rhs.id
        }
        for (idx, block) in headingless.enumerated() {
            out += "\n" + block.raw
            let hasMore = idx < headingless.count - 1 || !sorted.isEmpty || !headed.isEmpty
            if hasMore && !MarkdownText.endsWithLineBreak(block.raw) { out += "\n" }
        }
        for note in sorted {
            out += "\n## \(MarkdownText.headingLocation(page: note.page, section: note.section))\n"
            out += ReaderComment.render(Self.json(note)) + "\n"
            out += MarkdownText.blockquote(note.quote) + "\n\n"
            if !note.body.isEmpty {
                out += note.body
                if !note.body.hasSuffix("\n") { out += "\n" }
            }
        }
        for (idx, block) in headed.enumerated() {
            let tail = block.headingGap + block.raw
            out += "\n" + block.heading! + block.headingEnding + tail
            if idx < headed.count - 1 && !MarkdownText.endsWithLineBreak(tail) { out += "\n" }
        }
        return out
    }

    private static let dropped: Set<String> = ["id", "page", "cfi", "quote", "prefix", "suffix", "section", "created", "updated", "ai", "provider", "scope"]

    private static func note(from object: [String: JSONValue], quoteLines: [String], body: String, headingPage: Int?, headingSection: String?) -> NoteEntry {
        let quoted = quoteLines.joined(separator: "\n")
        return NoteEntry(
            id: object["id"]?.string ?? IDs.make("n"),
            page: object["page"]?.int ?? headingPage,
            cfi: object["cfi"]?.string,
            quote: object["quote"]?.string ?? quoted,
            prefix: object["prefix"]?.string ?? "",
            suffix: object["suffix"]?.string ?? "",
            section: object["section"]?.string ?? headingSection,
            created: object["created"]?.string,
            updated: object["updated"]?.string,
            ai: object["ai"]?.bool ?? false,
            provider: object["provider"]?.string,
            scope: object["scope"]?.string ?? "passage",
            body: body.trimmingCharacters(in: .whitespacesAndNewlines),
            extras: MarkdownText.knownKeys(object, drop: dropped)
        )
    }

    private static func json(_ note: NoteEntry) -> JSONValue {
        var object = note.extras
        object["id"] = .string(note.id)
        if let page = note.page { object["page"] = .number(Double(page)) }
        if let cfi = note.cfi { object["cfi"] = .string(cfi) }
        object["quote"] = .string(note.quote)
        object["prefix"] = .string(note.prefix)
        object["suffix"] = .string(note.suffix)
        if let section = note.section { object["section"] = .string(section) }
        if let created = note.created { object["created"] = .string(created) }
        if let updated = note.updated { object["updated"] = .string(updated) }
        if note.ai { object["ai"] = .bool(true) }
        if let provider = note.provider { object["provider"] = .string(provider) }
        if note.scope != "passage" { object["scope"] = .string(note.scope) }
        return .object(object)
    }
}

public struct HighlightsDocument: Equatable, Sendable {
    public var frontMatter: FrontMatter
    public var highlights: [HighlightEntry]
    public var warnings: [String]
    public var preservedBlocks: [PreservedSidecarBlock]

    public init(
        frontMatter: FrontMatter,
        highlights: [HighlightEntry],
        warnings: [String] = [],
        preservedBlocks: [PreservedSidecarBlock] = []
    ) {
        self.frontMatter = frontMatter
        self.highlights = highlights
        self.warnings = warnings
        self.preservedBlocks = preservedBlocks
    }

    /// Same passage on the same page or CFI. A second highlight of that range is a duplicate.
    public func containsSameRange(quote: String, page: Int?, cfi: String?) -> Bool {
        highlights.contains { $0.quote == quote && $0.page == page && $0.cfi == cfi }
    }

    /// Drops one highlight. The next `render()` omits it from `highlights.md`.
    public mutating func removeHighlight(id: String) -> HighlightEntry? {
        guard let index = highlights.firstIndex(where: { $0.id == id }) else { return nil }
        return highlights.remove(at: index)
    }

    public static func parse(_ text: String) -> HighlightsDocument {
        let (matter, rawBody, warnings) = MarkdownText.splitFrontMatterRaw(text)
        let body = rawBody.map(\.text)
        var highlights: [HighlightEntry] = []
        var extra = warnings
        var preserved: [PreservedSidecarBlock] = []
        var headingPage: Int?
        var headingSection: String?
        var currentHeadingLine: String?
        var currentHeadingEnding = "\n"
        var headingHasEntry = false
        var headingGapLines: [MarkdownText.RawLine] = []
        var index = 0
        while index < body.count {
            let line = body[index]
            if line.hasPrefix("## ") {
                let parsed = MarkdownText.parseHeading(line)
                headingPage = parsed.page
                headingSection = parsed.section
                currentHeadingLine = line
                currentHeadingEnding = MarkdownText.normalizedHeadingEnding(rawBody[index].lineEnding)
                headingHasEntry = false
                headingGapLines = []
                index += 1
                continue
            }
            if line.hasPrefix("# ") {
                currentHeadingLine = nil
                headingHasEntry = false
                headingGapLines = []
                index += 1
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if currentHeadingLine != nil && !headingHasEntry {
                    headingGapLines.append(rawBody[index])
                }
                index += 1
                continue
            }
            guard let object = ReaderComment.parse(line: line)?.object else {
                let start = index
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("<!--") {
                    extra.append("Ignored a highlight block with no readable reader anchor.")
                    index += 1
                    var peek = index
                    while peek < body.count, body[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                        peek += 1
                    }
                    if peek < body.count, body[peek].hasPrefix(">") {
                        index = peek
                    }
                    while index < body.count, body[index].hasPrefix(">") {
                        index += 1
                    }
                    MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                } else if line.hasPrefix(">") {
                    extra.append("Ignored a highlight block with no reader anchor.")
                    while index < body.count, body[index].hasPrefix(">") {
                        index += 1
                    }
                    MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                } else {
                    extra.append("Ignored a highlight block with no reader anchor.")
                    while index < body.count {
                        let next = body[index]
                        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                        if next.isEmpty || next.hasPrefix("# ") || next.hasPrefix("## ") || next.hasPrefix(">") || nextTrimmed.hasPrefix("<!--") {
                            break
                        }
                        index += 1
                    }
                    MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                }
                let preserveEOF = index == rawBody.count && (currentHeadingLine != nil || (highlights.isEmpty && preserved.allSatisfy { $0.heading == nil }))
                let raw = MarkdownText.joinRawPreserved(Array(rawBody[start..<index]), atEOF: preserveEOF)
                let gap = headingHasEntry ? "" : MarkdownText.joinRawVerbatim(headingGapLines)
                headingHasEntry = true
                headingGapLines = []
                if !raw.isEmpty {
                    preserved.append(PreservedSidecarBlock(
                        heading: currentHeadingLine,
                        raw: raw,
                        headingEnding: currentHeadingEnding,
                        headingGap: gap
                    ))
                }
                continue
            }
            let commentStart = index
            index += 1
            var quoteLines: [String] = []
            while index < body.count, body[index].hasPrefix(">") {
                var quote = String(body[index].dropFirst())
                if quote.hasPrefix(" ") { quote.removeFirst() }
                quoteLines.append(quote)
                index += 1
            }
            guard let color = object["color"]?.int, HighlightPalette.isValid(color) else {
                extra.append("Ignored a highlight with a missing or invalid color.")
                if quoteLines.isEmpty {
                    var peek = index
                    while peek < body.count, body[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                        peek += 1
                    }
                    if peek < body.count, body[peek].hasPrefix(">") {
                        index = peek
                        while index < body.count, body[index].hasPrefix(">") {
                            index += 1
                        }
                    }
                }
                MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                let preserveEOF = index == rawBody.count && (currentHeadingLine != nil || (highlights.isEmpty && preserved.allSatisfy { $0.heading == nil }))
                let raw = MarkdownText.joinRawPreserved(Array(rawBody[commentStart..<index]), atEOF: preserveEOF)
                let gap = headingHasEntry ? "" : MarkdownText.joinRawVerbatim(headingGapLines)
                headingHasEntry = true
                headingGapLines = []
                if !raw.isEmpty {
                    preserved.append(PreservedSidecarBlock(
                        heading: currentHeadingLine,
                        raw: raw,
                        headingEnding: currentHeadingEnding,
                        headingGap: gap
                    ))
                }
                continue
            }
            headingHasEntry = true
            headingGapLines = []
            highlights.append(highlight(from: object, color: color, quoteLines: quoteLines, headingPage: headingPage, headingSection: headingSection))
        }
        let front = matter ?? FrontMatter(kind: "highlights", document: "", fingerprint: "")
        return HighlightsDocument(frontMatter: front, highlights: highlights, warnings: extra, preservedBlocks: preserved)
    }

    public func render() -> String {
        var out = MarkdownText.renderFrontMatter(frontMatter.withKind("highlights"))
        out += "\n\n# Highlights · \(frontMatter.displayTitle)\n"
        let headingless = preservedBlocks.filter { $0.heading == nil }
        let headed = preservedBlocks.filter { $0.heading != nil }
        let sorted = highlights.sorted { lhs, rhs in
            let lp = lhs.page ?? Int.max
            let rp = rhs.page ?? Int.max
            if lp != rp { return lp < rp }
            return lhs.id < rhs.id
        }
        for (idx, block) in headingless.enumerated() {
            out += "\n" + block.raw
            let hasMore = idx < headingless.count - 1 || !sorted.isEmpty || !headed.isEmpty
            if hasMore && !MarkdownText.endsWithLineBreak(block.raw) { out += "\n" }
        }
        var lastHeading: String?
        for highlight in sorted {
            let heading = MarkdownText.headingLocation(page: highlight.page, section: highlight.section)
            let headingLine = "## \(heading)"
            if headingLine != lastHeading {
                out += "\n\(headingLine)\n"
                lastHeading = headingLine
            }
            out += ReaderComment.render(Self.json(highlight)) + "\n"
            out += MarkdownText.blockquote(highlight.quote) + "\n"
        }
        for (idx, block) in headed.enumerated() {
            let tail = block.headingGap + block.raw
            out += "\n" + block.heading! + block.headingEnding + tail
            if idx < headed.count - 1 && !MarkdownText.endsWithLineBreak(tail) { out += "\n" }
        }
        return out
    }

    private static let dropped: Set<String> = ["id", "color", "page", "cfi", "quote", "prefix", "suffix", "section", "rects", "note"]

    private static func highlight(from object: [String: JSONValue], color: Int, quoteLines: [String], headingPage: Int?, headingSection: String?) -> HighlightEntry {
        var rects: [[Double]] = []
        if let rows = object["rects"]?.array {
            for row in rows {
                if let values = row.array?.compactMap(\.double) {
                    rects.append(values)
                }
            }
        }
        return HighlightEntry(
            id: object["id"]?.string ?? IDs.make("h"),
            color: color,
            page: object["page"]?.int ?? headingPage,
            cfi: object["cfi"]?.string,
            quote: object["quote"]?.string ?? quoteLines.joined(separator: "\n"),
            prefix: object["prefix"]?.string ?? "",
            suffix: object["suffix"]?.string ?? "",
            section: object["section"]?.string ?? headingSection,
            rects: rects,
            noteID: object["note"]?.string,
            extras: MarkdownText.knownKeys(object, drop: dropped)
        )
    }

    private static func json(_ highlight: HighlightEntry) -> JSONValue {
        var object = highlight.extras
        object["id"] = .string(highlight.id)
        object["color"] = .number(Double(highlight.color))
        if let page = highlight.page { object["page"] = .number(Double(page)) }
        if let cfi = highlight.cfi { object["cfi"] = .string(cfi) }
        object["quote"] = .string(highlight.quote)
        object["prefix"] = .string(highlight.prefix)
        object["suffix"] = .string(highlight.suffix)
        if let section = highlight.section { object["section"] = .string(section) }
        if !highlight.rects.isEmpty {
            object["rects"] = .array(highlight.rects.map { row in .array(row.map { .number($0) }) })
        }
        if let noteID = highlight.noteID { object["note"] = .string(noteID) }
        return .object(object)
    }
}

public struct WordsDocument: Equatable, Sendable {
    public var frontMatter: FrontMatter
    public var words: [WordEntry]
    public var warnings: [String]
    public var preservedBlocks: [PreservedSidecarBlock]
    public var preservedSightings: [String: [String]]

    public init(
        frontMatter: FrontMatter,
        words: [WordEntry],
        warnings: [String] = [],
        preservedBlocks: [PreservedSidecarBlock] = [],
        preservedSightings: [String: [String]] = [:]
    ) {
        self.frontMatter = frontMatter
        self.words = words
        self.warnings = warnings
        self.preservedBlocks = preservedBlocks
        self.preservedSightings = preservedSightings
    }

    public static func parse(_ text: String) -> WordsDocument {
        let (matter, rawBody, warnings) = MarkdownText.splitFrontMatterRaw(text)
        var words: [WordEntry] = []
        var extra = warnings
        var preserved: [PreservedSidecarBlock] = []
        var preservedSightings: [String: [String]] = [:]
        let chunks = splitSections(rawBody)
        for (chunkIdx, chunk) in chunks.enumerated() {
            let isLastChunk = chunkIdx == chunks.count - 1
            guard chunk.heading.hasPrefix("## ") else {
                let preserveEOF = isLastChunk && words.isEmpty && preserved.allSatisfy { $0.heading == nil }
                let raw = MarkdownText.joinRawPreserved(chunk.lines, atEOF: preserveEOF)
                if !raw.isEmpty {
                    extra.append("Ignored a word block with no reader anchor.")
                    preserved.append(PreservedSidecarBlock(heading: nil, raw: raw))
                }
                continue
            }
            let word = String(chunk.heading.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            var sightings: [String] = []
            let allowSightingEOF = isLastChunk && preserved.allSatisfy { $0.heading == nil }
            if let entry = parseWord(word, rawLines: chunk.lines, allowTrailingEOF: allowSightingEOF, warnings: &extra, preservedSightings: &sightings) {
                words.append(entry)
                if !sightings.isEmpty {
                    preservedSightings[entry.id, default: []].append(contentsOf: sightings)
                }
            } else {
                let raw = MarkdownText.joinRawPreserved(chunk.lines, preserveLeading: true, atEOF: isLastChunk)
                preserved.append(PreservedSidecarBlock(heading: chunk.heading, raw: raw, headingEnding: chunk.headingEnding))
            }
        }
        let front = matter ?? FrontMatter(kind: "words", document: "", fingerprint: "")
        return WordsDocument(
            frontMatter: front,
            words: words,
            warnings: extra,
            preservedBlocks: preserved,
            preservedSightings: preservedSightings
        )
    }

    public func render() -> String {
        var out = MarkdownText.renderFrontMatter(frontMatter.withKind("words"))
        out += "\n\n# Words · \(frontMatter.displayTitle)\n"
        let headingless = preservedBlocks.filter { $0.heading == nil }
        let headed = preservedBlocks.filter { $0.heading != nil }
        let sorted = words.sorted { lhs, rhs in
            let lp = lhs.lookups.first?.page ?? Int.max
            let rp = rhs.lookups.first?.page ?? Int.max
            if lp != rp { return lp < rp }
            return lhs.word.localizedCaseInsensitiveCompare(rhs.word) == .orderedAscending
        }
        for (idx, block) in headingless.enumerated() {
            out += "\n" + block.raw
            let hasMore = idx < headingless.count - 1 || !sorted.isEmpty || !headed.isEmpty
            if hasMore && !MarkdownText.endsWithLineBreak(block.raw) { out += "\n" }
        }
        for (wordIdx, word) in sorted.enumerated() {
            out += "\n## \(word.word)\n"
            out += ReaderComment.render(Self.metaJSON(word)) + "\n"
            out += word.definition.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            if let explanation = word.explanation, !explanation.isEmpty {
                let provider = word.explanationProvider ?? "AI"
                out += "\nIn context (\(provider)): \(explanation)\n"
            }
            for lookup in word.lookups {
                out += "\n- \(Self.bullet(word: word.word, lookup: lookup))\n"
                out += "  " + ReaderComment.render(Self.lookupJSON(lookup)) + "\n"
            }
            if let extras = preservedSightings[word.id] {
                for (sightingIdx, raw) in extras.enumerated() {
                    out += "\n" + raw
                    let hasMore = sightingIdx < extras.count - 1 || wordIdx < sorted.count - 1 || !headed.isEmpty
                    if hasMore && !MarkdownText.endsWithLineBreak(raw) { out += "\n" }
                }
            }
        }
        for (idx, block) in headed.enumerated() {
            let tail = block.headingGap + block.raw
            out += "\n" + block.heading! + block.headingEnding
            if !tail.isEmpty {
                out += tail
                if idx < headed.count - 1 && !MarkdownText.endsWithLineBreak(tail) { out += "\n" }
            }
        }
        return out
    }

    private struct Section {
        var heading: String
        var headingEnding: String
        var lines: [MarkdownText.RawLine]
    }

    private static func splitSections(_ lines: [MarkdownText.RawLine]) -> [Section] {
        var sections: [Section] = []
        var current: Section?
        for line in lines {
            if line.text.hasPrefix("## ") {
                if let current { sections.append(current) }
                current = Section(
                    heading: line.text,
                    headingEnding: MarkdownText.normalizedHeadingEnding(line.lineEnding),
                    lines: []
                )
            } else if line.text.hasPrefix("# ") {
                continue
            } else {
                if current == nil { current = Section(heading: "", headingEnding: "\n", lines: []) }
                current?.lines.append(line)
            }
        }
        if let current { sections.append(current) }
        return sections
    }

    private static func parseWord(_ word: String, rawLines: [MarkdownText.RawLine], allowTrailingEOF: Bool, warnings: inout [String], preservedSightings: inout [String]) -> WordEntry? {
        let lines = rawLines.map(\.text)
        var meta: [String: JSONValue]?
        var lookups: [LookupEntry] = []
        var prose: [String] = []
        var preMetaSightings: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let object = ReaderComment.parse(line: line)?.object {
                if object["lookup"] != nil || (meta != nil && object["quote"] != nil && object["id"] == nil) {
                    lookups.append(lookup(from: object, bullet: previousBullet(lines, index: index)))
                } else if meta == nil {
                    meta = object
                } else {
                    lookups.append(lookup(from: object, bullet: previousBullet(lines, index: index)))
                }
                index += 1
                continue
            }
            if trimmed.hasPrefix("- ") && !followingComment(lines, index: index) {
                let start = index
                warnings.append("Ignored a word sighting with no reader anchor: \(trimmed)")
                index += 1
                var peek = index
                while peek < lines.count, lines[peek].trimmingCharacters(in: .whitespaces).isEmpty {
                    peek += 1
                }
                if peek < lines.count, lines[peek].trimmingCharacters(in: .whitespaces).hasPrefix("<!--") {
                    index = peek + 1
                }
                MarkdownText.consumeTrailingDamagedLines(lines, index: &index)
                let raw = MarkdownText.joinRawPreserved(Array(rawLines[start..<index]), atEOF: allowTrailingEOF && index == rawLines.count)
                if !raw.isEmpty {
                    preservedSightings.append(raw)
                }
                continue
            }
            if trimmed.hasPrefix("<!--") {
                let start = index
                index += 1
                MarkdownText.consumeTrailingDamagedLines(lines, index: &index)
                let raw = MarkdownText.joinRawPreserved(Array(rawLines[start..<index]), atEOF: allowTrailingEOF && index == rawLines.count)
                if meta != nil {
                    warnings.append("Ignored a malformed reader anchor in \(word).")
                    if !raw.isEmpty {
                        preservedSightings.append(raw)
                    }
                } else if !raw.isEmpty {
                    preMetaSightings.append(raw)
                }
                continue
            }
            if !trimmed.hasPrefix("- ") {
                prose.append(line)
            }
            index += 1
        }
        guard let meta else {
            warnings.append("Ignored \(word): the entry has no reader anchor.")
            return nil
        }
        if !preMetaSightings.isEmpty {
            for raw in preMetaSightings {
                warnings.append("Ignored a malformed reader anchor in \(word).")
                preservedSightings.append(raw)
            }
        }
        let (definition, explanation, provider) = splitProse(prose)
        let dropped: Set<String> = ["id", "learned", "pronunciation", "partOfSpeech"]
        return WordEntry(
            id: meta["id"]?.string ?? "w_\(word)",
            word: word,
            definition: definition,
            explanation: explanation,
            explanationProvider: provider,
            pronunciation: meta["pronunciation"]?.string,
            partOfSpeech: meta["partOfSpeech"]?.string,
            learned: meta["learned"]?.bool ?? false,
            lookups: lookups,
            extras: MarkdownText.knownKeys(meta, drop: dropped)
        )
    }

    private static func followingComment(_ lines: [String], index: Int) -> Bool {
        var next = index + 1
        while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty {
            next += 1
        }
        guard next < lines.count else { return false }
        return ReaderComment.parse(line: lines[next]) != nil
    }

    private static func previousBullet(_ lines: [String], index: Int) -> String? {
        var previous = index - 1
        while previous >= 0, lines[previous].trimmingCharacters(in: .whitespaces).isEmpty {
            previous -= 1
        }
        guard previous >= 0 else { return nil }
        let line = lines[previous].trimmingCharacters(in: .whitespaces)
        return line.hasPrefix("- ") ? line : nil
    }

    private static func splitProse(_ lines: [String]) -> (String, String?, String?) {
        var definition: [String] = []
        var explanation: String?
        var provider: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("In context ("), let close = trimmed.firstIndex(of: ")") {
                let name = trimmed[trimmed.index(trimmed.startIndex, offsetBy: "In context (".count)..<close]
                provider = String(name)
                var rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix(":") { rest = rest.dropFirst().trimmingCharacters(in: .whitespaces) }
                explanation = String(rest)
            } else if !trimmed.isEmpty {
                definition.append(trimmed)
            }
        }
        return (definition.joined(separator: "\n"), explanation, provider)
    }

    private static func lookup(from object: [String: JSONValue], bullet: String?) -> LookupEntry {
        let parsed = bullet.flatMap(parseBullet)
        let dropped: Set<String> = ["lookup", "id", "page", "cfi", "quote", "prefix", "suffix", "section", "sentence", "date"]
        return LookupEntry(
            id: object["lookup"]?.string ?? object["id"]?.string ?? IDs.make("l"),
            page: object["page"]?.int ?? parsed?.page,
            cfi: object["cfi"]?.string,
            section: object["section"]?.string ?? parsed?.section,
            quote: object["quote"]?.string ?? "",
            prefix: object["prefix"]?.string ?? "",
            suffix: object["suffix"]?.string ?? "",
            sentence: object["sentence"]?.string ?? parsed?.sentence ?? "",
            date: object["date"]?.string ?? parsed?.date ?? "",
            extras: MarkdownText.knownKeys(object, drop: dropped)
        )
    }

    private struct Bullet {
        var page: Int?
        var section: String?
        var date: String
        var sentence: String
    }

    private static func parseBullet(_ line: String) -> Bullet? {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("- ") else { return nil }
        text.removeFirst(2)
        var sentence = ""
        if let range = text.range(of: " · \"", options: .backwards) {
            sentence = String(text[range.upperBound...])
            if sentence.hasSuffix("\"") { sentence.removeLast() }
            sentence = sentence.replacingOccurrences(of: "**", with: "")
            text = String(text[..<range.lowerBound])
        }
        let parts = text.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        var page: Int?
        var section: String?
        var date = ""
        if let first = parts.first, first.hasPrefix("p. ") {
            page = Int(first.dropFirst(3).prefix { $0.isNumber })
        }
        if parts.count >= 3 {
            section = parts[1]
            date = parts[2]
        } else if parts.count == 2 {
            date = parts[1]
        }
        return Bullet(page: page, section: section, date: date, sentence: sentence)
    }

    private static func bullet(word: String, lookup: LookupEntry) -> String {
        let location: String
        if let page = lookup.page {
            location = "p. \(page)"
        } else if let cfi = lookup.cfi {
            location = cfi
        } else {
            location = "unknown"
        }
        let section = lookup.section ?? ""
        let date = displayDate(lookup.date)
        let sentence = lookup.sentence.isEmpty ? emphasized(word: word, lookup: lookup) : emphasize(word: lookup.quote.isEmpty ? word : lookup.quote, in: lookup.sentence)
        var pieces = [location]
        if !section.isEmpty { pieces.append(section) }
        if !date.isEmpty { pieces.append(date) }
        pieces.append("\"\(sentence)\"")
        return pieces.joined(separator: " · ")
    }

    private static func emphasized(word: String, lookup: LookupEntry) -> String {
        let sentence = lookup.prefix + (lookup.quote.isEmpty ? word : lookup.quote) + lookup.suffix
        return emphasize(word: lookup.quote.isEmpty ? word : lookup.quote, in: sentence)
    }

    private static func emphasize(word: String, in sentence: String) -> String {
        guard !word.isEmpty, let range = sentence.range(of: word) else { return sentence }
        return sentence.replacingCharacters(in: range, with: "**\(word)**")
    }

    static func displayDate(_ raw: String) -> String {
        if raw.count >= 16, raw.contains("T") {
            let date = raw.prefix(10)
            let time = raw.dropFirst(11).prefix(5)
            return "\(date) \(time)"
        }
        return raw
    }

    private static func metaJSON(_ word: WordEntry) -> JSONValue {
        var object = word.extras
        object["id"] = .string(word.id)
        object["learned"] = .bool(word.learned)
        if let pronunciation = word.pronunciation { object["pronunciation"] = .string(pronunciation) }
        if let part = word.partOfSpeech { object["partOfSpeech"] = .string(part) }
        return .object(object)
    }

    private static func lookupJSON(_ lookup: LookupEntry) -> JSONValue {
        var object = lookup.extras
        object["lookup"] = .string(lookup.id)
        if let page = lookup.page { object["page"] = .number(Double(page)) }
        if let cfi = lookup.cfi { object["cfi"] = .string(cfi) }
        object["quote"] = .string(lookup.quote)
        object["prefix"] = .string(lookup.prefix)
        object["suffix"] = .string(lookup.suffix)
        if let section = lookup.section { object["section"] = .string(section) }
        if !lookup.sentence.isEmpty { object["sentence"] = .string(lookup.sentence) }
        if !lookup.date.isEmpty { object["date"] = .string(lookup.date) }
        return .object(object)
    }
}

public struct MarksDocument: Equatable, Sendable {
    public var frontMatter: FrontMatter
    public var marks: [MarkEntry]
    public var warnings: [String]
    public var preservedBlocks: [PreservedSidecarBlock]

    public init(
        frontMatter: FrontMatter,
        marks: [MarkEntry],
        warnings: [String] = [],
        preservedBlocks: [PreservedSidecarBlock] = []
    ) {
        self.frontMatter = frontMatter
        self.marks = marks
        self.warnings = warnings
        self.preservedBlocks = preservedBlocks
    }

    private static let dropped: Set<String> = [
        "id", "symbol", "scope", "page", "scrollY", "zoom", "pdfX", "pdfY",
        "cfi", "section", "quote", "prefix", "suffix",
        "bookFingerprint", "bookPath", "document", "setAt",
    ]

    public static func parse(_ text: String, forcedScope: MarkScope? = nil) -> MarksDocument {
        let (matter, rawBody, warnings) = MarkdownText.splitFrontMatterRaw(text)
        let body = rawBody.map(\.text)
        var marks: [MarkEntry] = []
        var extra = warnings
        var preserved: [PreservedSidecarBlock] = []
        var inSection = false
        var sectionHeading: String?
        var sectionHeadingEnding = "\n"
        var sectionRawLines: [MarkdownText.RawLine] = []
        var sectionInvalidBlocks: [(lines: [MarkdownText.RawLine], atEOF: Bool)] = []
        var sectionHasMark = false
        var sectionWarned = false
        var sectionHasNonBlank = false

        func finishSection(atEOF: Bool) {
            guard inSection else { return }
            if !sectionHasMark {
                if !sectionWarned && sectionHasNonBlank {
                    extra.append("Ignored a mark block with no reader anchor.")
                }
                let hasContent = sectionRawLines.contains { !$0.text.isEmpty }
                let raw = hasContent ? MarkdownText.joinRawPreserved(sectionRawLines, preserveLeading: true, atEOF: atEOF) : ""
                if !raw.isEmpty {
                    preserved.append(PreservedSidecarBlock(heading: sectionHeading, raw: raw, headingEnding: sectionHeadingEnding))
                }
            } else if !sectionInvalidBlocks.isEmpty {
                for (blockIdx, block) in sectionInvalidBlocks.enumerated() {
                    let preserveEOF = atEOF && block.atEOF && blockIdx == sectionInvalidBlocks.count - 1
                    let raw = MarkdownText.joinRawPreserved(block.lines, atEOF: preserveEOF)
                    if !raw.isEmpty {
                        preserved.append(PreservedSidecarBlock(
                            heading: sectionHeading,
                            raw: raw,
                            headingEnding: sectionHeadingEnding
                        ))
                    }
                }
            }
        }

        var index = 0
        while index < body.count {
            let line = body[index]
            let rawLine = rawBody[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                finishSection(atEOF: false)
                inSection = true
                sectionHeading = line
                sectionHeadingEnding = MarkdownText.normalizedHeadingEnding(rawLine.lineEnding)
                sectionRawLines = []
                sectionInvalidBlocks = []
                sectionHasMark = false
                sectionWarned = false
                sectionHasNonBlank = false
                index += 1
                continue
            }
            if line.hasPrefix("# ") {
                index += 1
                continue
            }
            if trimmed.isEmpty {
                if inSection { sectionRawLines.append(rawLine) }
                index += 1
                continue
            }
            if let object = ReaderComment.parse(line: line)?.object {
                guard let symbol = object["symbol"]?.string, !symbol.isEmpty else {
                    extra.append("Ignored a mark with no symbol.")
                    sectionWarned = true
                    let start = index
                    index += 1
                    MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                    let slice = Array(rawBody[start..<index])
                    if inSection {
                        sectionRawLines.append(contentsOf: slice)
                        sectionInvalidBlocks.append((slice, index == rawBody.count))
                    } else {
                        let preserveEOF = index == rawBody.count && marks.isEmpty && preserved.allSatisfy { $0.heading == nil }
                        let raw = MarkdownText.joinRawPreserved(slice, atEOF: preserveEOF)
                        if !raw.isEmpty {
                            preserved.append(PreservedSidecarBlock(heading: nil, raw: raw))
                        }
                    }
                    continue
                }
                let scope = forcedScope ?? (object["scope"]?.string == "global" ? .global : MarkScope.forSymbol(symbol))
                let position = ReadingPosition(
                    page: object["page"]?.int,
                    scrollY: object["scrollY"]?.double,
                    zoom: object["zoom"]?.double,
                    pdfX: object["pdfX"]?.double,
                    pdfY: object["pdfY"]?.double,
                    cfi: object["cfi"]?.string,
                    section: object["section"]?.string,
                    quote: object["quote"]?.string,
                    prefix: object["prefix"]?.string,
                    suffix: object["suffix"]?.string
                )
                marks.append(MarkEntry(
                    id: object["id"]?.string ?? "m_\(symbol)",
                    symbol: symbol,
                    scope: scope,
                    position: position,
                    bookFingerprint: object["bookFingerprint"]?.string,
                    bookPath: object["bookPath"]?.string,
                    documentTitle: object["document"]?.string,
                    setAt: object["setAt"]?.string ?? "",
                    extras: MarkdownText.knownKeys(object, drop: dropped)
                ))
                sectionHasMark = true
                index += 1
                continue
            }
            if trimmed.hasPrefix("<!--") {
                extra.append("Ignored a mark block with no readable reader anchor.")
                sectionWarned = true
                let start = index
                index += 1
                MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                let slice = Array(rawBody[start..<index])
                if inSection {
                    sectionRawLines.append(contentsOf: slice)
                    sectionInvalidBlocks.append((slice, index == rawBody.count))
                } else {
                    let preserveEOF = index == rawBody.count && marks.isEmpty && preserved.allSatisfy { $0.heading == nil }
                    let raw = MarkdownText.joinRawPreserved(slice, atEOF: preserveEOF)
                    if !raw.isEmpty {
                        preserved.append(PreservedSidecarBlock(heading: nil, raw: raw))
                    }
                }
                continue
            }
            if inSection {
                sectionHasNonBlank = true
                sectionRawLines.append(rawLine)
                index += 1
            } else {
                let start = index
                extra.append("Ignored a mark block with no reader anchor.")
                while index < body.count {
                    let next = body[index]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if next.isEmpty || next.hasPrefix("# ") || next.hasPrefix("## ") || nextTrimmed.hasPrefix("<!--") {
                        break
                    }
                    index += 1
                }
                MarkdownText.consumeTrailingDamagedLines(body, index: &index)
                let preserveEOF = index == rawBody.count && marks.isEmpty && preserved.allSatisfy { $0.heading == nil }
                let raw = MarkdownText.joinRawPreserved(Array(rawBody[start..<index]), atEOF: preserveEOF)
                if !raw.isEmpty {
                    preserved.append(PreservedSidecarBlock(heading: nil, raw: raw))
                }
            }
        }
        finishSection(atEOF: true)
        let front = matter ?? FrontMatter(kind: "marks", document: "", fingerprint: "")
        return MarksDocument(frontMatter: front, marks: marks, warnings: extra, preservedBlocks: preserved)
    }

    public func render() -> String {
        var out = MarkdownText.renderFrontMatter(frontMatter.withKind("marks"))
        let title = frontMatter.document == "global" ? "All books" : frontMatter.displayTitle
        out += "\n\n# Marks · \(title)\n"
        let headingless = preservedBlocks.filter { $0.heading == nil }
        let headed = preservedBlocks.filter { $0.heading != nil }
        let sorted = marks.sorted { $0.symbol < $1.symbol }
        for (idx, block) in headingless.enumerated() {
            out += "\n" + block.raw
            let hasMore = idx < headingless.count - 1 || !sorted.isEmpty || !headed.isEmpty
            if hasMore && !MarkdownText.endsWithLineBreak(block.raw) { out += "\n" }
        }
        for mark in sorted {
            out += "\n## \(mark.symbol)\n"
            out += ReaderComment.render(Self.json(mark)) + "\n"
            if let quote = mark.position.quote, !quote.isEmpty {
                out += MarkdownText.blockquote(quote) + "\n"
            }
            out += "\n\(MarkdownText.headingLocation(page: mark.position.page, section: mark.position.section))\n"
        }
        for (idx, block) in headed.enumerated() {
            let tail = block.headingGap + block.raw
            out += "\n" + block.heading! + block.headingEnding + tail
            if idx < headed.count - 1 && !MarkdownText.endsWithLineBreak(tail) { out += "\n" }
        }
        return out
    }

    private static func json(_ mark: MarkEntry) -> JSONValue {
        var object = mark.extras
        object["id"] = .string(mark.id)
        object["symbol"] = .string(mark.symbol)
        object["scope"] = .string(mark.scope.rawValue)
        let position = mark.position
        if let page = position.page { object["page"] = .number(Double(page)) }
        if let scrollY = position.scrollY { object["scrollY"] = .number(scrollY) }
        if let zoom = position.zoom { object["zoom"] = .number(zoom) }
        if let pdfX = position.pdfX { object["pdfX"] = .number(pdfX) }
        if let pdfY = position.pdfY { object["pdfY"] = .number(pdfY) }
        if let cfi = position.cfi { object["cfi"] = .string(cfi) }
        if let section = position.section { object["section"] = .string(section) }
        if let quote = position.quote { object["quote"] = .string(quote) }
        if let prefix = position.prefix { object["prefix"] = .string(prefix) }
        if let suffix = position.suffix { object["suffix"] = .string(suffix) }
        if let fingerprint = mark.bookFingerprint { object["bookFingerprint"] = .string(fingerprint) }
        if let path = mark.bookPath { object["bookPath"] = .string(path) }
        if let title = mark.documentTitle { object["document"] = .string(title) }
        if !mark.setAt.isEmpty { object["setAt"] = .string(mark.setAt) }
        return .object(object)
    }
}
