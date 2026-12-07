import Foundation

// MARK: - Fast Anchor-Based Text Aligner (Pure Foundation)

/// Aligns timed spoken words (from offline CTC forced alignment OR rolling Parakeet windows)
/// onto live `TTSChapterPlan` document words.
public enum AudiobookTextAligner {
    private struct DocWord {
        let chapterIndex: Int
        let segmentIndex: Int
        let wordRange: TTSUTF16Range
        let normalized: String
    }

    /// Result of aligning a rolling audio window (Path #3).
    public struct WindowAlignmentResult: Equatable, Sendable {
        public let alignedWords: [AudiobookAlignedWord]
        /// Fraction of spoken words in the window that matched the document text (`0...1`).
        public let matchRatio: Double
        /// First matched word's timestamp, if found.
        public var anchorStartSec: Double? { alignedWords.first?.startSec }
    }

    /// Lowercased alphanumeric token normalization for edition-resilient matching.
    public static func normalizeWord(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.append(contentsOf: String(scalar).lowercased())
            }
        }
        return out
    }

    /// Aligns a full `.sync.json` map onto `chapters` in `O(N log N)` time using
    /// rare 3-gram anchors -> longest increasing subsequence -> local monotonic gap fill.
    public static func alignBook(
        syncMap: AudiobookSyncMap,
        chapters: [TTSChapterPlan]
    ) -> AudiobookAlignmentIndex {
        let docWords = flattenDocumentWords(chapters)
        guard !docWords.isEmpty, !syncMap.words.isEmpty else {
            return AudiobookAlignmentIndex(words: [], documentWordCount: docWords.count)
        }

        let audioTokens = syncMap.words.enumerated().compactMap { (idx, w) -> (Int, String)? in
            let norm = normalizeWord(w.word)
            return norm.isEmpty ? nil : (idx, norm)
        }
        guard !audioTokens.isEmpty else {
            return AudiobookAlignmentIndex(words: [], documentWordCount: docWords.count)
        }

        let matchedPairs = alignTokenSequences(
            docTokens: docWords.map(\.normalized),
            audioTokens: audioTokens.map(\.1)
        )

        var aligned: [AudiobookAlignedWord] = []
        aligned.reserveCapacity(matchedPairs.count)
        for (docIdx, audioTokenIdx) in matchedPairs {
            let dw = docWords[docIdx]
            let aw = syncMap.words[audioTokens[audioTokenIdx].0]
            aligned.append(
                AudiobookAlignedWord(
                    chapterIndex: dw.chapterIndex,
                    segmentIndex: dw.segmentIndex,
                    wordRange: dw.wordRange,
                    startSec: aw.startSec,
                    endSec: aw.endSec,
                    confidence: aw.confidence
                )
            )
        }

        return AudiobookAlignmentIndex(words: aligned, documentWordCount: docWords.count)
    }

    /// Aligns a rolling 20-35s Parakeet window against the document around `(nearChapter, nearSegment)`
    /// (Path #3 fallback when no `.sync.json` exists).
    public static func alignWindow(
        windowWords: [AudiobookTimedWord],
        chapters: [TTSChapterPlan],
        nearChapter: Int,
        nearSegment: Int,
        searchRadiusWords: Int = 1200
    ) -> WindowAlignmentResult {
        let docWords = flattenDocumentWords(chapters)
        guard !docWords.isEmpty, !windowWords.isEmpty else {
            return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
        }

        let audioTokens = windowWords.enumerated().compactMap { (idx, w) -> (Int, String)? in
            let norm = normalizeWord(w.word)
            return norm.isEmpty ? nil : (idx, norm)
        }
        guard !audioTokens.isEmpty else {
            return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
        }

        // Locate the center index in `docWords` corresponding to `(nearChapter, nearSegment)`.
        let centerIdx = docWords.firstIndex {
            $0.chapterIndex > nearChapter || ($0.chapterIndex == nearChapter && $0.segmentIndex >= nearSegment)
        } ?? max(0, docWords.count - 1)

        func runRange(_ range: Range<Int>) -> WindowAlignmentResult {
            guard range.lowerBound < range.upperBound else {
                return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
            }
            let subDoc = Array(docWords[range])
            let pairs = alignWindowTokens(docTokens: subDoc.map(\.normalized), audioTokens: audioTokens.map(\.1))
            var aligned: [AudiobookAlignedWord] = []
            aligned.reserveCapacity(pairs.count)
            for (localDocIdx, audioTokenIdx) in pairs {
                let dw = subDoc[localDocIdx]
                let aw = windowWords[audioTokens[audioTokenIdx].0]
                aligned.append(AudiobookAlignedWord(
                    chapterIndex: dw.chapterIndex, segmentIndex: dw.segmentIndex,
                    wordRange: dw.wordRange, startSec: aw.startSec, endSec: aw.endSec, confidence: aw.confidence
                ))
            }
            return WindowAlignmentResult(
                alignedWords: aligned,
                matchRatio: Double(pairs.count) / Double(max(1, audioTokens.count))
            )
        }

        let localStart = max(0, centerIdx - searchRadiusWords)
        let localEnd = min(docWords.count, centerIdx + searchRadiusWords)
        var best = runRange(localStart..<localEnd)

        // If local search missed (e.g. coarse chapter estimate drifted or user scrubbed across a long chapter),
        // widen to the full chapter plus adjacent margins.
        if best.matchRatio < 0.35 {
            let chStart = docWords.firstIndex { $0.chapterIndex >= nearChapter } ?? localStart
            let chEnd = docWords.lastIndex { $0.chapterIndex <= nearChapter }.map { $0 + 1 } ?? localEnd
            let wideStart = max(0, min(localStart, chStart - 600))
            let wideEnd = min(docWords.count, max(localEnd, chEnd + 600))
            if wideStart < localStart || wideEnd > localEnd {
                let widened = runRange(wideStart..<wideEnd)
                if widened.matchRatio > best.matchRatio { best = widened }
            }
        }
        return best
    }

    /// Matches a document chapter to an embedded `.m4b` chapter marker by title or ordinal.
    public static func matchAudioChapter(
        forDocumentChapter chapterIndex: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker]
    ) -> AudiobookChapterMarker? {
        guard !audioChapters.isEmpty, chapters.indices.contains(chapterIndex) else { return nil }
        let docTitle = normalizeChapterTitle(chapters[chapterIndex].title)

        // 1. Exact normalized title match (e.g. "chapter 3" == "chapter 3")
        if !docTitle.isEmpty {
            if let exact = audioChapters.first(where: { normalizeChapterTitle($0.title) == docTitle }) {
                return exact
            }
            // 2. Chapter number match ("Chapter 4: Creation" or "4 Creation" -> 4)
            if let docNum = extractChapterNumber(chapters[chapterIndex].title) {
                if let byNum = audioChapters.first(where: { extractChapterNumber($0.title) == docNum }) {
                    return byNum
                }
            }
            // 3. Introduction/Prologue match (tolerating typos like "Introduciton/Chapter 1")
            if docTitle.hasPrefix("intro") || docTitle.hasPrefix("prologue") {
                if let intro = audioChapters.first(where: {
                    let t = normalizeChapterTitle($0.title)
                    return t.contains("intro") || t.contains("prologue")
                }) {
                    return intro
                }
            }
            // 4. Containment match
            if docTitle.count >= 5 {
                if let contains = audioChapters.first(where: {
                    let t = normalizeChapterTitle($0.title)
                    return !t.isEmpty && (t.contains(docTitle) || docTitle.contains(t))
                }) {
                    return contains
                }
            }
        }

        // 4. Same chapter count fallback -> direct index match
        if audioChapters.count == chapters.count, audioChapters.indices.contains(chapterIndex) {
            return audioChapters[chapterIndex]
        }
        return nil
    }

    /// Coarse audio timestamp estimate (used before rolling window alignment snaps to the exact word).
    public static func coarseAudioTime(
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

        if let marker = matchAudioChapter(forDocumentChapter: chapterIndex, in: chapters, audioChapters: audioChapters) {
            return marker.startSec + chapterFraction * marker.durationSec
        }

        // Book-wide proportional fallback using cumulative word counts.
        let totalWords = max(1, chapters.reduce(0) { $0 + max($1.totalWordCount, 1) })
        let priorWords = chapters.prefix(chapterIndex).reduce(0) { $0 + max($1.totalWordCount, 1) }
        let thisWords = max(chapter.totalWordCount, 1)
        let bookFraction = (Double(priorWords) + chapterFraction * Double(thisWords)) / Double(totalWords)
        return min(max(bookFraction * totalAudioDuration, 0), totalAudioDuration)
    }

    // MARK: - Internal Alignment Algorithms

    private static func flattenDocumentWords(_ chapters: [TTSChapterPlan]) -> [DocWord] {
        var result: [DocWord] = []
        let estCount = chapters.reduce(0) { $0 + $1.totalWordCount }
        result.reserveCapacity(estCount)
        for chapter in chapters {
            for segment in chapter.segments {
                let ns = segment.text as NSString
                for range in segment.wordRanges {
                    guard range.location >= 0, range.end <= ns.length else { continue }
                    let raw = ns.substring(with: range.nsRange)
                    let norm = normalizeWord(raw)
                    guard !norm.isEmpty else { continue }
                    result.append(
                        DocWord(
                            chapterIndex: chapter.chapterIndex,
                            segmentIndex: segment.segmentIndex,
                            wordRange: range,
                            normalized: norm
                        )
                    )
                }
            }
        }
        return result
    }

    /// Fast monotonic alignment of two token sequences of arbitrary length (up to 250k+ words).
    /// Returns strictly increasing `(docIndex, audioIndex)` pairs.
    private static func alignTokenSequences(docTokens: [String], audioTokens: [String]) -> [(Int, Int)] {
        guard !docTokens.isEmpty, !audioTokens.isEmpty else { return [] }

        // Small sequences: direct greedy/DP alignment.
        if docTokens.count <= 200 && audioTokens.count <= 200 {
            return localAlignGap(
                docTokens: docTokens, docRange: 0..<docTokens.count,
                audioTokens: audioTokens, audioRange: 0..<audioTokens.count
            )
        }

        // 1. Build 3-gram index on docTokens (ignoring very common 3-grams with > 4 occurrences).
        var docTrigrams: [String: [Int]] = [:]
        if docTokens.count >= 3 {
            docTrigrams.reserveCapacity(docTokens.count)
            for i in 0...(docTokens.count - 3) {
                let key = "\(docTokens[i]) \(docTokens[i + 1]) \(docTokens[i + 2])"
                docTrigrams[key, default: []].append(i)
            }
        }

        // 2. Collect candidate anchors where 3-gram appears <= 3 times in doc and <= 3 times in audio.
        var audioTrigramCounts: [String: Int] = [:]
        if audioTokens.count >= 3 {
            audioTrigramCounts.reserveCapacity(audioTokens.count)
            for j in 0...(audioTokens.count - 3) {
                let key = "\(audioTokens[j]) \(audioTokens[j + 1]) \(audioTokens[j + 2])"
                audioTrigramCounts[key, default: 0] += 1
            }
        }

        var rawAnchors: [(doc: Int, audio: Int)] = []
        if audioTokens.count >= 3 {
            for j in 0...(audioTokens.count - 3) {
                let key = "\(audioTokens[j]) \(audioTokens[j + 1]) \(audioTokens[j + 2])"
                guard let count = audioTrigramCounts[key], count <= 3,
                      let docPositions = docTrigrams[key], docPositions.count <= 3 else { continue }
                if docPositions.count == 1 && count == 1 {
                    rawAnchors.append((doc: docPositions[0], audio: j))
                } else {
                    // Pick the candidate closest to proportional position.
                    let expectedDoc = Double(j) / Double(max(1, audioTokens.count)) * Double(docTokens.count)
                    if let bestDoc = docPositions.min(by: { abs(Double($0) - expectedDoc) < abs(Double($1) - expectedDoc) }) {
                        rawAnchors.append((doc: bestDoc, audio: j))
                    }
                }
            }
        }

        // 3. Longest Increasing Subsequence on `doc` (anchors are already ordered by `audio`)
        // to reject false repeated matches and keep strictly monotonic spine.
        let spine = longestIncreasingAnchors(rawAnchors)
        if spine.isEmpty {
            return alignWindowTokens(docTokens: docTokens, audioTokens: audioTokens)
        }

        // 4. Fill gaps between consecutive spine anchors using bounded local alignment.
        var result: [(Int, Int)] = []
        result.reserveCapacity(min(docTokens.count, audioTokens.count))

        var prevDoc = 0
        var prevAudio = 0
        for (anchorIdx, anchor) in spine.enumerated() {
            if anchor.doc > prevDoc && anchor.audio > prevAudio {
                let gapDocStart = anchorIdx == 0
                    ? max(prevDoc, anchor.doc - max(anchor.audio * 3, 40))
                    : prevDoc
                let gapPairs = localAlignGap(
                    docTokens: docTokens, docRange: gapDocStart..<anchor.doc,
                    audioTokens: audioTokens, audioRange: prevAudio..<anchor.audio
                )
                result.append(contentsOf: gapPairs)
            }
            for k in 0..<3 {
                let d = anchor.doc + k
                let a = anchor.audio + k
                if d >= prevDoc && a >= prevAudio && d < docTokens.count && a < audioTokens.count {
                    if let last = result.last, last.0 >= d || last.1 >= a {
                        continue
                    }
                    result.append((d, a))
                }
            }
            prevDoc = max(prevDoc, anchor.doc + 3)
            prevAudio = max(prevAudio, anchor.audio + 3)
        }

        if prevDoc < docTokens.count && prevAudio < audioTokens.count {
            let tailDocEnd = min(docTokens.count, prevDoc + max((audioTokens.count - prevAudio) * 3, 40))
            let tailPairs = localAlignGap(
                docTokens: docTokens, docRange: prevDoc..<tailDocEnd,
                audioTokens: audioTokens, audioRange: prevAudio..<audioTokens.count
            )
            result.append(contentsOf: tailPairs)
        }

        return result
    }

    /// Finds the best local substring match of a short `audioTokens` window (~30-120 words)
    /// inside a wider `docTokens` neighborhood (~2400 words).
    private static func alignWindowTokens(docTokens: [String], audioTokens: [String]) -> [(Int, Int)] {
        guard !docTokens.isEmpty, !audioTokens.isEmpty else { return [] }

        // Vote on `offset = docIndex - audioIndex` using 2-grams (falls back to 1-grams if tiny).
        var docBigrams: [String: [Int]] = [:]
        let useBigrams = docTokens.count >= 2 && audioTokens.count >= 2
        if useBigrams {
            for i in 0..<(docTokens.count - 1) {
                let key = "\(docTokens[i]) \(docTokens[i + 1])"
                docBigrams[key, default: []].append(i)
            }
        } else {
            for i in 0..<docTokens.count {
                docBigrams[docTokens[i], default: []].append(i)
            }
        }

        var votes: [Int: Int] = [:]
        let stepEnd = useBigrams ? audioTokens.count - 1 : audioTokens.count
        for j in 0..<stepEnd {
            let key = useBigrams ? "\(audioTokens[j]) \(audioTokens[j + 1])" : audioTokens[j]
            guard let hits = docBigrams[key], hits.count <= 12 else { continue }
            for i in hits {
                // Bucket offsets by 4 words to tolerate insertions/deletions.
                let bucket = (i - j) / 4
                votes[bucket, default: 0] += 1
            }
        }

        guard let bestBucket = votes.max(by: { $0.value < $1.value })?.key else {
            return []
        }

        let approxStart = bestBucket * 4
        let margin = max(24, audioTokens.count / 2)
        let winStart = max(0, approxStart - margin)
        let winEnd = min(docTokens.count, max(winStart, approxStart + audioTokens.count + margin))
        guard winEnd > winStart else { return [] }

        return localAlignGap(
            docTokens: docTokens,
            docRange: winStart..<winEnd,
            audioTokens: audioTokens,
            audioRange: 0..<audioTokens.count
        )
    }

    /// Longest strictly increasing subsequence of `(doc, audio)` anchors in `O(K log K)`.
    private static func longestIncreasingAnchors(_ anchors: [(doc: Int, audio: Int)]) -> [(doc: Int, audio: Int)] {
        guard !anchors.isEmpty else { return [] }
        // Deduplicate same audio index keeping first; anchors are already non-decreasing in audio.
        var tailsDoc: [Int] = []
        var tailsIdx: [Int] = []
        var prev = Array(repeating: -1, count: anchors.count)

        for i in 0..<anchors.count {
            let d = anchors[i].doc
            var lo = 0
            var hi = tailsDoc.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if tailsDoc[mid] < d {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            if lo > 0 {
                let candidatePrev = tailsIdx[lo - 1]
                // Ensure strict increase in audio as well.
                if anchors[candidatePrev].audio >= anchors[i].audio {
                    continue
                }
                prev[i] = candidatePrev
            }
            if lo == tailsDoc.count {
                tailsDoc.append(d)
                tailsIdx.append(i)
            } else {
                tailsDoc[lo] = d
                tailsIdx[lo] = i
            }
        }

        guard let lastTail = tailsIdx.last else { return [] }
        var chain: [(doc: Int, audio: Int)] = []
        var cur = lastTail
        while cur != -1 {
            chain.append(anchors[cur])
            cur = prev[cur]
        }
        return chain.reversed()
    }

    /// Bounded LCS DP for gap filling (falls back to greedy matching for very large unanchored gaps
    /// so worst-case runtime and memory remain tightly bounded).
    private static func localAlignGap(
        docTokens: [String],
        docRange: Range<Int>,
        audioTokens: [String],
        audioRange: Range<Int>
    ) -> [(Int, Int)] {
        let m = docRange.count
        let n = audioRange.count
        guard m > 0, n > 0 else { return [] }

        // Cap DP matrix at ~300k cells so pathological mismatches never spike RAM.
        if m * n > 300_000 {
            return greedyLinearAlign(
                docTokens: docTokens, docRange: docRange,
                audioTokens: audioTokens, audioRange: audioRange
            )
        }

        let cols = n + 1
        var dp = Array(repeating: 0, count: (m + 1) * cols)
        for i in 1...m {
            let dTok = docTokens[docRange.lowerBound + i - 1]
            let row = i * cols
            let prevRow = (i - 1) * cols
            for j in 1...n {
                if dTok == audioTokens[audioRange.lowerBound + j - 1] {
                    dp[row + j] = dp[prevRow + j - 1] + 1
                } else {
                    dp[row + j] = max(dp[prevRow + j], dp[row + j - 1])
                }
            }
        }

        var pairs: [(Int, Int)] = []
        var i = m
        var j = n
        while i > 0 && j > 0 {
            if docTokens[docRange.lowerBound + i - 1] == audioTokens[audioRange.lowerBound + j - 1] {
                pairs.append((docRange.lowerBound + i - 1, audioRange.lowerBound + j - 1))
                i -= 1
                j -= 1
            } else if dp[(i - 1) * cols + j] >= dp[i * cols + j - 1] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    private static func greedyLinearAlign(
        docTokens: [String],
        docRange: Range<Int>,
        audioTokens: [String],
        audioRange: Range<Int>
    ) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        var d = docRange.lowerBound
        var a = audioRange.lowerBound
        let lookahead = 20
        while d < docRange.upperBound && a < audioRange.upperBound {
            if docTokens[d] == audioTokens[a] {
                pairs.append((d, a))
                d += 1
                a += 1
                continue
            }
            var found = false
            for delta in 1...lookahead {
                if d + delta < docRange.upperBound && docTokens[d + delta] == audioTokens[a] {
                    d += delta
                    found = true
                    break
                }
                if a + delta < audioRange.upperBound && docTokens[d] == audioTokens[a + delta] {
                    a += delta
                    found = true
                    break
                }
            }
            if !found {
                d += 1
                a += 1
            }
        }
        return pairs
    }

    private static func normalizeChapterTitle(_ title: String) -> String {
        title
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func extractChapterNumber(_ title: String) -> Int? {
        let low = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = try? NSRegularExpression(pattern: #"\b(?:chapter|part|book|ch\.?)\s+(\d+)\b"#),
           let match = regex.firstMatch(in: low, range: NSRange(low.startIndex..., in: low)),
           let range = Range(match.range(at: 1), in: low),
           let num = Int(low[range]) {
            return num
        }
        // Match bare leading chapter numbers such as "1 The Reach of Explanations" or "18. The Beginning".
        if let regex = try? NSRegularExpression(pattern: #"^(\d{1,3})(?:[\.\:\-\)]\s*|\s+)[a-z]"#),
           let match = regex.firstMatch(in: low, range: NSRange(low.startIndex..., in: low)),
           let range = Range(match.range(at: 1), in: low),
           let num = Int(low[range]) {
            return num
        }
        return nil
    }
}
