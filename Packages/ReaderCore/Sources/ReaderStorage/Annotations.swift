import Foundation
import ReaderModels
import ReaderFormats

public struct AnnotationAnchor: Equatable, Sendable {
    public var text: String
    public var page: Int?
    public var cfi: String?
    public var section: String?
    public var prefix: String
    public var suffix: String
    public var rects: [[Double]]

    public init(text: String, page: Int? = nil, cfi: String? = nil, section: String? = nil, prefix: String = "", suffix: String = "", rects: [[Double]] = []) {
        self.text = text
        self.page = page
        self.cfi = cfi
        self.section = section
        self.prefix = prefix
        self.suffix = suffix
        self.rects = rects
    }
}

/// A highlight, a highlight paired with its note, or a legacy standalone note.
/// Backed by a closed sum type (`Content`) so an empty `(nil, nil)` annotation cannot be constructed.
public struct Annotation: Equatable, Sendable, Identifiable {
    public enum Content: Equatable, Sendable {
        case highlight(HighlightEntry)
        case annotated(HighlightEntry, NoteEntry)
        case orphanNote(NoteEntry)
    }

    public var content: Content

    public init(content: Content) {
        self.content = content
    }

    public init(highlight: HighlightEntry, note: NoteEntry? = nil) {
        if let note {
            self.content = .annotated(highlight, note)
        } else {
            self.content = .highlight(highlight)
        }
    }

    public init(orphanNote note: NoteEntry) {
        self.content = .orphanNote(note)
    }

    public init?(highlight: HighlightEntry?, note: NoteEntry?) {
        switch (highlight, note) {
        case let (.some(h), .some(n)):
            self.content = .annotated(h, n)
        case let (.some(h), .none):
            self.content = .highlight(h)
        case let (.none, .some(n)):
            self.content = .orphanNote(n)
        case (.none, .none):
            return nil
        }
    }

    public var highlight: HighlightEntry? {
        switch content {
        case .highlight(let h), .annotated(let h, _): return h
        case .orphanNote: return nil
        }
    }

    public var note: NoteEntry? {
        switch content {
        case .annotated(_, let n), .orphanNote(let n): return n
        case .highlight: return nil
        }
    }

    public var id: String {
        switch content {
        case .highlight(let h), .annotated(let h, _): return h.id
        case .orphanNote(let n): return n.id
        }
    }

    public var quote: String {
        switch content {
        case .highlight(let h), .annotated(let h, _): return h.quote
        case .orphanNote(let n): return n.quote
        }
    }

    public var body: String { note?.body ?? "" }
    public var color: Int { highlight?.color ?? HighlightColor.yellow.rawValue }
    public var highlightColor: HighlightColor { HighlightColor.clamping(color) }
    public var page: Int? { highlight?.page ?? note?.page }
    public var cfi: String? { highlight?.cfi ?? note?.cfi }
    public var section: String? {
        let value = highlight?.section ?? note?.section
        if let value, !value.isEmpty { return value }
        return nil
    }
    public var rects: [[Double]] { highlight?.rects ?? [] }
    public var ai: Bool { note?.ai ?? false }
    public var editedAt: String { note?.updated ?? note?.created ?? "" }
    public var hasNote: Bool { note != nil }

    /// Reading position for jumping directly to this annotation without losing its identity or context.
    public var readingPosition: ReadingPosition {
        ReadingPosition(
            page: page,
            cfi: cfi,
            section: section,
            quote: quote,
            prefix: highlight?.prefix ?? note?.prefix,
            suffix: highlight?.suffix ?? note?.suffix,
            annotationID: id
        )
    }
}

public enum AnnotationKind: Hashable, Equatable, Sendable {
    case all
    case notes
    case color(Int)
}

public enum AnnotationSort: Equatable, Sendable {
    case position
    case recentlyEdited
}

