import Foundation
import ReaderCore
import XCTest

final class VaultTests: XCTestCase {
    func testVaultDetectionStopsAtObsidianFolder() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/Users/arturokuang/Downloads/SecondBrain/.obsidian")
        try fs.createDirectory("/Users/arturokuang/Downloads/SecondBrain/books/beginning-of-infinity")
        try fs.write("/Users/arturokuang/Downloads/SecondBrain/books/beginning-of-infinity/book.epub", Data("epub".utf8))
        let found = VaultFinder.locate(bookPath: "/Users/arturokuang/Downloads/SecondBrain/books/beginning-of-infinity/book.epub", fs: fs)
        XCTAssertEqual(found?.vaultName, "SecondBrain")
        XCTAssertEqual(found?.bookFolder, "/Users/arturokuang/Downloads/SecondBrain/books/beginning-of-infinity")
        XCTAssertNil(VaultFinder.locate(bookPath: "/tmp/loose/book.pdf", fs: fs))
    }

    func testOwnedBlocksPreserveFreeformText() {
        let original = "freeform outline\n\t- a typo here\n\t- still mine\n"
        let added = OwnedBlocks.upsert(original, id: "n1", body: "Reader note")
        XCTAssertTrue(added.hasPrefix(original))
        XCTAssertEqual(OwnedBlocks.body(id: "n1", in: added), "Reader note")
        let edited = OwnedBlocks.upsert(added, id: "n1", body: "Rewritten")
        XCTAssertTrue(edited.hasPrefix(original))
        XCTAssertEqual(OwnedBlocks.body(id: "n1", in: edited), "Rewritten")
        XCTAssertFalse(edited.contains("Reader note\n"))
        let removed = OwnedBlocks.remove(edited, id: "n1")
        XCTAssertTrue(removed.hasPrefix(original))
        XCTAssertEqual(removed.trimmingCharacters(in: .whitespacesAndNewlines), original.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertFalse(removed.contains("reader:begin"))
    }

    func testVocabularyInsertsUnderChapterWithoutReordering() {
        let hand = """
        # Vocabulary — Beginning of Infinity

        ## Chapter 3

        ### already
        - **Meaning:** handwritten
        - **Book context:** “old”
        - **Added:** October 1, 2026

        ## Chapter 5

        ### later
        - **Meaning:** stays put
        - **Added:** October 2, 2026
        """
        let entry = VocabEntry(id: "w1", word: "progeny", chapter: 4, meaning: "Offspring.", bookContext: "the progeny of a pair", plainLanguage: nil, example: nil, added: LongDate.format(year: 2026, month: 10, day: 13), readerOwned: true)
        let updated = VocabularyFile.upsert(hand, title: "Beginning of Infinity", entry: entry)
        XCTAssertTrue(updated.contains("### already"))
        XCTAssertTrue(updated.contains("### later"))
        let chapter4 = updated.range(of: "## Chapter 4")!
        let chapter5 = updated.range(of: "## Chapter 5")!
        let chapter3 = updated.range(of: "## Chapter 3")!
        XCTAssertLessThan(chapter3.lowerBound, chapter4.lowerBound)
        XCTAssertLessThan(chapter4.lowerBound, chapter5.lowerBound)
        XCTAssertTrue(updated.contains("- **Meaning:** Offspring"))
        XCTAssertTrue(updated.contains("### Progeny"))
        XCTAssertTrue(updated.contains("- **Book context:** “the progeny of a pair”"))
        XCTAssertTrue(updated.contains("- **Added:** October 13, 2026"))
        XCTAssertFalse(updated.contains("In plain language"))
        XCTAssertFalse(updated.contains("**Example:**"))
        let parsed = VocabularyFile.parse(updated)
        XCTAssertEqual(parsed.first { $0.word == "already" }?.meaning, "handwritten")
        XCTAssertEqual(parsed.first { $0.word == "already" }?.readerOwned, false)
        XCTAssertEqual(parsed.first { $0.id == "w1" }?.chapter, 4)
        XCTAssertEqual(parsed.first { $0.id == "w1" }?.readerOwned, true)
    }

    func testRewritingANoteKeepsEarlierBlockLocations() {
        let path = "/books/beginning-of-infinity/book.epub"
        let firstLocation = "epubcfi(/6/8!/4,/1:89,/1:130)"
        let newest = "epubcfi(/6/10!/4,/1:211,/1:222)"
        let first = VaultNoteBlock(
            id: "h1",
            quote: "hard to vary",
            body: "",
            color: 1,
            link: ReaderLink(path: path, location: firstLocation, id: "h1")
        )
        let original = VaultNoteFile.upsert("", block: first)
        let stamped = VaultNoteBlock(
            id: "h1",
            quote: "hard to vary",
            body: "",
            color: 1,
            link: ReaderLink(path: path, location: newest, id: "h1")
        )
        let added = VaultNoteBlock(
            id: "h2",
            quote: "a later passage",
            body: "note",
            link: ReaderLink(path: path, location: newest, id: "h2")
        )
        let updated = VaultNoteFile.upsertPreservingLocations(original, blocks: [stamped, added])
        let blocks = VaultNoteFile.blocks(updated)
        XCTAssertEqual(blocks.first { $0.id == "h1" }?.quote, "hard to vary")
        XCTAssertEqual(blocks.first { $0.id == "h1" }?.link.location, firstLocation)
        XCTAssertFalse(blocks.first { $0.id == "h1" }?.link.url.contains("1:211") ?? true)
        XCTAssertEqual(blocks.first { $0.id == "h2" }?.link.location, newest)
    }

    func testHighlightAndNoteBlocksRoundTripLinks() {
        let link = ReaderLink(path: "/Users/arturokuang/Downloads/SecondBrain/books/beginning-of-infinity/book.epub", location: "epubcfi(/6/4!/4,/1:0,/1:12)", id: "h1")
        let block = VaultNoteBlock(id: "h1", quote: "hard to vary", body: "A note of mine.", color: 1, link: link, chapter: 4)
        let file = VaultNoteFile.upsert("Arturo's outline\n\t- typo\n", block: block)
        XCTAssertTrue(file.hasPrefix("Arturo's outline\n\t- typo\n"))
        XCTAssertTrue(file.contains("> [!quote] yellow"))
        XCTAssertTrue(file.contains("> hard to vary"))
        XCTAssertTrue(file.contains("[↗ Open in Reader](reader://open?"))
        XCTAssertTrue(file.contains("^h1"))
        let parsed = VaultNoteFile.blocks(file)
        XCTAssertEqual(parsed.first?.quote, "hard to vary")
        XCTAssertEqual(parsed.first?.color, 1)
        XCTAssertEqual(parsed.first?.body, "A note of mine.")
        XCTAssertEqual(parsed.first?.link.path, link.path)
        let again = ReaderLink.parse(parsed.first?.link.url ?? "")
        XCTAssertEqual(again?.location, link.location)
        let obsidian = ObsidianLink.open(vault: "SecondBrain", file: "books/beginning-of-infinity/notes/Chapter 4.md", blockID: "h1")
        XCTAssertTrue(obsidian.hasPrefix("obsidian://open?vault=SecondBrain&file="))
        XCTAssertTrue(obsidian.contains("%23%5Eh1") || obsidian.contains("#^h1") || obsidian.contains("%5Eh1"))
    }

    func testConceptsMasteryAndTutorEvent() throws {
        let source = """
        ## Ch 4 · Explanations

        - ★ **C1.7 · Good explanations are hard to vary** · pre: C1.2, C1.5 · find: `Persephone`, `hard to vary`, `tilt`
          - **Claim:** An explanation that survives variation is good.
          - **Trap:** A prophecy can be made unfalsifiable.
        - **B4 · Background primer** · find: `primer`
        - **C1.7b · A variant** · pre: C1.7 · find: `variant`
        """
        let concepts = ConceptsFile.parse(source)
        XCTAssertEqual(concepts.map(\.id), ["C1.7", "B4", "C1.7b"])
        XCTAssertEqual(concepts[0].chapter, 4)
        XCTAssertEqual(concepts[0].prerequisites, ["C1.2", "C1.5"])
        XCTAssertEqual(concepts[0].findTerms, ["Persephone", "hard to vary", "tilt"])
        XCTAssertEqual(concepts[0].claim, "An explanation that survives variation is good.")
        XCTAssertTrue(concepts[0].wiki.contains("[[C1.7 Good explanations"))
        let suggested = ConceptsFile.suggested(passage: "That account is hard to vary.", concepts: concepts, chapter: 4)
        XCTAssertEqual(suggested.map(\.id), ["C1.7"])
        XCTAssertEqual(ConceptsFile.autocomplete(prefix: "c1.7b", concepts: concepts).map(\.id), ["C1.7b"])
        let stub = ConceptsFile.stub(for: concepts[0])
        XCTAssertTrue(stub.contains("**Claim:**"))
        let event = TutorExchange(bookID: "beginning-of-infinity", chapter: 4, conceptIDs: ["C1.7"], passageCharacterCount: 42, date: "2026-10-13", eventID: "reader-abc")
        let line = event.jsonLine()
        XCTAssertFalse(line.contains("passage\""))
        XCTAssertTrue(line.contains("\"passage_chars\":42"))
        XCTAssertTrue(line.contains("\"type\":\"reader_passage_question\""))
        XCTAssertTrue(line.contains("\"source\":\"reader_app\""))
        let json = try XCTUnwrap(JSONValue.parse(line))
        XCTAssertEqual(json["book_id"]?.string, "beginning-of-infinity")
        XCTAssertNil(json["passage"])
        let tutor = ClaudeCommand.tutorInvocation(executable: "/opt/homebrew/bin/claude", prompt: "Ask one question.", workingDirectory: "/vault/book", sessionID: "sess-1")
        XCTAssertEqual(tutor.workingDirectory, "/vault/book")
        XCTAssertTrue(tutor.arguments.contains("--resume"))
        XCTAssertTrue(tutor.arguments.contains("sess-1"))
        XCTAssertFalse(tutor.arguments.contains("--ephemeral"))
        XCTAssertTrue(tutor.arguments.contains("--continue") == false)
        XCTAssertTrue(ClaudeCommand.tutorWriteTools.contains("Write(learner/**)"))
        let fresh = ClaudeCommand.tutorInvocation(executable: "claude", prompt: "Hi", workingDirectory: "/book", sessionID: nil)
        XCTAssertFalse(fresh.arguments.contains("--continue"))
        let prompt = TutorPrompt.message(passage: "hard to vary", chapter: 4, chapterFile: "book/04.md", concepts: [concepts[0]], question: "Why?", command: .learn)
        XCTAssertTrue(prompt.contains("/learn"))
        XCTAssertTrue(prompt.contains("one question at a time"))
        XCTAssertTrue(prompt.contains("C1.7"))
    }

    func testExternalEditMergesByBlockAndKeepsConflicts() {
        let original = "mine\n"
        let h1 = HighlightEntry(id: "h1", color: 1, page: 1, quote: "alpha")
        let n1Base = NoteEntry(id: "h1", page: 1, quote: "alpha", body: "v1")
        let baseline = VaultAnnotationSync.render(
            existing: original,
            bookPath: "/book.pdf",
            annotations: [Annotation(highlight: h1, note: n1Base)]
        )
        let outside = OwnedBlocks.upsert(
            baseline,
            id: "h1",
            body: (OwnedBlocks.body(id: "h1", in: baseline) ?? "").replacingOccurrences(of: "v1", with: "from obsidian")
        )
        let adopted = VaultAnnotationSync.merge(
            baseline: baseline,
            disk: outside,
            bookPath: "/book.pdf",
            annotations: [Annotation(highlight: h1, note: n1Base)]
        )
        XCTAssertTrue(adopted.conflicts.isEmpty)
        XCTAssertEqual(VaultNoteFile.blocks(adopted.text).first { $0.id == "h1" }?.body, "from obsidian")
        let n1Reader = NoteEntry(id: "h1", page: 1, quote: "alpha", body: "typing in reader")
        let clash = VaultAnnotationSync.merge(
            baseline: baseline,
            disk: outside,
            bookPath: "/book.pdf",
            annotations: [Annotation(highlight: h1, note: n1Reader)]
        )
        XCTAssertEqual(clash.conflicts, ["h1"])
        XCTAssertTrue(clash.text.contains("typing in reader"))
        XCTAssertTrue(clash.text.contains("from obsidian"))
        XCTAssertTrue(clash.text.hasPrefix("mine\n"))
    }

    func testTutorSendsTheQuestionAndStartsAFreshSession() {
        let prompt = TutorPrompt.message(passage: "hard to vary", chapter: 4, chapterFile: "book/04-explanations.md", concepts: [], question: "Why is this hard?", command: .learn)
        XCTAssertTrue(prompt.hasPrefix("/learn Why is this hard?"))
        XCTAssertTrue(prompt.contains("hard to vary"))
        let fresh = ClaudeCommand.tutorInvocation(executable: "claude", prompt: prompt, workingDirectory: "/book", sessionID: nil)
        XCTAssertFalse(fresh.arguments.contains("--continue"))
        XCTAssertFalse(fresh.arguments.contains("--resume"))
        let resumed = ClaudeCommand.tutorInvocation(executable: "claude", prompt: prompt, workingDirectory: "/book", sessionID: "sess-9")
        XCTAssertEqual(Array(resumed.arguments.drop(while: { $0 != "--resume" }).prefix(2)), ["--resume", "sess-9"])
        XCTAssertFalse(resumed.arguments.contains("--continue"))
        let home = "/Users/arturokuang"
        XCTAssertEqual(
            ClaudeExecutable.resolve(override: "/custom/claude", home: home, fileExists: { _ in false }, loginShellPath: { nil }),
            "/custom/claude"
        )
        XCTAssertEqual(
            ClaudeExecutable.resolve(override: "  ", home: home, fileExists: { $0.hasSuffix("/.local/bin/claude") }, loginShellPath: { "/opt/homebrew/bin/claude" }),
            home + "/.local/bin/claude"
        )
        XCTAssertEqual(
            ClaudeExecutable.resolve(override: nil, home: home, fileExists: { $0 == "/opt/homebrew/bin/claude" }, loginShellPath: { "/opt/homebrew/bin/claude" }),
            "/opt/homebrew/bin/claude"
        )
    }

    func testClaudeSessionIDIsReadFromStreamJSON() {
        let stdout = """
        {"type":"assistant","session_id":"sess-9","message":{"content":[{"type":"text","text":"Why?"}]}}
        {"type":"result","session_id":"sess-9","result":"Why?"}
        """
        XCTAssertEqual(CLIOutput.claudeSessionID(stdout), "sess-9")
        XCTAssertEqual(try CLIOutput.parseClaude(stdout), "Why?")
        let link = ReaderLink(path: "/book.pdf", location: "page=4&y=12", id: "h1")
        XCTAssertEqual(ReaderLink.parse(link.url)?.pageNumber, 4)
        XCTAssertEqual(ReaderLink.parse(link.url)?.verticalOffset, 12)
    }

    func testPDFVaultLinkResolvesTheHighlightThenThePage() {
        let encoded = "reader://open?path=/books/book.pdf&loc=page%3D3&id=h_highlight&fp=sha256%3Aabc"
        let parsed = ReaderLink.parse(encoded)
        XCTAssertEqual(parsed?.path, "/books/book.pdf")
        XCTAssertEqual(parsed?.pageNumber, 3)
        XCTAssertEqual(parsed?.id, "h_highlight")
        XCTAssertEqual(parsed?.fingerprint, "sha256:abc")
        XCTAssertNil(parsed?.scrollFraction)

        let fraction = ReaderLink.parse("reader://open?path=/books/book.pdf&loc=page%3D3%26fp%3D0.25")
        XCTAssertEqual(fraction?.pageNumber, 3)
        XCTAssertEqual(fraction?.scrollFraction, 0.25)
        XCTAssertEqual(ReaderLink.parse("reader://open?path=/books/book.pdf&loc=page%253D2")?.pageNumber, 2)

        let highlight = HighlightEntry(id: "h_highlight", color: 1, page: 3, quote: "on page three", rects: [[8, 10, 40, 22]])
        let byID = PDFJumpResolver.resolve(link: ReaderLink(path: "/books/book.pdf", location: "page=1", id: "h_highlight"), highlights: [highlight], notes: [])
        XCTAssertEqual(byID?.page, 3)
        XCTAssertEqual(byID?.rects, [[8, 10, 40, 22]])
        XCTAssertEqual(byID?.quote, "on page three")

        let bare = ReaderLink(path: "/books/book.pdf", location: "page=3&fp=0.4&y=80")
        let byPage = PDFJumpResolver.resolve(link: bare, highlights: [], notes: [])
        XCTAssertEqual(byPage?.page, 3)
        XCTAssertEqual(byPage?.scrollY, 0.4)
        XCTAssertEqual(byPage?.pdfY, 80)
        XCTAssertTrue(byPage?.rects.isEmpty == true)

        let note = NoteEntry(id: "n1", page: 2, quote: "a note", body: "body")
        let byNote = PDFJumpResolver.resolve(link: ReaderLink(path: "/books/book.pdf", id: "n1"), highlights: [], notes: [note])
        XCTAssertEqual(byNote?.page, 2)
        XCTAssertEqual(byNote?.quote, "a note")
    }

    func testChapterTextFileNames() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/book/book")
        try fs.write("/book/book/00-introduction.md", Data("intro".utf8))
        try fs.write("/book/book/04-explanations.md", Data("ch".utf8))
        XCTAssertEqual(ChapterFiles.chapterTextFile(bookFolder: "/book", chapter: 0, fs: fs), "book/00-introduction.md")
        XCTAssertEqual(ChapterFiles.chapterTextFile(bookFolder: "/book", chapter: 4, fs: fs), "book/04-explanations.md")
        XCTAssertEqual(ChapterFiles.notesFile(chapter: 4, bookTitle: "Ignored"), "Chapter 4.md")
        XCTAssertEqual(ChapterFiles.number(in: "Chapter 4 · Explanations"), 4)
        XCTAssertEqual(ChapterFiles.number(in: "Introduction"), 0)
        let spine = [
            EPUBSpineItem(id: "cover", href: "cover.xhtml", mediaType: "application/xhtml+xml", title: "cover.xhtml"),
            EPUBSpineItem(id: "intro", href: "text/intro.xhtml", mediaType: "application/xhtml+xml", title: "intro.xhtml"),
            EPUBSpineItem(id: "c1", href: "text/ch01.xhtml", mediaType: "application/xhtml+xml", title: "ch01.xhtml"),
            EPUBSpineItem(id: "c1b", href: "text/ch01b.xhtml", mediaType: "application/xhtml+xml", title: "ch01b.xhtml"),
            EPUBSpineItem(id: "c18", href: "text/ch18.xhtml", mediaType: "application/xhtml+xml", title: "ch18.xhtml"),
        ]
        let toc = [
            EPUBTOCItem(title: "Cover", href: "cover.xhtml", depth: 0),
            EPUBTOCItem(title: "Introduction", href: "text/intro.xhtml", depth: 0),
            EPUBTOCItem(title: "Chapter 1. The Reach of Explanations", href: "text/ch01.xhtml#start", depth: 0),
            EPUBTOCItem(title: "Chapter 18. The Beginning", href: "text/ch18.xhtml", depth: 0),
        ]
        let placed = SpineChapters.placements(spine: spine, toc: toc)
        XCTAssertEqual(placed.map(\.chapter), [nil, 0, 1, 1, 18])
        XCTAssertFalse(ConceptMatching.contains(term: "219", in: "postcode SW1A 2190"))
        XCTAssertTrue(ConceptMatching.contains(term: "219", in: "postcode 219"))
        XCTAssertFalse(ConceptMatching.contains(term: "aerodynamic", in: "aerodynamics"))
        XCTAssertTrue(ConceptMatching.contains(term: "aerodynamic", in: "an aerodynamic tilt"))
        XCTAssertEqual(VocabularyFile.heading("progeny"), "Progeny")
        XCTAssertEqual(VocabularyFile.shortMeaning("noun\n1. Offspring; descendants of a person.\n2. Outcome."), "Offspring")
        XCTAssertEqual(placed[2].title, "Chapter 1. The Reach of Explanations")
        XCTAssertEqual(ChapterFiles.notesFile(chapter: placed[2].chapter, bookTitle: "book.epub"), "Chapter 1.md")
    }

    func testVaultClassifyLinkAndMergeOnce() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/SecondBrain/.obsidian")
        try fs.createDirectory("/SecondBrain/books/boi/notes")
        try fs.write("/SecondBrain/books/boi/CLAUDE.md", Data("tutor".utf8))
        XCTAssertEqual(VaultFinder.classify(bookFolder: "/SecondBrain/books/boi", fs: fs), .bookFolder)
        try fs.createDirectory("/SecondBrain/inbox")
        XCTAssertEqual(VaultFinder.classify(bookFolder: "/SecondBrain/inbox", fs: fs), .loose)
        let linked = VaultFinder.resolve(bookPath: "/Downloads/book.pdf", linkedFolder: "/SecondBrain/books/boi", fs: fs)
        guard case .vault(let location) = linked else {
            return XCTFail("expected a vault")
        }
        XCTAssertEqual(location.bookFolder, "/SecondBrain/books/boi")
        XCTAssertEqual(VaultFinder.resolve(bookPath: "/Downloads/book.pdf", linkedFolder: "/missing", fs: fs), .missingLink("/missing"))
        var state = ViewState.fresh
        state.vaultBookFolder = location.bookFolder
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(ViewState.self, from: data)
        XCTAssertEqual(decoded.vaultBookFolder, "/SecondBrain/books/boi")
        let old = try JSONDecoder().decode(ViewState.self, from: Data("{\"version\":1}".utf8))
        XCTAssertNil(old.vaultBookFolder)
        let existing = "My notes stay.\n"
        let highlight = HighlightEntry(id: "h1", color: 1, page: 2, quote: "hard to vary", section: "Chapter 4")
        let note = NoteEntry(id: "n1", page: 2, quote: "hard to vary", section: "Chapter 4", body: "a note")
        var package = SidecarPackage.empty(identity: FrontMatter(kind: "notes", document: "book.pdf", fingerprint: "sha256:x"))
        package.highlights.highlights = [highlight]
        package.notes.notes = [note]
        let merged = VaultAnnotationSync.mergeSidecarOnce(existing: existing, bookPath: "/Downloads/book.pdf", annotations: AnnotationIndex.items(highlights: package.highlights.highlights, notes: package.notes.notes))
        XCTAssertTrue(merged.hasPrefix("My notes stay."))
        XCTAssertTrue(merged.contains("^h1"))
        let again = VaultAnnotationSync.mergeSidecarOnce(existing: merged, bookPath: "/Downloads/book.pdf", annotations: AnnotationIndex.items(highlights: package.highlights.highlights, notes: package.notes.notes))
        XCTAssertEqual(again, merged)
        XCTAssertTrue(AIErrorDiagnostic.missingKey(provider: .openai).headline.contains("ChatGPT"))
        XCTAssertTrue(AIErrorDiagnostic.missingCLI(provider: .claudeCLI).headline.contains("Claude Code"))
    }

    func testPDFLookupHeadingAndVocabularyFileName() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/vault/books/boi")
        let settings = VaultBookSettings()
        let written = VaultPaths.vocabularyFile(bookFolder: "/vault/books/boi", settings: settings, fs: fs)
        XCTAssertEqual(written, "/vault/books/boi/words.md")
        XCTAssertEqual(ObsidianLink.displayPath(vaultRoot: "/vault", absolute: written), "books/boi/words.md")
        try fs.createDirectory("/vault/books/boi/learner")
        try fs.write("/vault/books/boi/learner/vocabulary.md", Data("# Vocabulary\n".utf8))
        XCTAssertTrue(VaultPaths.vocabularyFile(bookFolder: "/vault/books/boi", settings: settings, fs: fs).hasSuffix("learner/vocabulary.md"))

        let entry = VocabEntry(
            id: "w_epistemology",
            word: "epistemology",
            chapter: nil,
            page: 3,
            meaning: "The study of knowledge.",
            bookContext: "epistemology matters",
            plainLanguage: nil,
            example: nil,
            added: "November 24, 2026",
            readerOwned: true
        )
        let markdown = VocabularyFile.upsert("", title: "Book", entry: entry)
        XCTAssertTrue(markdown.contains("## Page 3"))
        XCTAssertFalse(markdown.contains("?"))
        XCTAssertEqual(VocabularyFile.parse(markdown).first?.page, 3)
        XCTAssertNil(VocabularyFile.parse(markdown).first?.chapter)
        XCTAssertNil(VocabularyFile.sectionHeading(for: VocabEntry(id: "w", word: "x", chapter: nil, meaning: "", bookContext: "", added: "", readerOwned: true)))
    }

    func testObsidianLinkKeepsMarkdownExtensionAndChapterNumbersMatchPDFOutlines() {
        let dotted = ObsidianLink.open(
            vault: "SecondBrain",
            file: "books/boi/notes/Book (z-library.sk, 1lib.sk).md",
            blockID: nil
        )
        XCTAssertTrue(dotted.contains(".md"))
        let withBlock = ObsidianLink.open(
            vault: "SecondBrain",
            file: "books/boi/notes/Chapter 10.md",
            blockID: "h123"
        )
        XCTAssertTrue(withBlock.contains("Chapter%2010.md%23%5Eh123"))

        XCTAssertEqual(ChapterFiles.number(in: "10 A Dream of Socrates"), 10)
        XCTAssertEqual(ChapterFiles.number(in: "4. Creation"), 4)
        XCTAssertEqual(ChapterFiles.number(in: "1: The Reach of Explanations"), 1)
        XCTAssertNil(ChapterFiles.number(in: "2026"))
        XCTAssertNil(ChapterFiles.number(in: "Bibliography"))
    }

    func testVocabularyPageRoundTripAndBatchRemoval() {
        let first = VocabEntry(
            id: "w_tacitly",
            word: "tacitly",
            chapter: 1,
            page: 14,
            meaning: "Implicitly.",
            bookContext: "tacitly relying on explanatory theories",
            added: "November 27, 2026",
            readerOwned: true
        )
        let second = VocabEntry(
            id: "w_parochial",
            word: "parochial",
            chapter: 1,
            page: 18,
            meaning: "Limited to a narrow scope.",
            bookContext: "parochial concerns",
            added: "November 27, 2026",
            readerOwned: true
        )
        var text = VocabularyFile.upsert("", title: "Beginning of Infinity", entry: first)
        text = VocabularyFile.upsert(text, title: "Beginning of Infinity", entry: second)
        let parsed = VocabularyFile.parse(text)
        XCTAssertEqual(parsed.first { $0.id == "w_tacitly" }?.page, 14)
        XCTAssertEqual(parsed.first { $0.id == "w_parochial" }?.page, 18)

        let afterOne = VocabularyFile.remove(text, id: "w_tacitly", word: "tacitly")
        XCTAssertEqual(VocabularyFile.parse(afterOne).map(\.word), ["Parochial"])
        XCTAssertTrue(afterOne.contains("## Chapter 1"))

        let afterBoth = VocabularyFile.remove(afterOne, id: "w_parochial", word: "parochial")
        XCTAssertTrue(VocabularyFile.parse(afterBoth).isEmpty)
        XCTAssertFalse(afterBoth.contains("## Chapter 1"))
    }

    func testMarkStoreBatchRemove() {
        var store = MarkStore(
            local: [
                MarkEntry(id: "m1", symbol: "a", position: ReadingPosition(page: 10), setAt: "t1"),
                MarkEntry(id: "m2", symbol: "b", position: ReadingPosition(page: 20), setAt: "t2"),
            ],
            global: [
                MarkEntry(id: "m3", symbol: "A", position: ReadingPosition(page: 30), setAt: "t3"),
            ]
        )
        XCTAssertTrue(store.remove(ids: ["m1", "m3"]))
        XCTAssertEqual(store.local.map(\.id), ["m2"])
        XCTAssertTrue(store.global.isEmpty)
        XCTAssertFalse(store.remove(ids: ["missing"]))
    }

    func testNoteVaultBookPreservesPDFAndEPUBDocIDs() {
        var index = LibraryIndex()
        SidecarStore.noteVaultBook(
            bookPath: "/vault/books/alpha/alpha.pdf",
            directory: "/vault/books/alpha",
            title: "Alpha",
            fingerprint: "sha256:aaa",
            pdfID: "deadbeef01",
            index: &index,
            now: "2026-12-06T00:00:00Z"
        )
        SidecarStore.noteVaultBook(
            bookPath: "/vault/books/beta/beta.epub",
            directory: "/vault/books/beta",
            title: "Beta",
            fingerprint: "sha256:bbb",
            epubID: "urn:isbn:12345",
            index: &index,
            now: "2026-12-06T00:00:00Z"
        )
        XCTAssertEqual(index.documents.first { $0.fingerprint == "sha256:aaa" }?.pdfID, "deadbeef01")
        XCTAssertEqual(index.documents.first { $0.fingerprint == "sha256:bbb" }?.epubID, "urn:isbn:12345")
    }
}
