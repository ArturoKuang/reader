import Foundation

public struct TravelingGuess: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var question: String
    public var guess: String
    public var page: Int?
    public var section: String?
    public var quote: String?
    public var createdAt: TimeInterval

    public init(
        id: String,
        question: String,
        guess: String,
        page: Int? = nil,
        section: String? = nil,
        quote: String? = nil,
        createdAt: TimeInterval
    ) {
        self.id = id
        self.question = question
        self.guess = guess
        self.page = page
        self.section = section
        self.quote = quote
        self.createdAt = createdAt
    }
}

public struct ReentryState: Codable, Equatable, Sendable {
    public var lastOpenedAt: TimeInterval?
    public var lastClosedAt: TimeInterval?
    public var lastPage: Int?
    public var lastSection: String?
    public var travelingGuess: TravelingGuess?
    public var lastDismissedAt: TimeInterval?
    public var recallDraft: String

    public init(
        lastOpenedAt: TimeInterval? = nil,
        lastClosedAt: TimeInterval? = nil,
        lastPage: Int? = nil,
        lastSection: String? = nil,
        travelingGuess: TravelingGuess? = nil,
        lastDismissedAt: TimeInterval? = nil,
        recallDraft: String = ""
    ) {
        self.lastOpenedAt = lastOpenedAt
        self.lastClosedAt = lastClosedAt
        self.lastPage = lastPage
        self.lastSection = lastSection
        self.travelingGuess = travelingGuess
        self.lastDismissedAt = lastDismissedAt
        self.recallDraft = recallDraft
    }

    public func daysAway(now: TimeInterval) -> Int? {
        guard let closed = lastClosedAt else { return nil }
        let elapsed = max(0, now - closed)
        return max(1, Int((elapsed / FSRSScheduler.daySeconds).rounded()))
    }

    public func shouldOfferReentry(
        now: TimeInterval,
        hasNotes: Bool,
        minAwaySeconds: TimeInterval = 43_200
    ) -> Bool {
        guard hasNotes, let closed = lastClosedAt else { return false }
        if let dismissed = lastDismissedAt, dismissed >= closed { return false }
        return (now - closed) >= minAwaySeconds
    }
}

public enum DraftKind: String, Codable, Equatable, Sendable {
    case passage
    case chapterRecall
    case synthesis
    case review
}

public struct UnfinishedDraft: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: DraftKind
    public var quote: String
    public var question: String
    public var body: String
    public var page: Int?
    public var cfi: String?
    public var section: String?
    /// Older passage drafts recorded only the page or CFI and the selected text.
    public var prefix: String?
    public var suffix: String?
    public var noteID: String?
    public var updatedAt: TimeInterval

    public init(
        id: String,
        kind: DraftKind,
        quote: String = "",
        question: String = "",
        body: String,
        page: Int? = nil,
        cfi: String? = nil,
        section: String? = nil,
        prefix: String? = nil,
        suffix: String? = nil,
        noteID: String? = nil,
        updatedAt: TimeInterval
    ) {
        self.id = id
        self.kind = kind
        self.quote = quote
        self.question = question
        self.body = body
        self.page = page
        self.cfi = cfi
        self.section = section
        self.prefix = prefix
        self.suffix = suffix
        self.noteID = noteID
        self.updatedAt = updatedAt
    }
}

public enum ClaimStatus: String, Codable, Equatable, Sendable {
    case holds
    case missing
    case inverted
}

public struct HonestCheckClaim: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var claim: String
    public var quote: String
    public var status: ClaimStatus
    public var readerPhrase: String?
    public var explanation: String

    public init(
        id: String,
        claim: String,
        quote: String,
        status: ClaimStatus,
        readerPhrase: String? = nil,
        explanation: String
    ) {
        self.id = id
        self.claim = claim
        self.quote = quote
        self.status = status
        self.readerPhrase = readerPhrase
        self.explanation = explanation
    }
}

public struct HonestCheckTwist: Codable, Equatable, Sendable {
    public var prompt: String
    public var quote: String?

    public init(prompt: String, quote: String? = nil) {
        self.prompt = prompt
        self.quote = quote
    }
}

public struct HonestCheckResult: Codable, Equatable, Sendable {
    public var draft: String
    public var passageQuote: String
    public var rubricClaims: [HonestCheckClaim]
    public var twist: HonestCheckTwist?
    public var providerLabel: String
    public var checkedAt: TimeInterval

    public init(
        draft: String,
        passageQuote: String,
        rubricClaims: [HonestCheckClaim],
        twist: HonestCheckTwist? = nil,
        providerLabel: String,
        checkedAt: TimeInterval
    ) {
        self.draft = draft
        self.passageQuote = passageQuote
        self.rubricClaims = rubricClaims
        self.twist = twist
        self.providerLabel = providerLabel
        self.checkedAt = checkedAt
    }

    public var holds: [HonestCheckClaim] {
        rubricClaims.filter { $0.status == .holds }
    }