public struct AnnotationGroup: Equatable, Sendable, Identifiable {
    public var title: String
    public var items: [Annotation]
    public var id: String { title }
}

public struct AnnotationCounts: Equatable, Sendable {
    public var notes: Int
    public var colors: [Int: Int]

    public init(notes: Int, colors: [Int: Int]) {
        self.notes = notes
        self.colors = colors
    }
}

/// A live PDF note stores the page and leaves `cfi` nil. The vault writes that page as `page=N`.
public enum PassageIdentity {
    public static func cfi(_ location: String?) -> String? {
        guard let location, !location.isEmpty, !location.hasPrefix("page=") else { return nil }
        return location
    }

    public static func same(quote: String, page: Int?, cfi: String?, otherQuote: String, otherPage: Int?, otherCFI: String?) -> Bool {
        quote == otherQuote && page == otherPage && self.cfi(cfi) == self.cfi(otherCFI)
    }
}

public enum AnnotationIndex {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private struct PassageKey: Hashable {
        let quote: String
        let page: Int?
        let cfi: String?

        init(quote: String, page: Int?, cfi: String?) {
            self.quote = quote
            self.page = page
            self.cfi = PassageIdentity.cfi(cfi)
        }
    }

    public static func items(highlights: [HighlightEntry], notes: [NoteEntry]) -> [Annotation] {
        let notesByID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var usedNotes = Set<String>()
        usedNotes.reserveCapacity(notes.count)
        var joined: [Annotation] = []
        joined.reserveCapacity(highlights.count + notes.count)
        var firstHighlightByPassage: [PassageKey: Int] = [:]
        firstHighlightByPassage.reserveCapacity(highlights.count)
        for highlight in highlights {
            let note = highlight.noteID.flatMap { notesByID[$0] }
            if let note { usedNotes.insert(note.id) }
            let key = PassageKey(quote: highlight.quote, page: highlight.page, cfi: highlight.cfi)
            if firstHighlightByPassage[key] == nil {
                firstHighlightByPassage[key] = joined.count
            }
            joined.append(Annotation(highlight: highlight, note: note))
        }
        for note in notes where !usedNotes.contains(note.id) {
            let key = PassageKey(quote: note.quote, page: note.page, cfi: note.cfi)
            if let index = firstHighlightByPassage[key] {
                if joined[index].note == nil, let highlight = joined[index].highlight {
                    joined[index] = Annotation(highlight: highlight, note: note)
                }
                continue
            }
            joined.append(Annotation(orphanNote: note))
        }
        return sort(joined, .position)
    }

    public static func grouped(_ items: [Annotation]) -> [AnnotationGroup] {
        var groups: [AnnotationGroup] = []
        var indexByTitle: [String: Int] = [:]
        for item in items {
            let title = item.section ?? item.page.map { "Page \($0)" } ?? "Notes"
            if let index = indexByTitle[title] {
                groups[index].items.append(item)
            } else {
                indexByTitle[title] = groups.count
                groups.append(AnnotationGroup(title: title, items: [item]))
            }
        }
        return groups
    }

    public static func filter(_ items: [Annotation], query: String) -> [Annotation] {
        let needle = fold(query)
        if needle.isEmpty { return items }
        return items.filter { fold($0.quote).contains(needle) || fold($0.body).contains(needle) }
    }

    public static func filter(_ items: [Annotation], kind: AnnotationKind) -> [Annotation] {
        switch kind {
        case .all: return items
        case .notes: return items.filter(\.hasNote)
        case .color(let color): return items.filter { $0.highlight?.color == color }
        }
    }

    public static func counts(_ items: [Annotation]) -> AnnotationCounts {
        var colors: [Int: Int] = [:]
        for item in items {
            guard let color = item.highlight?.color else { continue }
            colors[color, default: 0] += 1
        }
        return AnnotationCounts(notes: items.filter(\.hasNote).count, colors: colors)
    }

