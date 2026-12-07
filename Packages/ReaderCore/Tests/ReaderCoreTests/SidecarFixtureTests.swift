import Foundation
import ReaderCore
import XCTest

final class SidecarFixtureTests: XCTestCase {
    private static let requiredCases: [String] = [
        "all-entry-types",
        "comment-escape",
        "crlf",
        "empty-file",
        "extras-roundtrip",
        "highlight-colors",
        "malformed-json",
        "orphan-block",
        "unicode-emoji-combining",
    ]

    private static let supportedFiles: [(filename: String, key: String)] = [
        ("notes.md", "notes"),
        ("highlights.md", "highlights"),
        ("words.md", "words"),
        ("marks.md", "marks"),
    ]

    private static func fixturesRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("docs/sync-design/spec/fixtures/sidecar")
    }

    func testAllSharedSidecarFixtures() throws {
        let root = Self.fixturesRoot()
        let discovered = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .map(\.lastPathComponent)
        .sorted()

        for required in Self.requiredCases {
            XCTAssertTrue(discovered.contains(required), "Missing required sidecar fixture case: \(required)")
        }

        for caseName in discovered {
            try verifyFixtureCase(named: caseName, at: root.appendingPathComponent(caseName))
        }
    }

    private func verifyFixtureCase(named caseName: String, at caseDir: URL) throws {
        let inputDir = caseDir.appendingPathComponent("input")
        let canonicalDir = caseDir.appendingPathComponent("canonical")
        let expectedURL = caseDir.appendingPathComponent("expected.json")

        let expectedData = try Data(contentsOf: expectedURL)
        guard let expectedRoot = JSONValue.parse(data: expectedData)?.object else {
            XCTFail("\(caseName): failed to parse expected.json")
            return
        }

        let inputFiles = Set(try FileManager.default.contentsOfDirectory(atPath: inputDir.path))
        let canonicalFiles = Set(try FileManager.default.contentsOfDirectory(atPath: canonicalDir.path))
        XCTAssertEqual(inputFiles, canonicalFiles, "\(caseName): input/ and canonical/ file sets must match")
        XCTAssertFalse(inputFiles.isEmpty, "\(caseName): fixture must contain at least one file")

        for (filename, key) in Self.supportedFiles {
            let hasFile = inputFiles.contains(filename)
            let hasSection = expectedRoot[key] != nil
            XCTAssertEqual(hasFile, hasSection, "\(caseName): mismatch between \(filename) and expected.json.\(key)")
            guard hasFile, let section = expectedRoot[key]?.object else { continue }

            let inputData = try Data(contentsOf: inputDir.appendingPathComponent(filename))
            let canonicalData = try Data(contentsOf: canonicalDir.appendingPathComponent(filename))
            guard let inputText = String(data: inputData, encoding: .utf8),
                  let canonicalText = String(data: canonicalData, encoding: .utf8) else {
                XCTFail("\(caseName)/\(filename): invalid UTF-8")
                continue
            }

            switch key {
            case "notes":
                try verifyNotes(caseName: caseName, inputText: inputText, canonicalText: canonicalText, canonicalData: canonicalData, expected: section)
            case "highlights":
                try verifyHighlights(caseName: caseName, inputText: inputText, canonicalText: canonicalText, canonicalData: canonicalData, expected: section)
            case "words":
                try verifyWords(caseName: caseName, inputText: inputText, canonicalText: canonicalText, canonicalData: canonicalData, expected: section)
            case "marks":
                try verifyMarks(caseName: caseName, inputText: inputText, canonicalText: canonicalText, canonicalData: canonicalData, expected: section)
            default:
                XCTFail("\(caseName): unexpected fixture key \(key)")
            }
        }
    }

    private func verifyNotes(caseName: String, inputText: String, canonicalText: String, canonicalData: Data, expected: JSONObject) throws {
        let expectedDoc = try decodeNotesDocument(expected, label: "\(caseName)/notes")

        // Rule 1: parse(input) == expected.json (including warnings)
        let parsedInput = NotesDocument.parse(inputText)
        assertNotesEqual(parsedInput, expectedDoc, label: "\(caseName)/notes parse(input)")
        XCTAssertEqual(parsedInput.warnings, expectedDoc.warnings, "\(caseName)/notes warnings")

        // Rule 2: write(expected.json) is byte-identical to canonical/
        let rendered = expectedDoc.render()
        XCTAssertEqual(Data(rendered.utf8), canonicalData, "\(caseName)/notes write(expected) != canonical")

        // Rule 3: parse(canonical) == expected.json (no warnings) and re-write gives identical bytes
        let parsedCanonical = NotesDocument.parse(canonicalText)
        assertNotesEqual(parsedCanonical, expectedDoc, label: "\(caseName)/notes parse(canonical)")
        XCTAssertEqual(parsedCanonical.warnings, [], "\(caseName)/notes canonical must parse with zero warnings")
        XCTAssertEqual(Data(parsedCanonical.render().utf8), canonicalData, "\(caseName)/notes re-write(parse(canonical)) != canonical")

        // Sorting stability: reversed entries still render byte-identically to canonical/
        var reversed = expectedDoc
        reversed.notes.reverse()
        XCTAssertEqual(Data(reversed.render().utf8), canonicalData, "\(caseName)/notes reversed render != canonical")
    }

    private func verifyHighlights(caseName: String, inputText: String, canonicalText: String, canonicalData: Data, expected: JSONObject) throws {
        let expectedDoc = try decodeHighlightsDocument(expected, label: "\(caseName)/highlights")

        let parsedInput = HighlightsDocument.parse(inputText)
        assertHighlightsEqual(parsedInput, expectedDoc, label: "\(caseName)/highlights parse(input)")
        XCTAssertEqual(parsedInput.warnings, expectedDoc.warnings, "\(caseName)/highlights warnings")

        let rendered = expectedDoc.render()
        XCTAssertEqual(Data(rendered.utf8), canonicalData, "\(caseName)/highlights write(expected) != canonical")

        let parsedCanonical = HighlightsDocument.parse(canonicalText)
        assertHighlightsEqual(parsedCanonical, expectedDoc, label: "\(caseName)/highlights parse(canonical)")
        XCTAssertEqual(parsedCanonical.warnings, [], "\(caseName)/highlights canonical must parse with zero warnings")
        XCTAssertEqual(Data(parsedCanonical.render().utf8), canonicalData, "\(caseName)/highlights re-write(parse(canonical)) != canonical")

        var reversed = expectedDoc
        reversed.highlights.reverse()
        XCTAssertEqual(Data(reversed.render().utf8), canonicalData, "\(caseName)/highlights reversed render != canonical")
    }

    private func verifyWords(caseName: String, inputText: String, canonicalText: String, canonicalData: Data, expected: JSONObject) throws {
        let expectedDoc = try decodeWordsDocument(expected, label: "\(caseName)/words")

        let parsedInput = WordsDocument.parse(inputText)
        assertWordsEqual(parsedInput, expectedDoc, label: "\(caseName)/words parse(input)")
        XCTAssertEqual(parsedInput.warnings, expectedDoc.warnings, "\(caseName)/words warnings")

        let rendered = expectedDoc.render()
        XCTAssertEqual(Data(rendered.utf8), canonicalData, "\(caseName)/words write(expected) != canonical")

        let parsedCanonical = WordsDocument.parse(canonicalText)
        assertWordsEqual(parsedCanonical, expectedDoc, label: "\(caseName)/words parse(canonical)")
        XCTAssertEqual(parsedCanonical.warnings, [], "\(caseName)/words canonical must parse with zero warnings")
        XCTAssertEqual(Data(parsedCanonical.render().utf8), canonicalData, "\(caseName)/words re-write(parse(canonical)) != canonical")

        var reversed = expectedDoc
        reversed.words.reverse()
        XCTAssertEqual(Data(reversed.render().utf8), canonicalData, "\(caseName)/words reversed render != canonical")
    }

    private func verifyMarks(caseName: String, inputText: String, canonicalText: String, canonicalData: Data, expected: JSONObject) throws {
        let expectedDoc = try decodeMarksDocument(expected, label: "\(caseName)/marks")

        let parsedInput = MarksDocument.parse(inputText)
        assertMarksEqual(parsedInput, expectedDoc, label: "\(caseName)/marks parse(input)")
        XCTAssertEqual(parsedInput.warnings, expectedDoc.warnings, "\(caseName)/marks warnings")

        let rendered = expectedDoc.render()
        XCTAssertEqual(Data(rendered.utf8), canonicalData, "\(caseName)/marks write(expected) != canonical")

        let parsedCanonical = MarksDocument.parse(canonicalText)
        assertMarksEqual(parsedCanonical, expectedDoc, label: "\(caseName)/marks parse(canonical)")
        XCTAssertEqual(parsedCanonical.warnings, [], "\(caseName)/marks canonical must parse with zero warnings")
        XCTAssertEqual(Data(parsedCanonical.render().utf8), canonicalData, "\(caseName)/marks re-write(parse(canonical)) != canonical")

        var reversed = expectedDoc
        reversed.marks.reverse()
        XCTAssertEqual(Data(reversed.render().utf8), canonicalData, "\(caseName)/marks reversed render != canonical")
    }

    // MARK: - Exact UTF-8 assertions (Swift String.== folds NFC/NFD)

    private func assertExactUTF8(_ actual: String?, _ expected: String?, _ message: String) {
        XCTAssertEqual(actual.map { Array($0.utf8) }, expected.map { Array($0.utf8) }, message)
    }

    private func assertNotesEqual(_ actual: NotesDocument, _ expected: NotesDocument, label: String) {
        XCTAssertEqual(actual.frontMatter, expected.frontMatter, "\(label) frontMatter")
        XCTAssertEqual(actual.notes, expected.notes, "\(label) notes")
        for (idx, pair) in zip(actual.notes, expected.notes).enumerated() {
            assertExactUTF8(pair.0.quote, pair.1.quote, "\(label) note[\(idx)].quote UTF-8")
            assertExactUTF8(pair.0.prefix, pair.1.prefix, "\(label) note[\(idx)].prefix UTF-8")
            assertExactUTF8(pair.0.suffix, pair.1.suffix, "\(label) note[\(idx)].suffix UTF-8")
            assertExactUTF8(pair.0.body, pair.1.body, "\(label) note[\(idx)].body UTF-8")
            assertExactUTF8(pair.0.section, pair.1.section, "\(label) note[\(idx)].section UTF-8")
        }
    }

    private func assertHighlightsEqual(_ actual: HighlightsDocument, _ expected: HighlightsDocument, label: String) {
        XCTAssertEqual(actual.frontMatter, expected.frontMatter, "\(label) frontMatter")
        XCTAssertEqual(actual.highlights, expected.highlights, "\(label) highlights")
        for (idx, pair) in zip(actual.highlights, expected.highlights).enumerated() {
            assertExactUTF8(pair.0.quote, pair.1.quote, "\(label) highlight[\(idx)].quote UTF-8")
            assertExactUTF8(pair.0.prefix, pair.1.prefix, "\(label) highlight[\(idx)].prefix UTF-8")
            assertExactUTF8(pair.0.suffix, pair.1.suffix, "\(label) highlight[\(idx)].suffix UTF-8")
            assertExactUTF8(pair.0.section, pair.1.section, "\(label) highlight[\(idx)].section UTF-8")
        }
    }

    private func assertWordsEqual(_ actual: WordsDocument, _ expected: WordsDocument, label: String) {
        XCTAssertEqual(actual.frontMatter, expected.frontMatter, "\(label) frontMatter")
        XCTAssertEqual(actual.words, expected.words, "\(label) words")
        for (idx, pair) in zip(actual.words, expected.words).enumerated() {
            assertExactUTF8(pair.0.id, pair.1.id, "\(label) word[\(idx)].id UTF-8")
            assertExactUTF8(pair.0.word, pair.1.word, "\(label) word[\(idx)].word UTF-8")
            assertExactUTF8(pair.0.definition, pair.1.definition, "\(label) word[\(idx)].definition UTF-8")
            for (lIdx, lPair) in zip(pair.0.lookups, pair.1.lookups).enumerated() {
                assertExactUTF8(lPair.0.quote, lPair.1.quote, "\(label) word[\(idx)].lookup[\(lIdx)].quote UTF-8")
                assertExactUTF8(lPair.0.sentence, lPair.1.sentence, "\(label) word[\(idx)].lookup[\(lIdx)].sentence UTF-8")
            }
        }
    }

    private func assertMarksEqual(_ actual: MarksDocument, _ expected: MarksDocument, label: String) {
        XCTAssertEqual(actual.frontMatter, expected.frontMatter, "\(label) frontMatter")
        XCTAssertEqual(actual.marks, expected.marks, "\(label) marks")
        for (idx, pair) in zip(actual.marks, expected.marks).enumerated() {
            assertExactUTF8(pair.0.symbol, pair.1.symbol, "\(label) mark[\(idx)].symbol UTF-8")
            assertExactUTF8(pair.0.position.quote, pair.1.position.quote, "\(label) mark[\(idx)].quote UTF-8")
            assertExactUTF8(pair.0.position.section, pair.1.position.section, "\(label) mark[\(idx)].section UTF-8")
        }
    }

    // MARK: - Decode expected.json wire shapes

    private func decodeFrontMatter(_ object: JSONObject?, label: String) throws -> FrontMatter {
        guard let fm = object else {
            throw ReaderFailure("\(label): missing frontMatter")
        }
        return FrontMatter(
            kind: fm.string("kind") ?? "",
            version: fm.int("version") ?? 1,
            document: fm.string("document") ?? "",
            fingerprint: fm.string("fingerprint") ?? "",
            pdfID: fm.string("pdfId"),
            epubID: fm.string("epubId")
        )
    }

    private func decodeWarnings(_ object: JSONObject) -> [String] {
        (object.array("warnings") ?? []).compactMap(\.string)
    }

    private func decodeNotesDocument(_ object: JSONObject, label: String) throws -> NotesDocument {
        let fm = try decodeFrontMatter(object.object("frontMatter"), label: label)
        let rawEntries = object.array("entries") ?? []
        let notes: [NoteEntry] = try rawEntries.map { item in
            guard let row = item.object else { throw ReaderFailure("\(label): note entry not object") }
            return NoteEntry(
                id: row.string("id") ?? "",
                page: row.int("page"),
                cfi: row.string("cfi"),
                quote: row.string("quote") ?? "",
                prefix: row.string("prefix") ?? "",
                suffix: row.string("suffix") ?? "",
                section: row.string("section"),
                created: row.string("created"),
                updated: row.string("updated"),
                ai: row.bool("ai") ?? false,
                provider: row.string("provider"),
                scope: row.string("scope") ?? "passage",
                body: row.string("body") ?? "",
                extras: row.object("extras") ?? [:]
            )
        }
        return NotesDocument(frontMatter: fm, notes: notes, warnings: decodeWarnings(object))
    }

    private func decodeHighlightsDocument(_ object: JSONObject, label: String) throws -> HighlightsDocument {
        let fm = try decodeFrontMatter(object.object("frontMatter"), label: label)
        let rawEntries = object.array("entries") ?? []
        let highlights: [HighlightEntry] = try rawEntries.map { item in
            guard let row = item.object else { throw ReaderFailure("\(label): highlight entry not object") }
            let rects: [[Double]] = (row.array("rects") ?? []).map { rectVal in
                (rectVal.array ?? []).compactMap(\.double)
            }
            return HighlightEntry(
                id: row.string("id") ?? "",
                color: row.int("color") ?? 1,
                page: row.int("page"),
                cfi: row.string("cfi"),
                quote: row.string("quote") ?? "",
                prefix: row.string("prefix") ?? "",
                suffix: row.string("suffix") ?? "",
                section: row.string("section"),
                rects: rects,
                noteID: row.string("noteId"),
                extras: row.object("extras") ?? [:]
            )
        }
        return HighlightsDocument(frontMatter: fm, highlights: highlights, warnings: decodeWarnings(object))
    }

    private func decodeWordsDocument(_ object: JSONObject, label: String) throws -> WordsDocument {
        let fm = try decodeFrontMatter(object.object("frontMatter"), label: label)
        let rawEntries = object.array("entries") ?? []
        let words: [WordEntry] = try rawEntries.map { item in
            guard let row = item.object else { throw ReaderFailure("\(label): word entry not object") }
            let lookups: [LookupEntry] = try (row.array("lookups") ?? []).map { lookupItem in
                guard let lookup = lookupItem.object else { throw ReaderFailure("\(label): lookup entry not object") }
                return LookupEntry(
                    id: lookup.string("id") ?? "",
                    page: lookup.int("page"),
                    cfi: lookup.string("cfi"),
                    section: lookup.string("section"),
                    quote: lookup.string("quote") ?? "",
                    prefix: lookup.string("prefix") ?? "",
                    suffix: lookup.string("suffix") ?? "",
                    sentence: lookup.string("sentence") ?? "",
                    date: lookup.string("date") ?? "",
                    extras: lookup.object("extras") ?? [:]
                )
            }
            return WordEntry(
                id: row.string("id") ?? "",
                word: row.string("word") ?? "",
                definition: row.string("definition") ?? "",
                explanation: row.string("explanation"),
                explanationProvider: row.string("explanationProvider"),
                pronunciation: row.string("pronunciation"),
                partOfSpeech: row.string("partOfSpeech"),
                learned: row.bool("learned") ?? false,
                lookups: lookups,
                extras: row.object("extras") ?? [:]
            )
        }
        return WordsDocument(frontMatter: fm, words: words, warnings: decodeWarnings(object))
    }

    private func decodeMarksDocument(_ object: JSONObject, label: String) throws -> MarksDocument {
        let fm = try decodeFrontMatter(object.object("frontMatter"), label: label)
        let rawEntries = object.array("entries") ?? []
        let marks: [MarkEntry] = try rawEntries.map { item in
            guard let row = item.object else { throw ReaderFailure("\(label): mark entry not object") }
            let pos = row.object("position") ?? [:]
            let position = ReadingPosition(
                page: pos.int("page"),
                scrollY: pos.double("scrollY"),
                zoom: pos.double("zoom"),
                pdfX: pos.double("pdfX"),
                pdfY: pos.double("pdfY"),
                cfi: pos.string("cfi"),
                section: pos.string("section"),
                quote: pos.string("quote"),
                prefix: pos.string("prefix"),
                suffix: pos.string("suffix")
            )
            let symbol = row.string("symbol") ?? ""
            let scope: MarkScope = row.string("scope") == "global" ? .global : .local
            return MarkEntry(
                id: row.string("id") ?? "",
                symbol: symbol,
                scope: scope,
                position: position,
                bookFingerprint: row.string("bookFingerprint"),
                bookPath: row.string("bookPath"),
                documentTitle: row.string("documentTitle"),
                setAt: row.string("setAt") ?? "",
                extras: row.object("extras") ?? [:]
            )
        }
        return MarksDocument(frontMatter: fm, marks: marks, warnings: decodeWarnings(object))
    }

    func testLarge2000HighlightsRoundTripAndSortingStability() {
        let fm = FrontMatter(
            kind: "highlights",
            version: 1,
            document: "LargeBook.pdf",
            fingerprint: "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            pdfID: "deadbeef"
        )
        let entries: [HighlightEntry] = (0..<2000).map { i in
            let page = (i / 10) + 1
            let chapter = (i / 100) + 1
            return HighlightEntry(
                id: String(format: "h_%04d", i),
                color: (i % 6) + 1,
                page: page,
                quote: String(format: "Passage %04d on page %d", i, page),
                prefix: "pre ",
                suffix: " suf",
                section: "Ch. \(chapter)",
                rects: i % 5 == 0 ? [[72, 100.25 + Double(i % 20) * 0.5, 480.5, 116.75 + Double(i % 20) * 0.5]] : [],
                extras: i % 50 == 0 ? ["batch": .number(Double(i / 50))] : [:]
            )
        }
        let doc = HighlightsDocument(frontMatter: fm, highlights: entries)
        let canonical = doc.render()
        let parsed = HighlightsDocument.parse(canonical)
        XCTAssertEqual(parsed.warnings, [])
        XCTAssertEqual(parsed.highlights, entries)
        XCTAssertEqual(parsed.render(), canonical)
        var reversed = doc
        reversed.highlights.reverse()
        XCTAssertEqual(reversed.render(), canonical)
    }
}
