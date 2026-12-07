import Foundation
import ReaderModels
import ReaderStorage

/// Structured Markdown blocks and inline runs for AI marginalia responses,
/// including clickable `(p. N)` / `(pp. N–M)` page citations. Foundation-only.
public enum AIMarkdownInline: Equatable, Sendable {
    case text(String)
    case bold(String)
    case italic(String)
    case code(String)
    case pageCitation(page: Int, label: String)
}

public struct AIMarkdownNumberedItem: Equatable, Sendable {
    public var number: Int
    public var inlines: [AIMarkdownInline]

    public init(number: Int, inlines: [AIMarkdownInline]) {
        self.number = number
        self.inlines = inlines
    }
}

public enum AIMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, inlines: [AIMarkdownInline])
    case paragraph([AIMarkdownInline])
    case bulletList([[AIMarkdownInline]])
    case numberedList([AIMarkdownNumberedItem])
    case blockquote([AIMarkdownInline])
    case codeBlock(language: String?, code: String)
}

public enum AIMarkdownParser {
    public static func parse(_ source: String) -> [AIMarkdownBlock] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [AIMarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // ATX heading
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, inlines: parseInlines(heading.text)))
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                blocks.append(.blockquote(parseInlines(quoteLines.joined(separator: "\n"))))
                continue
            }

            // Unordered list
            if isBulletLine(trimmed) != nil {
                var items: [[AIMarkdownInline]] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let content = isBulletLine(t) else { break }
                    items.append(parseInlines(content))
                    i += 1
                }
                blocks.append(.bulletList(items))
                continue
            }

            // Ordered list
            if isNumberedLine(trimmed) != nil {
                var items: [AIMarkdownNumberedItem] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let parsed = isNumberedLine(t) else { break }
                    items.append(AIMarkdownNumberedItem(number: parsed.number, inlines: parseInlines(parsed.text)))
                    i += 1
                }
                blocks.append(.numberedList(items))
                continue
            }

            // Paragraph
            var paraLines: [String] = []
            while i < lines.count {
                let current = lines[i]
                let t = current.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || parseHeading(t) != nil || t.hasPrefix(">") || isBulletLine(t) != nil || isNumberedLine(t) != nil {
                    break
                }
                paraLines.append(current)
                i += 1
            }
            if !paraLines.isEmpty {
                blocks.append(.paragraph(parseInlines(paraLines.joined(separator: "\n"))))
            }
        }

        return blocks
    }

    /// Parses inline code, bold, italic, and `(p. N)` / `[p. N]` / `(pp. N–M)` page citations.
    /// Code spans are never scanned for citations or formatting.
    public static func parseInlines(_ input: String) -> [AIMarkdownInline] {
        var result: [AIMarkdownInline] = []
        var buffer = ""
        var index = input.startIndex

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            result.append(contentsOf: splitCitations(in: buffer))
            buffer = ""
        }

        while index < input.endIndex {
            let ch = input[index]

            // Inline code: `...`
            if ch == "`" {
                let afterTick = input.index(after: index)
                if let closing = input[afterTick...].firstIndex(of: "`"), closing > afterTick {
                    flushBuffer()
                    result.append(.code(String(input[afterTick..<closing])))
                    index = input.index(after: closing)
                    continue
                }
            }

            // Bold: **...**
            if ch == "*", input.index(after: index) < input.endIndex, input[input.index(after: index)] == "*" {
                let contentStart = input.index(index, offsetBy: 2)
                if let closing = input[contentStart...].range(of: "**"), closing.lowerBound > contentStart {
                    flushBuffer()
                    result.append(.bold(String(input[contentStart..<closing.lowerBound])))
                    index = closing.upperBound
                    continue
                }
            }

            // Italic: *...* (avoid matching spaces right after opening *)
            if ch == "*" {
                let contentStart = input.index(after: index)
                if contentStart < input.endIndex,
                   input[contentStart] != " ",
                   input[contentStart] != "*",
                   let closing = input[contentStart...].firstIndex(of: "*"),
                   closing > contentStart {
                    flushBuffer()
                    result.append(.italic(String(input[contentStart..<closing])))
                    index = input.index(after: closing)
                    continue
                }
            }

            buffer.append(ch)
            index = input.index(after: index)
        }

        flushBuffer()
        return result
    }

    /// Splits plain text into `.text` and `.pageCitation` runs for `(p. N)`, `[p. N]`, `(pp. N–M)`.
    public static func splitCitations(in text: String) -> [AIMarkdownInline] {
        guard let regex = citationRegex else { return [.text(text)] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return [.text(text)] }

        var out: [AIMarkdownInline] = []
        var cursor = 0
        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                let prefix = nsText.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
                if !prefix.isEmpty { out.append(.text(prefix)) }
            }
            let pageRange = match.range(at: 1)
            let label = nsText.substring(with: fullRange)
            if pageRange.location != NSNotFound,
               let page = Int(nsText.substring(with: pageRange)),
               page > 0 {
                out.append(.pageCitation(page: page, label: label))
            } else {
                out.append(.text(label))
            }
            cursor = fullRange.location + fullRange.length
        }
        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor)
            if !tail.isEmpty { out.append(.text(tail)) }
        }
        return out
    }

    private static let citationRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"[\(\[]\s*pp?\.?\s*(\d{1,5})(?:\s*[–\-]\s*\d{1,5})?\s*[\)\]]"#,
            options: [.caseInsensitive]
        )
    }()

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", hashes < 6 {
            hashes += 1
            idx = trimmed.index(after: idx)
        }
        guard hashes > 0, idx < trimmed.endIndex, trimmed[idx] == " " else { return nil }
        let rest = trimmed[trimmed.index(after: idx)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (hashes, rest)
    }

    private static func isBulletLine(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "• "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func isNumberedLine(_ trimmed: String) -> (number: Int, text: String)? {
        var idx = trimmed.startIndex
        var digits = ""
        while idx < trimmed.endIndex, trimmed[idx].isNumber, digits.count < 4 {
            digits.append(trimmed[idx])
            idx = trimmed.index(after: idx)
        }
        guard !digits.isEmpty,
              let number = Int(digits),
              idx < trimmed.endIndex,
              trimmed[idx] == "." || trimmed[idx] == ")" else { return nil }
        let afterPunct = trimmed.index(after: idx)
        guard afterPunct < trimmed.endIndex, trimmed[afterPunct] == " " else { return nil }
        let text = String(trimmed[trimmed.index(after: afterPunct)...])
        return (number, text)
    }
}
