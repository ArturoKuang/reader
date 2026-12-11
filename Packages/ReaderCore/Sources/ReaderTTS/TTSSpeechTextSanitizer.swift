import Foundation

/// Transforms raw document text into clean spoken English for Kokoro TTS while leaving
/// the original display text (and its UTF-16 highlight offsets) untouched.
///
/// Fixes real-world PDF, EPUB, and Markdown artifacts that cause Kokoro's Misaki lexicon
/// lookup to miss and fall through to its ASCII-only BART G2P model (which maps unknown
/// characters to `<unk>`, dropping syllables or garbling words):
/// - PDF line-wrap hyphens (`commu- nication` -> `communication`, `self- aware` -> `self-aware`)
/// - Unicode typographic ligatures (`ﬁrst` -> `first`, `diﬀerent` -> `different`, `ﬂow` -> `flow`)
/// - Soft hyphens (`\u{00AD}`) and zero-width format characters (`\u{200B}` etc.)
/// - Unicode hyphens (`\u{2010}`, `\u{2011}`) and double/en dashes (`--`, `–`)
/// - Accented Latin letters and special Latin ligatures (`café` -> `cafe`, `naïve` -> `naive`)
/// - Common book-citation abbreviations before numbers (`pp. 12` -> `pages 12`, `Fig. 3` -> `Figure 3`)
public enum TTSSpeechTextSanitizer {
    /// Words that commonly follow an intentional suspended hyphen (`pre- and post-war`,
    /// `short- or long-term`, `five- to ten-minute`) and must never be merged across a line break.
    private static let suspendedHyphenFollowers: Set<String> = [
        "and", "or", "nor", "to", "but", "vs", "versus",
    ]

    /// Characters that are treated as hyphens at the end of a wrapped PDF line.
    public static let wrapHyphenScalars: Set<Unicode.Scalar> = [
        "-", "\u{00AD}", "\u{2010}", "\u{2011}", "\u{2043}", "\u{FE63}", "\u{FF0D}",
    ]

    /// Invisible format characters that split words inside Kokoro's English phonemizer.
    private static let strippedScalars: Set<Unicode.Scalar> = [
        "\u{00AD}", // soft hyphen
        "\u{200B}", // zero-width space
        "\u{200C}", // zero-width non-joiner
        "\u{200D}", // zero-width joiner
        "\u{2060}", // word joiner
        "\u{FEFF}", // zero-width no-break space / BOM
    ]

    /// Unicode hyphens normalized to ASCII `-` so Kokoro hits hyphenated lexicon entries.
    private static let unicodeHyphenScalars: Set<Unicode.Scalar> = [
        "\u{2010}", // hyphen
        "\u{2011}", // non-breaking hyphen
        "\u{2043}", // hyphen bullet
        "\u{FE63}", // small hyphen-minus
        "\u{FF0D}", // fullwidth hyphen-minus
    ]

    /// Non-ASCII space separators normalized to ASCII space.
    private static let exoticSpaceScalars: Set<Unicode.Scalar> = [
        "\u{00A0}", "\u{1680}",
        "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}", "\u{2004}",
        "\u{2005}", "\u{2006}", "\u{2007}", "\u{2008}", "\u{2009}", "\u{200A}",
        "\u{202F}", "\u{205F}", "\u{3000}",
    ]

    /// Typographic ligatures and special Latin characters that BART's ASCII G2P maps to `<unk>`.
    private static let ligatureReplacements: [Unicode.Scalar: String] = [
        "\u{FB00}": "ff",
        "\u{FB01}": "fi",
        "\u{FB02}": "fl",
        "\u{FB03}": "ffi",
        "\u{FB04}": "ffl",
        "\u{FB05}": "st",
        "\u{FB06}": "st",
        "\u{0132}": "IJ",
        "\u{0133}": "ij",
        "\u{00C6}": "Ae",
        "\u{00E6}": "ae",
        "\u{0152}": "Oe",
        "\u{0153}": "oe",
        "\u{00DF}": "ss",
        "\u{00D8}": "O",
        "\u{00F8}": "o",
        "\u{0141}": "L",
        "\u{0142}": "l",
        "\u{0110}": "D",
        "\u{0111}": "d",
    ]

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Finds UTF-16 offsets within `rawText` of hyphens immediately followed by a single
    /// line break (`\n`, `\r`, or `\r\n`) between word characters (e.g. `"commu-\nnication"`).
    /// Offsets remain valid after newlines are replaced 1:1 with spaces in `TTSTextPlanner.planPDF`.
    public static func pdfLineBreakHyphenOffsets(in rawText: String) -> [Int] {
        let scalars = Array(rawText.unicodeScalars)
        guard scalars.count >= 3 else { return [] }

        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(scalars.count)
        var cursor = 0
        for scalar in scalars {
            utf16Offsets.append(cursor)
            cursor += scalar.utf16.count
        }

        var result: [Int] = []
        for idx in 1..<(scalars.count - 1) {
            let scalar = scalars[idx]
            guard wrapHyphenScalars.contains(scalar) else { continue }
            guard scalars[idx - 1].properties.isAlphabetic else { continue }
            // Must be followed by a single newline (optionally preceded by spaces/tabs).
            var next = idx + 1
            while next < scalars.count, scalars[next] == " " || scalars[next] == "\t" { next += 1 }
            guard next < scalars.count, CharacterSet.newlines.contains(scalars[next]) else { continue }
            var afterNewline = next + 1
            if scalars[next] == "\r", afterNewline < scalars.count, scalars[afterNewline] == "\n" {
                afterNewline += 1
            }
            while afterNewline < scalars.count, scalars[afterNewline] == " " || scalars[afterNewline] == "\t" {
                afterNewline += 1
            }
            // Blank line ends a paragraph, not a wrapped word.
            guard afterNewline < scalars.count, !CharacterSet.newlines.contains(scalars[afterNewline]) else { continue }
            if scalars[afterNewline].properties.isAlphabetic {
                result.append(utf16Offsets[idx])
            }
        }
        return result
    }

