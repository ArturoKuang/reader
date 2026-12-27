import Foundation
import ReaderStorage
import ReaderModels

public struct Focus: Equatable, Sendable {
    public var quote: String
    public var page: Int?
    public var section: String?
    public var cfi: String?

    public init(quote: String, page: Int? = nil, section: String? = nil, cfi: String? = nil) {
        self.quote = quote
        self.page = page
        self.section = section
        self.cfi = cfi
    }
}

public enum AIPurpose: Equatable, Sendable {
    case ask(String)
    case explainWord(String)
    case explainSimply
    case summarizeSection
    case suggestNote
    /// Structured pre-read briefing for the current chapter/section.
    case chapterBrief(chapterTitle: String?, conceptTerms: [String])
    /// Concise 2-sentence plain-English paraphrase + argument connection for a dense passage.
    case unpackPassage
    /// One sharp active-recall question for the current section/page.
    case recallQuestion(chapterTitle: String?)
    /// Concise verification & nuance feedback on the reader's recall answer.
    case recallFeedback(question: String, userAnswer: String)
    /// Help beside a selection. Its size decides the shape of the reply.
    case help(HelpSize)
    /// The same passage once more, through an everyday example.
    case anotherWay
    /// A question the reader typed while help was open.
    case followUp(String)

    /// Help sits beside the passage, so a page citation would only repeat where the reader is.
    var citesPages: Bool {
        switch self {
        case .help, .anotherWay, .followUp: return false
        default: return true
        }
    }

    /// Explaining a passage needs only the text around it, so a command-line tutor gets that in
    /// its prompt and answers at once instead of opening files.
    var fitsInPrompt: Bool {
        switch self {
        case .help, .anotherWay: return true
        default: return false
        }
    }
}

public enum ContextMode: String, Equatable, Sendable {
    case wholeBook
    case chapterPlusPassages
}

public struct ConversationTurn: Equatable, Sendable, Codable {
    public enum Role: String, Equatable, Sendable, Codable {
        case user
        case assistant
    }

    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

public struct PromptBundle: Equatable, Sendable {
    public var system: String
    public var user: String
    public var messages: [ConversationTurn]
    public var contextMode: ContextMode
    public var estimatedTokens: Int

    public init(
        system: String,
        user: String,
        messages: [ConversationTurn] = [],
        contextMode: ContextMode,
        estimatedTokens: Int
    ) {
        self.system = system
        self.user = user
        self.messages = messages.isEmpty ? [ConversationTurn(role: .user, text: user)] : messages
        self.contextMode = contextMode
        self.estimatedTokens = estimatedTokens
    }
}

public enum PromptAssembly {
    public static func estimateTokens(_ text: String) -> Int {
        max(1, text.utf8.count / 4)
    }

