import Foundation
import ReaderModels
import ReaderStorage

public struct BlindRubricClaim: Codable, Equatable, Sendable {
    public var id: String
    public var claim: String
    public var quote: String
    public var trap: String?

    public init(id: String, claim: String, quote: String, trap: String? = nil) {
        self.id = id
        self.claim = claim
        self.quote = quote
        self.trap = trap
    }
}

public struct BlindRubric: Codable, Equatable, Sendable {
    public var claims: [BlindRubricClaim]
    public var twist: HonestCheckTwist?

    public init(claims: [BlindRubricClaim], twist: HonestCheckTwist? = nil) {
        self.claims = claims
        self.twist = twist
    }
}

public struct PreReadQuestionResult: Codable, Equatable, Sendable {
    public var question: String
    public var answerQuote: String?

    public init(question: String, answerQuote: String? = nil) {
        self.question = question
        self.answerQuote = answerQuote
    }
}

public enum HonestCheckStage: Equatable, Sendable {
    case listingClaims
    case readingDraft
}

public enum LearningPrompts {
    /// Stage 1: receives ONLY the passage — never the reader's draft — so the rubric cannot be biased.
    public static func honestCheckStage1Prompt(passage: String, section: String?) -> String {
        let context = section.map { "Section: \($0)\n" } ?? ""
        return """
        You are building a blind reading-comprehension rubric before seeing any reader draft.
        List 3 to 5 essential factual claims stated in the passage below, each anchored to a short exact quote, plus one "Change one thing" transfer twist that tests whether a paraphrase holds up under a constraint change.
        Never praise or address the reader. Return ONLY valid JSON with no extra prose:
        {"claims":[{"id":"c1","claim":"...","quote":"exact short substring from passage","trap":"common misreading"}],"twist":{"prompt":"Change one thing: ...","quote":"exact short substring"}}

        \(context)Passage:
        \"\"\"
        \(passage)
        \"\"\"
        """
    }

    /// Stage 2: evaluates the reader's draft strictly against the frozen rubric without flattery.
    public static func honestCheckStage2Prompt(
        passage: String,
        rubric: BlindRubric,
        draft: String
    ) -> String {
        let rubricJSON = encodeJSON(rubric.claims)
        return """
        Evaluate the reader's draft strictly against the fixed claims listed before reading the draft.
        Never flatter, praise, or soften errors. Never rewrite the reader's draft.
        For each claim id, classify status as exactly one of:
        - "holds": accurately expressed in the reader's draft
        - "missing": omitted from the reader's draft
        - "inverted": contradicted, overstated, or turned around by the reader's draft
        Return ONLY valid JSON with no extra prose:
        {"evaluations":[{"id":"c1","status":"holds|missing|inverted","readerPhrase":"exact short quote from draft or null","explanation":"concise factual contrast"}]}

        Frozen claims:
        \(rubricJSON)

        Passage:
        \"\"\"
        \(passage)
        \"\"\"

        Reader's draft:
        \"\"\"
        \(draft)
        \"\"\"
        """
    }

    /// Chapter Wrap Stage 1: extracts core chapter claims before reading the reader's recall.
    public static func chapterWrapStage1Prompt(chapterTitle: String, chapterText: String) -> String {
        let clipped = String(chapterText.prefix(12_000))
        return """
        You are building a blind chapter rubric before seeing the reader's free recall.
        List 4 to 6 core claims or mechanisms from "\(chapterTitle)", each with a short exact quote from the text and a common misreading trap.
        Return ONLY valid JSON with no extra prose:
        {"claims":[{"id":"c1","claim":"...","quote":"exact short substring","trap":"common misreading"}],"twist":null}

        Chapter text:
        \"\"\"
        \(clipped)
        \"\"\"
        """
    }