    /// Produces clean spoken text from `text` for Kokoro TTS synthesis.
    ///
    /// - Parameters:
    ///   - text: Display text (e.g. `TTSSynthesisPage.text`).
    ///   - lineBreakHyphenOffsets: UTF-16 offsets in `text` where a PDF line-wrap hyphen occurred.
    ///   - isKnownWord: Optional dictionary check used to tell broken single words (`commu- nication` ->
    ///     `communication`) from wrapped hyphenated compounds (`self- aware` -> `self-aware`).
    public static func sanitize(
        _ text: String,
        lineBreakHyphenOffsets: [Int] = [],
        isKnownWord: ((String) -> Bool)? = nil
    ) -> String {
        guard !text.isEmpty else { return text }

        // 1. Rejoin PDF line-wrap hyphens first while UTF-16 offsets still match `text`.
        let dehyphenated = rejoinPDFLineWrapHyphens(
            in: text,
            offsets: lineBreakHyphenOffsets,
            isKnownWord: isKnownWord
        )

        // 2. Character-level normalization: ligatures, invisible chars, Unicode hyphens, spaces, Latin diacritics.
        let normalizedChars = normalizeCharacters(dehyphenated)

        // 3. Dash normalization (`--` / `---` -> `—`, numeric `1984–1990` -> `1984-1990`, prose `–` -> `—`).
        let normalizedDashes = normalizeDashes(normalizedChars)

        // 4. Expand common book-citation abbreviations before numbers (`pp. 12`, `Fig. 3`, `Ch. 4`, etc.).
        return expandNumericAbbreviations(normalizedDashes)
    }

    /// Lightweight word-level folding matching `sanitize(_:)` for `KokoroWordAligner.normalizeWord`.
    /// Ensures display words like `"ﬁrst"`, `"café"`, `"naïve"`, `"extra\u{00AD}ordinary"` match
    /// sanitized spoken tokens as exact LCS anchors.
    public static func foldForAlignment(_ word: String) -> String {
        guard !word.isEmpty else { return word }
        return normalizeCharacters(word)
    }

    // MARK: - Step 1: PDF line-wrap de-hyphenation

    private static func rejoinPDFLineWrapHyphens(
        in text: String,
        offsets: [Int],
        isKnownWord: ((String) -> Bool)?
    ) -> String {
        guard !offsets.isEmpty else { return text }
        let ns = text as NSString
        let length = ns.length
        let uniqueSorted = Array(Set(offsets.filter { $0 > 0 && $0 < length })).sorted(by: >)
        guard !uniqueSorted.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for hyphenOffset in uniqueSorted {
            guard hyphenOffset > 0, hyphenOffset < mutable.length else { continue }
            let unit = mutable.character(at: hyphenOffset)
            guard let scalar = Unicode.Scalar(unit), wrapHyphenScalars.contains(scalar) else { continue }

            // Find the space run after the hyphen (was `\n` / `\r\n` in `page.string`).
            var rightStart = hyphenOffset + 1
            while rightStart < mutable.length {
                let ch = mutable.character(at: rightStart)
                if ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D {
                    rightStart += 1
                } else {
                    break
                }
            }
            guard rightStart > hyphenOffset + 1, rightStart < mutable.length else { continue }

            // Extract left and right alphabetic fragments (folding ligatures/diacritics for lookup).
            var leftStart = hyphenOffset
            while leftStart > 0 {
                let prev = mutable.character(at: leftStart - 1)
                guard let s = Unicode.Scalar(prev), s.properties.isAlphabetic else { break }
                leftStart -= 1
            }
            var rightEnd = rightStart
            while rightEnd < mutable.length {
                let next = mutable.character(at: rightEnd)
                guard let s = Unicode.Scalar(next), s.properties.isAlphabetic else { break }
                rightEnd += 1
            }
            guard leftStart < hyphenOffset, rightEnd > rightStart else { continue }

            let leftRaw = mutable.substring(with: NSRange(location: leftStart, length: hyphenOffset - leftStart))
            let rightRaw = mutable.substring(with: NSRange(location: rightStart, length: rightEnd - rightStart))

            // Only rejoin when the continuation starts lowercase (avoids merging `"New-\nYork"` or headings).
            guard let firstRight = rightRaw.unicodeScalars.first, firstRight.properties.isLowercase else { continue }

            let leftClean = normalizeCharacters(leftRaw).lowercased()
            let rightClean = normalizeCharacters(rightRaw).lowercased()

            // Preserve suspended hyphens like `"pre- and post-war"`.
            if suspendedHyphenFollowers.contains(rightClean) { continue }

            let replacementRange = NSRange(location: hyphenOffset, length: rightStart - hyphenOffset)
            if let isKnownWord {
                let joined = leftClean + rightClean
                if isKnownWord(joined) {
                    mutable.replaceCharacters(in: replacementRange, with: "")
                } else if leftClean.count >= 2, rightClean.count >= 2, isKnownWord(leftClean), isKnownWord(rightClean) {
                    // Genuine hyphenated compound wrapped at its hyphen (`self-\naware` -> `self-aware`).
                    mutable.replaceCharacters(in: replacementRange, with: "-")
                } else {
                    mutable.replaceCharacters(in: replacementRange, with: "")
                }
            } else {
                mutable.replaceCharacters(in: replacementRange, with: "")
            }
        }
        return mutable as String
    }

