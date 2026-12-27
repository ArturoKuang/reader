import XCTest
@testable import ReaderCore

/// The shelf, the notes by subject, and the one search over all of it.
final class HomeTests: XCTestCase {
    private func note(_ id: String, _ book: String, _ body: String, quote: String = "", word: String? = nil, question: String? = nil,
                      connections: [NoteConnection] = [], page: Int = 1, updated: String = "") -> EarlierNote {
        EarlierNote(id: id, bookTitle: book, bookPath: "/b/\(book).pdf", fingerprint: book, quote: quote, body: body, word: word,
                    question: question, connections: connections, position: ReadingPosition(page: page), updated: updated)
    }

    private func entry(_ name: String, updated: String = "", read: String? = nil) -> LibraryEntry {
        var entry = LibraryEntry(fingerprint: name, pdfID: nil, epubID: nil, title: name, bookPath: "/b/\(name).pdf",
                                 sidecarPath: "/b/\(name).reader", placement: .sibling, updated: updated)
        entry.read = read
        return entry
    }

    // MARK: Shelf

    func testTheShelfStartsWithTheBookReadLast() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/b")
        for name in ["old", "new", "opened"] { try fs.write("/b/\(name).pdf", Data()) }
        var index = LibraryIndex(documents: [
            entry("old", updated: "2026-01-01"), entry("new", updated: "2026-01-02", read: "2026-03-01"),
            entry("opened", updated: "2026-02-01"), entry("gone", updated: "2026-09-01"),
        ])
        XCTAssertEqual(index.shelf(fs: fs).map(\.title), ["new", "opened", "old"], "A book whose file is missing is not shown")

