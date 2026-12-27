import Foundation
import ReaderModels

/// How much was selected decides what help says. There is no mode to choose.
public enum HelpSize: String, Equatable, Sendable, Codable {
    /// A word or a short term: what it means here.
    case word
    /// A sentence or two: its hard parts, each beside plain wording.
    case sentence
    /// A longer passage: the steps of its argument.
    case argument

    public static func of(_ text: String) -> HelpSize {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentences = Sentences.count(trimmed)
        if sentences > 2 { return .argument }
        let words = trimmed.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }
        let unspaced = words.contains { $0.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) } }
        if unspaced { return trimmed.count <= 6 ? .word : .sentence }
        let finished = trimmed.last.map { ".!?…".contains($0) } ?? false
        if sentences < 2, words.count <= 4, trimmed.count <= 60, words.count <= 2 || !finished { return .word }
        return .sentence
    }
}

/// One part of an explanation, tied to the book's own words.
public struct HelpPiece: Equatable, Sendable, Codable, Identifiable {
    public var id: Int
    /// Copied from the passage. Empty when the reply did not quote it.
    public var quote: String
    public var plain: String

    public init(id: Int, quote: String, plain: String) {
        self.id = id
        self.quote = quote
        self.plain = plain
    }
}

/// An answer to a follow-up question.
public struct HelpAnswer: Equatable, Sendable, Codable {
    public var text: String
    /// The line in the book the answer rests on, when it named one.
    public var source: String?
    /// The answer uses knowledge the book does not contain.
    public var beyond: Bool

    public init(text: String, source: String? = nil, beyond: Bool = false) {
        self.text = text
        self.source = source
        self.beyond = beyond
    }
}

public enum PassageHelp {
    static let beyondMark = "Beyond this book"

    private static let manner = """
    Use plain, everyday words and short sentences. Keep names and pronouns clear from the surrounding text. \
    Do not praise, quiz or address the reader. Do not add an introduction, a heading, a list marker, a page citation or a closing remark.
    """

    public static func question(_ size: HelpSize) -> String {
        switch size {
        case .word:
            return "What does this mean in this passage?"
        case .sentence:
            return """
            Help the reader read the selected passage for themselves. Pick its 1 to 4 hardest parts, in the order they appear. \
            For each part write two lines and then a blank line:
            > the exact words from the selection, copied character for character, at most 12 words
            what those words say here, in one sentence of at most 25 words

            Quote only the selection. \(manner)
            """
        case .argument:
            return """
            Show how the selected passage makes its argument, in 2 to 6 steps and in the order they appear. \
            For each step write two lines and then a blank line:
            > the first 4 to 10 words of the sentence where the step starts, copied character for character
            what the step claims or does, in one sentence of at most 20 words

            Quote only the selection. \(manner)
            """
        }
    }

    public static let anotherWay = """
    Explain the selected passage another way, with one concrete everyday example. Use at most 3 sentences and do not repeat your earlier wording. \(manner)
    """

    public static func followUp(_ question: String) -> String {
        """
        \(question)

        Answer about the selected passage in at most 4 short sentences. If one line of the book supports the answer, end with a new line that starts with "> " \
        and copies up to 20 words of it exactly. If the answer relies on something the book does not say, make "\(beyondMark):" the first line. \(manner)
        """
    }