    /// Chapter Wrap Stage 2: emits ONLY omissions and inversions; never lists points that hold.
    public static func chapterWrapStage2Prompt(rubric: BlindRubric, recall: String) -> String {
        let rubricJSON = encodeJSON(rubric.claims)
        return """
        Compare the reader's free recall strictly against the frozen chapter claims below.
        Never flatter or praise. Never rewrite the reader's recall.
        Include ONLY claims whose status is "missing" or "inverted". Omit claims that hold.
        Return ONLY valid JSON with no extra prose:
        {"evaluations":[{"id":"c1","status":"missing|inverted","readerPhrase":"exact short quote from recall or null","explanation":"concise factual contrast"}]}

        Frozen chapter claims:
        \(rubricJSON)

        Reader's free recall:
        \"\"\"
        \(recall)
        \"\"\"
        """
    }

    public static func transferScenarioPrompt(
        bookTitle: String,
        quote: String,
        noteBody: String,
        previousPrompts: [String]
    ) -> String {
        let avoided = previousPrompts.isEmpty ? "None." : previousPrompts.joined(separator: " | ")
        return """
        Write one concrete transfer question that tests whether the reader can apply the principle in their note below to a different real-world setting.
        Do not give away the answer inside the question. Do not flatter or use chatbot phrasing.
        Avoid repeating these earlier scenarios: \(avoided)
        Return ONLY valid JSON with no extra prose:
        {"prompt":"...","guidance":"1 concise sentence explaining what to check after revealing the note"}

        Book: \(bookTitle)
        Passage quote: "\(quote)"
        Reader's note: "\(noteBody)"
        """
    }

