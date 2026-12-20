import ReaderModels
import Foundation

/// A locally cached Pre-Read Chapter Brief generated for a book section/chapter.
public struct ChapterBrief: Codable, Equatable, Sendable {
    public var bookFingerprint: String
    public var chapterKey: String
    public var chapterTitle: String
    public var markdown: String
    public var providerLabel: String
    public var generatedAt: String

    public init(
        bookFingerprint: String,
        chapterKey: String,
        chapterTitle: String,
        markdown: String,
        providerLabel: String,
        generatedAt: String
    ) {
        self.bookFingerprint = bookFingerprint
        self.chapterKey = chapterKey
        self.chapterTitle = chapterTitle
        self.markdown = markdown
        self.providerLabel = providerLabel
        self.generatedAt = generatedAt
    }
}

/// Persists Pre-Read Chapter Briefs in Reader's local caches directory, keyed by book
/// fingerprint and normalized chapter key, so reopening a chapter never re-spends tokens.
public enum ChapterBriefCache {
    public static func chapterKey(section: String?, page: Int?) -> String {
        let trimmed = section?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            let slug = trimmed.lowercased().map { ch -> Character in
                (ch.isLetter || ch.isNumber) ? ch : "-"
            }
            let collapsed = String(slug)
                .split(separator: "-", omittingEmptySubsequences: true)
                .joined(separator: "-")
            if !collapsed.isEmpty {
                return String(collapsed.prefix(64))
            }
        }
        if let page, page > 0 {
            return "page-\(page)"
        }
        return "overview"
    }

    public static func path(caches: String, fingerprint: String, chapterKey: String) -> String {
        let bookSlug = fingerprint.replacingOccurrences(of: ":", with: "-")
        let safeChapter = chapterKey.replacingOccurrences(of: "/", with: "-")
        return Paths.join(Paths.join(Paths.join(caches, "Reader"), "Briefs"), "\(bookSlug)--\(safeChapter).json")
    }

    public static func load(
        caches: String,
        fingerprint: String,
        chapterKey: String,
        fs: FileSystem
    ) -> ChapterBrief? {
        let file = path(caches: caches, fingerprint: fingerprint, chapterKey: chapterKey)
        guard fs.exists(file), let data = try? fs.read(file) else { return nil }
        return try? JSONDecoder().decode(ChapterBrief.self, from: data)
    }

    public static func save(_ brief: ChapterBrief, caches: String, fs: FileSystem) throws {
        let file = path(caches: caches, fingerprint: brief.bookFingerprint, chapterKey: brief.chapterKey)
        try fs.createDirectory(Paths.parent(file))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try fs.write(file, try encoder.encode(brief))
    }

    public static func remove(
        caches: String,
        fingerprint: String,
        chapterKey: String,
        fs: FileSystem
    ) {
        let file = path(caches: caches, fingerprint: fingerprint, chapterKey: chapterKey)
        if fs.exists(file) {
            try? fs.remove(file)
        }
    }
}

/// A local, in-memory session cache for Unpack Passage results keyed by passage text hash.
public struct UnpackCache: Sendable {
    public struct Entry: Equatable, Sendable {
        public let quote: String
        public let markdown: String
        public let providerLabel: String

        public init(quote: String, markdown: String, providerLabel: String) {
            self.quote = quote
            self.markdown = markdown
            self.providerLabel = providerLabel
        }
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public static func key(for quote: String) -> String {
        let normalized = quote.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return SHA256.hex(Data(normalized.utf8))
    }

    public func entry(for quote: String) -> Entry? {
        entries[Self.key(for: quote)]
    }

    public mutating func store(_ entry: Entry) {
        entries[Self.key(for: entry.quote)] = entry
    }
}

/// Formats a Recall Checkpoint answer as a clean Markdown note that lives in `notes.md`
/// or Vault `notes/Chapter N.md` and syncs across devices like any other Reader note.
public struct RecallCheckpointEntry: Equatable, Sendable {
    public static let defaultPrompt = "In 1–2 sentences, what is the main claim of this section and why does it matter?"

    public var prompt: String
    public var response: String
    public var feedback: String?
    public var sectionTitle: String?
    public var page: Int?

    public init(
        prompt: String = defaultPrompt,
        response: String,
        feedback: String? = nil,
        sectionTitle: String? = nil,
        page: Int? = nil
    ) {
        self.prompt = prompt
        self.response = response
        self.feedback = feedback
        self.sectionTitle = sectionTitle
        self.page = page
    }

    public func formattedNoteBody() -> String {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanResponse = response.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = []
        lines.append("**Recall Checkpoint**")
        if !cleanPrompt.isEmpty {
            lines.append("> \(cleanPrompt)")
        }
        if !cleanResponse.isEmpty {
            lines.append("")
            lines.append(cleanResponse)
        }
        if let feedback = feedback?.trimmingCharacters(in: .whitespacesAndNewlines), !feedback.isEmpty {
            lines.append("")
            lines.append("**Feedback:** \(feedback)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Vault `learning/events.jsonl` line emitted when a Recall Checkpoint is saved.
/// Intentionally omits prose text, matching `TutorExchange`.
public struct RecallCheckpointEvent: Equatable, Sendable {
    public var bookID: String
    public var chapter: Int?
    public var conceptIDs: [String]
    public var responseCharacterCount: Int
    public var date: String
    public var eventID: String

    public init(
        bookID: String,
        chapter: Int?,
        conceptIDs: [String],
        responseCharacterCount: Int,
        date: String,
        eventID: String
    ) {
        self.bookID = bookID
        self.chapter = chapter
        self.conceptIDs = conceptIDs
        self.responseCharacterCount = responseCharacterCount
        self.date = date
        self.eventID = eventID
    }

    public func jsonLine() -> String {
        var fields: [String: Any] = [
            "schema_version": 1, "event_id": eventID, "date": date,
            "type": "reader_recall_checkpoint", "source": "reader_app",
            "book_id": bookID, "concepts": conceptIDs, "response_chars": responseCharacterCount
        ]
        fields["chapter"] = chapter
        let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
