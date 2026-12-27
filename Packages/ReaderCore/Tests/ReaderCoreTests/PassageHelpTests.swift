import XCTest
@testable import ReaderAI
@testable import ReaderModels
@testable import ReaderStorage

final class PassageHelpTests: XCTestCase {
    private let darwin = """
    I should premise that I use the term Struggle for Existence in a large and metaphorical sense, including dependence of one being on another, \
    and including (which is more important) not only the life of the individual, but success in leaving progeny. Two canine animals in a time of dearth, \
    may be truly said to struggle with each other which shall get food and live. But a plant on the edge of a desert is said to struggle for life against the drought.
    """

    func testTheSizeOfTheSelectionDecidesTheHelp() {
        XCTAssertEqual(HelpSize.of("dearth"), .word)
        XCTAssertEqual(HelpSize.of(" dearth, "), .word)
        XCTAssertEqual(HelpSize.of("dearth."), .word)
        XCTAssertEqual(HelpSize.of("Struggle for Existence"), .word)
        XCTAssertEqual(HelpSize.of("He never came back."), .sentence)
        XCTAssertEqual(HelpSize.of("in a large and metaphorical sense"), .sentence)
        XCTAssertEqual(HelpSize.of(String(darwin.prefix(240))), .sentence)
        XCTAssertEqual(HelpSize.of("One claim. Another claim."), .sentence)
        XCTAssertEqual(HelpSize.of(darwin), .argument)
        XCTAssertEqual(HelpSize.of("概念"), .word)
        XCTAssertEqual(HelpSize.of("这是一个比较长的句子。"), .sentence)
    }

    func testSentenceCount() {
        XCTAssertEqual(Sentences.count(""), 0)
        XCTAssertEqual(Sentences.count("…"), 0)
        XCTAssertEqual(Sentences.count("no full stop"), 1)
        XCTAssertEqual(Sentences.count("Dr. Smith met J. S. Mill, e.g. in London. He left."), 2)
        XCTAssertEqual(Sentences.count("It grew by 3.5 percent. \"Why?\" she asked. Nobody knew!"), 3)
        XCTAssertEqual(Sentences.count("So am I. You are not."), 2)
        XCTAssertEqual(Sentences.count("A pause... then more. The end"), 2)
        XCTAssertEqual(Sentences.count("一。二！三？"), 3)
    }

    func testReadsPairsAndDropsWhatTheFormatDidNotAskFor() {
        let reply = """
        Here is the passage in plain words:

        > “in a large and metaphorical sense”
        He means it broadly. It is not only about fighting. (p. 62)

        > success in leaving progeny
        **Having young** that survive counts too.
        """
        XCTAssertEqual(PassageHelp.pieces(from: reply), [
            HelpPiece(id: 0, quote: "in a large and metaphorical sense", plain: "He means it broadly. It is not only about fighting."),
            HelpPiece(id: 1, quote: "success in leaving progeny", plain: "Having young that survive counts too."),
        ])
    }

    func testAReplyStillArrivingShowsOnlyWhatIsReady() {
        XCTAssertEqual(PassageHelp.pieces(from: "> in a large"), [])
        XCTAssertEqual(PassageHelp.pieces(from: "> one\nFirst.\n\n> two").map(\.quote), ["one"])
    }

    func testAReplyThatIgnoredTheFormatIsStillShown() {
        let pieces = PassageHelp.pieces(from: "It means living things depend on each other.")
        XCTAssertEqual(pieces, [HelpPiece(id: 0, quote: "", plain: "It means living things depend on each other.")])
        XCTAssertEqual(PassageHelp.pieces(from: ""), [])
    }

