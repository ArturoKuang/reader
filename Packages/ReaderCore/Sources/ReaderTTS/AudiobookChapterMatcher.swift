import Foundation

/// Typed chapter-to-audiobook-marker matching and bracketed coarse timestamp estimation.
internal enum AudiobookChapterMatcher {
    private enum UnitKind: Equatable {
        case chapter
        case part
        case book
        case bare
    }

    private struct Designation: Equatable {
        let kind: UnitKind
        let number: Int
    }

    private static let labeledNumRegex = try? NSRegularExpression(
        pattern: #"\b(chapter|ch\.?|part|book)\s+([0-9]{1,3}|[ivxlcdm]{1,7}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)\b"#
    )
    private static let bareLeadingNumRegex = try? NSRegularExpression(
        pattern: #"^([0-9]{1,3})(?:[\.\:\-\)]\s*|\s+)\p{L}"#
    )
    private static let nonAlphaNumRegex = try? NSRegularExpression(
        pattern: #"[^\p{L}\p{N}]+"#
    )

    static func matchAudioChapter(
        forDocumentChapter chapterIndex: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker]
    ) -> AudiobookChapterMarker? {
        guard !audioChapters.isEmpty, chapters.indices.contains(chapterIndex) else { return nil }
        let rawTitle = chapters[chapterIndex].title
        let docTitle = normalizeChapterTitle(rawTitle)

        if !docTitle.isEmpty {
            // 1. Exact normalized title match.
            if let exact = audioChapters.first(where: { normalizeChapterTitle($0.title) == docTitle }) {
                return exact
            }

            // 2. Typed chapter/part/book designation match (keeps "Part 2" distinct from "Chapter 2",
            //    and supports Arabic, Roman numerals, and spelled-out numbers).
            if let docDesig = extractDesignation(rawTitle) {
                // First prefer exact kind match (or bare <-> chapter).
                if let byKind = audioChapters.first(where: { marker in
                    guard let mDesig = extractDesignation(marker.title), mDesig.number == docDesig.number else {
                        return false
                    }
                    return kindsCompatible(docDesig.kind, mDesig.kind)
                }) {
                    return byKind
                }
            }

            // 3. Dedicated Prologue vs Introduction matching (never conflate Prologue with Intro).
            let docWords = Set(docTitle.split(separator: " ").map(String.init))
            if docWords.contains("prologue") || docTitle.hasPrefix("prologue") {
                if let match = audioChapters.first(where: {
                    let t = normalizeChapterTitle($0.title)
                    return t.contains("prologue")
                }) {
                    return match
                }
            } else if docTitle.hasPrefix("intro") {
                if let match = audioChapters.first(where: {
                    let t = normalizeChapterTitle($0.title)
                    return t.contains("intro")
                }) {
                    return match
                }
            }

            // 4. Word-bounded containment match (minimum 5 chars on BOTH sides so "I" or "Chapter 1"
            //    never falsely matches "Epilogue" or "Chapter 10").
            if docTitle.count >= 5 {
                let docTokens = docTitle.split(separator: " ").map(String.init)
                if let contains = audioChapters.first(where: { marker in
                    let t = normalizeChapterTitle(marker.title)
                    guard t.count >= 5 else { return false }
                    let markerTokens = t.split(separator: " ").map(String.init)
                    return isContiguousTokenSubsequence(markerTokens, in: docTokens)
                        || isContiguousTokenSubsequence(docTokens, in: markerTokens)
                }) {
                    return contains
                }
            }
        }

        // 5. Direct index fallback only when counts match and neither side contradicts the other.
        if audioChapters.count == chapters.count, audioChapters.indices.contains(chapterIndex) {
            return audioChapters[chapterIndex]
        }
        return nil
    }

    static func coarseAudioTime(
        forChapter chapterIndex: Int,
        segment segmentIndex: Int,
        utf16Offset: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker],
        totalAudioDuration: TimeInterval
    ) -> TimeInterval {
        guard totalAudioDuration > 0, chapters.indices.contains(chapterIndex) else { return 0 }
        let chapter = chapters[chapterIndex]
        let chapterFraction = TTSTimeEstimator.fraction(
            segmentIndex: segmentIndex,
            charOffset: utf16Offset,
            in: chapter
        )

        // Precompute marker mapping for every chapter to detect merged markers and bracket unmatched ones.
        let matchedMarkers: [AudiobookChapterMarker?] = chapters.indices.map { idx in
            matchAudioChapter(forDocumentChapter: idx, in: chapters, audioChapters: audioChapters)
        }

        if let marker = matchedMarkers[chapterIndex] {
            // Subdivide merged markers (e.g. "Introduciton/Chapter 1") proportionally by word count
            // across all document chapters that map to the same audio marker.
            let siblings = chapters.indices.filter { matchedMarkers[$0]?.index == marker.index }
            if siblings.count > 1 {
                let totalSiblingWords = max(1, siblings.reduce(0) { $0 + max(chapters[$1].totalWordCount, 1) })
                let priorSiblingWords = siblings
                    .prefix(while: { $0 < chapterIndex })
                    .reduce(0) { $0 + max(chapters[$1].totalWordCount, 1) }
                let thisWords = max(chapter.totalWordCount, 1)
                let mergedFraction = (Double(priorSiblingWords) + chapterFraction * Double(thisWords))
                    / Double(totalSiblingWords)
                return marker.startSec + mergedFraction * marker.durationSec
            }
            return marker.startSec + chapterFraction * marker.durationSec
        }

        // Bracket unmatched chapters (front matter, interludes, afterword/back matter) between
        // the nearest preceding and following matched audio markers instead of book-wide proportion.
        var prevIdx: Int?
        var prevEndSec: Double = 0
        for i in stride(from: chapterIndex - 1, through: 0, by: -1) {
            if let m = matchedMarkers[i] {
                prevIdx = i
                prevEndSec = m.endSec
                break
            }
        }
        var nextIdx: Int?
        var nextStartSec: Double = totalAudioDuration
        for i in (chapterIndex + 1)..<chapters.count {
            if let m = matchedMarkers[i] {
                nextIdx = i
                nextStartSec = m.startSec
                break
            }
        }

        if prevIdx != nil || nextIdx != nil {
            let rangeStartIdx = (prevIdx ?? -1) + 1
            let rangeEndIdx = nextIdx ?? chapters.count
            let spanChapters = rangeStartIdx..<rangeEndIdx
            let spanWords = max(1, spanChapters.reduce(0) { $0 + max(chapters[$1].totalWordCount, 1) })
            let priorWords = (rangeStartIdx..<chapterIndex).reduce(0) { $0 + max(chapters[$1].totalWordCount, 1) }
            let thisWords = max(chapter.totalWordCount, 1)
            let frac = (Double(priorWords) + chapterFraction * Double(thisWords)) / Double(spanWords)
            let clampedStart = min(max(prevEndSec, 0), totalAudioDuration)
            let clampedEnd = min(max(nextStartSec, clampedStart), totalAudioDuration)
            return clampedStart + frac * (clampedEnd - clampedStart)
        }

        // Pure proportional fallback when the audiobook has no chapter markers at all.
        let totalWords = max(1, chapters.reduce(0) { $0 + max($1.totalWordCount, 1) })
        let priorWords = chapters.prefix(chapterIndex).reduce(0) { $0 + max($1.totalWordCount, 1) }
        let thisWords = max(chapter.totalWordCount, 1)
        let bookFraction = (Double(priorWords) + chapterFraction * Double(thisWords)) / Double(totalWords)
        return min(max(bookFraction * totalAudioDuration, 0), totalAudioDuration)
    }

    // MARK: - Helpers

    private static func normalizeChapterTitle(_ title: String) -> String {
        let folded = title.precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let nsRange = NSRange(folded.startIndex..., in: folded)
        let cleaned = nonAlphaNumRegex?
            .stringByReplacingMatches(in: folded, range: nsRange, withTemplate: " ") ?? folded
        return cleaned.trimmingCharacters(in: .whitespaces)
    }

    private static func extractDesignation(_ title: String) -> Designation? {
        let low = title.precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nsRange = NSRange(low.startIndex..., in: low)
        if let match = labeledNumRegex?.firstMatch(in: low, range: nsRange),
           let kindRange = Range(match.range(at: 1), in: low),
           let numRange = Range(match.range(at: 2), in: low),
           let num = parseNumberToken(String(low[numRange])) {
            let kindToken = String(low[kindRange])
            let kind: UnitKind
            if kindToken.hasPrefix("part") {
                kind = .part
            } else if kindToken.hasPrefix("book") {
                kind = .book
            } else {
                kind = .chapter
            }
            return Designation(kind: kind, number: num)
        }
        if let match = bareLeadingNumRegex?.firstMatch(in: low, range: nsRange),
           let numRange = Range(match.range(at: 1), in: low),
           let num = Int(low[numRange]) {
            return Designation(kind: .bare, number: num)
        }
        if let num = Int(low), num > 0, num <= 300 {
            return Designation(kind: .bare, number: num)
        }
        return nil
    }

    private static func kindsCompatible(_ lhs: UnitKind, _ rhs: UnitKind) -> Bool {
        if lhs == rhs { return true }
        return (lhs == .chapter && rhs == .bare) || (lhs == .bare && rhs == .chapter)
    }

    private static func isContiguousTokenSubsequence(_ needle: [String], in haystack: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count) {
            if Array(haystack[start..<(start + needle.count)]) == needle {
                return true
            }
        }
        return false
    }

    private static func parseNumberToken(_ token: String) -> Int? {
        if let n = Int(token) { return n }
        let words: [String: Int] = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
            "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
            "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
            "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
        ]
        if let w = words[token] { return w }
        return parseRomanNumeral(token)
    }

    private static func parseRomanNumeral(_ raw: String) -> Int? {
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100, "d": 500, "m": 1000]
        var total = 0
        var prev = 0
        for ch in raw.reversed() {
            guard let v = values[ch] else { return nil }
            if v < prev {
                total -= v
            } else {
                total += v
                prev = v
            }
        }
        return total > 0 && total <= 300 ? total : nil
    }
}