    public static func sort(_ items: [Annotation], _ order: AnnotationSort) -> [Annotation] {
        guard items.count > 1 else { return items }
        let keyed = items.map { (item: $0, key: positionKey($0)) }
        switch order {
        case .position:
            return keyed.sorted { $0.key < $1.key }.map(\.item)
        case .recentlyEdited:
            return keyed.sorted { lhs, rhs in
                let leftEdited = lhs.item.editedAt
                let rightEdited = rhs.item.editedAt
                if leftEdited.isEmpty != rightEdited.isEmpty { return !leftEdited.isEmpty }
                if leftEdited != rightEdited { return leftEdited > rightEdited }
                return lhs.key < rhs.key
            }.map(\.item)
        }
    }

    public static func nearest(_ items: [Annotation], to page: Int) -> Annotation? {
        let positioned = items.filter { $0.page != nil }
        guard let best = positioned.min(by: { abs(($0.page ?? page) - page) < abs(($1.page ?? page) - page) }) else {
            return items.first
        }
        return best
    }

    /// The annotation an id refers to: a highlight id, a standalone note id, or a linked note id.
    public static func resolve(id: String, highlights: [HighlightEntry], notes: [NoteEntry]) -> Annotation? {
        let all = items(highlights: highlights, notes: notes)
        return all.first { $0.id == id } ?? all.first { $0.note?.id == id || $0.highlight?.noteID == id }
    }

    public static func resolve(id: String, in package: SidecarPackage) -> Annotation? {
        resolve(id: id, highlights: package.highlights.highlights, notes: package.notes.notes)
    }

    /// `items` in the order of `ids`, so rows hold still while one of them is edited.
    /// Items `ids` does not name follow in their own order.
    public static func holding(_ items: [Annotation], order ids: [String]) -> [Annotation] {
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { lhs, rhs in
            (rank[lhs.element.id] ?? ids.count, lhs.offset) < (rank[rhs.element.id] ?? ids.count, rhs.offset)
        }.map(\.element)
    }

    /// The highlight already covering this exact passage, if any. A quote can repeat on a page or in a
    /// section, so line rects, and failing those the surrounding text, tell the occurrences apart.
    /// Whatever either side lacks is not compared.
    public static func highlight(matchingQuote quote: String, page: Int?, cfi: String?, rects: [[Double]] = [], prefix: String = "", suffix: String = "", in highlights: [HighlightEntry]) -> HighlightEntry? {
        highlights.first { entry in
            guard PassageIdentity.same(quote: entry.quote, page: entry.page, cfi: entry.cfi, otherQuote: quote, otherPage: page, otherCFI: cfi) else { return false }
            if !rects.isEmpty, !entry.rects.isEmpty { return overlap(rects, entry.rects) }
            // Markdown offsets already name one occurrence.
            if cfi.flatMap({ MarkdownAnchor(value: $0) })?.startOffset != nil { return true }
            return sameContext(entry.prefix, prefix, fromEnd: true) && sameContext(entry.suffix, suffix, fromEnd: false)
        }
    }

    /// Rects are `[minX, minY, maxX, maxY]`. Neighboring lines may touch, so a sliver does not count.
    private static func overlap(_ lhs: [[Double]], _ rhs: [[Double]]) -> Bool {
        lhs.contains { a in
            rhs.contains { b in
                guard a.count >= 4, b.count >= 4 else { return false }
                let width = min(a[2], b[2]) - max(a[0], b[0])
                let height = min(a[3], b[3]) - max(a[1], b[1])
                guard width > 0, height > 0 else { return false }
                let smaller = min((a[2] - a[0]) * (a[3] - a[1]), (b[2] - b[0]) * (b[3] - b[1]))
                return width * height > smaller * 0.25
            }
        }
    }