    func testAnswersNameTheirLineAndSayWhenTheyGoBeyondTheBook() {
        let grounded = PassageHelp.answer(from: "Because food runs short first.\n\n> which shall get food and live")
        XCTAssertEqual(grounded, HelpAnswer(text: "Because food runs short first.", source: "which shall get food and live"))
        let beyond = PassageHelp.answer(from: "**Beyond this book:** Wallace reached the same idea.")
        XCTAssertEqual(beyond, HelpAnswer(text: "Wallace reached the same idea.", beyond: true))
        let ownLine = PassageHelp.answer(from: "Beyond this book:\nWallace did.\n\nHe wrote in 1858.")
        XCTAssertEqual(ownLine, HelpAnswer(text: "Wallace did.\n\nHe wrote in 1858.", beyond: true))
    }

    func testHelpIsRemembered() {
        var cache = HelpCache()
        let pieces = [HelpPiece(id: 0, quote: "a", plain: "b")]
        cache.store(pieces, for: "two  words", size: .sentence)
        XCTAssertEqual(cache.pieces(for: "two\nwords", size: .sentence), pieces)
        XCTAssertNil(cache.pieces(for: "two words", size: .argument))
        cache.store([], for: "empty", size: .sentence)
        XCTAssertNil(cache.pieces(for: "empty", size: .sentence))
    }

    func testPromptsCarryTheReadersQuestionAndKeepTheFormat() {
        XCTAssertTrue(PromptAssembly.questionText(.help(.sentence)).contains("> the exact words"))
        XCTAssertTrue(PromptAssembly.questionText(.help(.argument)).contains("2 to 6 steps"))
        let followUp = PromptAssembly.questionText(.followUp("Why a plant?"))
        XCTAssertTrue(followUp.hasPrefix("Why a plant?"))
        XCTAssertTrue(followUp.contains("Beyond this book"))
    }

    func testOnlyTheTextAroundThePassageIsSent() throws {
        let filler = String(repeating: "word ", count: 100)
        let book = BookText(title: "Origin", pages: [
            BookPage(marker: "p. 1", text: "The far page. " + filler, page: 1),
            BookPage(marker: "p. 2", text: filler + "just before", page: 2),
            BookPage(marker: "p. 3", text: "A plant on the edge of a desert. " + filler, page: 3),
            BookPage(marker: "p. 4", text: "just after " + filler, page: 4),
        ])
        let near = try XCTUnwrap(PassageHelp.surroundings(of: "edge of a\ndesert", page: 3, index: nil, in: book, reach: 60))
        XCTAssertEqual(near.pages.map(\.page), [2, 3])
        XCTAssertTrue(near.pages[0].text.hasSuffix("just before"))
        XCTAssertLessThan(near.pages.map(\.text.count).reduce(0, +), 160)
        let chapter = BookText(title: "Origin", pages: [BookPage(marker: "1", text: "one"), BookPage(marker: "2", text: "two three", spineIndex: 1)])
        XCTAssertEqual(PassageHelp.surroundings(of: "three", page: nil, index: 1, in: chapter)?.pages.last?.text, "two three")
        XCTAssertEqual(PassageHelp.surroundings(of: "one", page: nil, index: nil, in: chapter)?.pages.first?.text, "one")
        XCTAssertNil(PassageHelp.surroundings(of: "nowhere", page: nil, index: nil, in: chapter))
    }

    // MARK: - Matching a copied phrase to the page

    func testAPhraseIsFoundAcrossLineBreaksHyphensAndQuotationMarks() throws {
        let page = "including depen-\ndence of one being on another, and “success\nin leaving progeny.”"
        let range = try XCTUnwrap(LooseText.range(of: "dependence of one being", in: page))
        XCTAssertEqual((page as NSString).substring(with: range), "depen-\ndence of one being")
        let quoted = try XCTUnwrap(LooseText.range(of: "\"Success in leaving progeny\"", in: page))
        XCTAssertEqual((page as NSString).substring(with: quoted), "success\nin leaving progeny")
        XCTAssertNil(LooseText.range(of: "success in raising progeny", in: page))
        XCTAssertNil(LooseText.range(of: "…", in: page))
    }