    /// `tokenBudget` is the maximum estimated size of the system prompt plus the user
    /// message and prior conversation turns. When the whole book does not fit, the current
    /// section is kept in full (truncated only if it alone exceeds the budget) and other
    /// paragraphs are added by overlap with the question and the focus.
    public static func assemble(
        book: BookText,
        focus: Focus?,
        purpose: AIPurpose,
        history: [ConversationTurn] = [],
        tokenBudget: Int
    ) -> PromptBundle {
        let system = systemPrompt(partial: false, cites: purpose.citesPages)
        let question = questionLine(purpose)
        let focusBlock = renderFocus(focus)
        let trimmedHistory = trimHistory(history, budget: max(128, tokenBudget / 4))
        let historyTokens = trimmedHistory.reduce(0) { $0 + estimateTokens($1.text) + 8 }

        let fullBookText = renderBook(book, pages: book.pages, partial: false)
        let fullUser = fullBookText + "\n" + focusBlock + "\n" + question
        let fullEstimate = estimateTokens(system + fullUser) + historyTokens
        if fullEstimate <= max(tokenBudget, 1) {
            let messages = buildMessages(
                bookContext: fullBookText + "\n" + focusBlock,
                history: trimmedHistory,
                currentQuestion: question
            )
            return PromptBundle(
                system: system,
                user: fullUser,
                messages: messages,
                contextMode: .wholeBook,
                estimatedTokens: fullEstimate
            )
        }

        let partialSystem = systemPrompt(partial: true, cites: purpose.citesPages)
        let focusPages = relevantPages(book: book, focus: focus)
        var chosen: [BookPage] = []
        let effectiveBookBudget = max(64, tokenBudget - historyTokens)
        var used = estimateTokens(partialSystem + focusBlock + question + "<book title=\"\" pages=\"0\" partial=\"chapter-plus-passages\">\n</book>\n")
        for page in focusPages {
            let piece = renderPage(page)
            let cost = estimateTokens(piece)
            if used + cost > effectiveBookBudget && !chosen.isEmpty {
                break
            }
            if used + cost > effectiveBookBudget {
                var truncated = page
                truncated.text = truncate(page.text, budget: max(32, effectiveBookBudget - used))
                chosen.append(truncated)
                used += estimateTokens(renderPage(truncated))
                break
            }
            chosen.append(page)
            used += cost
        }

        let historyTerms = trimmedHistory.suffix(4).map(\.text).joined(separator: " ")
        let terms = tokens(of: (focus?.quote ?? "") + " " + questionText(purpose) + " " + historyTerms)
        var passages: [(page: BookPage, text: String, score: Int)] = []
        for page in book.pages where !focusPages.contains(where: { $0.marker == page.marker && $0.page == page.page && $0.spineIndex == page.spineIndex }) {
            for paragraph in page.text.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
                let score = tokens(of: paragraph).intersection(terms).count
                if score > 0 {
                    passages.append((page, paragraph, score))
                }
            }
        }
        passages.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return (lhs.page.page ?? lhs.page.spineIndex ?? 0) < (rhs.page.page ?? rhs.page.spineIndex ?? 0)
        }
        var extras: [BookPage] = []
        for passage in passages {
            let page = BookPage(marker: passage.page.marker, section: passage.page.section, text: passage.text, page: passage.page.page, spineIndex: passage.page.spineIndex)
            let cost = estimateTokens(renderPage(page))
            if used + cost > effectiveBookBudget { continue }
            extras.append(page)
            used += cost
        }
        let pages = chosen + extras
        let partialBookText = renderBook(book, pages: pages, partial: true)
        let user = partialBookText + "\n" + focusBlock + "\n" + question
        let messages = buildMessages(
            bookContext: partialBookText + "\n" + focusBlock,
            history: trimmedHistory,
            currentQuestion: question
        )
        return PromptBundle(
            system: partialSystem,
            user: user,
            messages: messages,
            contextMode: .chapterPlusPassages,
            estimatedTokens: estimateTokens(partialSystem + user) + historyTokens
        )
    }

    private static func trimHistory(_ history: [ConversationTurn], budget: Int) -> [ConversationTurn] {
        let nonEmpty = history.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else { return [] }
        // Keep the most recent turns within the history token budget.
        var kept: [ConversationTurn] = []
        var used = 0
        for turn in nonEmpty.reversed() {
            let cost = estimateTokens(turn.text) + 8
            if used + cost > budget && !kept.isEmpty { break }
            kept.append(turn)
            used += cost
        }
        var ordered = Array(kept.reversed())
        // Ensure history begins with a user turn so Anthropic/OpenAI alternation is valid.
        while ordered.first?.role == .assistant {
            ordered.removeFirst()
        }
        return ordered
    }

    private static func buildMessages(
        bookContext: String,
        history: [ConversationTurn],
        currentQuestion: String
    ) -> [ConversationTurn] {
        guard !history.isEmpty else {
            return [ConversationTurn(role: .user, text: bookContext + "\n" + currentQuestion)]
        }
        // Normalize alternating roles and attach bookContext to the opening user message.
        var normalized: [ConversationTurn] = []
        for turn in history {
            if let last = normalized.last, last.role == turn.role {
                normalized[normalized.count - 1].text += "\n\n" + turn.text
            } else {
                normalized.append(turn)
            }
        }
        if normalized.first?.role == .user {
            normalized[0].text = bookContext + "\n\n" + normalized[0].text
        } else {
            normalized.insert(ConversationTurn(role: .user, text: bookContext), at: 0)
        }
        if normalized.last?.role == .user {
            normalized[normalized.count - 1].text += "\n\n" + currentQuestion
        } else {
            normalized.append(ConversationTurn(role: .user, text: currentQuestion))
        }
        return normalized
    }

    public static func bookFile(_ book: BookText) -> String {
        book.pages.map { "[\($0.marker)]\n\($0.text)" }.joined(separator: "\n\n")
    }

    public static func focusFile(
        book: BookText,
        focus: Focus?,
        question: String,
        history: [ConversationTurn] = [],
        citesPages: Bool = true
    ) -> String {
        var lines = ["# Focus", ""]
        lines.append("Book: \(book.title)")
        if let page = focus?.page { lines.append("Page: \(page)") }
        if let section = focus?.section { lines.append("Section: \(section)") }
        if let cfi = focus?.cfi { lines.append("CFI: \(cfi)") }
        lines.append("")
        lines.append("Selection:")
        lines.append("> \(focus?.quote ?? "")")
        let recent = trimHistory(history, budget: 3_000)
        if !recent.isEmpty {
            lines.append("")
            lines.append("## Conversation So Far")
            lines.append("")
            for turn in recent {
                let speaker = turn.role == .user ? "Reader" : "Assistant"
                lines.append("**\(speaker):** \(turn.text)")
                lines.append("")
            }
        }
        lines.append("")
        lines.append("Question:")
        lines.append(question)
        lines.append("")
        lines.append((citesPages ? "Cite pages as (p. N). " : "") + "Do not modify any files.")
        return lines.joined(separator: "\n")
    }

    /// One prompt for a command-line tutor that is not given any files.
    static func inline(_ prompt: PromptBundle) -> String {
        guard prompt.messages.count > 1 else { return prompt.system + "\n\n" + prompt.user }
        let said = prompt.messages.map { ($0.role == .user ? "Reader:\n" : "You:\n") + $0.text }
        return ([prompt.system] + said).joined(separator: "\n\n")
    }

    private static func systemPrompt(partial: Bool, cites: Bool) -> String {
        var text = "You answer questions about the book below."
        if cites { text += " Cite pages as (p. N)." }
        if partial {
            text += " The book was longer than the context window, so this request has the current section and the passages that best match the question. Say if the answer needs text you were not given."
        }
        return text
    }

    private static func questionLine(_ purpose: AIPurpose) -> String {
        "Question: " + questionText(purpose)
    }

    public static func questionText(_ purpose: AIPurpose) -> String {
        switch purpose {
        case .ask(let question):
            return question
        case .explainWord(let word):
            return "In this passage, what does \"\(word)\" mean?"
        case .explainSimply:
            return "Explain this passage in simpler words."
        case .summarizeSection:
            return "Summarize this section."
        case .suggestNote:
            return "Suggest a short reading note for this passage, written the way the reader might keep it."
        case .chapterBrief(let chapterTitle, let conceptTerms):
            let scope = chapterTitle.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "\"\($0)\"" } ?? "this chapter/section"
            var lines = [
                "Create a concise Pre-Read Brief for \(scope) so the reader builds a mental map before reading in full. Use exactly these Markdown sections:",
                "## Core Thesis (2 sentences max)",
                "## Questions This Section Answers (3–5 short bullets)",
                "## Argument Map (3–6 short ordered bullets tracking the flow of ideas)",
                "## Key Terms & Concepts to Watch (3–6 terms with 1-line definitions in context)",
                "Keep the entire brief scannable in under 90 seconds. Do not spoil unnecessary anecdotes; focus on load-bearing claims and structure."
            ]
            if !conceptTerms.isEmpty {
                let list = conceptTerms.prefix(12).joined(separator: ", ")
                lines.append("Pay special attention to these tracked book concepts if they appear here: \(list).")
            }
            return lines.joined(separator: "\n")
        case .unpackPassage:
            return "Unpack this passage concisely: first give a 2-sentence plain-English paraphrase of what the author is claiming, then 1 sentence explaining how it connects to the surrounding argument. No preamble."
        case .recallQuestion(let chapterTitle):
            let scope = chapterTitle.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "\"\($0)\"" } ?? "the current section"
            return "Write exactly ONE concise active-recall comprehension question (1–2 sentences, no answer, no preamble) that tests whether the reader grasped the core claim or mechanism of \(scope)."
        case .recallFeedback(let question, let userAnswer):
            return "The reader answered this recall checkpoint question:\nQuestion: \(question)\nReader's answer: \(userAnswer)\nGive concise feedback in 2–3 sentences: confirm what they got right, and briefly add any key nuance or correction grounded in the book."
        case .help(let size):
            return PassageHelp.question(size)
        case .anotherWay:
            return PassageHelp.anotherWay
        case .followUp(let question):
            return PassageHelp.followUp(question)
        }
    }

    private static func relevantPages(book: BookText, focus: Focus?) -> [BookPage] {
        if let section = focus?.section, !section.isEmpty {
            let matches = book.pages.filter { $0.section == section }
            if !matches.isEmpty { return matches }
        }
        if let page = focus?.page, let match = book.pages.first(where: { $0.page == page }) {
            return [match]
        }
        if let focus, let match = book.pages.first(where: { $0.text.contains(focus.quote) }) {
            return [match]
        }
        return Array(book.pages.prefix(1))
    }

    private static func renderBook(_ book: BookText, pages: [BookPage], partial: Bool) -> String {
        let partialAttribute = partial ? " partial=\"chapter-plus-passages\"" : ""
        var text = "<book title=\"\(escape(book.title))\" pages=\"\(book.pages.count)\"\(partialAttribute)>\n"
        for page in pages {
            text += renderPage(page)
        }
        text += "</book>"
        return text
    }

    private static func renderPage(_ page: BookPage) -> String {
        var text = "[\(page.marker)]\n"
        text += page.text
        if !page.text.hasSuffix("\n") { text += "\n" }
        return text
    }

    private static func renderFocus(_ focus: Focus?) -> String {
        guard let focus else { return "<focus>\n\n</focus>" }
        var attributes = ""
        if let page = focus.page { attributes += " page=\"\(page)\"" }
        if let section = focus.section, !section.isEmpty { attributes += " section=\"\(escape(section))\"" }
        if let cfi = focus.cfi, !cfi.isEmpty { attributes += " cfi=\"\(escape(cfi))\"" }
        return "<focus\(attributes)>\n\(focus.quote)\n</focus>"
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    private static func tokens(of text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
    }

    private static func truncate(_ text: String, budget: Int) -> String {
        let limit = max(16, budget * 4)
        if text.utf8.count <= limit { return text }
        let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[..<end]) + "…"
    }
}

public enum BookTextCache {
    public static func path(caches: String, fingerprint: String) -> String {
        let name = fingerprint.replacingOccurrences(of: ":", with: "-") + ".json"
        return Paths.join(Paths.join(caches, "Reader"), name)
    }

    public static func load(caches: String, fingerprint: String, fs: FileSystem) -> BookText? {
        let file = path(caches: caches, fingerprint: fingerprint)
        guard fs.exists(file), let data = try? fs.read(file) else { return nil }
        return try? JSONDecoder().decode(BookText.self, from: data)
    }

    public static func save(_ book: BookText, caches: String, fingerprint: String, fs: FileSystem) throws {
        let file = path(caches: caches, fingerprint: fingerprint)
        try fs.createDirectory(Paths.parent(file))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try fs.write(file, try encoder.encode(book))
    }
}