        index.hide(fingerprint: "new")
        XCTAssertEqual(index.shelf(fs: fs).map(\.title), ["opened", "old"])
        XCTAssertEqual(index.documents.count, 4, "Its notes are still known")
    }

    func testOpeningABookAgainKeepsItsLastLineAndReturnsItToTheShelf() throws {
        let fs = MemoryFileSystem()
        let book = Data("%PDF-1.4 one".utf8)
        try fs.createDirectory("/b")
        try fs.write("/b/one.pdf", book)
        var index = LibraryIndex()
        _ = try SidecarStore.open(bookPath: "/b/one.pdf", bookData: book, title: "one", index: &index, applicationSupport: "/support", fs: fs, now: "2026-01-01")
        let fingerprint = try XCTUnwrap(index.documents.first?.fingerprint)
        index.remember(fingerprint: fingerprint, line: "Two canine animals.", section: "Chapter 3", read: "2026-01-02")
        index.hide(fingerprint: fingerprint)

        _ = try SidecarStore.open(bookPath: "/b/one.pdf", bookData: book, title: "one", index: &index, applicationSupport: "/support", fs: fs, now: "2026-01-03")
        let shelf = index.shelf(fs: fs)
        XCTAssertEqual(shelf.map(\.line), ["Two canine animals."])
        XCTAssertEqual(shelf.first?.section, "Chapter 3")
        XCTAssertEqual(shelf.first?.lastRead, "2026-01-03")
    }

    func testTheShelfFollowsTheDeviceReadLast() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/b")
        for name in ["one", "two"] { try fs.write("/b/\(name).pdf", Data()) }
        var one = entry("one", updated: "2026-01-01", read: "2026-01-03")
        (one.line, one.section) = ("Call me Ishmael.", "Chapter 1")
        let index = LibraryIndex(documents: [one, entry("two", updated: "2026-01-04")])
        func shelf(_ read: String) -> [LibraryEntry] {
            index.shelf(fs: fs, elsewhere: ["one": PlaceElsewhere(device: "your phone", read: read, line: "Two canine animals.", section: "Chapter 3", position: ReadingPosition(page: 40))])
        }
        XCTAssertEqual(shelf("2026-01-02").map(\.title), ["two", "one"])
        XCTAssertEqual(shelf("2026-01-02").last?.line, "Call me Ishmael.")
        XCTAssertEqual(shelf("2026-01-02").last?.lastPlace, "Chapter 1")

        let newer = shelf("2026-01-05")
        XCTAssertEqual(newer.map(\.title), ["one", "two"])
        XCTAssertEqual(newer.first?.line, "Two canine animals.")
        XCTAssertEqual(newer.first?.lastPlace, "Chapter 3 · last read on your phone")
        var bare = try XCTUnwrap(newer.first)
        bare.section = nil
        XCTAssertEqual(bare.lastPlace, "Last read on your phone")
        XCTAssertNil(newer.last?.lastPlace)
        XCTAssertNil(index.documents.first?.readOn, "Only the shelf says so")
    }

    func testFindsALineAnotherDeviceRemembers() throws {
        let page = "Two canine ani-\nmals, in a time of\ndearth, may \u{FB01}nd food.  The rest go on."
        let found = try XCTUnwrap(ReadingLine.find("Two canine animals, in a time of dearth, may find food.", in: page))
        XCTAssertEqual((page as NSString).substring(with: found), "Two canine ani-\nmals, in a time of\ndearth, may \u{FB01}nd food.")
        XCTAssertEqual(ReadingLine.find("The rest go on.", in: page).map { ($0 as NSRange).upperBound }, (page as NSString).length)
        XCTAssertNil(ReadingLine.find("Another book.", in: page))
        XCTAssertEqual(ReadingLine.find("Nothing is easier than to say so.", in: "othing is easier than to say so. N"), NSRange(location: 7, length: 25))
        XCTAssertNil(ReadingLine.find(" - ", in: page))
        XCTAssertNil(ReadingLine.find("Longer than the text", in: "Longer"))
    }

    func testTellsALineFromTheSameLineElsewhere() {
        let said = "\u{201C}I do not know,\u{201D} he said."
        let chapter = "He waited. \(said) The rain went on for the whole afternoon. \(said) Then he left."
        let text = BookText(title: "b", pages: [BookPage(marker: "", text: chapter)])
        XCTAssertEqual(text.lead(of: said, page: 1, scroll: 0), "He waited. ")
        XCTAssertEqual(text.lead(of: said, page: 1, scroll: 0.7), "e rain went on for the whole afternoon. ")
        XCTAssertNil(text.lead(of: "Then he left.", page: 1, scroll: 1), "The line is enough")
        XCTAssertNil(text.lead(of: said, page: 2, scroll: 0))
    }

    func testHowFarThroughTheText() {
        let text = BookText(title: "b", pages: ["12345", "123", "12"].map { BookPage(marker: "", section: nil, text: $0) })
        XCTAssertEqual(text.fraction(page: 1, scroll: 0), 0)
        XCTAssertEqual(text.fraction(page: 2, scroll: 1), 0.8)
        XCTAssertEqual(text.fraction(page: 3, scroll: 2), 1)
        XCTAssertNil(text.fraction(page: 4, scroll: 0))
        XCTAssertNil(BookText(title: "b", pages: []).fraction(page: 1, scroll: 0))
    }

    func testAnOlderIndexStillLoads() throws {
        let json = #"{"documents":[{"bookPath":"/b/a.pdf","fingerprint":"a","placement":"sibling","sidecarPath":"/b/a.reader","title":"a","updated":"2026"}]}"#
        let index = try JSONDecoder().decode(LibraryIndex.self, from: Data(json.utf8))
        XCTAssertNil(index.documents.first?.line)
        XCTAssertEqual(index.documents.first?.lastRead, "2026")
    }

    func testTheLastLineIsTheFirstWholeSentenceInView() {
        let text = "The struggle\nI use this term in a large sense. Two canine animals may struggle. But a plant is said to struggle too."
        XCTAssertEqual(ReadingLine.at(0, in: text), "I use this term in a large sense.", "A heading is not a sentence")
        let second = (text as NSString).range(of: "canine").location
        XCTAssertEqual(ReadingLine.at(second, in: text), "Two canine animals may struggle.")
        let tail = (text as NSString).range(of: "struggle. But").location
        XCTAssertEqual(ReadingLine.at(tail, in: text), "But a plant is said to struggle too.")
        XCTAssertEqual(ReadingLine.at(0, in: "Contents of the book"), "Contents of the book")
        XCTAssertNil(ReadingLine.at(0, in: ""))
    }

    func testTheLastLineOnAPrintedPageIsReadAcrossItsLines() {
        let page = "ORIGIN OF SPECIES\nnot only the life of the individual, but success in leav-\ning progeny. Two canine animals, in a time of dearth, may\nbe truly said to struggle with each other."
        let offset = (page as NSString).range(of: "ing progeny").location
        XCTAssertEqual(ReadingLine.at(offset, onPrintedPage: page), "Two canine animals, in a time of dearth, may be truly said to struggle with each other.")
        XCTAssertEqual(ReadingLine.at(0, onPrintedPage: page), "not only the life of the individual, but success in leaving progeny.")
    }

    // MARK: Ideas

    func testNotesFromDifferentBooksMeetUnderTheWordTheyShare() {
        let ideas = NoteIdeas.group([
            note("1", "Origin", "Struggle here includes needing water.", quote: "Two canine animals may be truly said to struggle with each other."),
            note("2", "Population", "People struggle too once food runs short.", quote: "The race of plants and animals shrinks under this law."),
            note("3", "Origin", "Weather sets the ceiling.", quote: "Climate plays an important part."),
            note("4", "Growth", "Check the start date of a chart.", quote: "Ask when the line begins."),
        ])
        XCTAssertEqual(ideas.first?.name, "Struggle")
        XCTAssertEqual(ideas.first?.books, 2)
        XCTAssertEqual(ideas.first.map { Set($0.notes.map(\.id)) }, ["1", "2"])
        XCTAssertEqual(ideas.last?.name, NoteIdeas.rest)
        XCTAssertEqual(ideas.flatMap(\.notes).count, 4, "Every note is shown exactly once")
    }

    func testARepeatedPhraseNamesTheIdea() {
        let ideas = NoteIdeas.group([
            note("1", "Origin", "Natural selection keeps what works."),
            note("2", "Origin", "So natural selection needs time."),
        ])
        XCTAssertEqual(ideas.map(\.name), ["Natural selection"])
    }

    func testAConnectedNoteJoinsItsPartner() {
        let struggle = note("1", "Origin", "Struggle includes needing water.")
        let ideas = NoteIdeas.group([
            struggle, note("2", "Population", "People struggle once food runs short."),
            note("3", "Growth", "Compare with the bacteria graph.", connections: [NoteConnection(to: struggle)]),
        ])
        XCTAssertEqual(ideas.map { Set($0.notes.map(\.id)) }, [["1", "2", "3"]])
    }

    func testUnrelatedNotesAreNotForcedTogether() {
        let ideas = NoteIdeas.group([note("1", "A", "Bees dance."), note("2", "B", "Ships need ballast.")])
        XCTAssertEqual(ideas.map(\.name), [NoteIdeas.rest])
        XCTAssertTrue(NoteIdeas.group([]).isEmpty)
    }

    func testNotesFollowTheBook() {
        var early = note("early", "A", "a"), late = note("late", "A", "b")
        early.position = ReadingPosition(cfi: "epubcfi(/6/4!/4/2,/1:3,/1:9)")
        late.position = ReadingPosition(cfi: "epubcfi(/6/12!/4/2,/1:0,/1:4)")
        XCTAssertEqual([late, early].inReadingOrder().map(\.id), ["early", "late"])
        XCTAssertEqual([note("p9", "A", "", page: 9), note("p2", "A", "", page: 2)].inReadingOrder().map(\.id), ["p2", "p9"])
    }

    // MARK: Search

    func testSearchFindsNotesWithTheWordsInAnyOrder() {
        let notes = [
            note("quote", "A", "Compare later.", quote: "The struggle for life.", updated: "2"),
            note("own", "A", "Life is a struggle.", updated: "1"), note("other", "A", "Bees."),
        ]
        XCTAssertEqual(LibrarySearch.notes("struggle life", in: notes).map(\.id), ["own", "quote"], "The reader's own words come first")
        XCTAssertTrue(LibrarySearch.notes("  ", in: notes).isEmpty)
    }

    func testSearchFindsALineBrokenAcrossAPrintedPage() throws {
        let book = BookText(title: "Origin", pages: [
            BookPage(marker: "p. 1", text: "Nothing here.", page: 1),
            BookPage(marker: "p. 2", text: "It is the doctrine of Malthus applied with mani-\nfold force to the whole animal and vegetable\nkingdoms. In this case there can be no artificial\nincrease of food.", page: 2),
        ])
        let lines = LibrarySearch.lines("manifold FORCE to the whole", in: book, entry: entry("Origin"))
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.before, "It is the doctrine of Malthus applied with ")
        XCTAssertEqual(line.match, "manifold force to the whole")
        XCTAssertEqual(line.position.page, 2)
        XCTAssertTrue(line.exact)
        XCTAssertEqual(lines.count, 1)
    }

    func testAnExactPhraseComesBeforeScatteredWords() {
        let book = BookText(title: "A", pages: [
            BookPage(marker: "1", text: "Food was short and the supply ran out. The food supply was low.", spineIndex: 3),
        ])
        let lines = LibrarySearch.lines("food supply", in: book, entry: entry("A"))
        XCTAssertEqual(lines.map(\.exact), [true, false])
        XCTAssertEqual(lines.first?.position.page, 4)
    }

    func testTheCoverIsTheOneThePublisherMarked() throws {
        func book(_ manifest: String, metadata: String = "") throws -> EPUBBook {
            try EPUBBook(data: ZipArchive.write([
                ZipEntry(name: "META-INF/container.xml", data: Data(#"<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>"#.utf8)),
                ZipEntry(name: "OEBPS/book.opf", data: Data("""
                <package><metadata><dc:title>Bees</dc:title>\(metadata)</metadata>
                <manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>\(manifest)</manifest>
                <spine><itemref idref="c1"/></spine></package>
                """.utf8)),
                ZipEntry(name: "OEBPS/c1.xhtml", data: Data("<html><body><p>Bees.</p></body></html>".utf8)),
                ZipEntry(name: "OEBPS/art/front.jpg", data: Data("front".utf8)), ZipEntry(name: "OEBPS/art/cover.png", data: Data("named".utf8)),
            ], compressed: false))
        }
        let front = #"<item id="front" href="art/front.jpg" media-type="image/jpeg"/>"#
        let named = #"<item id="pic" href="art/cover.png" media-type="image/png"/>"#
        XCTAssertEqual(try book(named + front.replacingOccurrences(of: "/>", with: #" properties="cover-image"/>"#)).cover, Data("front".utf8), "EPUB 3")
        XCTAssertEqual(try book(named + front, metadata: #"<meta name="cover" content="front"/>"#).cover, Data("front".utf8), "EPUB 2")
        XCTAssertEqual(try book(front + named).cover, Data("named".utf8), "Only the file name says so")
        XCTAssertNil(try book(front).cover)
    }

    func testALongSentenceIsCutAroundTheMatch() throws {
        let long = String(repeating: "many small words go by ", count: 8) + "then ballast " + String(repeating: "and yet more words go by ", count: 10) + "end."
        let line = try XCTUnwrap(LibrarySearch.lines("ballast", in: BookText(title: "A", pages: [BookPage(marker: "1", text: long)]), entry: entry("A")).first)
        XCTAssertEqual(line.match, "ballast")
        XCTAssertTrue(line.before.hasPrefix("…") && line.after.hasSuffix("…"))
        XCTAssertLessThan(line.before.count + line.after.count, 180)
    }
}
