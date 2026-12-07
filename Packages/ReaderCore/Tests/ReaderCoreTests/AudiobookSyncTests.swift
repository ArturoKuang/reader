import Foundation
import XCTest
@testable import ReaderCore

final class AudiobookSyncTests: XCTestCase {

    // MARK: - AISettings

    func testAISettingsDefaultsPreferAudiobookAndRoundTrips() throws {
        let legacyJSON = #"{"defaultProvider":"agyCLI","ttsRateMultiplier":1.25}"#
        let decoded = try JSONDecoder().decode(AISettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.ttsPreferAudiobook)
        XCTAssertEqual(decoded.ttsRateMultiplier, 1.25)

        var disabled = decoded
        disabled.ttsPreferAudiobook = false
        let encoded = try JSONEncoder().encode(disabled)
        let roundTripped = try JSONDecoder().decode(AISettings.self, from: encoded)
        XCTAssertFalse(roundTripped.ttsPreferAudiobook)
    }

    // MARK: - Discovery

    func testDiscoveryFindsSiblingM4BSyncMapAndNarrator() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/vault/books/beginning-of-infinity/audio")
        let bookPath = "/vault/books/beginning-of-infinity/book.epub"
        try fs.write(bookPath, Data("epub".utf8))
        try fs.write("/vault/books/beginning-of-infinity/audio/beginning-of-infinity.m4b", Data("m4b".utf8))
        try fs.write("/vault/books/beginning-of-infinity/audio/beginning-of-infinity.sync.json", Data("{}".utf8))
        try fs.write("/vault/books/beginning-of-infinity/audio/extra.mp3", Data("mp3".utf8))
        try fs.write(
            "/vault/books/beginning-of-infinity/audiobook.md",
            Data("""
            ---
            type: audiobook
            title: "The Beginning of Infinity"
            narrator: "Walter Dixon"
            ---
            """.utf8)
        )

