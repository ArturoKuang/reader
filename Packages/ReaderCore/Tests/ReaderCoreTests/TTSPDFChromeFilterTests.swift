import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class TTSPDFChromeFilterTests: XCTestCase {
    private func slice(_ text: String, _ range: TTSUTF16Range) -> String {
        (text as NSString).substring(with: range.nsRange)
    }

    private func makePage(
        index: Int,
        lines: [(text: String, minY: Double, height: Double)]
    ) -> TTSTextPlanner.PageSource {
        var full = ""
        var marginLines: [TTSTextPlanner.PageLine] = []
        for (i, line) in lines.enumerated() {
            let start = full.utf16.count
            let suffix = i + 1 < lines.count ? "\n" : ""
            full += line.text + suffix
            let length = (line.text + suffix).utf16.count
            let minY = line.minY
            let maxY = minY + line.height
            let midY = (minY + maxY) * 0.5
            if midY <= TTSPDFChromeFilter.extractionBandFraction
                || midY >= 1.0 - TTSPDFChromeFilter.extractionBandFraction {
                marginLines.append(TTSTextPlanner.PageLine(
                    utf16Ranges: [TTSUTF16Range(location: start, length: length)],
                    normalizedMinY: minY,
                    normalizedMaxY: maxY,
                    normalizedHeight: line.height,
                    text: line.text
                ))
            }
        }
        return TTSTextPlanner.PageSource(pageIndex: index, text: full, marginLines: marginLines)
    }

    private func assertLocatorsExact(pages: [TTSTextPlanner.PageSource], plans: [TTSChapterPlan], file: StaticString = #filePath, line: UInt = #line) {
        let byIndex = Dictionary(uniqueKeysWithValues: pages.map { ($0.pageIndex, $0.text) })
        for segment in plans.flatMap(\.segments) {
            guard case .pdf(let pageIndex, let range) = segment.locator, let pageText = byIndex[pageIndex] else {
                XCTFail("Expected PDF locator for valid page", file: file, line: line)
                continue
            }
            let sliced = slice(pageText, range).replacingOccurrences(of: "\n", with: " ")
            XCTAssertEqual(sliced, segment.text, "Locator drifted on page \(pageIndex)", file: file, line: line)
            for word in segment.wordRanges {
                let pageWord = slice(pageText, segment.locator.sourceRange(forSegmentRange: word))
                XCTAssertEqual(pageWord, slice(segment.text, word), file: file, line: line)
            }
        }
    }

    // MARK: - Running headers, footers, and page numbers

    func testSkipsAlternatingHeadersAndBottomPageNumbersWhileKeepingFootnote() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [
                ("THE HIDDEN REALITY", 0.055, 0.016),
                ("In that spirit, then, consider the fictional doppelgängers in the", 0.130, 0.020),
                ("distant cosmos of parallel worlds.", 0.158, 0.020),
                ("*‘Glayvin’ is a term of indeterminate meaning, coined by The Simpsons.", 0.850, 0.016),
                ("260", 0.915, 0.016),
            ]),
            makePage(index: 1, lines: [
                ("THE MULTIVERSE", 0.055, 0.016),
                ("Why would anyone suppose that reality repeats itself?", 0.130, 0.020),
                ("Because infinite space makes every arrangement inevitable.", 0.158, 0.020),
                ("261", 0.915, 0.016),
            ]),
            makePage(index: 2, lines: [
                ("THE HIDDEN REALITY", 0.055, 0.016),
                ("Yet the quilted multiverse relies on a simple geometric assumption.", 0.130, 0.020),
                ("262", 0.915, 0.016),
            ]),
            makePage(index: 3, lines: [
                ("THE MULTIVERSE", 0.055, 0.016),
                ("Space must stretch without end in every direction.", 0.130, 0.020),
                ("263", 0.915, 0.016),
            ]),
        ]

        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let spoken = plans.flatMap(\.segments).map(\.text)

        XCTAssertFalse(spoken.contains { $0.contains("THE HIDDEN REALITY") })
        XCTAssertFalse(spoken.contains { $0.contains("THE MULTIVERSE") })
        for number in ["260", "261", "262", "263"] {
            XCTAssertFalse(spoken.contains { $0 == number || $0.contains(number) }, "Page number \(number) should be skipped")
        }
        XCTAssertTrue(spoken.contains { $0.contains("fictional doppelgängers") })
        XCTAssertTrue(spoken.contains { $0.contains("Glayvin") }, "Footnotes must not be stripped")
        XCTAssertTrue(spoken.contains { $0.contains("Why would anyone suppose") })
        assertLocatorsExact(pages: pages, plans: plans)
    }

    func testSkipsCombinedHeaderAndPageNumberVariants() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [
                ("260 THE HIDDEN REALITY", 0.05, 0.016),
                ("First page body sentence.", 0.13, 0.020),
            ]),
            makePage(index: 1, lines: [
                ("THE MULTIVERSE 261", 0.05, 0.016),
                ("Second page body sentence.", 0.13, 0.020),
            ]),
            makePage(index: 2, lines: [
                ("262 | THE HIDDEN REALITY", 0.05, 0.016),
                ("Third page body sentence.", 0.13, 0.020),
            ]),
            makePage(index: 3, lines: [
                ("THE MULTIVERSE · 263", 0.05, 0.016),
                ("Fourth page body sentence.", 0.13, 0.020),
            ]),
        ]

        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertEqual(spoken, [
            "First page body sentence.",
            "Second page body sentence.",
            "Third page body sentence.",
            "Fourth page body sentence.",
        ])
        assertLocatorsExact(pages: pages, plans: plans)
    }

    func testSkipsSplitLeftRightItemsOnSameHeaderRow() {
        // Two separate PDFKit lines sharing the same visual Y: left page number + right running title.
        func splitHeaderPage(index: Int, number: String, header: String, body: String) -> TTSTextPlanner.PageSource {
            let text = "\(number) \(header)\n\(body)"
            let numRange = TTSUTF16Range(location: 0, length: number.utf16.count)
            let headerStart = number.utf16.count + 1
            let headerRange = TTSUTF16Range(location: headerStart, length: header.utf16.count)
            let bodyStart = headerStart + header.utf16.count + 1
            let bodyRange = TTSUTF16Range(location: bodyStart, length: body.utf16.count)
            return TTSTextPlanner.PageSource(
                pageIndex: index,
                text: text,
                marginLines: [
                    .init(utf16Ranges: [numRange], normalizedMinY: 0.055, normalizedMaxY: 0.071, normalizedHeight: 0.016, text: number),
                    .init(utf16Ranges: [headerRange], normalizedMinY: 0.056, normalizedMaxY: 0.072, normalizedHeight: 0.016, text: header),
                    .init(utf16Ranges: [bodyRange], normalizedMinY: 0.130, normalizedMaxY: 0.150, normalizedHeight: 0.020, text: body),
                ]
            )
        }

        let pages = [
            splitHeaderPage(index: 0, number: "10", header: "THE MULTIVERSE", body: "Alpha body text."),
            splitHeaderPage(index: 1, number: "11", header: "THE MULTIVERSE", body: "Beta body text."),
            splitHeaderPage(index: 2, number: "12", header: "THE MULTIVERSE", body: "Gamma body text."),
        ]
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        XCTAssertEqual(plans.flatMap(\.segments).map(\.text), ["Alpha body text.", "Beta body text.", "Gamma body text."])
        assertLocatorsExact(pages: pages, plans: plans)
    }

    func testSkipsDiversePageNumberFormatsAndProtectsStandaloneI() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [("Preface begins.", 0.14, 0.020), ("i", 0.91, 0.016)]),
            makePage(index: 1, lines: [("Preface continues.", 0.14, 0.020), ("ii", 0.91, 0.016)]),
            makePage(index: 2, lines: [("Preface ends.", 0.14, 0.020), ("xiv", 0.91, 0.016)]),
            makePage(index: 3, lines: [("Decorated number.", 0.14, 0.020), ("— 42 —", 0.91, 0.016)]),
            makePage(index: 4, lines: [("Labeled page.", 0.14, 0.020), ("Page 5 of 12", 0.91, 0.016)]),
            makePage(index: 5, lines: [("Slash page.", 0.14, 0.020), ("6 / 12", 0.91, 0.016)]),
            makePage(index: 6, lines: [("CJK page.", 0.14, 0.020), ("第 7 页", 0.91, 0.016)]),
            makePage(index: 7, lines: [("Section page.", 0.14, 0.020), ("A-8", 0.91, 0.016)]),
        ]

        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        XCTAssertEqual(plans.flatMap(\.segments).map(\.text), [
            "Preface begins.", "Preface continues.", "Preface ends.",
            "Decorated number.", "Labeled page.", "Slash page.", "CJK page.", "Section page.",
        ])
        assertLocatorsExact(pages: pages, plans: plans)

        // An uncorroborated standalone "I" at the bottom of a single-page poem is NOT stripped.
        let poem = [makePage(index: 0, lines: [
            ("Two roads diverged in a yellow wood,", 0.14, 0.020),
            ("And sorry could not travel both was", 0.86, 0.020),
            ("I", 0.89, 0.020),
        ])]
        let poemPlans = TTSTextPlanner.planPDF(pages: poem, outline: [])
        XCTAssertTrue(poemPlans.flatMap(\.segments).map(\.text).joined(separator: " ").contains("I"))
    }

    func testOutOfOrderPDFStreamStillSkipsHeaderAndKeepsExactLocators() {
        // PDF stream emits body first, footer in the middle, and visual top header at the very end!
        func makeOutOfOrder(index: Int, number: String) -> TTSTextPlanner.PageSource {
            let part1 = "First paragraph on page \(index).\n"
            let footer = "\(number)\n"
            let part2 = "Second paragraph on page \(index).\n"
            let header = "THE MULTIVERSE"
            let text = part1 + footer + part2 + header
            let p1Range = TTSUTF16Range(location: 0, length: part1.utf16.count)
            let footerRange = TTSUTF16Range(location: p1Range.end, length: footer.utf16.count)
            let p2Range = TTSUTF16Range(location: footerRange.end, length: part2.utf16.count)
            let headerRange = TTSUTF16Range(location: p2Range.end, length: header.utf16.count)
            return TTSTextPlanner.PageSource(
                pageIndex: index,
                text: text,
                marginLines: [
                    .init(utf16Ranges: [headerRange], normalizedMinY: 0.055, normalizedMaxY: 0.071, normalizedHeight: 0.016, text: header),
                    .init(utf16Ranges: [p1Range], normalizedMinY: 0.130, normalizedMaxY: 0.150, normalizedHeight: 0.020, text: part1),
                    .init(utf16Ranges: [footerRange], normalizedMinY: 0.915, normalizedMaxY: 0.931, normalizedHeight: 0.016, text: number),
                ]
            )
        }

        let pages = [makeOutOfOrder(index: 0, number: "10"), makeOutOfOrder(index: 1, number: "11")]
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        XCTAssertEqual(plans.flatMap(\.segments).map(\.text), [
            "First paragraph on page 0.",
            "Second paragraph on page 0.",
            "First paragraph on page 1.",
            "Second paragraph on page 1.",
        ])
        assertLocatorsExact(pages: pages, plans: plans)
    }

    func testMatchesBookTitleAndOutlineOnShortTwoPageExcerptWithoutStrippingChapterStart() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [
                ("The Multiverse", 0.06, 0.018), // Chapter opening heading on startPageIndex 0 — must keep!
                ("Opening sentence of the chapter.", 0.13, 0.020),
                ("260", 0.92, 0.016),
            ]),
            makePage(index: 1, lines: [
                ("THE MULTIVERSE", 0.06, 0.016), // Running header on page 1 — matches outline from page 0!
                ("Continuing sentence on page two.", 0.13, 0.020),
                ("261", 0.92, 0.016),
            ]),
            makePage(index: 2, lines: [
                ("THE HIDDEN REALITY", 0.06, 0.016), // Running header matching book title before subtitle!
                ("Third page body sentence.", 0.13, 0.020),
                ("262", 0.92, 0.016),
            ]),
        ]

        let plans = TTSTextPlanner.planPDF(
            pages: pages,
            outline: [.init(title: "Chapter 10: The Multiverse", startPageIndex: 0)],
            bookTitles: ["The Hidden Reality: Parallel Universes and the Deep Laws of the Cosmos"]
        )
        XCTAssertEqual(plans.flatMap(\.segments).map(\.text), [
            "The Multiverse Opening sentence of the chapter.",
            "Continuing sentence on page two.",
            "Third page body sentence.",
        ])
        assertLocatorsExact(pages: pages, plans: plans)
    }

    func testEstablishedChromeSlotSkipsSinglePageChapterHeaderWithoutOutline() {
        // 8-page book: even pages repeat book title at y=0.055; odd page 7 has a 1-page-only
        // running header "EPILOGUE" at the exact same y=0.055 slot.
        var pages: [TTSTextPlanner.PageSource] = []
        for i in 0..<8 {
            let header: String
            if i % 2 == 0 {
                header = "THE HIDDEN REALITY"
            } else if i < 7 {
                header = "THE MULTIVERSE"
            } else {
                header = "EPILOGUE"
            }
            pages.append(makePage(index: i, lines: [
                (header, 0.055, 0.016),
                ("Body paragraph for page \(i).", 0.130, 0.020),
                ("\(260 + i)", 0.915, 0.016),
            ]))
        }

        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [], bookTitles: [])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertEqual(spoken.count, 8)
        XCTAssertFalse(spoken.contains { $0.contains("EPILOGUE") })
        XCTAssertFalse(spoken.contains { $0.contains("THE HIDDEN REALITY") })
        XCTAssertFalse(spoken.contains { $0.contains("THE MULTIVERSE") })
        assertLocatorsExact(pages: pages, plans: plans)
    }

    // MARK: - False-positive guards

    func testDoesNotStripSparseCorpusPagesLikeText10p() {
        // Mirrors testdata/corpus/small/text-10p.pdf: 9 single-line pages + 1 two-line page.
        var pages: [TTSTextPlanner.PageSource] = []
        for i in 0..<10 {
            if i == 2 {
                pages.append(makePage(index: i, lines: [
                    ("Field journal page 3.", 0.085, 0.020),
                    ("The quick brown fox jumps over the lazy dog.", 0.115, 0.020),
                ]))
            } else {
                pages.append(makePage(index: i, lines: [
                    ("Field journal page \(i + 1).", 0.085, 0.020),
                ]))
            }
        }
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [], bookTitles: ["text-10p"])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertEqual(spoken.count, 11)
        XCTAssertEqual(spoken[0], "Field journal page 1.")
        XCTAssertEqual(spoken[2], "Field journal page 3.")
        XCTAssertEqual(spoken[3], "The quick brown fox jumps over the lazy dog.")
    }

    func testDoesNotStripDistinctChapterAndSectionHeadingsLikeOutlinePDF() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [("Chapter 1 overview.", 0.08, 0.020), ("First section text.", 0.12, 0.020)]),
            makePage(index: 1, lines: [("Section 1.1 details.", 0.08, 0.020), ("Second section text.", 0.12, 0.020)]),
            makePage(index: 2, lines: [("Section 1.2 details.", 0.08, 0.020), ("Third section text.", 0.12, 0.020)]),
            makePage(index: 3, lines: [("Chapter 2 overview.", 0.08, 0.020), ("Fourth section text.", 0.12, 0.020)]),
            makePage(index: 4, lines: [("Chapter 1", 0.08, 0.020), ("Fifth section text.", 0.12, 0.020)]),
            makePage(index: 5, lines: [("Chapter 2", 0.08, 0.020), ("Sixth section text.", 0.12, 0.020)]),
        ]
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertTrue(spoken.contains("Chapter 1 overview."))
        XCTAssertTrue(spoken.contains("Chapter 2 overview."))
        XCTAssertTrue(spoken.contains("Section 1.1 details."))
        XCTAssertTrue(spoken.contains("Section 1.2 details."))
        XCTAssertTrue(spoken.contains { $0.contains("Chapter 1") && $0.contains("Fifth") })
        XCTAssertTrue(spoken.contains { $0.contains("Chapter 2") && $0.contains("Sixth") })
    }

    func testDoesNotStripOversizedChapterTitleOrDenseBodyProse() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [
                ("THE MULTIVERSE", 0.06, 0.042), // Large display title (2.1x body height)
                ("First dense line near top.", 0.12, 0.020),
                ("Bottom dense body line.", 0.93, 0.020),
            ]),
            makePage(index: 1, lines: [
                ("THE MULTIVERSE", 0.06, 0.042),
                ("Second dense line near top.", 0.12, 0.020),
                ("Another bottom body line.", 0.93, 0.020),
            ]),
        ]
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertTrue(spoken.contains { $0.contains("THE MULTIVERSE") }, "Oversized display titles must not be stripped")
        XCTAssertTrue(spoken.contains("Bottom dense body line."))
        XCTAssertTrue(spoken.contains("Another bottom body line."))
    }

    func testTwoPageMatchRequiresProximity() {
        // Same short word "Summary" on page 2 and page 50 (gap = 48 pages) must not be treated as running chrome.
        var pages: [TTSTextPlanner.PageSource] = []
        for i in 0..<55 {
            if i == 2 || i == 50 {
                pages.append(makePage(index: i, lines: [
                    ("Summary", 0.08, 0.020),
                    ("Key takeaways for part \(i).", 0.12, 0.020),
                ]))
            } else {
                pages.append(makePage(index: i, lines: [
                    ("Unique opening line on page \(i).", 0.08, 0.020),
                    ("Continuation text on page \(i).", 0.12, 0.020),
                ]))
            }
        }
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let spoken = plans.flatMap(\.segments).map(\.text)
        XCTAssertEqual(spoken.filter { $0.contains("Summary") }.count, 2)
    }

    func testStartResolverTargetMapsClickedBodyWordAccuratelyAfterSkippedHeader() {
        let pages: [TTSTextPlanner.PageSource] = [
            makePage(index: 0, lines: [
                ("THE MULTIVERSE", 0.055, 0.016),
                ("Hello 📘 world from body text.", 0.130, 0.020),
                ("260", 0.915, 0.016),
            ]),
            makePage(index: 1, lines: [
                ("THE MULTIVERSE", 0.055, 0.016),
                ("Next page continues cleanly.", 0.130, 0.020),
                ("261", 0.915, 0.016),
            ]),
        ]
        let plans = TTSTextPlanner.planPDF(pages: pages, outline: [])
        let pageText = pages[0].text as NSString
        let worldOffset = pageText.range(of: "world").location
        let target = TTSStartResolver.target(pageOrSection: 0, utf16Offset: worldOffset, in: plans)
        XCTAssertEqual(target?.chapterIndex, 0)
        XCTAssertEqual(target?.segmentIndex, 0)
        let segment = plans[0].segments[0]
        XCTAssertEqual((segment.text as NSString).substring(from: target!.charOffset), "world from body text.")

        // Clicking on the skipped header at offset 0 cleanly starts at the first body segment.
        let headerClick = TTSStartResolver.target(pageOrSection: 0, utf16Offset: 2, in: plans)
        XCTAssertEqual(headerClick, TTSSeekTarget(chapterIndex: 0, segmentIndex: 0, charOffset: 0))
    }
}