    func testAnEllipsisSpansTheWordsBetween() throws {
        let page = "one being on another, and including not only the life"
        let range = try XCTUnwrap(LooseText.range(ofQuote: "being on … the life", in: page))
        XCTAssertEqual((page as NSString).substring(with: range), "being on another, and including not only the life")
        XCTAssertNil(LooseText.range(ofQuote: "the life ... being on", in: page))
    }

    func testMatchingReportsUTF16OffsetsAndCanSkipAhead() throws {
        let page = "🙂 the ﬁrst, the first"
        let first = try XCTUnwrap(LooseText.range(of: "the first", in: page))
        XCTAssertEqual((page as NSString).substring(with: first), "the ﬁrst")
        let second = try XCTUnwrap(LooseText.range(of: "the first", in: page, from: NSMaxRange(first)))
        XCTAssertEqual((page as NSString).substring(with: second), "the first")
    }

    // MARK: - Paragraphs on a page

    private func page(_ rows: [(Double, Double)], leading: Double = 14, height: Double = 11, gaps: [Int: Double] = [:]) -> [PageParagraph.Line] {
        var top = 40.0
        return rows.enumerated().map { index, row in
            top += gaps[index] ?? 0
            defer { top += leading }
            return PageParagraph.Line(minX: row.0, maxX: row.1, top: top, bottom: top + height)
        }
    }

    func testAnIndentStartsAParagraph() {
        let lines = page([(50, 350), (50, 350), (50, 200), (66, 350), (50, 350), (50, 352), (66, 350), (50, 350)])
        XCTAssertEqual(PageParagraph.lines(lines, around: 4...4), 3...5)
        XCTAssertEqual(PageParagraph.lines(lines, around: 0...0), 0...2)
        XCTAssertEqual(PageParagraph.lines(lines, around: 5...6), 3...7)
    }

    func testAGapOrAShortLastLineStartsAParagraph() {
        let spaced = page([(50, 350), (50, 350), (50, 350), (50, 350), (50, 350)], gaps: [2: 12])
        XCTAssertEqual(PageParagraph.lines(spaced, around: 1...1), 0...1)
        XCTAssertEqual(PageParagraph.lines(spaced, around: 3...3), 2...4)
        let block = page([(50, 350), (50, 180), (50, 350), (50, 345)])
        XCTAssertEqual(PageParagraph.lines(block, around: 3...3), 2...3)
    }

    func testAnotherColumnIsAnotherParagraph() {
        var lines = page([(50, 200), (50, 200), (50, 200)])
        lines += page([(220, 370), (220, 370)])
        XCTAssertEqual(PageParagraph.lines(lines, around: 1...1), 0...2)
        XCTAssertEqual(PageParagraph.lines(lines, around: 3...3), 3...4)
        XCTAssertNil(PageParagraph.lines(lines, around: 9...9))
    }

    // MARK: - The reader's earlier notes

    private func note(_ id: String, book: String = "malthus", quote: String, body: String, word: String? = nil, question: String? = nil) -> EarlierNote {
        EarlierNote(id: id, bookTitle: book, bookPath: "/\(book).pdf", fingerprint: book, quote: quote, body: body, word: word, question: question)
    }

    func testANoteFromAnotherBookIsShownWithThePartThatConnects() throws {
        let notes = [
            note("a", quote: "This implies a strong and constantly operating check on population from the difficulty of subsistence.",
                 body: "A check is whatever stops the doubling. For him, it's hunger."),
            note("b", quote: "The ships were made ready before dawn.", body: "Nice opening."),
        ]
        let found = RelatedNotes.find(for: "The amount of food gives the extreme limit; but it is the checks to population that keep the number down.", in: notes, here: "darwin")
        XCTAssertEqual(found.map(\.note.id), ["a"])
        XCTAssertTrue(found[0].reason.contains("check on population"), found[0].reason)
    }