    public var issues: [HonestCheckClaim] {
        rubricClaims
            .filter { $0.status != .holds }
            .sorted { lhs, rhs in
                if lhs.status != rhs.status { return lhs.status == .inverted }
                return lhs.id < rhs.id
            }
    }
}

public struct ChapterWrapGap: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var status: ClaimStatus
    public var readerPhrase: String?
    public var explanation: String
    public var quote: String
    public var page: Int?
    public var wasHighlighted: Bool
    public var relatedNoteSnippet: String?

    public init(
        id: String,
        status: ClaimStatus,
        readerPhrase: String? = nil,
        explanation: String,
        quote: String,
        page: Int? = nil,
        wasHighlighted: Bool = false,
        relatedNoteSnippet: String? = nil
    ) {
        self.id = id
        self.status = status
        self.readerPhrase = readerPhrase
        self.explanation = explanation
        self.quote = quote
        self.page = page
        self.wasHighlighted = wasHighlighted
        self.relatedNoteSnippet = relatedNoteSnippet
    }
}

public struct ChapterWrapRecord: Codable, Equatable, Sendable {
    public var chapterKey: String
    public var chapterTitle: String
    public var recallDraft: String
    public var savedNoteID: String?
    public var lastCheckedDraft: String?
    public var gaps: [ChapterWrapGap]
    public var synthesisNoteID: String?
    public var updatedAt: TimeInterval

    public init(
        chapterKey: String,
        chapterTitle: String,
        recallDraft: String = "",
        savedNoteID: String? = nil,
        lastCheckedDraft: String? = nil,
        gaps: [ChapterWrapGap] = [],
        synthesisNoteID: String? = nil,
        updatedAt: TimeInterval = 0
    ) {
        self.chapterKey = chapterKey
        self.chapterTitle = chapterTitle
        self.recallDraft = recallDraft
        self.savedNoteID = savedNoteID
        self.lastCheckedDraft = lastCheckedDraft
        self.gaps = gaps
        self.synthesisNoteID = synthesisNoteID
        self.updatedAt = updatedAt
    }
}

public struct SynthesisLinkRef: Codable, Equatable, Sendable, Hashable {
    public var bookFingerprint: String
    public var bookTitle: String
    public var bookPath: String
    public var noteID: String
    public var noteExcerpt: String

    public init(
        bookFingerprint: String,
        bookTitle: String,
        bookPath: String,
        noteID: String,
        noteExcerpt: String
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookTitle = bookTitle
        self.bookPath = bookPath
        self.noteID = noteID
        self.noteExcerpt = noteExcerpt
    }
}

public struct TransferScenario: Codable, Equatable, Sendable {
    public var prompt: String
    public var guidance: String?

    public init(prompt: String, guidance: String? = nil) {
        self.prompt = prompt
        self.guidance = guidance
    }
}

public struct LearningState: Codable, Equatable, Sendable {
    public var version: Int
    public var reentry: ReentryState
    public var cards: [String: FSRSCard]
    public var drafts: [String: UnfinishedDraft]
    public var chapterWraps: [String: ChapterWrapRecord]
    public var synthesisLinks: [String: [SynthesisLinkRef]]
    public var cachedScenarios: [String: [TransferScenario]]

    public init(
        version: Int = 1,
        reentry: ReentryState = ReentryState(),
        cards: [String: FSRSCard] = [:],
        drafts: [String: UnfinishedDraft] = [:],
        chapterWraps: [String: ChapterWrapRecord] = [:],
        synthesisLinks: [String: [SynthesisLinkRef]] = [:],
        cachedScenarios: [String: [TransferScenario]] = [:]
    ) {
        self.version = version
        self.reentry = reentry
        self.cards = cards
        self.drafts = drafts
        self.chapterWraps = chapterWraps
        self.synthesisLinks = synthesisLinks
        self.cachedScenarios = cachedScenarios
    }

    public static let empty = LearningState()
}

public enum LearningTextAnalyzer {
    private static let stopwords: Set<String> = [
        "that", "this", "with", "from", "have", "will", "would", "could", "should",
        "about", "which", "their", "there", "where", "when", "what", "were", "been",
        "into", "more", "some", "than", "then", "them", "they", "only", "also", "very",
        "just", "over", "such", "does", "make", "made", "most", "even", "each", "both",
    ]

