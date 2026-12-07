import Foundation
import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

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

    func testSparseRollingCacheDoesNotCorruptUnvisitedMiddleChapter() {
        let ch0 = makePlan(chapterIndex: 0, title: "Chapter 1", sentences: (0..<35).map { i in
            "Opening chapter sentence \(i) about the universe and of the cosmos in general."
        })
        let ch1 = makePlan(chapterIndex: 1, title: "Chapter 2", sentences: (0..<35).map { i in
            "Middle unvisited chapter sentence \(i) with the and of and in and to everywhere."
        })
        let ch2 = makePlan(chapterIndex: 2, title: "Chapter 3", sentences: (0..<35).map { i in
            "Closing chapter sentence \(i) about the multiverse and quantum physics in reality."
        })

        // Two disjoint 20-word rolling windows in Ch 0 (t=10..18s) and Ch 2 (t=600..608s),
        // with boundary stopwords outside any 3-gram anchor.
        let win1Tokens = "Opening chapter sentence 5 about the universe and of the cosmos in general Opening chapter sentence 6 about the of"
            .split(separator: " ").enumerated().map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: 10.0 + Double(idx) * 0.4, endSec: 10.3 + Double(idx) * 0.4)
            }
        let win2Tokens = "in and Closing chapter sentence 5 about the multiverse and quantum physics in reality Closing chapter sentence 6 about"
            .split(separator: " ").enumerated().map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: 600.0 + Double(idx) * 0.4, endSec: 600.3 + Double(idx) * 0.4)
            }

        let sparseMap = AudiobookSyncMap(
            audioFile: "book.m4b",
            audioDurationSec: 900,
            aligner: "rolling-parakeet",
            words: win1Tokens + win2Tokens
        )
        let index = AudiobookTextAligner.alignBook(syncMap: sparseMap, chapters: [ch0, ch1, ch2])
        XCTAssertTrue(index.words.allSatisfy { $0.chapterIndex != 1 }, "Unvisited middle chapter must receive zero aligned words")
        XCTAssertGreaterThan(index.words.filter { $0.chapterIndex == 0 }.count, 10)
        XCTAssertGreaterThan(index.words.filter { $0.chapterIndex == 2 }.count, 10)
    }

    func testAlignWindowRecoversAcrossChapterBoundaryViaWholeBookFallback() {
        let ch0 = makePlan(chapterIndex: 0, title: "Chapter 1", sentences: (0..<220).map { i in
            "First chapter filler sentence number \(i) discussing classical mechanics and optics."
        })
        var ch1Sentences = (0..<120).map { i in
            "Second chapter filler sentence number \(i) discussing thermodynamics and entropy."
        }
        ch1Sentences.append("Photons interfering across parallel universes reveal the deep structure of quantum reality.")
        let ch1 = makePlan(chapterIndex: 1, title: "Chapter 2", sentences: ch1Sentences)

        let spoken = "Photons interfering across parallel universes reveal the deep structure of quantum reality"
            .split(separator: " ").enumerated().map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: 5000 + Double(idx) * 0.4, endSec: 5000.35 + Double(idx) * 0.4)
            }

        // Caller still thinks we're at Chapter 0 segment 0, while spoken target is >1000 words into Chapter 1.
        let result = AudiobookTextAligner.alignWindow(
            windowWords: spoken,
            chapters: [ch0, ch1],
            nearChapter: 0,
            nearSegment: 0
        )
        XCTAssertGreaterThan(result.matchRatio, 0.8)
        XCTAssertEqual(result.alignedWords.first?.chapterIndex, 1)
        XCTAssertEqual(result.alignedWords.first?.segmentIndex, 120)
    }

    func testAlignWindowRejectsUnrelatedProseStopwordFalsePositive() {
        let ch0 = makePlan(chapterIndex: 0, title: "Chapter 1", sentences: [
            "The story of a journey to the edge of the sea is one that begins in a quiet harbor with a small boat and a crew that hopes for good weather as they sail on by the coast.",
            "In a moment the wind shifts to the north and the waves rise on the bow so that everyone on deck holds on to a rope for safety as it rolls by the rocks in the dark."
        ])
        let unrelated = "The narrator of this recording is proud to present a brief note on the audio production that was recorded in a studio with a team for listeners on the go by it"
            .split(separator: " ").enumerated().map { idx, tok in
                AudiobookTimedWord(word: String(tok), startSec: Double(idx) * 0.35, endSec: Double(idx) * 0.35 + 0.3)
            }

        let result = AudiobookTextAligner.alignWindow(
            windowWords: unrelated,
            chapters: [ch0],
            nearChapter: 0,
            nearSegment: 0
        )
        XCTAssertLessThan(result.matchRatio, 0.30, "Unrelated prose sharing scattered stopwords must not pass alignment acceptance")
    }

    func testChapterTimeRangeDoesNotCollapseAtHalfChapterCoverage() {
        let sentences = (0..<100).map { "Sentence \($0) alpha beta gamma delta epsilon zeta eta theta." }
        let ch0 = makePlan(chapterIndex: 0, title: "Chapter 1", sentences: sentences)
        let audioChapters = [AudiobookChapterMarker(index: 0, title: "Chapter 1", startSec: 1000, endSec: 4600)]

        // Align first 60% of the chapter (segments 0..59 -> t = 1000..3100), leaving segments 60..99 unaligned.
        var words: [AudiobookAlignedWord] = []
        var t = 1000.0
        for segIdx in 0..<60 {
            for r in ch0.segments[segIdx].wordRanges {
                words.append(AudiobookAlignedWord(chapterIndex: 0, segmentIndex: segIdx, wordRange: r, startSec: t, endSec: t + 0.3))
                t += 0.35
            }
        }
        let index = AudiobookAlignmentIndex(words: words, documentWordCount: ch0.totalWordCount)
        let range = index.chapterTimeRange(forChapter: 0, in: [ch0], audioChapters: audioChapters, totalDuration: 7200)
        XCTAssertEqual(range.start, 1000, accuracy: 0.1)
        XCTAssertEqual(range.end, 4600, accuracy: 0.1)
    }

    func testAudioTimeClickingInsideWordReturnsThatWordNotNext() {
        let words = [
            AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 0, length: 13), startSec: 10.0, endSec: 10.8),
            AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 14, length: 7), startSec: 10.9, endSec: 11.4),
        ]
        let index = AudiobookAlignmentIndex(words: words, documentWordCount: 2)
        let hit = index.audioTime(forChapter: 0, segment: 0, utf16Offset: 10)
        XCTAssertEqual(hit?.timeSec ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(hit?.isExact, true)
    }

    func testAudioTimeCapsNearestNeighborAndInterpolatesWithinSegment() {
        let sparse = [
            AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 10, wordRange: TTSUTF16Range(location: 0, length: 5), startSec: 40_200, endSec: 40_201)
        ]
        let sparseIndex = AudiobookAlignmentIndex(words: sparse, documentWordCount: 2000)
        XCTAssertNil(
            sparseIndex.audioTime(forChapter: 0, segment: 180, utf16Offset: 0),
            "Distant unaligned segment must return nil so coarseAudioTime runs instead of snapping 50 minutes away"
        )

        let sameSeg = [
            AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 0, length: 5), startSec: 0.0, endSec: 1.0),
            AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 80, length: 5), startSec: 10.0, endSec: 11.0),
        ]
        let sameSegIndex = AudiobookAlignmentIndex(words: sameSeg, documentWordCount: 20)
        let midHit = sameSegIndex.audioTime(forChapter: 0, segment: 0, utf16Offset: 40)
        XCTAssertNotNil(midHit)
        XCTAssertEqual(midHit?.timeSec ?? -1, 5.2, accuracy: 1.0)
        XCTAssertEqual(midHit?.isExact, false)
    }

    func testMergingPreservesSeamWordsAndDeduplicatesDocOrder() {
        let w1 = AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 0, length: 4), startSec: 28.5, endSec: 29.0)
        let w2 = AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 5, length: 4), startSec: 29.6, endSec: 29.9)
        let index1 = AudiobookAlignmentIndex(words: [w1, w2], documentWordCount: 100)

        // New window has nominal [28.0, 62.0] but its first recognized word starts at 30.1 (same docOrder as w2).
        let w2New = AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 5, length: 4), startSec: 30.1, endSec: 30.4)
        let w3 = AudiobookAlignedWord(chapterIndex: 0, segmentIndex: 0, wordRange: TTSUTF16Range(location: 10, length: 4), startSec: 30.5, endSec: 30.9)
        let merged = index1.merging(windowAlignedWords: [w2New, w3], windowStartSec: 28.0, windowEndSec: 62.0, documentWordCount: 100)

        // Seam word w1 (28.5..29.0) must be preserved, and w2 must not be duplicated.
        XCTAssertEqual(merged.words.count, 3)
        XCTAssertEqual(merged.words[0], w1)
        XCTAssertEqual(merged.words[1], w2New)
        XCTAssertEqual(merged.words[2], w3)
    }

    func testChapterTimeRangeHandlesOutOfBoundsChapterIndexSafely() {
        let ch0 = makePlan(chapterIndex: 0, title: "Chapter 1", sentences: ["Hello world."])
        let index = AudiobookAlignmentIndex(words: [], documentWordCount: 2)
        let neg = index.chapterTimeRange(forChapter: -1, in: [ch0], audioChapters: [], totalDuration: 100)
        XCTAssertGreaterThanOrEqual(neg.start, 0)
        XCTAssertLessThanOrEqual(neg.end, 100)
        let over = index.chapterTimeRange(forChapter: 5, in: [ch0], audioChapters: [], totalDuration: 100)
        XCTAssertGreaterThanOrEqual(over.start, 0)
        XCTAssertLessThanOrEqual(over.end, 100)
    }

    func testMatchAudioChapterRejectsFalseContainmentAndDistinguishesPartVsChapterAndRomans() {
        let chapters = [
            makePlan(chapterIndex: 0, title: "Epilogue", sentences: ["End."]),
            makePlan(chapterIndex: 1, title: "Chapter 10: Conclusion", sentences: ["Ten."]),
            makePlan(chapterIndex: 2, title: "Chapter 2: Details", sentences: ["Two."]),
            makePlan(chapterIndex: 3, title: "Chapter IV", sentences: ["Four."]),
            makePlan(chapterIndex: 4, title: "Prologue: Dawn", sentences: ["Start."]),
        ]
        let markers = [
            AudiobookChapterMarker(index: 0, title: "Intro", startSec: 0, endSec: 30),
            AudiobookChapterMarker(index: 1, title: "Prologue", startSec: 30, endSec: 300),
            AudiobookChapterMarker(index: 2, title: "I", startSec: 300, endSec: 600),
            AudiobookChapterMarker(index: 3, title: "Chapter 1", startSec: 600, endSec: 1200),
            AudiobookChapterMarker(index: 4, title: "Part 2", startSec: 1200, endSec: 1210),
            AudiobookChapterMarker(index: 5, title: "Chapter 2", startSec: 1210, endSec: 2400),
            AudiobookChapterMarker(index: 6, title: "Chapter 4", startSec: 2400, endSec: 3600),
        ]

        XCTAssertNil(AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 0, in: chapters, audioChapters: markers))
        XCTAssertNil(AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 1, in: chapters, audioChapters: markers))
        XCTAssertEqual(AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 2, in: chapters, audioChapters: markers)?.index, 5)
        XCTAssertEqual(AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 3, in: chapters, audioChapters: markers)?.index, 6)
        XCTAssertEqual(AudiobookTextAligner.matchAudioChapter(forDocumentChapter: 4, in: chapters, audioChapters: markers)?.index, 1)
    }

    func testCoarseAudioTimeBracketsBackMatterAndSubdividesMergedChapters() {
        let intro = makePlan(chapterIndex: 0, title: "Introduction", sentences: (0..<10).map { "Intro sentence \($0) words here." })
        let ch1 = makePlan(chapterIndex: 1, title: "1 The Reach", sentences: (0..<90).map { "Chapter one sentence \($0) words here." })
        let ch2 = makePlan(chapterIndex: 2, title: "2 Reality", sentences: (0..<100).map { "Chapter two sentence \($0) words here." })
        let afterword = makePlan(chapterIndex: 3, title: "Afterword", sentences: (0..<10).map { "Afterword sentence \($0) words here." })
        let bib = makePlan(chapterIndex: 4, title: "Bibliography", sentences: (0..<200).map { "Bib entry \($0) reference here." })
        let chapters = [intro, ch1, ch2, afterword, bib]
        let audio = [
            AudiobookChapterMarker(index: 0, title: "Introduciton/Chapter 1", startSec: 0, endSec: 5000),
            AudiobookChapterMarker(index: 1, title: "Chapter 2", startSec: 5000, endSec: 9000),
        ]

        // Merged marker (0..5000): intro has 10% of words -> 0..500; ch1 has 90% -> 500..5000.
        let ch1Start = AudiobookTextAligner.coarseAudioTime(
            forChapter: 1, segment: 0, utf16Offset: 0, in: chapters, audioChapters: audio, totalAudioDuration: 9500
        )
        XCTAssertEqual(ch1Start, 500, accuracy: 80)

        // Back matter after Ch 2 must bracket after Ch 2's endSec (9000), NOT jump backward into Ch 1/Ch 2!
        let afterwordStart = AudiobookTextAligner.coarseAudioTime(
            forChapter: 3, segment: 0, utf16Offset: 0, in: chapters, audioChapters: audio, totalAudioDuration: 9500
        )
        XCTAssertGreaterThanOrEqual(afterwordStart, 9000)
    }

    func testNormalizeWordFoldsLigaturesAndNFCNFDDiacritics() {
        XCTAssertEqual(AudiobookTextAligner.normalizeWord("in\u{FB01}nity"), "infinity")
        XCTAssertEqual(AudiobookTextAligner.normalizeWord("o\u{FB04}ine"), "offline")
        XCTAssertEqual(AudiobookTextAligner.normalizeWord("caf\u{00E9}"), AudiobookTextAligner.normalizeWord("cafe\u{0301}"))
        XCTAssertEqual(AudiobookTextAligner.normalizeWord("Schr\u{00F6}dinger"), "schrodinger")
    }

    func testTimedWordEncodeSanitizesNonFiniteNumbers() throws {
        let word = AudiobookTimedWord(word: "test", startSec: .infinity, endSec: .nan, confidence: .nan)
        let data = try JSONEncoder().encode(word)
        let decoded = try JSONDecoder().decode(AudiobookTimedWord.self, from: data)
        XCTAssertEqual(decoded.word, "test")
        XCTAssertTrue(decoded.startSec.isFinite)
        XCTAssertTrue(decoded.endSec.isFinite)
        XCTAssertTrue(decoded.confidence.isFinite)
    }
}