    func testANoteOnTheSameWordsComesFirst() {
        let notes = [
            note("far", book: "malthus", quote: "population increases in a geometrical ratio", body: "Doubling beats adding."),
            note("near", book: "darwin", quote: "geometrical ratio of increase", body: "Malthus again."),
        ]
        let found = RelatedNotes.find(for: "owing to the high geometrical ratio of increase of all organic beings", in: notes, here: "darwin")
        XCTAssertEqual(found.first?.note.id, "near")
        XCTAssertEqual(found.first?.reason, "You wrote this here")
    }

    func testAKeptWordIsShownWhenThePassageUsesIt() {
        let notes = [note("w", quote: "in a time of dearth", body: "A shortage.", word: "dearth")]
        let found = RelatedNotes.find(for: "Two canine animals in a time of dearth", in: notes, here: "darwin")
        XCTAssertEqual(found.first?.reason, "You kept “dearth”")
    }

    func testChanceOverlapsAreNotShown() {
        let notes = (0..<8).map { note("n\($0)", quote: "The animals of the northern country, number \($0)", body: "About animals.") }
        XCTAssertEqual(RelatedNotes.find(for: "Some animals sleep.", in: notes, here: "darwin"), [])
        XCTAssertEqual(RelatedNotes.find(for: "the of and it", in: notes, here: "darwin"), [])
        let some = RelatedNotes.find(for: "animals of a northern country", in: notes, here: "darwin", excluding: "n0", limit: 3)
        XCTAssertEqual(some.count, 3)
        XCTAssertFalse(some.contains { $0.note.id == "n0" })
    }

    func testStemsAgreeAcrossEndings() {
        XCTAssertEqual(RelatedNotes.stem("checks"), RelatedNotes.stem("checked"))
        XCTAssertEqual(RelatedNotes.stem("checking"), RelatedNotes.stem("check"))
        XCTAssertEqual(RelatedNotes.stem("stopping"), RelatedNotes.stem("stop"))
        XCTAssertEqual(RelatedNotes.stem("species"), RelatedNotes.stem("species"))
        XCTAssertNotEqual(RelatedNotes.stem("plant"), RelatedNotes.stem("planet"))
    }

    func testALongClauseKeepsTheSharedWordInView() {
        let clause = "and this constantly operating and powerful natural check upon every living population in the country"
        let short = RelatedNotes.shorten(clause, to: 40, keeping: [RelatedNotes.stem("population")])
        XCTAssertTrue(short.contains("population"), short)
        XCTAssertLessThanOrEqual(short.count, 42)
    }

    // MARK: - Connected notes

    private func note(_ id: String, _ quote: String, _ body: String, book: String = "sha256:b", page: Int? = nil) -> EarlierNote {
        EarlierNote(id: id, bookTitle: "Growth", bookPath: "/Books/Growth (2).pdf", fingerprint: book, quote: quote, body: body, position: ReadingPosition(page: page))
    }

    func testAConnectionIsALinkAtTheEndOfTheNote() throws {
        let other = NoteConnection(to: note("n_2", "a quantity that doubles", "Doubling hides itself [at first],\nso nobody worries until the very last moment, when it is late."))
        XCTAssertEqual(other.label, "Doubling hides itself at first, so nobody worries until…")
        let body = NoteText(question: "Why so slow?", words: "It is not slow.\n\nIt only looks slow.").toggling(other).markdown
        XCTAssertTrue(body.hasPrefix("**Why so slow?**\n\nIt is not slow.\n\nIt only looks slow.\n\n↔ [Doubling hides"), body)
        let read = NoteText(body)
        XCTAssertEqual(read, NoteText(question: "Why so slow?", words: "It is not slow.\n\nIt only looks slow.", connections: [other]))
        XCTAssertEqual(read.connections.first?.path, "/Books/Growth (2).pdf")
        XCTAssertEqual(read.toggling(other).markdown, "**Why so slow?**\n\nIt is not slow.\n\nIt only looks slow.")
        XCTAssertEqual(NoteText("Plain.\n\n").markdown, "Plain.")
        XCTAssertEqual(NoteText("↔ [not a note](https://example.com)").connections, [])
    }