    public static func passageClauses(from text: String) -> [String] {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return [] }
        let delimiters = CharacterSet(charactersIn: ".;?!")
        var parts: [String] = []
        var buffer = ""
        for scalar in collapsed.unicodeScalars {
            buffer.unicodeScalars.append(scalar)
            if delimiters.contains(scalar) {
                let piece = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if piece.count >= 12 {
                    parts.append(piece)
                    buffer = ""
                }
            }
        }
        let remainder = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            parts.append(remainder)
        }
        return parts.isEmpty ? [collapsed] : parts
    }

    private static func wholeWord(_ word: String) -> NSRegularExpression? {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }

    /// Hide every occurrence in a review hint. Prefer complete words, with a
    /// literal fallback for sentences that don't use word boundaries.
    public static func clozePrompt(word: String, text: String, allowEmbedded: Bool = true) -> String? {
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !text.isEmpty else { return nil }
        let blank = "________"
        if let masked = wholeWord(term)?.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: blank
        ), masked != text {
            return masked
        }
        guard allowEmbedded else { return nil }
        let fallback = text.replacingOccurrences(of: term, with: blank, options: .caseInsensitive)
        return fallback == text ? nil : fallback
    }

    public static func clozeSentence(
        word: String,
        sentence: String
    ) -> (before: String, match: String, after: String)? {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty, !sentence.isEmpty else { return nil }
        if let regex = wholeWord(trimmedWord),
           let match = regex.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)),
           let range = Range(match.range, in: sentence) {
            return (
                before: String(sentence[..<range.lowerBound]),
                match: String(sentence[range]),
                after: String(sentence[range.upperBound...])
            )
        }
        guard let fallback = sentence.range(of: trimmedWord, options: [.caseInsensitive]) else {
            return nil
        }
        return (
            before: String(sentence[..<fallback.lowerBound]),
            match: String(sentence[fallback]),
            after: String(sentence[fallback.upperBound...])
        )
    }

    public static func clozeMatches(typed: String, expected: String) -> Bool {
        let lhs = normalizeWord(typed)
        let rhs = normalizeWord(expected)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        return stem(lhs) == stem(rhs) && min(lhs.count, rhs.count) >= 4
    }

    public static func omittedHighlights(
        recall: String,
        highlights: [HighlightEntry]
    ) -> [HighlightEntry] {
        let recallTokens = contentTokens(in: recall)
        return highlights.filter { highlight in
            let tokens = contentTokens(in: highlight.quote)
            guard !tokens.isEmpty else { return false }
            let shared = recallTokens.intersection(tokens).count
            let needed = min(2, tokens.count)
            return shared < needed
        }
    }

    public static func overlappingNotes(
        currentText: String,
        candidates: [CrossBookNote],
        limit: Int = 2
    ) -> [CrossBookNote] {
        let query = contentTokens(in: currentText)
        guard !query.isEmpty, limit > 0 else { return Array(candidates.prefix(max(0, limit))) }
        let scored = candidates.compactMap { candidate -> (CrossBookNote, Int)? in
            let body = candidate.note.quote + " " + candidate.note.body
            let overlap = query.intersection(contentTokens(in: body)).count
            return overlap > 0 ? (candidate, overlap) : nil
        }
        if scored.isEmpty {
            return Array(candidates.prefix(limit))
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.id < rhs.0.id
            }
            .prefix(limit)
            .map(\.0)
    }

    static func contentTokens(in text: String) -> Set<String> {
        let raw = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        return Set(raw.filter { $0.count >= 4 && !stopwords.contains($0) }.map(stem))
    }

    private static func normalizeWord(_ value: String) -> String {
        let edge = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return value.trimmingCharacters(in: edge).lowercased()
    }

    private static func stem(_ word: String) -> String {
        guard word.count > 4 else { return word }
        for suffix in ["ings", "ing", "ied", "ies", "ed", "es", "s"] {
            if word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
                return String(word.dropLast(suffix.count))
            }
        }
        return word
    }
}

public struct CrossBookNote: Equatable, Sendable, Identifiable {
    public var id: String { "\(bookFingerprint):\(note.id)" }
    public var bookFingerprint: String
    public var bookTitle: String
    public var bookPath: String
    public var sidecarPath: String
    public var vaultBookFolder: String?
    public var note: NoteEntry

    public init(
        bookFingerprint: String,
        bookTitle: String,
        bookPath: String,
        sidecarPath: String,
        vaultBookFolder: String?,
        note: NoteEntry
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookTitle = bookTitle
        self.bookPath = bookPath
        self.sidecarPath = sidecarPath
        self.vaultBookFolder = vaultBookFolder
        self.note = note
    }
}

public struct DueReviewEntry: Equatable, Sendable, Identifiable {
    public var id: String { "\(bookFingerprint):\(card.id)" }
    public var bookFingerprint: String
    public var bookTitle: String
    public var bookPath: String
    public var sidecarPath: String
    public var vaultBookFolder: String?
    public var card: FSRSCard
    public var note: NoteEntry?
    public var word: WordEntry?
    public var scenarios: [TransferScenario]

    public init(
        bookFingerprint: String,
        bookTitle: String,
        bookPath: String,
        sidecarPath: String,
        vaultBookFolder: String?,
        card: FSRSCard,
        note: NoteEntry? = nil,
        word: WordEntry? = nil,
        scenarios: [TransferScenario] = []
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookTitle = bookTitle
        self.bookPath = bookPath
        self.sidecarPath = sidecarPath
        self.vaultBookFolder = vaultBookFolder
        self.card = card
        self.note = note
        self.word = word
        self.scenarios = scenarios
    }

    public var isWord: Bool { card.itemKind == .word }
}
