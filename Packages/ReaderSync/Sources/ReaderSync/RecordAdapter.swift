import Foundation
import ReaderCore

public enum RecordAdapter {
    public static func wordId(for word: String) -> String {
        "w_" + WordStore.normalize(word)
    }

    public static func isHandWrittenVaultWord(_ word: WordEntry) -> Bool {
        word.id.hasPrefix("hand_") || word.id.hasPrefix("hand-")
    }

    public static func normalizedWordId(for word: WordEntry) -> String {
        word.id.hasPrefix("w_") ? word.id : wordId(for: word.word)
    }

    public static func positionId(bookId: String, deviceId: String) -> String {
        "p_\(bookId)_\(deviceId)"
    }

    public static func highlightPayload(_ entry: HighlightEntry) -> JSONObject {
        var object: JSONObject = [
            "color": .number(Double(entry.color)),
            "quote": .string(entry.quote),
            "prefix": .string(entry.prefix),
            "suffix": .string(entry.suffix),
            "extras": .object(entry.extras),
        ]
        if let page = entry.page { object["page"] = .number(Double(page)) }
        if let cfi = entry.cfi { object["cfi"] = .string(cfi) }
        if let section = entry.section { object["section"] = .string(section) }
        if !entry.rects.isEmpty {
            object["rects"] = .array(entry.rects.map { .array($0.map(JSONValue.number)) })
        }
        if let noteId = entry.noteID { object["noteId"] = .string(noteId) }
        return object
    }

    public static func notePayload(_ entry: NoteEntry, highlightId: String?) -> JSONObject {
        var object: JSONObject = [
            "quote": .string(entry.quote),
            "prefix": .string(entry.prefix),
            "suffix": .string(entry.suffix),
            "ai": .bool(entry.ai),
            "scope": .string(entry.scope),
            "body": .string(entry.body),
            "extras": .object(entry.extras),
        ]
        if let page = entry.page { object["page"] = .number(Double(page)) }
        if let cfi = entry.cfi { object["cfi"] = .string(cfi) }
        if let section = entry.section { object["section"] = .string(section) }
        if let created = entry.created { object["created"] = .string(created) }
        if let updated = entry.updated { object["updated"] = .string(updated) }
        if let provider = entry.provider { object["provider"] = .string(provider) }
        if let highlightId { object["highlightId"] = .string(highlightId) }
        return object
    }

    public static func wordPayload(_ entry: WordEntry) -> JSONObject {
        var object: JSONObject = [
            "word": .string(entry.word),
            "definition": .string(entry.definition),
            "learned": .bool(entry.learned),
            "extras": .object(entry.extras),
        ]
        if let explanation = entry.explanation { object["explanation"] = .string(explanation) }
        if let provider = entry.explanationProvider { object["explanationProvider"] = .string(provider) }
        if let pronunciation = entry.pronunciation { object["pronunciation"] = .string(pronunciation) }
        if let part = entry.partOfSpeech { object["partOfSpeech"] = .string(part) }
        return object
    }

    public static func lookupPayload(_ entry: LookupEntry, wordId: String) -> JSONObject {
        var object: JSONObject = [
            "wordId": .string(wordId),
            "quote": .string(entry.quote),
            "prefix": .string(entry.prefix),
            "suffix": .string(entry.suffix),
            "sentence": .string(entry.sentence),
            "date": .string(entry.date),
            "extras": .object(entry.extras),
        ]
        if let page = entry.page { object["page"] = .number(Double(page)) }
        if let cfi = entry.cfi { object["cfi"] = .string(cfi) }
        if let section = entry.section { object["section"] = .string(section) }
        return object
    }

    /// EPUB positions are chapter-start only in v1: drop intra-chapter offsets and progression.
    public static func positionPayload(bookId: String, deviceId: String, locator: SyncLocator, place: PlaceRead? = nil) -> JSONObject {
        let normalized: SyncLocator
        switch locator {
        case .pdf(let page, let point):
            normalized = .pdf(page: max(page, 1), point: point)
        case .epub(let cfi, _):
            normalized = .epub(cfi: EPUBPosition.chapterStart(cfi: cfi), progression: nil)
        case .markdown(let anchor, let progression):
            let clamped = progression.map { min(max($0, 0), 1) }
            normalized = .markdown(anchor: MarkdownPosition.sectionAnchor(anchor), progression: clamped)
        case .other(let format, let raw):
            normalized = .other(format: format, raw: raw)
        }
        return [
            "bookId": .string(bookId),
            "deviceId": .string(deviceId),
            "locator": .object(normalized.jsonObject()),
            "extras": .object(place?.extras ?? [:]),
        ]
    }

