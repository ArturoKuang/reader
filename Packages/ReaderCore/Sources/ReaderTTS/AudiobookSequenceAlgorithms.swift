import Foundation

/// Pure sequence alignment algorithms (LIS spine + bounded LCS gap fill) used by `AudiobookTextAligner`.
internal enum AudiobookSequenceAlgorithms {
    /// Longest strictly increasing subsequence of `(doc, audio)` anchors in `O(K log K)`.
    static func longestIncreasingAnchors(_ anchors: [(doc: Int, audio: Int)]) -> [(doc: Int, audio: Int)] {
        guard !anchors.isEmpty else { return [] }
        var tailsDoc: [Int] = []
        var tailsIdx: [Int] = []
        var prev = Array(repeating: -1, count: anchors.count)

        for i in 0..<anchors.count {
            let d = anchors[i].doc
            var lo = 0
            var hi = tailsDoc.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if tailsDoc[mid] < d { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 {
                let candidatePrev = tailsIdx[lo - 1]
                if anchors[candidatePrev].audio >= anchors[i].audio { continue }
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
    static func localAlignGap(
        docTokens: [String],
        docRange: Range<Int>,
        audioTokens: [String],
        audioRange: Range<Int>
    ) -> [(Int, Int)] {
        let m = docRange.count
        let n = audioRange.count
        guard m > 0, n > 0 else { return [] }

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

    static func greedyLinearAlign(
        docTokens: [String],
        docRange: Range<Int>,
        audioTokens: [String],
        audioRange: Range<Int>
    ) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        var d = docRange.lowerBound
        var a = audioRange.lowerBound
        let lookahead = 40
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
}