    // MARK: - Step 2: Character normalization

    private static func normalizeCharacters(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for ch in text {
            // Fast path for plain ASCII characters.
            if ch.isASCII {
                out.append(ch)
                continue
            }
            // Process scalar-by-scalar for single-scalar special characters, or fold accented Latin graphemes.
            if ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first {
                if strippedScalars.contains(scalar) {
                    continue
                }
                if let expanded = ligatureReplacements[scalar] {
                    out.append(expanded)
                    continue
                }
                if unicodeHyphenScalars.contains(scalar) {
                    out.append("-")
                    continue
                }
                if exoticSpaceScalars.contains(scalar) {
                    out.append(" ")
                    continue
                }
                if isLatinLetter(scalar) {
                    out.append(foldLatinCharacter(ch))
                    continue
                }
                // Fullwidth ASCII letters/digits (`Ａ-Ｚ`, `ａ-ｚ`, `０-９`).
                if (0xFF10...0xFF19).contains(scalar.value)
                    || (0xFF21...0xFF3A).contains(scalar.value)
                    || (0xFF41...0xFF5A).contains(scalar.value),
                   let ascii = Unicode.Scalar(scalar.value - 0xFEE0) {
                    out.append(Character(ascii))
                    continue
                }
                out.append(ch)
            } else {
                // Multi-scalar grapheme cluster (e.g. NFD `e\u{0301}` or emoji).
                if let first = ch.unicodeScalars.first, isLatinLetter(first) {
                    out.append(foldLatinCharacter(ch))
                } else {
                    for scalar in ch.unicodeScalars where !strippedScalars.contains(scalar) {
                        out.append(Character(scalar))
                    }
                }
            }
        }
        return out
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x0041...0x005A).contains(v)
            || (0x0061...0x007A).contains(v)
            || (0x00C0...0x024F).contains(v)
            || (0x1E00...0x1EFF).contains(v)
    }

    private static func foldLatinCharacter(_ ch: Character) -> String {
        // First check base scalar after stripping combining marks (handles `œ\u{0301}` etc.).
        let folded = String(ch).folding(options: .diacriticInsensitive, locale: posixLocale)
        var result = ""
        for scalar in folded.unicodeScalars where !strippedScalars.contains(scalar) {
            if let mapped = ligatureReplacements[scalar] {
                result.append(mapped)
            } else {
                result.append(Character(scalar))
            }
        }
        return result
    }

    // MARK: - Step 3: Dash normalization

    private static let doubleHyphenRegex = try! NSRegularExpression(pattern: "--+")
    private static let numericEnDashRegex = try! NSRegularExpression(pattern: "(?<=[0-9])\u{2013}(?=[0-9])")

    private static func normalizeDashes(_ text: String) -> String {
        var result = text
        if result.contains("--") {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = doubleHyphenRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "—")
        }
        if result.contains("\u{2013}") {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = numericEnDashRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "-")
            result = result.replacingOccurrences(of: "\u{2013}", with: "—")
        }
        return result
    }

    // MARK: - Step 4: Numeric book-citation abbreviations

    private struct AbbreviationRule {
        let regex: NSRegularExpression
        let replacement: String
    }

    private static let abbreviationRules: [AbbreviationRule] = [
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])pp\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "pages"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])p\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "page"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])figs\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "figures"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])fig\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "figure"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])ch\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "chapter"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])sec\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "section"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])eqs\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "equations"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])eq\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "equation"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])no\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "number"
        ),
        AbbreviationRule(
            regex: try! NSRegularExpression(pattern: #"(?<![A-Za-z])approx\.(?=\s+[0-9])"#, options: [.caseInsensitive]),
            replacement: "approximately"
        ),
    ]

    private static func expandNumericAbbreviations(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var result = text
        for rule in abbreviationRules {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = rule.regex.stringByReplacingMatches(in: result, range: range, withTemplate: rule.replacement)
        }
        return result
    }
}
