import Foundation

public struct HighlightPaintMark: Equatable, Sendable {
    public var id: String
    public var quote: String
    public var color: Int
    public var prefix: String
    public var suffix: String
    public var chapter: Int?
    public var spineIndex: Int?

    public init(id: String = "", quote: String, color: Int, prefix: String, suffix: String, chapter: Int? = nil, spineIndex: Int? = nil) {
        self.id = id
        self.quote = quote
        self.color = color
        self.prefix = prefix
        self.suffix = suffix
        self.chapter = chapter
        self.spineIndex = spineIndex
    }
}

public enum HighlightPaint {
    /// One paint instruction per highlight. The spine index comes from the CFI; the chapter comes from the section title.
    public static func marks(for highlights: [HighlightEntry]) -> [HighlightPaintMark] {
        highlights.compactMap { highlight in
            guard !highlight.quote.isEmpty else { return nil }
            return HighlightPaintMark(
                id: highlight.id,
                quote: highlight.quote,
                color: highlight.color,
                prefix: highlight.prefix,
                suffix: highlight.suffix,
                chapter: highlight.section.flatMap { ChapterFiles.number(in: $0) },
                spineIndex: highlight.cfi.flatMap { EPUBCFI(value: $0)?.spineIndex }
            )
        }
    }

    /// The copy of `mark.quote` that belongs to this highlight.
    /// A CFI spine index must match when the record has one; otherwise the chapter must.
    /// Prefix and suffix have to sit against that copy, so a repeated phrase in another chapter is left alone.
    public static func occurrence(of mark: HighlightPaintMark, in text: String, chapter: Int?, spineIndex: Int?) -> Range<String.Index>? {
        if let wanted = mark.spineIndex {
            guard spineIndex == wanted else { return nil }
        } else if let wanted = mark.chapter {
            guard chapter == wanted else { return nil }
        }
        var search = text.startIndex
        while let range = text.range(of: mark.quote, range: search..<text.endIndex) {
            let before = text[..<range.lowerBound]
            let after = text[range.upperBound...]
            let prefixOK = mark.prefix.isEmpty || before.hasSuffix(mark.prefix)
            let suffixOK = mark.suffix.isEmpty || after.hasPrefix(mark.suffix)
            if prefixOK && suffixOK { return range }
            search = range.upperBound
        }
        return nil
    }
}

public enum HighlightAppearance {
    public static let blendMode = "multiply"
    public static let opacity = SharedTokens.Highlight.opacity
    /// Dark Aqua uses deeper swatches so a multiply blend stays visible on a black page.
    public static let darkHex = ["E0B400", "3DDC84", "3DB7E8", "E86A9A", "C46BE0", "E8873A"]

    public static func components(color: Int, dark: Bool) -> (r: Double, g: Double, b: Double, a: Double)? {
        let source = dark ? darkHex : HighlightPalette.hex
        guard HighlightPalette.isValid(color), let value = Int(source[color - 1], radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xff) / 255,
            Double((value >> 8) & 0xff) / 255,
            Double(value & 0xff) / 255,
            opacity
        )
    }

    public static func css(dark: Bool) -> String {
        (1...6).compactMap { color -> String? in
            guard let part = components(color: color, dark: dark) else { return nil }
            let hex = String(format: "#%02X%02X%02X%02X", intByte(part.r), intByte(part.g), intByte(part.b), intByte(part.a))
            return ".reader-hl-\(color) { background: \(hex); }"
        }.joined(separator: "\n")
    }

    private static func intByte(_ value: Double) -> Int {
        min(255, max(0, Int((value * 255).rounded())))
    }
}