    /// Stored context can be longer than a fresh selection's, so the nearer text must agree.
    private static func sameContext(_ lhs: String, _ rhs: String, fromEnd: Bool) -> Bool {
        let a = lhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let b = rhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if a.isEmpty || b.isEmpty { return true }
        return fromEnd ? a.hasSuffix(b) || b.hasSuffix(a) : a.hasPrefix(b) || b.hasPrefix(a)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
    }

    /// Page, then top-of-page first (PDF y grows upward), then x. EPUB uses spine index and CFI offset;
    /// Markdown uses section index and text offset.
    private static func positionKey(_ item: Annotation) -> (Int, Int, Int, Double, Double) {
        let cfi = item.cfi.flatMap { EPUBCFI(value: $0) }
        let markdown = item.cfi.flatMap { MarkdownAnchor(value: $0) }
        let page = item.page ?? Int.max
        let spine = cfi?.spineIndex ?? markdown?.sectionIndex ?? (item.page == nil ? Int.max : 0)
        let offset = cfi?.startOffset ?? markdown?.startOffset ?? 0
        let rect = item.rects.first
        let top = rect.flatMap { $0.count > 3 ? $0[3] : nil } ?? 0
        let x = rect?.first ?? 0
        return (page == Int.max ? spine : page, page == Int.max ? offset : 0, 0, -top, x)
    }
}

public enum AnnotationEdit {
    private static let placeholders: Set<String> = ["Write a note…", "Write a note...", "Add Note"]

    @discardableResult
    public static func addHighlight(selection: AnnotationAnchor, color: Int, id: String, package: inout SidecarPackage) -> HighlightEntry? {
        guard HighlightPalette.isValid(color), !selection.text.isEmpty else { return nil }
        if let existing = AnnotationIndex.highlight(matchingQuote: selection.text, page: selection.page, cfi: selection.cfi, rects: selection.rects, prefix: selection.prefix, suffix: selection.suffix, in: package.highlights.highlights) {
            return existing
        }
        let entry = HighlightEntry(
            id: id,
            color: color,
            page: selection.page,
            cfi: selection.cfi,
            quote: selection.text,
            prefix: selection.prefix,
            suffix: selection.suffix,
            section: selection.section,
            rects: selection.rects
        )
        package.highlights.highlights.append(entry)
        package.state.lastHighlightColor = color
        return entry
    }

    public static func addNote(toSelection selection: AnnotationAnchor, color: Int, highlightID: String?, noteID: String, now: String, package: inout SidecarPackage) -> Annotation {
        let chosen = HighlightPalette.isValid(color) ? color : package.state.lastHighlightColor
        if highlightID == nil {
            let note = NoteEntry(
                id: noteID,
                page: selection.page,
                cfi: selection.cfi,
                quote: selection.text,
                prefix: selection.prefix,
                suffix: selection.suffix,
                section: selection.section,
                created: now,
                body: ""
            )
            package.notes.notes.append(note)
            return Annotation(orphanNote: note)
        }
        if let existing = AnnotationIndex.highlight(matchingQuote: selection.text, page: selection.page, cfi: selection.cfi, rects: selection.rects, prefix: selection.prefix, suffix: selection.suffix, in: package.highlights.highlights) {
            // A note attached to a highlight always reuses the highlight's id (spec / Android).
            let linked = existing.noteID ?? existing.id
            addNote(toHighlight: existing.id, noteID: linked, now: now, package: &package)
            let note = package.notes.notes.first { $0.id == linked }
            let highlight = package.highlights.highlights.first { $0.id == existing.id } ?? existing
            return Annotation(highlight: highlight, note: note)
        }
        // New highlight + note: both records share the highlight id, even if the
        // caller passed a different noteID.
        let hid = highlightID ?? noteID
        let note = NoteEntry(
            id: hid,
            page: selection.page,
            cfi: selection.cfi,
            quote: selection.text,
            prefix: selection.prefix,
            suffix: selection.suffix,
            section: selection.section,
            created: now,
            body: ""
        )
        let highlight = HighlightEntry(
            id: hid,
            color: chosen,
            page: selection.page,
            cfi: selection.cfi,
            quote: selection.text,
            prefix: selection.prefix,
            suffix: selection.suffix,
            section: selection.section,
            rects: selection.rects,
            noteID: hid
        )
        package.highlights.highlights.append(highlight)
        package.notes.notes.append(note)
        package.state.lastHighlightColor = chosen
        return Annotation(highlight: highlight, note: note)
    }