        let media = try XCTUnwrap(AudiobookDiscovery.discover(forBookPath: bookPath, fs: fs))
        XCTAssertEqual(media.audioPath, "/vault/books/beginning-of-infinity/audio/beginning-of-infinity.m4b")
        XCTAssertEqual(media.syncMapPath, "/vault/books/beginning-of-infinity/audio/beginning-of-infinity.sync.json")
        XCTAssertTrue(media.hasPrecomputedSync)
        XCTAssertEqual(media.displayTitle, "The Beginning of Infinity")
        XCTAssertEqual(media.narrator, "Walter Dixon")
        XCTAssertEqual(media.menuLabel, "Audiobook — Walter Dixon")
    }

    func testDiscoveryReturnsNilWhenNoAudiobookPresent() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/vault/books/ddia")
        try fs.write("/vault/books/ddia/book.pdf", Data("pdf".utf8))
        XCTAssertNil(AudiobookDiscovery.discover(forBookPath: "/vault/books/ddia/book.pdf", fs: fs))
    }

    // MARK: - SyncMap Codec & Window Merging

    func testSyncMapCompactRoundTripAndWindowMerge() throws {
        let original = AudiobookSyncMap(
            audioFile: "test.m4b",
            audioDurationSec: 120.5,
            audioByteSize: 9999,
            aligner: "ctc-forced-aligner",
            createdAt: "2026-12-06T00:00:00Z",
            chapters: [
                AudiobookChapterMarker(index: 0, title: "Chapter 1", startSec: 0, endSec: 120.5)
            ],
            words: [
                AudiobookTimedWord(word: "the", startSec: 0.10, endSec: 0.25, confidence: 0.98),
                AudiobookTimedWord(word: "reach", startSec: 0.26, endSec: 0.60, confidence: 0.95),
                AudiobookTimedWord(word: "later", startSec: 45.0, endSec: 45.4, confidence: 0.90),
            ]
        )

        let fs = MemoryFileSystem()
        let path = "/tmp/test.sync.json"
        try original.save(to: path, fs: fs)
        let loaded = try AudiobookSyncMap.load(from: path, fs: fs)

        XCTAssertEqual(loaded.version, 1)
        XCTAssertEqual(loaded.words.count, 3)
        XCTAssertEqual(loaded.words[1].word, "reach")
        XCTAssertEqual(loaded.words[1].startSec, 0.26, accuracy: 0.002)
        XCTAssertEqual(loaded.words[1].confidence, 0.95, accuracy: 0.02)

        // Merge a rolling window over [10, 30] without disturbing words at 0.1s or 45s.
        let updated = loaded.mergingWindow(
            words: [
                AudiobookTimedWord(word: "middle", startSec: 15.0, endSec: 15.5, confidence: 0.88)
            ],
            startSec: 10.0,
            endSec: 30.0
        )
        XCTAssertEqual(updated.words.map(\.word), ["the", "reach", "middle", "later"])
    }

    // MARK: - Full-Book & Rolling-Window Alignment

    private func makePlan(chapterIndex: Int, title: String, sentences: [String]) -> TTSChapterPlan {
        let segments = sentences.enumerated().map { idx, text in
            TTSDocumentSegment(
                sentenceIndex: idx,
                text: text,
                wordRanges: TTSTextPlanner.wordRanges(in: text),
                locator: .pdf(pageIndex: chapterIndex, utf16Range: TTSUTF16Range(location: idx * 200, length: text.utf16.count))
            )
        }
        return TTSChapterPlan(chapterIndex: chapterIndex, title: title, totalChapters: 2, segments: segments)
    }

    func testFullBookAlignmentHandlesSkippedFootnotesAndBidirectionalLookup() {
        let ch0 = makePlan(
            chapterIndex: 0,
            title: "Chapter 1: The Reach of Explanations",
            sentences: [
                "Progress that is both rapid enough to be noticed and stable enough to continue has been achieved only once.",
                "[Footnote 1: See Popper 1963 for details.]",
                "Explanations have a fundamental place in the universe."
            ]
        )
        let ch1 = makePlan(
            chapterIndex: 1,
            title: "Chapter 2: Closer to Reality",
            sentences: [
                "The history of science is a sequence of conjectures and refutations."
            ]
        )
        let chapters = [ch0, ch1]

        // Narrator skips the footnote and says "Chapter One" before starting.
        let spokenSentence =
            "Chapter One Progress that is both rapid enough to be noticed and stable enough to continue has been achieved only once Explanations have a fundamental place in the universe The history of science is a sequence of conjectures and refutations"
        let spokenTokens = spokenSentence.split(separator: " ").map(String.init)
        let timedWords = spokenTokens.enumerated().map { idx, token in
            AudiobookTimedWord(
                word: token,
                startSec: Double(idx) * 0.4,
                endSec: Double(idx) * 0.4 + 0.35,
                confidence: 0.96
            )
        }

        let syncMap = AudiobookSyncMap(
            audioFile: "book.m4b",
            audioDurationSec: 30.0,
            aligner: "ctc-forced-aligner",
            words: timedWords
        )

        let index = AudiobookTextAligner.alignBook(syncMap: syncMap, chapters: chapters)
        XCTAssertGreaterThan(index.documentCoverage, 0.75)

        // Lookup by audio time should highlight "Explanations" in segment 2 of chapter 0.
        let expIdx = spokenTokens.firstIndex(of: "Explanations")!
        let hit = index.word(atAudioTime: Double(expIdx) * 0.4 + 0.1)
        XCTAssertEqual(hit?.chapterIndex, 0)
        XCTAssertEqual(hit?.segmentIndex, 2)
        XCTAssertEqual(hit?.wordRange.location, 0)

        // Lookup by document position should jump straight to "conjectures" in chapter 1.
        let segText = ch1.segments[0].text as NSString
        let conjRange = segText.range(of: "conjectures")
        let seek = index.audioTime(forChapter: 1, segment: 0, utf16Offset: conjRange.location)
        let conjAudioIdx = spokenTokens.firstIndex(of: "conjectures")!
        XCTAssertNotNil(seek)
        XCTAssertTrue(seek?.isExact == true)
        XCTAssertEqual(seek?.timeSec ?? -1, Double(conjAudioIdx) * 0.4, accuracy: 0.01)
    }

    func testRollingWindowAlignmentSnapsToExactSentenceAndCoarseEstimateUsesChapters() {
        let ch0 = makePlan(
            chapterIndex: 0,
            title: "Chapter 1",
            sentences: [
                "First sentence of the opening chapter introduces our topic.",
                "Second sentence expands on the idea of universal explainers.",
                "Third sentence concludes the first section neatly."
            ]
        )
        let ch1 = makePlan(
            chapterIndex: 1,
            title: "Chapter 2",
            sentences: [
                "In the second chapter we examine quantum computation and reality.",
                "Good explanations are hard to vary while still accounting for what they purport to account for."
            ]
        )
        let chapters = [ch0, ch1]

        let audioChapters = [
            AudiobookChapterMarker(index: 0, title: "Introduction/Chapter 1", startSec: 0, endSec: 600),
            AudiobookChapterMarker(index: 1, title: "Chapter 2", startSec: 600, endSec: 1200),
        ]

        // Coarse estimate for start of Chapter 2 should land at 600s.
        let coarse = AudiobookTextAligner.coarseAudioTime(
            forChapter: 1, segment: 0, utf16Offset: 0,
            in: chapters, audioChapters: audioChapters, totalAudioDuration: 1200
        )
        XCTAssertEqual(coarse, 600, accuracy: 1.0)

        // Rolling Parakeet window around 630s containing segment 1 of Chapter 2.
        let windowPhrase = "Good explanations are hard to vary while still accounting for what they purport to account for"
        let windowWords = windowPhrase.split(separator: " ").enumerated().map { idx, tok in
            AudiobookTimedWord(
                word: String(tok),
                startSec: 630.0 + Double(idx) * 0.35,
                endSec: 630.0 + Double(idx) * 0.35 + 0.30,
                confidence: 0.92
            )
        }

        let res = AudiobookTextAligner.alignWindow(
            windowWords: windowWords,
            chapters: chapters,
            nearChapter: 1,
            nearSegment: 1
        )
        XCTAssertGreaterThan(res.matchRatio, 0.9)
        XCTAssertEqual(res.alignedWords.first?.chapterIndex, 1)
        XCTAssertEqual(res.alignedWords.first?.segmentIndex, 1)
        XCTAssertEqual(res.anchorStartSec ?? -1, 630.0, accuracy: 0.01)
    }

    func testEditionMismatchProducesLowCoverage() {
        let ch0 = makePlan(
            chapterIndex: 0,
            title: "Chapter 1",
            sentences: [
                "From my grandfather Verus I learned good morals and the government of my temper."
            ]
        )
        let completelyDifferent = "Quantum entanglement exhibits nonclassical correlations across spacelike intervals"
            .split(separator: " ")
            .enumerated()
            .map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: Double(idx), endSec: Double(idx) + 0.8)
            }
        let syncMap = AudiobookSyncMap(audioFile: "other.m4b", audioDurationSec: 20, aligner: "test", words: completelyDifferent)
        let index = AudiobookTextAligner.alignBook(syncMap: syncMap, chapters: [ch0])
        XCTAssertLessThan(index.documentCoverage, 0.2)
    }

    func testBareNumberedPDFChaptersMatchAudioChapters() {
        let chapters = [
            makePlan(chapterIndex: 0, title: "Cover Page", sentences: ["The Beginning of Infinity."]),
            makePlan(chapterIndex: 1, title: "Introduction", sentences: ["Introduction text."]),
            makePlan(chapterIndex: 2, title: "1 The Reach of Explanations", sentences: ["Progress that is rapid."]),
            makePlan(chapterIndex: 3, title: "18 The Beginning", sentences: ["The beginning of infinity."]),
        ]
        let audioChapters = [
            AudiobookChapterMarker(index: 0, title: "Introduciton/Chapter 1", startSec: 0, endSec: 5446),
            AudiobookChapterMarker(index: 1, title: "Chapter 18", startSec: 69170, endSec: 72027),
        ]

        XCTAssertEqual(
            AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 1, in: chapters, audioChapters: audioChapters)?.index,
            0
        )
        XCTAssertEqual(
            AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 2, in: chapters, audioChapters: audioChapters)?.index,
            0
        )
        XCTAssertEqual(
            AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 3, in: chapters, audioChapters: audioChapters)?.index,
            1
        )
    }

    func testChapterTimeRangeKeepsFullMarkerDurationDuringSparseRollingSync() {
        let sentences = (0..<60).map { "Sentence number \($0) contains distinct vocabulary for rolling sync testing." }
        let ch0 = makePlan(chapterIndex: 0, title: "11 The Multiverse", sentences: sentences)
        let audioChapters = [
            AudiobookChapterMarker(index: 0, title: "Chapter 11", startSec: 39_923, endSec: 47_132)
        ]

        // Only 10 words aligned in a single 30s rolling window (< 50% of chapter).
        let sparseWords = (0..<10).map { i in
            AudiobookAlignedWord(
                chapterIndex: 0,
                segmentIndex: 5,
                wordRange: TTSUTF16Range(location: i * 4, length: 3),
                startSec: 40_500 + Double(i) * 0.4,
                endSec: 40_500 + Double(i) * 0.4 + 0.35
            )
        }
        let sparseIndex = AudiobookAlignmentIndex(words: sparseWords, documentWordCount: ch0.totalWordCount)
        let sparseRange = sparseIndex.chapterTimeRange(
            forChapter: 0, in: [ch0], audioChapters: audioChapters, totalDuration: 72_000
        )
        XCTAssertEqual(sparseRange.start, 39_923, accuracy: 0.1)
        XCTAssertEqual(sparseRange.end, 47_132, accuracy: 0.1)
    }

    func testAlignWindowWidensToFullChapterWhenScrubbedPastSearchRadius() {
        var sentences: [String] = []
        for i in 0..<250 {
            sentences.append("Filler paragraph number \(i) discussing generic physics concepts and scientific explanations.")
        }
        sentences.append("Even the space outside cannot be ordinary space because exiles could return by that route.")
        let ch0 = makePlan(chapterIndex: 0, title: "11 The Multiverse", sentences: sentences)

        let spoken = "Even the space outside cannot be ordinary space because exiles could return by that route"
            .split(separator: " ")
            .enumerated()
            .map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: 40_500 + Double(idx) * 0.35, endSec: 40_500 + Double(idx) * 0.35 + 0.3)
            }

        // Start searching near segment 0 with a small radius (500 words); target is ~2500 words away in same chapter.
        let result = AudiobookTextAligner.alignWindow(
            windowWords: spoken,
            chapters: [ch0],
            nearChapter: 0,
            nearSegment: 0,
            searchRadiusWords: 500
        )
        XCTAssertGreaterThan(result.matchRatio, 0.8)
        XCTAssertEqual(result.alignedWords.first?.segmentIndex, 250)
    }

    func testProjectAudioTimeConvergesTowardClickedTargetWord() {
        let sentences = (0..<40).map { i in
            "Word\(i) alpha beta gamma delta epsilon zeta eta theta iota."
        }
        let ch0 = makePlan(chapterIndex: 0, title: "11 The Multiverse", sentences: sentences)

        // Window aligned to segments 20..22 at ~2.5 words/sec (30 words over 12s: t = 500..512).
        var windowWords: [AudiobookAlignedWord] = []
        var t = 500.0
        for segIdx in 20...22 {
            for r in ch0.segments[segIdx].wordRanges {
                windowWords.append(AudiobookAlignedWord(
                    chapterIndex: 0, segmentIndex: segIdx, wordRange: r, startSec: t, endSec: t + 0.35
                ))
                t += 0.4
            }
        }

        // Target is segment 10 (100 words earlier -> ~40 seconds before t=500 -> ~460s).
        let projectedBack = AudiobookAlignmentIndex.projectAudioTime(
            forChapter: 0, segment: 10, utf16Offset: 0, in: [ch0], fromWindow: windowWords, totalDuration: 7200
        )
        XCTAssertNotNil(projectedBack)
        XCTAssertEqual(projectedBack ?? 0, 460.0, accuracy: 3.0)

        // Target is segment 30 (70 words after segment 23 -> ~28 seconds after t=512 -> ~540s).
        let projectedForward = AudiobookAlignmentIndex.projectAudioTime(
            forChapter: 0, segment: 30, utf16Offset: 0, in: [ch0], fromWindow: windowWords, totalDuration: 7200
        )
        XCTAssertNotNil(projectedForward)
        XCTAssertEqual(projectedForward ?? 0, 540.0, accuracy: 4.0)
    }
}
