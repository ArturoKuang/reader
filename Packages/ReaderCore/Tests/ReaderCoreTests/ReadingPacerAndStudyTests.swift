import Foundation
import XCTest
@testable import ReaderCore

final class ReadingPacerAndStudyTests: XCTestCase {
    func testEffectiveWPMRampsInIntervalsUpToTarget() {
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 0, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 340), 300)
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 119, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 340), 300)
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 120, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 340), 315)
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 245, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 340), 330)
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 600, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 340), 340)
        // Disabled stays at base.
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 300, elapsedReadingSeconds: 600, rampEnabled: false, stepWPM: 15, intervalSeconds: 120, targetWPM: 450), 300)
        // Base already above target does not slow down.
        XCTAssertEqual(ReadingPacerTiming.effectiveWPM(baseWPM: 500, elapsedReadingSeconds: 600, rampEnabled: true, stepWPM: 15, intervalSeconds: 120, targetWPM: 420), 500)
    }

    func testEffectiveAudioRateRampsSmoothlyUpToCeiling() {
        XCTAssertEqual(ReadingPacerTiming.effectiveAudioRate(baseRate: 1.0, elapsedReadingSeconds: 0, rampEnabled: true, step: 0.05, intervalSeconds: 120, targetRate: 1.25), 1.0, accuracy: 0.0001)
        XCTAssertEqual(ReadingPacerTiming.effectiveAudioRate(baseRate: 1.0, elapsedReadingSeconds: 120, rampEnabled: true, step: 0.05, intervalSeconds: 120, targetRate: 1.25), 1.05, accuracy: 0.0001)
        XCTAssertEqual(ReadingPacerTiming.effectiveAudioRate(baseRate: 1.0, elapsedReadingSeconds: 360, rampEnabled: true, step: 0.05, intervalSeconds: 120, targetRate: 1.25), 1.15, accuracy: 0.0001)
        XCTAssertEqual(ReadingPacerTiming.effectiveAudioRate(baseRate: 1.0, elapsedReadingSeconds: 2000, rampEnabled: true, step: 0.05, intervalSeconds: 120, targetRate: 1.25), 1.25, accuracy: 0.0001)
        XCTAssertEqual(ReadingPacerTiming.effectiveAudioRate(baseRate: 1.75, elapsedReadingSeconds: 600, rampEnabled: true, step: 0.05, intervalSeconds: 120, targetRate: 1.5), 1.75, accuracy: 0.0001)
    }

    func testAdaptiveWordDwellWeightsLengthPunctuationAndConceptTerms() {
        let shortWord = ReadingPacerTiming.wordDwellSeconds(word: "is", trailingContext: " ", isLastWordInSegment: false, wpm: 300)
        let longWord = ReadingPacerTiming.wordDwellSeconds(word: "epistemology", trailingContext: " ", isLastWordInSegment: false, wpm: 300)
        let commaWord = ReadingPacerTiming.wordDwellSeconds(word: "claim", trailingContext: ", ", isLastWordInSegment: false, wpm: 300)
        let periodWord = ReadingPacerTiming.wordDwellSeconds(word: "claim", trailingContext: ".", isLastWordInSegment: true, wpm: 300)
        let plainConcept = ReadingPacerTiming.wordDwellSeconds(word: "fallibilism", trailingContext: " ", isLastWordInSegment: false, wpm: 300)
        let emphasizedConcept = ReadingPacerTiming.wordDwellSeconds(
            word: "fallibilism",
            trailingContext: " ",
            isLastWordInSegment: false,
            wpm: 300,
            emphasizedTerms: ["fallibilism"]
        )

        XCTAssertGreaterThan(longWord, shortWord)
        XCTAssertGreaterThan(commaWord, shortWord)
        XCTAssertGreaterThan(periodWord, commaWord)
        XCTAssertGreaterThan(emphasizedConcept, plainConcept)
    }

    func testWordTimelineProducesMonotonicNonOverlappingSteps() {
        let text = "Good explanations are hard to vary, unlike bad ones."
        let wordRanges: [TTSUTF16Range] = [
            TTSUTF16Range(location: 0, length: 4),
            TTSUTF16Range(location: 5, length: 12),
            TTSUTF16Range(location: 18, length: 3),
            TTSUTF16Range(location: 22, length: 4),
            TTSUTF16Range(location: 27, length: 2),
            TTSUTF16Range(location: 30, length: 4),
            TTSUTF16Range(location: 36, length: 6),
            TTSUTF16Range(location: 43, length: 3),
            TTSUTF16Range(location: 47, length: 4),
        ]
        let segment = TTSDocumentSegment(
            sentenceIndex: 0,
            text: text,
            wordRanges: wordRanges,
            locator: .pdf(pageIndex: 0, utf16Range: TTSUTF16Range(location: 0, length: text.utf16.count))
        )
        let steps = ReadingPacerTiming.wordTimeline(for: segment, wpm: 300, emphasizedTerms: ["explanations"])
        XCTAssertEqual(steps.count, wordRanges.count)
        XCTAssertEqual(steps.first?.startOffset, 0)
        for index in 1..<steps.count {
            XCTAssertEqual(steps[index].startOffset, steps[index - 1].endOffset, accuracy: 0.0001)
            XCTAssertGreaterThan(steps[index].duration, 0)
        }
        // "vary," has comma pause so it should dwell longer than "hard".
        XCTAssertGreaterThan(steps[5].duration, steps[3].duration)
        // Final word with period + segment end dwells longest.
        XCTAssertGreaterThan(steps[8].duration, steps[5].duration)
    }

    func testChapterBriefCacheRoundTripsAndRemoves() throws {
        let fs = MemoryFileSystem()
        let slug = ChapterBriefCache.chapterKey(section: "Chapter 1: The Reach of Explanations", page: 12)
        XCTAssertEqual(slug, "chapter-1-the-reach-of-explanations")

        let brief = ChapterBrief(
            bookFingerprint: "sha256:abc123",
            chapterKey: slug,
            chapterTitle: "Chapter 1: The Reach of Explanations",
            markdown: "## Core Thesis\nExplanations with reach resist variation.",
            providerLabel: "Claude",
            generatedAt: "2026-12-19T22:00:00Z"
        )
        try ChapterBriefCache.save(brief, caches: "/tmp/caches", fs: fs)

        let loaded = ChapterBriefCache.load(caches: "/tmp/caches", fingerprint: "sha256:abc123", chapterKey: slug, fs: fs)
        XCTAssertEqual(loaded, brief)

        ChapterBriefCache.remove(caches: "/tmp/caches", fingerprint: "sha256:abc123", chapterKey: slug, fs: fs)
        XCTAssertNil(ChapterBriefCache.load(caches: "/tmp/caches", fingerprint: "sha256:abc123", chapterKey: slug, fs: fs))
    }

    func testUnpackCacheNormalizesWhitespace() {
        var cache = UnpackCache()
        let entry = UnpackCache.Entry(
            quote: "Good   explanations\nare hard to vary.",
            markdown: "A good explanation cannot be tweaked without breaking.",
            providerLabel: "ChatGPT"
        )
        cache.store(entry)
        XCTAssertEqual(cache.entry(for: "  Good explanations are hard to vary.  "), entry)
    }

    func testRecallCheckpointNoteFormattingAndEventJSON() throws {
        let entry = RecallCheckpointEntry(
            prompt: "Why do bad explanations fail?",
            response: "Because their details can be freely altered to fit any observation.",
            feedback: "Spot on — Deutsch calls this being easy to vary.",
            sectionTitle: "Chapter 1",
            page: 14
        )
        let body = entry.formattedNoteBody()
        XCTAssertTrue(body.contains("**Recall Checkpoint**"))
        XCTAssertTrue(body.contains("> Why do bad explanations fail?"))
        XCTAssertTrue(body.contains("Because their details can be freely altered"))
        XCTAssertTrue(body.contains("**Feedback:** Spot on"))

        let event = RecallCheckpointEvent(
            bookID: "The \"Beginning\" of Infinity",
            chapter: 1,
            conceptIDs: ["reach", "fallibilism"],
            responseCharacterCount: 68,
            date: "2026-12-19",
            eventID: "reader-recall-1"
        )
        let line = event.jsonLine()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(fields["book_id"] as? String, event.bookID)
        XCTAssertTrue(line.contains("\"type\":\"reader_recall_checkpoint\""))
        XCTAssertTrue(line.contains("\"response_chars\":68"))
        XCTAssertFalse(line.contains("freely altered"))
    }

    func testNewAIPurposePromptsIncludeStructuredInstructions() {
        let book = BookText(title: "Test Book", pages: [BookPage(marker: "Page 1", section: "Chapter 1", text: "Explanations have reach.", page: 1)])
        let focus = Focus(quote: "Explanations have reach.", page: 1, section: "Chapter 1")

        let briefBundle = PromptAssembly.assemble(
            book: book,
            focus: focus,
            purpose: .chapterBrief(chapterTitle: "Chapter 1", conceptTerms: ["Reach", "Fallibilism"]),
            tokenBudget: 10_000
        )
        XCTAssertTrue(briefBundle.user.contains("## Core Thesis"))
        XCTAssertTrue(briefBundle.user.contains("Reach, Fallibilism"))

        let unpackBundle = PromptAssembly.assemble(
            book: book,
            focus: focus,
            purpose: .unpackPassage,
            tokenBudget: 10_000
        )
        XCTAssertTrue(unpackBundle.user.contains("2-sentence plain-English paraphrase"))

        let recallBundle = PromptAssembly.assemble(
            book: book,
            focus: focus,
            purpose: .recallQuestion(chapterTitle: "Chapter 1"),
            tokenBudget: 10_000
        )
        XCTAssertTrue(recallBundle.user.contains("ONE concise active-recall"))
    }

    func testLegacyAISettingsDecodesWithNewPacerDefaults() throws {
        let legacyJSON = """
        {"defaultProvider":"openai","openAIModel":"gpt-4.1","ttsRateMultiplier":1.25}
        """
        let decoded = try JSONDecoder().decode(AISettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.ttsRateMultiplier, 1.25)
        XCTAssertFalse(decoded.ttsSpotlightEnabled)
        XCTAssertFalse(decoded.ttsRampEnabled)
        XCTAssertEqual(decoded.ttsRampTargetRate, 1.5)
        XCTAssertEqual(decoded.pacerWPM, ReadingPacerTiming.defaultWPM)
        XCTAssertTrue(decoded.pacerSpotlightEnabled)
        XCTAssertFalse(decoded.pacerRampEnabled)
        XCTAssertEqual(decoded.pacerRampTargetWPM, ReadingPacerTiming.defaultRampTargetWPM)
    }
}