    @discardableResult
    public static func addNote(toHighlight id: String, noteID: String, now: String, package: inout SidecarPackage) -> Bool {
        guard let index = package.highlights.highlights.firstIndex(where: { $0.id == id }) else { return false }
        if let linked = package.highlights.highlights[index].noteID, package.notes.notes.contains(where: { $0.id == linked }) {
            return true
        }
        let highlight = package.highlights.highlights[index]
        // New notes on a highlight reuse the highlight id (spec / Android).
        let resolvedNoteID = highlight.noteID ?? highlight.id
        let note = NoteEntry(
            id: resolvedNoteID,
            page: highlight.page,
            cfi: highlight.cfi,
            quote: highlight.quote,
            prefix: highlight.prefix,
            suffix: highlight.suffix,
            section: highlight.section,
            created: now,
            body: ""
        )
        package.notes.notes.append(note)
        package.highlights.highlights[index].noteID = resolvedNoteID
        return true
    }

    /// Removes a note that repeats a highlight's passage after the note was saved under the highlight's id.
    public static func dropDuplicateNotes(highlights: inout [HighlightEntry], notes: inout [NoteEntry]) {
        guard !highlights.isEmpty, !notes.isEmpty else { return }
        struct PassageKey: Hashable {
            let quote: String
            let page: Int?
            let cfi: String?
            init(quote: String, page: Int?, cfi: String?) {
                self.quote = quote
                self.page = page
                self.cfi = PassageIdentity.cfi(cfi)
            }
        }
        var linkedNoteIDs = Set<String>()
        var firstHighlightHasNote: [PassageKey: Bool] = [:]
        firstHighlightHasNote.reserveCapacity(highlights.count)
        for highlight in highlights {
            if let noteID = highlight.noteID { linkedNoteIDs.insert(noteID) }
            let key = PassageKey(quote: highlight.quote, page: highlight.page, cfi: highlight.cfi)
            if firstHighlightHasNote[key] == nil {
                firstHighlightHasNote[key] = (highlight.noteID != nil)
            }
        }
        notes.removeAll { note in
            // With a repeated quote, the first matching passage may belong to another note.
            if linkedNoteIDs.contains(note.id) { return false }
            let key = PassageKey(quote: note.quote, page: note.page, cfi: note.cfi)
            return firstHighlightHasNote[key] == true
        }
    }

    /// Empty, whitespace, or only a placeholder.
    public static func isBlankNote(_ body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || placeholders.contains(trimmed)
    }