    /// The text around a passage: enough to explain it, without sending the whole book.
    /// `index` is the EPUB spine item or Markdown section, for books without page numbers.
    public static func surroundings(of quote: String, page: Int?, index: Int?, in book: BookText, reach: Int = 4_000) -> BookText? {
        func holds(_ candidate: BookPage) -> Bool { LooseText.range(of: quote, in: candidate.text) != nil }
        let named = book.pages.indices.filter { at in
            if let page { return book.pages[at].page == page }
            if let index { return (book.pages[at].spineIndex ?? at) == index }
            return false
        }
        guard let middle = named.first(where: { holds(book.pages[$0]) }) ?? named.first ?? book.pages.firstIndex(where: holds) else { return nil }
        let text = book.pages[middle].text as NSString
        let place = LooseText.range(of: quote, in: text as String) ?? NSRange(location: 0, length: min(text.length, reach))
        let start = max(0, place.location - reach)
        let end = min(text.length, NSMaxRange(place) + reach)
        func part(_ at: Int, _ range: NSRange, of source: NSString) -> BookPage {
            var page = book.pages[at]
            page.text = source.substring(with: source.rangeOfComposedCharacterSequences(for: range))
            return page
        }
        var pages = [part(middle, NSRange(location: start, length: end - start), of: text)]
        let missingBefore = reach - (place.location - start)
        if missingBefore > 0, middle > 0 {
            let before = book.pages[middle - 1].text as NSString
            let length = min(before.length, missingBefore)
            pages.insert(part(middle - 1, NSRange(location: before.length - length, length: length), of: before), at: 0)
        }
        let missingAfter = reach - (end - NSMaxRange(place))
        if missingAfter > 0, middle + 1 < book.pages.count {
            let after = book.pages[middle + 1].text as NSString
            pages.append(part(middle + 1, NSRange(location: 0, length: min(after.length, missingAfter)), of: after))
        }
        return BookText(title: book.title, pages: pages.filter { $0.text.contains(where: \.isLetter) })
    }

    /// Reads the quote-and-explanation pairs of a reply. Also works on a reply that is
    /// still arriving: the last pair is held back until its explanation has begun.
    public static func pieces(from reply: String) -> [HelpPiece] {
        var pieces: [(quote: [String], plain: [String])] = []
        for raw in reply.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") { continue }
            if line.hasPrefix(">") {
                let quote = line.drop { $0 == ">" || $0 == " " }
                if let last = pieces.last, last.plain.isEmpty {
                    pieces[pieces.count - 1].quote.append(String(quote))
                } else {
                    pieces.append((quote: [String(quote)], plain: []))
                }
            } else if pieces.isEmpty {
                // Text before the first quote is either a stray introduction or a reply that ignored the format.
                pieces.append((quote: [], plain: [line]))
            } else {
                pieces[pieces.count - 1].plain.append(line)
            }
        }
        if pieces.count > 1, pieces[0].quote.isEmpty { pieces.removeFirst() }
        return pieces.enumerated().compactMap { index, piece in
            let plain = plainText(piece.plain.joined(separator: " "))
            guard !plain.isEmpty else { return nil }
            return HelpPiece(id: index, quote: unquoted(piece.quote.joined(separator: " ")), plain: plain)
        }
    }

    public static func answer(from reply: String) -> HelpAnswer {
        var beyond = false
        var body: [String] = []
        var source: [String] = []
        for raw in reply.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(">") {
                source.append(String(line.drop { $0 == ">" || $0 == " " }))
                continue
            }
            if body.allSatisfy(\.isEmpty) {
                let bare = line.drop { "*_".contains($0) }
                if bare.lowercased().hasPrefix(beyondMark.lowercased()) {
                    beyond = true
                    line = String(bare.dropFirst(beyondMark.count).drop { ":*_. ".contains($0) })
                }
            }
            body.append(line)
        }
        let paragraphs = body.split(whereSeparator: \.isEmpty).map { plainText($0.joined(separator: " ")) }.filter { !$0.isEmpty }
        let quote = unquoted(source.joined(separator: " "))
        return HelpAnswer(text: paragraphs.joined(separator: "\n\n"), source: quote.isEmpty ? nil : quote, beyond: beyond)
    }

    /// The reply is prose. Emphasis marks and list numbers would only be noise in a card.
    static func plainText(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: #"^(?:[-*•]|\d{1,2}[.)])\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*\(p{1,2}\. ?[\d–-]+\)"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unquoted(_ value: String) -> String {
        let marks = CharacterSet(charactersIn: "\"“”*_ ").union(.whitespacesAndNewlines)
        return value.trimmingCharacters(in: marks)
    }
}

/// Explanations already asked for in this sitting, so opening one again is instant and free.
public struct HelpCache: Sendable {
    private var replies: [String: [HelpPiece]] = [:]

    public init() {}

    private static func key(_ text: String, _ size: HelpSize) -> String { size.rawValue + UnpackCache.key(for: text) }

    public func pieces(for text: String, size: HelpSize) -> [HelpPiece]? { replies[Self.key(text, size)] }

    public mutating func store(_ pieces: [HelpPiece], for text: String, size: HelpSize) {
        guard !pieces.isEmpty else { return }
        replies[Self.key(text, size)] = pieces
    }
}