    func testAConnectionSurvivesTheVault() throws {
        let other = NoteConnection(to: note("n_2", "", "Doubling"))
        let body = NoteText(words: "Mine.").toggling(other).markdown
        let block = VaultNoteBlock(id: "n_1", quote: "a line", body: body, link: ReaderLink(path: "/Books/A.pdf", location: "page=3", id: "n_1"))
        let read = try XCTUnwrap(VaultNoteFile.blocks(VaultNoteFile.upsert("", block: block)).first)
        XCTAssertEqual(read.link.location, "page=3")
        XCTAssertEqual(NoteText(read.body), NoteText(words: "Mine.", connections: [other]))
    }

    func testAConnectionCountsForBothNotes() {
        var mine = note("n_1", "Every step works on what came before.", "Growth feeds growth.", book: "sha256:a")
        let other = note("n_2", "a quantity that doubles", "Doubling hides itself.")
        let stranger = note("n_3", "A cat sat.", "Cats.")
        mine.connections = [NoteConnection(to: other)]
        XCTAssertEqual([mine, other, stranger].connected(to: mine), [other])
        XCTAssertEqual([mine, other, stranger].connected(to: other), [mine])
        let found = RelatedNotes.find(for: "Every step works on what came before.", in: [stranger, other, mine], here: "sha256:a")
        XCTAssertEqual(found.map(\.reason), ["You wrote this here", "You connected these"])
    }

    func testANoteComesBackWhereItsSubjectReturns() {
        let filler = (0..<40).map { EchoSentence(text: "Sentence number \($0) speaks of harbours, weather and bread.", place: $0 / 10 + 1) }
        var book = filler
        book[12].text = "The population doubles every generation, and each doubling is larger than the last."
        book[30].text = "Bread doubles in the oven."
        let doubling = note("n_2", "a quantity that doubles looks calm", "Doubling hides itself.")
        let here = note("n_4", "Sentence number 5 speaks of harbours, weather and bread.", "Harbours and bread.", book: "sha256:a", page: 1)
        let found = NoteEchoes.find(in: book, notes: [doubling, here, note("n_3", "A cat sat.", "Cats.")], here: "sha256:a")
        XCTAssertEqual(found.map(\.note.id), ["n_2"])
        XCTAssertEqual(found.first?.quote, book[12].text)
        XCTAssertEqual(found.first?.place, 2)
        XCTAssertEqual(NoteEchoes.find(in: book, notes: [], here: "sha256:a"), [])
    }

    func testPrintedLinesAreJoinedIntoSentencesBeforeTheyAreCompared() {
        let page = """
        ON THE ORIGIN OF SPECIES
        A struggle for existence inevitably follows from the high rate at which organic be-
        ings tend to increase. Every being must suffer destruction during some period of
        its life.
        There is no exception to the rule that every organic being increases.
        """
        let printed = NoteEchoes.sentences(in: BookText(title: "Origin", pages: [BookPage(marker: "", text: page, page: 3)]))
        XCTAssertEqual(printed.map(\.text), [
            "ON THE ORIGIN OF SPECIES",
            "A struggle for existence inevitably follows from the high rate at which organic beings tend to increase.",
            "Every being must suffer destruction during some period of its life.",
            "There is no exception to the rule that every organic being increases.",
        ])
        XCTAssertEqual(printed.map(\.place), [3, 3, 3, 3])
        let written = NoteEchoes.sentences(in: BookText(title: "Web", pages: [BookPage(marker: "", text: "One line is a paragraph here\nand so is the next line", spineIndex: 0)]))
        XCTAssertEqual(written.count, 2)
    }