    public static func highlight(from payload: JSONObject, id: String) -> HighlightEntry {
        HighlightEntry(
            id: id,
            color: payload.int("color") ?? HighlightColor.yellow.rawValue,
            page: payload.int("page"),
            cfi: payload.string("cfi"),
            quote: payload.string("quote") ?? "",
            prefix: payload.string("prefix") ?? "",
            suffix: payload.string("suffix") ?? "",
            section: payload.string("section"),
            rects: rects(from: payload["rects"]),
            noteID: payload.string("noteId"),
            extras: JSONSupport.extras(from: payload)
        )
    }

    public static func note(from payload: JSONObject, id: String) -> NoteEntry {
        NoteEntry(
            id: id,
            page: payload.int("page"),
            cfi: payload.string("cfi"),
            quote: payload.string("quote") ?? "",
            prefix: payload.string("prefix") ?? "",
            suffix: payload.string("suffix") ?? "",
            section: payload.string("section"),
            created: payload.string("created"),
            updated: payload.string("updated"),
            ai: payload.bool("ai") ?? false,
            provider: payload.string("provider"),
            scope: payload.string("scope") ?? "passage",
            body: payload.string("body") ?? "",
            extras: JSONSupport.extras(from: payload)
        )
    }

    public static func word(from payload: JSONObject, id: String, lookups: [LookupEntry] = []) -> WordEntry {
        WordEntry(
            id: id,
            word: payload.string("word") ?? "",
            definition: payload.string("definition") ?? "",
            explanation: payload.string("explanation"),
            explanationProvider: payload.string("explanationProvider"),
            pronunciation: payload.string("pronunciation"),
            partOfSpeech: payload.string("partOfSpeech"),
            learned: payload.bool("learned") ?? false,
            lookups: lookups,
            extras: JSONSupport.extras(from: payload)
        )
    }

    public static func lookup(from payload: JSONObject, id: String) -> LookupEntry {
        LookupEntry(
            id: id,
            page: payload.int("page"),
            cfi: payload.string("cfi"),
            section: payload.string("section"),
            quote: payload.string("quote") ?? "",
            prefix: payload.string("prefix") ?? "",
            suffix: payload.string("suffix") ?? "",
            sentence: payload.string("sentence") ?? "",
            date: payload.string("date") ?? "",
            extras: JSONSupport.extras(from: payload)
        )
    }

    public static func highlightColorName(_ color: Int) -> String {
        HighlightColor(rawValue: color)?.name ?? "Highlight"
    }

    public static func highlightColorHex(_ color: Int) -> String {
        HighlightColor.clamping(color).hex
    }

    private static func rects(from value: JSONValue?) -> [[Double]] {
        guard let rows = value?.array else { return [] }
        return rows.compactMap { row in
            guard let items = row.array else { return nil }
            let numbers = items.compactMap(\.double)
            return numbers.count == items.count ? numbers : nil
        }
    }
}

public enum EPUBPosition {
    /// v1: Mac sends and applies only the chapter (spine index) of a CFI.
    public static func chapterStart(cfi: String?) -> String {
        guard let cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex else {
            return cfi ?? "epubcfi(/6/2!)"
        }
        let step = (spine + 1) * 2
        return "epubcfi(/6/\(step)!)"
    }

    public static func sameChapter(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = lhs.flatMap(EPUBCFI.init(value:)),
              let right = rhs.flatMap(EPUBCFI.init(value:)),
              let a = left.spineIndex, let b = right.spineIndex else { return false }
        return a == b
    }
}

public enum MarkdownPosition {
    /// Normalizes a Markdown anchor to its section-level `mdloc(s=<index>,a=<anchorID>)`.
    public static func sectionAnchor(_ anchor: String?) -> String {
        guard let anchor, !anchor.isEmpty else {
            return MarkdownAnchor.make(sectionIndex: 0, anchorID: "md-preamble").rawValue
        }
        if let parsed = MarkdownAnchor(value: anchor) {
            return MarkdownAnchor.make(sectionIndex: parsed.sectionIndex, anchorID: parsed.anchorID).rawValue
        }
        return anchor
    }

    public static func sameSection(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = lhs.flatMap(MarkdownAnchor.init(value:)),
              let right = rhs.flatMap(MarkdownAnchor.init(value:)) else {
            return lhs != nil && lhs == rhs
        }
        return left.sectionIndex == right.sectionIndex && left.anchorID == right.anchorID
    }
}
