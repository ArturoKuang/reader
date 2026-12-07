import Foundation
import ReaderModels
import ReaderFormats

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

    /// NFKC + diacritic- and case-folded alphanumeric token normalization for PDF ligatures and ASR matching.
    public static func normalizeWord(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var out = ""
        out.reserveCapacity(folded.count)
        for scalar in folded.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /// Aligns a full `.sync.json` map (or sparse multi-window rolling cache) onto `chapters`.
    public static func alignBook(
        syncMap: AudiobookSyncMap,
        chapters: [TTSChapterPlan]
    ) -> AudiobookAlignmentIndex {
        let docWords = flattenDocumentWords(chapters)
        guard !docWords.isEmpty, !syncMap.words.isEmpty else {
            return AudiobookAlignmentIndex(words: [], documentWordCount: docWords.count)
        }

        let sortedWords = syncMap.words.sorted { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.endSec < rhs.endSec
        }

        // Split sparse rolling caches into contiguous time runs so disjoint windows never bridge
        // across untouched intermediate chapters.
        let runs = splitContiguousTimeRuns(sortedWords, maxGapSec: 12.0)
        if runs.count > 1 || syncMap.aligner == "rolling-parakeet" {
            let docTokens = docWords.map(\.normalized)
            var aligned: [AudiobookAlignedWord] = []
            for run in runs {
                let res = alignWindowAgainstDocWords(
                    windowWords: run, docWords: docWords, docTokens: docTokens,
                    nearChapter: 0, nearSegment: 0, searchRadiusWords: docWords.count
                )
                if res.matchRatio >= 0.30 {
                    aligned.append(contentsOf: res.alignedWords)
                }
            }
            return AudiobookAlignmentIndex(words: aligned, documentWordCount: docWords.count)
        }

        let audioTokens = sortedWords.enumerated().compactMap { (idx, w) -> (Int, String)? in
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
            let aw = sortedWords[audioTokens[audioTokenIdx].0]
            aligned.append(AudiobookAlignedWord(
                chapterIndex: dw.chapterIndex, segmentIndex: dw.segmentIndex,
                wordRange: dw.wordRange, startSec: aw.startSec, endSec: aw.endSec, confidence: aw.confidence
            ))
        }
        return AudiobookAlignmentIndex(words: aligned, documentWordCount: docWords.count)
    }

    /// Aligns a rolling 20-35s Parakeet window against the document around `(nearChapter, nearSegment)`
    /// with automatic full-chapter and whole-book 3-gram fallback recovery (Path #3).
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
        return alignWindowAgainstDocWords(
            windowWords: windowWords,
            docWords: docWords,
            docTokens: docWords.map(\.normalized),
            nearChapter: nearChapter,
            nearSegment: nearSegment,
            searchRadiusWords: searchRadiusWords
        )
    }

    /// Matches a document chapter to an embedded `.m4b` chapter marker by title or designation.
    public static func matchAudioChapter(
        forDocumentChapter chapterIndex: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker]
    ) -> AudiobookChapterMarker? {
        AudiobookChapterMatcher.matchAudioChapter(
            forDocumentChapter: chapterIndex, in: chapters, audioChapters: audioChapters
        )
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
        AudiobookChapterMatcher.coarseAudioTime(
            forChapter: chapterIndex,
            segment: segmentIndex,
            utf16Offset: utf16Offset,
            in: chapters,
            audioChapters: audioChapters,
            totalAudioDuration: totalAudioDuration
        )
    }

    // MARK: - Internal Alignment Algorithms

    private static func splitContiguousTimeRuns(
        _ sortedWords: [AudiobookTimedWord],
        maxGapSec: Double
    ) -> [[AudiobookTimedWord]] {
        guard !sortedWords.isEmpty else { return [] }
        var runs: [[AudiobookTimedWord]] = []
        var current: [AudiobookTimedWord] = [sortedWords[0]]
        for i in 1..<sortedWords.count {
            let prev = sortedWords[i - 1]
            let next = sortedWords[i]
            if next.startSec - prev.endSec > maxGapSec {
                runs.append(current)
                current = [next]
            } else {
                current.append(next)
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    private static func alignWindowAgainstDocWords(
        windowWords: [AudiobookTimedWord],
        docWords: [DocWord],
        docTokens: [String],
        nearChapter: Int,
        nearSegment: Int,
        searchRadiusWords: Int
    ) -> WindowAlignmentResult {
        let audioTokens = windowWords.enumerated().compactMap { (idx, w) -> (Int, String)? in
            let norm = normalizeWord(w.word)
            return norm.isEmpty ? nil : (idx, norm)
        }
        guard !audioTokens.isEmpty else {
            return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
        }
        let audioNorms = audioTokens.map(\.1)

        func runRange(_ range: Range<Int>) -> WindowAlignmentResult {
            guard range.lowerBound < range.upperBound else {
                return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
            }
            let pairs = alignWindowTokens(docTokens: docTokens, docRange: range, audioTokens: audioNorms)
            guard !pairs.isEmpty, hasLocalContiguity(pairs: pairs, audioCount: audioNorms.count) else {
                return WindowAlignmentResult(alignedWords: [], matchRatio: 0)
            }
            var aligned: [AudiobookAlignedWord] = []
            aligned.reserveCapacity(pairs.count)
            for (docIdx, audioTokenIdx) in pairs {
                let dw = docWords[docIdx]
                let aw = windowWords[audioTokens[audioTokenIdx].0]
                aligned.append(AudiobookAlignedWord(
                    chapterIndex: dw.chapterIndex, segmentIndex: dw.segmentIndex,
                    wordRange: dw.wordRange, startSec: aw.startSec, endSec: aw.endSec, confidence: aw.confidence
                ))
            }
            return WindowAlignmentResult(
                alignedWords: aligned,
                matchRatio: Double(pairs.count) / Double(max(1, audioNorms.count))
            )
        }

        let centerIdx = docWords.firstIndex {
            $0.chapterIndex > nearChapter || ($0.chapterIndex == nearChapter && $0.segmentIndex >= nearSegment)
        } ?? max(0, docWords.count - 1)

        let localStart = max(0, centerIdx - searchRadiusWords)
        let localEnd = min(docWords.count, centerIdx + searchRadiusWords)
        var best = runRange(localStart..<localEnd)

        // 1. Widen to full chapter + adjacent margins if local search missed.
        if best.matchRatio < 0.35, (localStart > 0 || localEnd < docWords.count) {
            let chStart = docWords.firstIndex { $0.chapterIndex >= nearChapter } ?? localStart
            let chEnd = docWords.lastIndex { $0.chapterIndex <= nearChapter }.map { $0 + 1 } ?? localEnd
            let wideStart = max(0, min(localStart, chStart - 600))
            let wideEnd = min(docWords.count, max(localEnd, chEnd + 600))
            if wideStart < localStart || wideEnd > localEnd {
                let widened = runRange(wideStart..<wideEnd)
                if widened.matchRatio > best.matchRatio { best = widened }
            }
        }

        // 2. Whole-book 3-gram anchor fallback (recovers from chapter crossings, merged markers,
        //    and repetitive passages where 2-grams exceed frequency caps).
        if best.matchRatio < 0.35 {
            for bookRange in locateWindowRangesInFullBook(docTokens: docTokens, audioTokens: audioNorms) {
                let globalHit = runRange(bookRange)
                if globalHit.matchRatio > best.matchRatio {
                    best = globalHit
                    if best.matchRatio >= 0.80 { break }
                }
            }
        }
        return best
    }

    /// Rejects scattered stopword subsequence false positives by requiring consecutive word runs
    /// and a bounded document span relative to the spoken window length.
    private static func hasLocalContiguity(pairs: [(Int, Int)], audioCount: Int) -> Bool {
        guard !pairs.isEmpty else { return false }
        if audioCount < 6 { return true }
        var contiguousTransitions = 0
        for k in 1..<pairs.count {
            let dStep = pairs[k].0 - pairs[k - 1].0
            let aStep = pairs[k].1 - pairs[k - 1].1
            if dStep >= 1 && dStep <= 2 && aStep >= 1 && aStep <= 2 {
                contiguousTransitions += 1
            }
        }
        let docSpan = (pairs.last!.0 - pairs.first!.0) + 1
        let maxReasonableSpan = max(audioCount * 2 + 12, 24)
        let minTransitions = max(2, pairs.count / 3)
        return contiguousTransitions >= minTransitions && docSpan <= maxReasonableSpan
    }

    private static func locateWindowRangesInFullBook(docTokens: [String], audioTokens: [String]) -> [Range<Int>] {
        guard docTokens.count >= 3, audioTokens.count >= 3 else { return [] }
        var needleTrigrams: [String: [Int]] = [:]
        for j in 0...(audioTokens.count - 3) {
            let key = "\(audioTokens[j]) \(audioTokens[j + 1]) \(audioTokens[j + 2])"
            needleTrigrams[key, default: []].append(j)
        }
        var docHits: [String: [Int]] = [:]
        for i in 0...(docTokens.count - 3) {
            let key = "\(docTokens[i]) \(docTokens[i + 1]) \(docTokens[i + 2])"
            guard needleTrigrams[key] != nil else { continue }
            docHits[key, default: []].append(i)
        }
        var votes: [Int: Int] = [:]
        for (key, docPositions) in docHits where docPositions.count <= 12 {
            guard let audioPositions = needleTrigrams[key] else { continue }
            let weight = docPositions.count == 1 ? 3 : 1
            for i in docPositions {
                for j in audioPositions {
                    let bucket = floorDiv(i - j, 4)
                    votes[bucket, default: 0] += weight
                }
            }
        }
        let minBucketGap = max(4, audioTokens.count / 4)
        let margin = max(40, audioTokens.count)
        return topCandidateBuckets(votes: votes, limit: 4, minBucketGap: minBucketGap).compactMap { bucket in
            let approxStart = bucket * 4
            let winStart = max(0, approxStart - margin)
            let winEnd = min(docTokens.count, max(winStart, approxStart + audioTokens.count + margin))
            return winEnd > winStart ? winStart..<winEnd : nil
        }
    }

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
            return AudiobookSequenceAlgorithms.localAlignGap(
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
        let spine = AudiobookSequenceAlgorithms.longestIncreasingAnchors(rawAnchors)
        if spine.isEmpty {
            return alignWindowTokens(docTokens: docTokens, docRange: 0..<docTokens.count, audioTokens: audioTokens)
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
                let gapPairs = AudiobookSequenceAlgorithms.localAlignGap(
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
            let tailPairs = AudiobookSequenceAlgorithms.localAlignGap(
                docTokens: docTokens, docRange: prevDoc..<tailDocEnd,
                audioTokens: audioTokens, audioRange: prevAudio..<audioTokens.count
            )
            result.append(contentsOf: tailPairs)
        }

        return result
    }

    /// Finds the best local substring match of a short `audioTokens` window (~30-120 words)
    /// inside `docTokens[docRange]` using Euclidean floor-division bucketing and adjacent bucket scoring.
    private static func alignWindowTokens(
        docTokens: [String],
        docRange: Range<Int>,
        audioTokens: [String]
    ) -> [(Int, Int)] {
        let docCount = docRange.count
        guard docCount > 0, !audioTokens.isEmpty else { return [] }

        var docBigrams: [String: [Int]] = [:]
        let useBigrams = docCount >= 2 && audioTokens.count >= 2
        if useBigrams {
            for i in docRange.lowerBound..<(docRange.upperBound - 1) {
                let key = "\(docTokens[i]) \(docTokens[i + 1])"
                docBigrams[key, default: []].append(i)
            }
        } else {
            for i in docRange {
                docBigrams[docTokens[i], default: []].append(i)
            }
        }

        let maxHitsPerBigram = max(12, docCount / 250)
        var votes: [Int: Int] = [:]
        let stepEnd = useBigrams ? audioTokens.count - 1 : audioTokens.count
        for j in 0..<stepEnd {
            let key = useBigrams ? "\(audioTokens[j]) \(audioTokens[j + 1])" : audioTokens[j]
            guard let hits = docBigrams[key], hits.count <= maxHitsPerBigram else { continue }
            for i in hits {
                let bucket = floorDiv(i - j, 4)
                votes[bucket, default: 0] += 1
            }
        }

        let minBucketGap = max(4, audioTokens.count / 4)
        let candidates = topCandidateBuckets(votes: votes, limit: 3, minBucketGap: minBucketGap)
        guard !candidates.isEmpty else { return [] }

        let margin = max(24, audioTokens.count / 2)
        var bestPairs: [(Int, Int)] = []
        for bucket in candidates {
            let approxStart = bucket * 4
            let winStart = max(docRange.lowerBound, approxStart - margin)
            let winEnd = min(docRange.upperBound, max(winStart, approxStart + audioTokens.count + margin))
            guard winEnd > winStart else { continue }
            let pairs = AudiobookSequenceAlgorithms.localAlignGap(
                docTokens: docTokens,
                docRange: winStart..<winEnd,
                audioTokens: audioTokens,
                audioRange: 0..<audioTokens.count
            )
            if pairs.count > bestPairs.count {
                bestPairs = pairs
                if bestPairs.count * 10 >= audioTokens.count * 8 { break }
            }
        }
        return bestPairs
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        let r = a % b
        return (r != 0 && ((r < 0) != (b < 0))) ? q - 1 : q
    }

    private static func topCandidateBuckets(votes: [Int: Int], limit: Int, minBucketGap: Int) -> [Int] {
        let scored: [(bucket: Int, score: Int)] = votes.map { (b, v) in
            (b, v + (votes[b + 1] ?? 0))
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.bucket < rhs.bucket
        }
        var chosen: [Int] = []
        for entry in scored {
            if chosen.contains(where: { abs($0 - entry.bucket) < minBucketGap }) { continue }
            chosen.append(entry.bucket)
            if chosen.count >= limit { break }
        }
        return chosen
    }
}