    func testANoteFromThisBookWaitsUntilItIsNoLongerFresh() {
        var book = (0..<120).map { EchoSentence(text: "Sentence number \($0) speaks of harbours, weather and bread.", place: 1) }
        book[4].text = "The population doubles every generation without any check."
        book[20].text = "Nobody watched the population as it doubles once more."
        let doubling = note("n_1", book[4].text, "Doubling hides itself in a population.", book: "sha256:a")
        XCTAssertEqual(NoteEchoes.find(in: book, notes: [doubling], here: "sha256:a"), [], "The note is still on the reader's mind")
        book[90].text = book[20].text
        XCTAssertEqual(NoteEchoes.find(in: book, notes: [doubling], here: "sha256:a").map(\.quote), [book[90].text])
    }

    /// A long book with many notes, some of them in this book and without page numbers.
    func testNotesComeBackQuicklyInALongBook() {
        let subjects = (0..<400).map { "subject\(["ab", "cd", "ef", "gh", "ik"][$0 % 5])\(["la", "mo", "ni", "pu"][$0 / 5 % 4])\(["ra", "sto", "ten", "vil", "wex"][$0 / 20 % 5])\(["ba", "de", "fi", "go"][$0 / 100])" }
        let pages = (0..<300).map { page in
            BookPage(marker: "", text: (0..<30).map { "Sentence number \($0) speaks about \(subjects[(page * 30 + $0) % 400]) and the ordinary weather of page \(page)." }.joined(separator: " "), spineIndex: page)
        }
        let sentences = NoteEchoes.sentences(in: BookText(title: "Long", pages: pages))
        XCTAssertEqual(sentences.count, 9000)
        let notes = (0..<200).map { note("n\($0)", book: $0 < 100 ? "here" : "there", quote: "What the writer said about \(subjects[$0 * 2]).", body: "This is \(subjects[$0 * 2]) again.") }
        let started = Date()
        XCTAssertFalse(NoteEchoes.find(in: sentences, notes: notes, here: "here").isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testARepeatedPhraseIsFoundByTheWordsAroundIt() throws {
        let text = "The check is weak. Later the check\nis strong, and the check is gone."
        let found = try XCTUnwrap(LooseText.range(of: "the check is", in: text, before: "Later ", after: " strong"))
        XCTAssertEqual((text as NSString).substring(with: found), "the check\nis")
        XCTAssertEqual(LooseText.range(of: "the check is", in: text, before: "", after: "")?.location, 0)
        XCTAssertEqual(LooseText.range(of: "the check is", in: text, before: "strong, and ", after: "")?.location, 50)
    }

    func testAQuestionIsTheBoldFirstLineOfTheNote() {
        let body = NoteQuestion.join(question: "What does he mean by struggle? ", body: "Needing something. No enemy required.\n")
        XCTAssertEqual(body, "**What does he mean by struggle?**\n\nNeeding something. No enemy required.")
        let split = NoteQuestion.split(body)
        XCTAssertEqual(split.question, "What does he mean by struggle?")
        XCTAssertEqual(split.body, "Needing something. No enemy required.")
        XCTAssertEqual(NoteQuestion.join(question: " ", body: "Plain."), "Plain.")
    }

    func testOrdinaryBoldTextIsNotAQuestion() {
        for body in ["**Bold** start of a line", "**Only a heading**", "**a** and **b**\n\nmore", "**Recall Checkpoint**\n\nanswer", "plain"] {
            XCTAssertNil(NoteQuestion.split(body).question, body)
            XCTAssertEqual(NoteQuestion.split(body).body, body)
        }
    }

    func testNotesAreReadFromEveryBook() throws {
        let fs = MemoryFileSystem()
        var package = SidecarPackage.empty(identity: FrontMatter(kind: "notes", document: "malthus.pdf", fingerprint: "sha256:1"))
        package.notes.notes = [NoteEntry(id: "n1", page: 4, quote: "a strong\nand far-\nreaching check", body: NoteQuestion.join(question: "Why?", body: "Hunger."))]
        package.words.words = [WordEntry(id: "w_dearth", word: "dearth", definition: "A shortage.", lookups: [LookupEntry(id: "l1", page: 2, quote: "dearth", sentence: "in a time of dearth", date: "2026-01-01")])]
        try package.write(to: "/books/malthus.pdf.reader", fs: fs)
        let entry = LibraryEntry(fingerprint: "sha256:1", pdfID: nil, epubID: nil, title: "Malthus", bookPath: "/books/malthus.pdf",
                                 sidecarPath: "/books/malthus.pdf.reader", placement: .sibling, updated: "")
        var index = LibraryIndex()
        index.documents = [entry, entry]
        let notes = NoteLibrary.notes(in: index, fs: fs)
        XCTAssertEqual(notes.map(\.id), ["n1", "w_dearth"])
        XCTAssertEqual(notes[0].question, "Why?")
        XCTAssertEqual(notes[0].body, "Hunger.")
        XCTAssertEqual(notes[0].position.page, 4)
        XCTAssertEqual(notes[0].quote, "a strong and far-reaching check")
        XCTAssertEqual(notes[0].position.quote, "a strong\nand far-\nreaching check", "Finding the line again needs the exact words")
        XCTAssertEqual(notes[1].word, "dearth")
        XCTAssertEqual(notes[1].quote, "in a time of dearth")
    }

    /// Explaining a passage must be quick: no files to open, no tools, and no citation to add.
    func testACommandLineTutorGetsThePassageInItsPrompt() throws {
        let book = BookText(title: "Origin", pages: [BookPage(marker: "p. 1", text: "I use the term Struggle for Existence in a large and metaphorical sense.", page: 1)])
        let focus = Focus(quote: "a large and metaphorical sense", page: 1)
        for provider in [ProviderID.claudeCLI, .agyCLI, .codexCLI] {
            for purpose in [AIPurpose.help(.sentence), .help(.argument), .anotherWay, .followUp("Why?")] {
                let runner = FakeCommandRunner()
                runner.setHandler { invocation, _, _ in
                    let staged = FileManager.default.fileExists(atPath: Paths.join(invocation.workingDirectory ?? "", "focus.md"))
                    let sent = invocation.arguments.joined(separator: " ")
                    XCTAssertFalse(sent.contains("ite pages"), sent)
                    if case .followUp = purpose {
                        XCTAssertTrue(staged)
                        let file = try LocalFileSystem().readString(Paths.join(invocation.workingDirectory ?? "", "focus.md"))
                        XCTAssertFalse(file.contains("Cite pages"))
                        XCTAssertTrue(file.contains("Why?"))
                    } else {
                        XCTAssertFalse(staged)
                        XCTAssertTrue(sent.contains(PromptAssembly.questionText(purpose)))
                        XCTAssertTrue(sent.contains("I use the term Struggle for Existence"))
                        if purpose == .anotherWay { XCTAssertTrue(sent.contains("Earlier question\n\nYou:\nEarlier answer\n\nReader:\n"), sent) }
                    }
                    if provider == .claudeCLI, purpose.fitsInPrompt { XCTAssertEqual(invocation.arguments.firstIndex(of: "--tools").map { invocation.arguments[$0 + 1] }, "") }
                    return CommandResult(exitCode: 1, stdout: "", stderr: "stop here", timedOut: false, cancelled: false)
                }
                var settings = AISettings.default
                settings.claudeCLIPath = "/fake/claude"
                settings.agyCLIPath = "/fake/agy"
                settings.codexCLIPath = "/fake/codex"
                let router = AIRouter(settings: settings, transport: FakeAITransport(), runner: runner)
                let directory = Paths.join(NSTemporaryDirectory(), UUID().uuidString)
                defer { try? FileManager.default.removeItem(atPath: directory) }
                let history = purpose == .anotherWay ? [ConversationTurn(role: .user, text: "Earlier question"), ConversationTurn(role: .assistant, text: "Earlier answer")] : []
                XCTAssertThrowsError(try sync {
                    try await router.answer(book: book, focus: focus, purpose: purpose, history: history, provider: provider, cliDirectory: directory, fs: LocalFileSystem())
                })
                XCTAssertEqual(runner.recordedInvocations.count, 1)
            }
        }
    }
}
