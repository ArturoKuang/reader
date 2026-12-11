import XCTest
@testable import ReaderCore
@testable import ReaderTTS

final class TTSSpeechTextSanitizerTests: XCTestCase {
    func testExpandsUnicodeLigaturesAndSpecialLatinLetters() {
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("The \u{FB01}rst speci\u{FB01}c \u{FB01}nding in\u{FB02}uenced \u{FB02}ow."),
            "The first specific finding influenced flow."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("A di\u{FB00}erent o\u{FB03}ce ba\u{FB04}ed \u{FB05}andards \u{FB06}ep."),
            "A different office baffled standards step."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Encyclop\u{00E6}dia c\u{0153}ur stra\u{00DF}e \u{00D8}resund."),
            "Encyclopaedia coeur strasse Oresund."
        )
    }

    func testStripsSoftHyphensAndZeroWidthCharacters() {
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("An extra\u{00AD}ordinary and in\u{00AD}ter\u{00AD}est\u{00AD}ing book."),
            "An extraordinary and interesting book."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Zero\u{200B}width\u{200C}join\u{200D}word\u{2060}mark\u{FEFF}!"),
            "Zerowidthjoinwordmark!"
        )
    }

    func testNormalizesUnicodeHyphensDashesAndSpaces() {
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Twenty\u{2011}one well\u{2010}known co\u{2011}op members."),
            "Twenty-one well-known co-op members."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Wait--really? Pause---now."),
            "Wait—really? Pause—now."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Years 1984\u{2013}1990 and word\u{2013}word."),
            "Years 1984-1990 and word—word."
        )
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("Non\u{00A0}breaking\u{2009}thin\u{202F}space."),
            "Non breaking thin space."
        )
    }

    func testFoldsLatinDiacriticsWithoutCorruptingNonLatinScriptsOrEmoji() {
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("The na\u{00EF}ve Pok\u{00E9}mon caf\u{00E9} fa\u{00E7}ade had Bront\u{00EB} \u{00FC}ber r\u{00E9}sum\u{00E9}."),
            "The naive Pokemon cafe facade had Bronte uber resume."
        )
        // NFD decomposed combining accent
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("A cafe\u{0301} cliche\u{0301}."),
            "A cafe cliche."
        )
        // CJK and emoji stay intact
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("中文句子 and 😀 smile."),
            "中文句子 and 😀 smile."
        )
    }

    func testExpandsNumericBookCitationAbbreviationsOnlyBeforeNumbers() {
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("See Fig. 3, Figs. 4, pp. 12\u{2013}15, p. 42, Ch. 4, Sec. 5, Eq. 7, No. 2, approx. 10."),
            "See figure 3, figures 4, pages 12-15, page 42, chapter 4, section 5, equation 7, number 2, approximately 10."
        )
        // Must not rewrite when not followed by a digit.
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize("He said no. The fig. tree grew."),
            "He said no. The fig. tree grew."
        )
    }

    func testPDFLineWrapDehyphenationDistinguishesBrokenWordsCompoundsAndSuspendedHyphens() {
        let rawPage = """
        The commu-
        nication was self-
        aware and dif-
        ferent in pre-
        and post-war New-
        York.
        """
        let plans = TTSTextPlanner.planPDF(
            pages: [.init(pageIndex: 0, text: rawPage)],
            outline: []
        )
        XCTAssertEqual(plans.count, 1)
        let segment = plans[0].segments[0]
        // Display text stays 1:1 UTF-16 with page.string (newlines -> spaces) for highlighting.
        XCTAssertEqual(segment.text.utf16.count, rawPage.utf16.count)
        XCTAssertEqual(segment.lineBreakHyphenOffsets.count, 5)

        let dictionary: Set<String> = [
            "communication", "different", "self", "aware", "pre", "and", "post", "war",
        ]
        let page = TTSSynthesisPager.page(in: plans[0], segmentIndex: 0, offset: 0, budget: .steady)!
        let spoken = TTSSpeechTextSanitizer.sanitize(
            page.text,
            lineBreakHyphenOffsets: page.lineBreakHyphenOffsets,
            isKnownWord: { dictionary.contains($0) }
        )
        // Broken words rejoin without hyphen; wrapped compound keeps hyphen without space;
        // suspended hyphen before "and" and capitalized "New- York" stay untouched.
        XCTAssertEqual(spoken, "The communication was self-aware and different in pre- and post-war New- York.")
    }

    func testPDFLineBreakHyphenOffsetsRebaseAcrossMidSegmentStartAndJoinedPages() throws {
        let rawPage = "First commu-\nnication ends. Second under-\nstanding ends."
        let plans = TTSTextPlanner.planPDF(pages: [.init(pageIndex: 0, text: rawPage)], outline: [])
        XCTAssertEqual(plans[0].segments.count, 2)

        // Full joined page includes both segments' wrap hyphens at rebased offsets.
        let fullPage = try XCTUnwrap(TTSSynthesisPager.page(in: plans[0], segmentIndex: 0, offset: 0, budget: .steady))
        XCTAssertEqual(fullPage.spans.count, 2)
        XCTAssertEqual(fullPage.lineBreakHyphenOffsets.count, 2)
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize(fullPage.text, lineBreakHyphenOffsets: fullPage.lineBreakHyphenOffsets),
            "First communication ends. Second understanding ends."
        )

        // Starting mid-segment past the first word still keeps the first wrap hyphen at its rebased offset.
        let midStart = try XCTUnwrap(TTSSynthesisPager.page(in: plans[0], segmentIndex: 0, offset: 6, budget: .steady))
        XCTAssertEqual(
            TTSSpeechTextSanitizer.sanitize(midStart.text, lineBreakHyphenOffsets: midStart.lineBreakHyphenOffsets),
            "communication ends. Second understanding ends."
        )
    }

    func testBlankLineAfterHyphenIsNotTreatedAsWordWrap() {
        let raw = "Trailing-\n\nnext."
        XCTAssertTrue(TTSSpeechTextSanitizer.pdfLineBreakHyphenOffsets(in: raw).isEmpty)
    }
}