    public static func updateNoteBody(id: String, body: String, now: String, package: inout SidecarPackage) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = package.notes.notes.firstIndex(where: { $0.id == id }) else { return }
        if isBlankNote(trimmed) {
            package.notes.notes.remove(at: index)
            for highlightIndex in package.highlights.highlights.indices where package.highlights.highlights[highlightIndex].noteID == id {
                package.highlights.highlights[highlightIndex].noteID = nil
            }
            return
        }
        package.notes.notes[index].body = trimmed
        package.notes.notes[index].updated = now
    }

    public static func removeNote(id: String, package: inout SidecarPackage) {
        package.notes.notes.removeAll { $0.id == id }
        for index in package.highlights.highlights.indices where package.highlights.highlights[index].noteID == id {
            package.highlights.highlights[index].noteID = nil
        }
    }

    public static func removeHighlightAndNote(id: String, package: inout SidecarPackage) {
        let noteID = package.highlights.highlights.first { $0.id == id }?.noteID
        package.highlights.highlights.removeAll { $0.id == id }
        if let noteID {
            package.notes.notes.removeAll { $0.id == noteID }
        } else {
            package.notes.notes.removeAll { $0.id == id }
        }
    }

    /// Removes the note behind a highlight or note id. A highlight stays.
    public static func removeNoteOnly(id: String, package: inout SidecarPackage) {
        guard let note = AnnotationIndex.resolve(id: id, in: package)?.note else { return }
        removeNote(id: note.id, package: &package)
    }

    /// Removes the highlight and note behind either one's id.
    public static func removeAnnotation(id: String, package: inout SidecarPackage) {
        remove(ids: [id], package: &package)
    }

    private static func lookupTables(in package: SidecarPackage) -> (byID: [String: Annotation], byNote: [String: Annotation]) {
        let all = AnnotationIndex.items(highlights: package.highlights.highlights, notes: package.notes.notes)
        var byID: [String: Annotation] = [:]
        var byNote: [String: Annotation] = [:]
        byID.reserveCapacity(all.count)
        byNote.reserveCapacity(all.count)
        for item in all {
            if byID[item.id] == nil { byID[item.id] = item }
            if let noteID = item.note?.id, byNote[noteID] == nil { byNote[noteID] = item }
            if let noteID = item.highlight?.noteID, byNote[noteID] == nil { byNote[noteID] = item }
        }
        return (byID, byNote)
    }

    /// Drops every selected annotation. Remaining highlights and notes keep their relative order.
    /// A highlight takes its linked note with it. Passing the previous arrays to `restore` puts the batch back.
    public static func remove(ids: Set<String>, package: inout SidecarPackage) {
        guard !ids.isEmpty else { return }
        let tables = lookupTables(in: package)
        var highlightIDs = Set<String>()
        var noteIDs = ids
        for id in ids {
            guard let item = tables.byID[id] ?? tables.byNote[id] else { continue }
            if let highlight = item.highlight { highlightIDs.insert(highlight.id) }
            if let noteID = item.highlight?.noteID { noteIDs.insert(noteID) }
            if let noteID = item.note?.id { noteIDs.insert(noteID) }
        }
        package.highlights.highlights.removeAll { highlightIDs.contains($0.id) }
        package.notes.notes.removeAll { noteIDs.contains($0.id) }
    }

    public static func restore(highlights: [HighlightEntry], notes: [NoteEntry], package: inout SidecarPackage) {
        package.highlights.highlights = highlights
        package.notes.notes = notes
    }

    public static func recolor(ids: Set<String>, color: Int, package: inout SidecarPackage) {
        guard HighlightPalette.isValid(color) else { return }
        let tables = lookupTables(in: package)
        let highlightIDs = Set(ids.compactMap { (tables.byID[$0] ?? tables.byNote[$0])?.highlight?.id })
        for index in package.highlights.highlights.indices where highlightIDs.contains(package.highlights.highlights[index].id) {
            package.highlights.highlights[index].color = color
        }
        package.state.lastHighlightColor = color
    }

    /// `id` may be the highlight's or its note's. A standalone note has no color to change.
    public static func recolor(id: String, color: Int, package: inout SidecarPackage) {
        guard HighlightPalette.isValid(color),
              let highlightID = AnnotationIndex.resolve(id: id, in: package)?.highlight?.id else { return }
        recolor(ids: [highlightID], color: color, package: &package)
    }
}