    public static func preReadQuestionPrompt(
        bookTitle: String,
        section: String?,
        excerpt: String
    ) -> String {
        let clipped = String(excerpt.prefix(4_000))
        let sec = section ?? "upcoming section"
        return """
        Write one short curiosity/prediction question whose answer appears in the excerpt below, so the reader can guess before reading.
        Do not reveal the answer. Return ONLY valid JSON with no extra prose:
        {"question":"...","answerQuote":"exact short substring that answers it"}

        Book: \(bookTitle) (\(sec))
        Excerpt:
        \"\"\"
        \(clipped)
        \"\"\"
        """
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum LearningPromptParser {
    public static func extractJSONObject(from raw: String) throws -> [String: JSONValue] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fenceStart = cleaned.range(of: "```") {
            var afterFence = cleaned[fenceStart.upperBound...]
            if afterFence.hasPrefix("json") || afterFence.hasPrefix("JSON") {
                afterFence = afterFence.dropFirst(4)
            }
            if let fenceEnd = afterFence.range(of: "```") {
                cleaned = String(afterFence[..<fenceEnd.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard let firstBrace = cleaned.firstIndex(of: "{"),
              let lastBrace = cleaned.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            throw ReaderFailure("Expected JSON object in learning response.")
        }
        let slice = String(cleaned[firstBrace...lastBrace])
        guard let object = JSONValue.parse(slice)?.object else {
            throw ReaderFailure("Could not parse JSON in learning response.")
        }
        return object
    }

    public static func parseRubric(_ raw: String) throws -> BlindRubric {
        let object = try extractJSONObject(from: raw)
        let claimValues = object["claims"]?.array ?? []
        var claims: [BlindRubricClaim] = []
        for (index, item) in claimValues.enumerated() {
            guard let claimText = item["claim"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !claimText.isEmpty else { continue }
            let id = item["id"]?.string ?? "c\(index + 1)"
            let quote = item["quote"]?.string ?? ""
            let trap = item["trap"]?.string
            claims.append(BlindRubricClaim(id: id, claim: claimText, quote: quote, trap: trap))
        }
        guard !claims.isEmpty else {
            throw ReaderFailure("Blind rubric returned no claims.")
        }
        var twist: HonestCheckTwist?
        if let twistObj = object["twist"]?.object,
           let prompt = twistObj["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prompt.isEmpty {
            twist = HonestCheckTwist(prompt: prompt, quote: twistObj["quote"]?.string)
        }
        return BlindRubric(claims: claims, twist: twist)
    }

    public static func parseHonestCheckEvaluations(
        _ raw: String,
        rubric: BlindRubric,
        draft: String,
        passageQuote: String,
        providerLabel: String,
        now: TimeInterval
    ) throws -> HonestCheckResult {
        let object = try extractJSONObject(from: raw)
        let rows = object["evaluations"]?.array ?? []
        var byID: [String: JSONValue] = [:]
        for row in rows {
            if let id = row["id"]?.string { byID[id] = row }
        }
        let claims = rubric.claims.map { claim -> HonestCheckClaim in
            let row = byID[claim.id]
            let statusRaw = row?["status"]?.string?.lowercased() ?? "missing"
            let status = ClaimStatus(rawValue: statusRaw) ?? .missing
            let phrase = row?["readerPhrase"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            let explanation = row?["explanation"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (claim.trap ?? claim.claim)
            return HonestCheckClaim(
                id: claim.id,
                claim: claim.claim,
                quote: claim.quote,
                status: status,
                readerPhrase: (phrase?.isEmpty == false) ? phrase : nil,
                explanation: explanation
            )
        }
        return HonestCheckResult(
            draft: draft,
            passageQuote: passageQuote,
            rubricClaims: claims,
            twist: rubric.twist,
            providerLabel: providerLabel,
            checkedAt: now
        )
    }

    public static func parseChapterGaps(
        _ raw: String,
        rubric: BlindRubric,
        highlightedQuotes: [String],
        notes: [NoteEntry]
    ) throws -> [ChapterWrapGap] {
        let object = try extractJSONObject(from: raw)
        let rows = object["evaluations"]?.array ?? []
        let claimsByID = Dictionary(uniqueKeysWithValues: rubric.claims.map { ($0.id, $0) })
        var gaps: [ChapterWrapGap] = []
        for row in rows {
            guard let id = row["id"]?.string,
                  let statusRaw = row["status"]?.string?.lowercased(),
                  let status = ClaimStatus(rawValue: statusRaw),
                  status != .holds else { continue }
            let claim = claimsByID[id]
            let quote = claim?.quote ?? ""
            let phrase = row["readerPhrase"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            let explanation = row["explanation"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? claim?.claim ?? ""
            let wasHighlighted = !quote.isEmpty && highlightedQuotes.contains {
                $0.localizedCaseInsensitiveContains(quote) || quote.localizedCaseInsensitiveContains($0)
            }
            let related = !quote.isEmpty ? notes.first {
                $0.quote.localizedCaseInsensitiveContains(quote) || quote.localizedCaseInsensitiveContains($0.quote)
            }?.body : nil
            gaps.append(ChapterWrapGap(
                id: id,
                status: status,
                readerPhrase: (phrase?.isEmpty == false) ? phrase : nil,
                explanation: explanation,
                quote: quote,
                page: nil,
                wasHighlighted: wasHighlighted,
                relatedNoteSnippet: related
            ))
        }
        return gaps.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status == .inverted }
            return lhs.id < rhs.id
        }
    }

    public static func parseTransferScenario(_ raw: String) throws -> TransferScenario {
        let object = try extractJSONObject(from: raw)
        guard let prompt = object["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !prompt.isEmpty else {
            throw ReaderFailure("Transfer scenario returned no prompt.")
        }
        return TransferScenario(prompt: prompt, guidance: object["guidance"]?.string)
    }

    public static func parsePreReadQuestion(_ raw: String) throws -> PreReadQuestionResult {
        let object = try extractJSONObject(from: raw)
        guard let question = object["question"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !question.isEmpty else {
            throw ReaderFailure("Pre-read prompt returned no question.")
        }
        return PreReadQuestionResult(question: question, answerQuote: object["answerQuote"]?.string)
    }
}

public final class LearningAIRunner {
    private let router: AIRouter

    public init(router: AIRouter) {
        self.router = router
    }

    public func runHonestCheck(
        book: BookText,
        focus: Focus,
        draft: String,
        provider: ProviderID,
        cliDirectory: String,
        originalBookPath: String?,
        fs: FileSystem,
        now: TimeInterval,
        onStage: @escaping @Sendable (HonestCheckStage) -> Void = { _ in }
    ) async throws -> HonestCheckResult {
        onStage(.listingClaims)
        let stage1Prompt = LearningPrompts.honestCheckStage1Prompt(passage: focus.quote, section: focus.section)
        let stage1Result = try await router.answer(
            book: book,
            focus: focus,
            purpose: .ask(stage1Prompt),
            history: [],
            provider: provider,
            cliDirectory: Paths.join(cliDirectory, "stage1"),
            originalBookPath: originalBookPath,
            fs: fs
        )
        let rubric = try LearningPromptParser.parseRubric(stage1Result.text)

        onStage(.readingDraft)
        let stage2Prompt = LearningPrompts.honestCheckStage2Prompt(
            passage: focus.quote,
            rubric: rubric,
            draft: draft
        )
        let stage2Result = try await router.answer(
            book: book,
            focus: focus,
            purpose: .ask(stage2Prompt),
            history: [],
            provider: provider,
            cliDirectory: Paths.join(cliDirectory, "stage2"),
            originalBookPath: originalBookPath,
            fs: fs
        )
        return try LearningPromptParser.parseHonestCheckEvaluations(
            stage2Result.text,
            rubric: rubric,
            draft: draft,
            passageQuote: focus.quote,
            providerLabel: stage2Result.providerLabel,
            now: now
        )
    }

    public func runChapterGapCheck(
        book: BookText,
        chapterTitle: String,
        chapterText: String,
        recall: String,
        highlights: [HighlightEntry],
        notes: [NoteEntry],
        provider: ProviderID,
        cliDirectory: String,
        originalBookPath: String?,
        fs: FileSystem,
        onStage: @escaping @Sendable (HonestCheckStage) -> Void = { _ in }
    ) async throws -> [ChapterWrapGap] {
        onStage(.listingClaims)
        let stage1 = try await router.answer(
            book: book,
            focus: nil,
            purpose: .ask(LearningPrompts.chapterWrapStage1Prompt(chapterTitle: chapterTitle, chapterText: chapterText)),
            history: [],
            provider: provider,
            cliDirectory: Paths.join(cliDirectory, "wrap1"),
            originalBookPath: originalBookPath,
            fs: fs
        )
        let rubric = try LearningPromptParser.parseRubric(stage1.text)

        onStage(.readingDraft)
        let stage2 = try await router.answer(
            book: book,
            focus: nil,
            purpose: .ask(LearningPrompts.chapterWrapStage2Prompt(rubric: rubric, recall: recall)),
            history: [],
            provider: provider,
            cliDirectory: Paths.join(cliDirectory, "wrap2"),
            originalBookPath: originalBookPath,
            fs: fs
        )
        return try LearningPromptParser.parseChapterGaps(
            stage2.text,
            rubric: rubric,
            highlightedQuotes: highlights.map(\.quote),
            notes: notes
        )
    }

    public func generateTransferScenario(
        book: BookText,
        note: NoteEntry,
        previousPrompts: [String],
        provider: ProviderID,
        cliDirectory: String,
        originalBookPath: String?,
        fs: FileSystem
    ) async throws -> TransferScenario {
        let prompt = LearningPrompts.transferScenarioPrompt(
            bookTitle: book.title,
            quote: note.quote,
            noteBody: note.body,
            previousPrompts: previousPrompts
        )
        let result = try await router.answer(
            book: book,
            focus: Focus(quote: note.quote, page: note.page, section: note.section, cfi: note.cfi),
            purpose: .ask(prompt),
            history: [],
            provider: provider,
            cliDirectory: cliDirectory,
            originalBookPath: originalBookPath,
            fs: fs
        )
        return try LearningPromptParser.parseTransferScenario(result.text)
    }

    public func generatePreReadQuestion(
        book: BookText,
        section: String?,
        excerpt: String,
        provider: ProviderID,
        cliDirectory: String,
        originalBookPath: String?,
        fs: FileSystem
    ) async throws -> PreReadQuestionResult {
        let prompt = LearningPrompts.preReadQuestionPrompt(
            bookTitle: book.title,
            section: section,
            excerpt: excerpt
        )
        let result = try await router.answer(
            book: book,
            focus: nil,
            purpose: .ask(prompt),
            history: [],
            provider: provider,
            cliDirectory: cliDirectory,
            originalBookPath: originalBookPath,
            fs: fs
        )
        return try LearningPromptParser.parsePreReadQuestion(result.text)
    }
}