public enum AnnotationExport {
    public static func markdown(book: String, items: [Annotation], path: String = "") -> String {
        var lines = ["# Notes — \(book)", ""]
        for group in AnnotationIndex.grouped(items) {
            lines.append("## \(group.title)")
            lines.append("")
            for item in group.items {
                let id = item.id
                let location = item.cfi ?? item.page.map { "page=\($0)" }
                let link = ReaderLink(path: path, location: location, id: id)
                let block = VaultNoteBlock(
                    id: id,
                    quote: item.quote,
                    body: item.body,
                    color: item.highlight == nil ? nil : item.color,
                    link: link
                )
                lines.append(block.markdown())
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}

public struct MarginSlot: Equatable, Sendable {
    public var id: String
    /// Desired top edge of the card in a y-up coordinate space.
    public var topY: Double
    public var height: Double

    public init(id: String, topY: Double, height: Double) {
        self.id = id
        self.topY = topY
        self.height = height
    }
}

public struct MarginPlacedSlot: Equatable, Sendable {
    public var id: String
    /// Bottom edge in a y-up coordinate space.
    public var y: Double
    /// True when stacking pushed this note down from its passage anchor by at least `displacementThreshold`.
    public var displaced: Bool

    public init(id: String, y: Double, displaced: Bool) {
        self.id = id
        self.y = y
        self.displaced = displaced
    }
}

/// Mutually exclusive UI states for the editorial margin rail.
public enum MarginRailState: Equatable, Sendable {
    case off
    case narrowFallback
    case emptyPage(bookNoteCount: Int, currentPage: Int?)
    case populated(visibleNoteCount: Int)

    /// Whisper-quiet editorial empty hint for `emptyPage`; nil in all other states.
    public var emptyCopy: (title: String, detail: String?)? {
        guard case let .emptyPage(bookNoteCount, currentPage) = self else { return nil }
        if bookNoteCount == 0 {
            return ("No notes yet", "Select text, then press ⇧⌘N.")
        }
        let noun = bookNoteCount == 1 ? "note" : "notes"
        let heading = currentPage.map { "No notes on p. \($0)" } ?? "No notes in this section"
        return (heading, "\(bookNoteCount) \(noun) elsewhere in this book.")
    }
}

public struct PDFMarginColumn: Equatable, Sendable {
    public var x: Double
    public var width: Double

    public init(x: Double, width: Double) {
        self.x = x
        self.width = width
    }
}

public enum MarginLayout {
    /// Minimum container width before reserving a dedicated PDF right margin gutter.
    public static let minPDFGutterContainerWidth: Double = 500
    /// Minimum reading width preserved for `PDFView` when reserving a margin gutter.
    public static let minPDFReadingWidth: Double = 320
    /// Minimum usable width for drawing margin cards in a PDF pane.
    public static let minPDFCardWidth: Double = 140
    /// Maximum comfortable editorial width for margin note cards.
    public static let maxPDFCardWidth: Double = 224
    /// Minimum vertical displacement (pt) before showing a passage quote cue on a stacked note.
    public static let displacementThreshold: Double = 18

    /// Computes the closed UI state of the margin rail.
    public static func railState(
        showMarginNotes: Bool,
        hasRoom: Bool,
        visibleNoteCount: Int,
        bookNoteCount: Int,
        currentPage: Int?
    ) -> MarginRailState {
        guard showMarginNotes else { return .off }
        guard hasRoom else { return .narrowFallback }
        if visibleNoteCount > 0 {
            return .populated(visibleNoteCount: visibleNoteCount)
        }
        return .emptyPage(bookNoteCount: max(bookNoteCount, 0), currentPage: currentPage)
    }

    /// Sort by vertical position and push a card down when it would cover the one above.
    /// `y` is the bottom of the card in a y-up coordinate space. Higher cards stay put; the next card moves down.
    public static func stack(_ cards: [(id: String, y: Double)], height: Double, gap: Double = 4) -> [(id: String, y: Double)] {
        stackVariable(
            cards.map { MarginSlot(id: $0.id, topY: $0.y + height, height: height) },
            gap: gap
        )
    }

    /// Stack variable-height cards in a y-up coordinate space without overlap.
    /// Returns each card's bottom `y` coordinate in descending visual order.
    public static func stackVariable(_ slots: [MarginSlot], gap: Double = 6) -> [(id: String, y: Double)] {
        stackEditorial(slots, gap: gap).map { ($0.id, $0.y) }
    }

    /// Stack variable-height marginalia slots and flag entries displaced downward from their anchor.
    public static func stackEditorial(_ slots: [MarginSlot], gap: Double = 10) -> [MarginPlacedSlot] {
        let sorted = slots.sorted { lhs, rhs in
            if lhs.topY == rhs.topY { return lhs.id < rhs.id }
            return lhs.topY > rhs.topY
        }
        var placed: [MarginPlacedSlot] = []
        placed.reserveCapacity(sorted.count)
        var nextTop = Double.greatestFiniteMagnitude
        for slot in sorted {
            let clampedHeight = max(slot.height, 0)
            let top = min(slot.topY, nextTop)
            let y = top - clampedHeight
            let displaced = (slot.topY - top) >= displacementThreshold
            placed.append(MarginPlacedSlot(id: slot.id, y: y, displaced: displaced))
            nextTop = y - gap
        }
        return placed
    }

    /// Width to reserve to the right of `PDFView` when "Show Notes in Margin" is on.
    /// Returns `0` when off or when the pane is too narrow to keep a readable PDF beside the gutter.
    public static func pdfGutterWidth(containerWidth: Double, showMarginNotes: Bool) -> Double {
        guard showMarginNotes, containerWidth >= minPDFGutterContainerWidth else { return 0 }
        let proportional = floor(containerWidth * 0.26)
        let maxAllowed = max(0, containerWidth - minPDFReadingWidth)
        let target = min(240, max(180, proportional))
        return min(target, maxAllowed)
    }

    /// Horizontal placement for PDF margin cards in container coordinates, or `nil` when too narrow.
    /// Anchors beside `rightmostPageMaxX` (clamped to `pdfTrailingX` so zoomed PDFs are never covered).
    public static func pdfCardColumn(
        containerWidth: Double,
        pdfTrailingX: Double,
        rightmostPageMaxX: Double,
        showMarginNotes: Bool
    ) -> PDFMarginColumn? {
        guard showMarginNotes else { return nil }
        let leadingGap = 14.0
        let trailingGap = 10.0
        let pageEdge = min(rightmostPageMaxX, pdfTrailingX)
        let available = containerWidth - pageEdge - leadingGap - trailingGap
        guard available >= minPDFCardWidth else { return nil }
        let width = min(available, maxPDFCardWidth)
        return PDFMarginColumn(x: pageEdge + leadingGap, width: width)
    }
}

public enum BookmarkEdit {
    public static func matches(_ bookmark: Bookmark, page: Int?, cfi: String?) -> Bool {
        if let cfi, let stored = bookmark.cfi, stored == cfi { return true }
        if let page, bookmark.page == page { return true }
        return false
    }

    /// Returns the bookmark that was added, or nil when an existing one was removed.
    @discardableResult
    public static func toggle(page: Int?, cfi: String?, title: String, section: String?, id: String, bookmarks: inout [Bookmark]) -> Bookmark? {
        if let index = bookmarks.firstIndex(where: { matches($0, page: page, cfi: cfi) }) {
            bookmarks.remove(at: index)
            return nil
        }
        let bookmark = Bookmark(id: id, page: page, cfi: cfi, title: title, section: section)
        bookmarks.append(bookmark)
        return bookmark
    }
}

public enum CopyLink {
    /// A reader:// link for the current selection, including the quote so the passage can be found again.
    public static func make(path: String, page: Int?, cfi: String?, quote: String) -> ReaderLink {
        var location = cfi ?? page.map { "page=\($0)" } ?? ""
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            location = location.isEmpty ? "quote=\(trimmed)" : location + "&quote=\(trimmed)"
        }
        return ReaderLink(path: path, location: location.isEmpty ? nil : location)
    }
}
