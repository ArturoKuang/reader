import Foundation
import ReaderCore
import XCTest

final class SidecarPreservationAndMergeTests: XCTestCase {
    func testNotesPreservesDamagedAnchorAndUnanchoredBlockAcrossOpenEditSave() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/books")
        let bookPath = "/books/Book.pdf"
        let bookData = Data("pdf-bytes-preserve".utf8)
        try fs.write(bookPath, bookData)
        let fp = SHA256.fingerprint(bookData)

        let rawNotes = """
        ---
        reader: notes
        version: 1
        document: Book.pdf
        fingerprint: \(fp)
        ---

        # Notes · Book

        ## p. 1
        <!-- reader {"id":"n_bad", not valid json} -->
        > broken json quote

        Keep every single word of this body!

        ## p. 2 · Ch. 1
        > Hand-typed quote without anchor

        Hand-typed thoughts that must survive save.

        ## p. 3
        <!-- reader {"id":"n_good","page":3,"prefix":"","quote":"valid quote","suffix":""} -->
        > valid quote

        Original body.
        """
        try fs.createDirectory("/books/Book.reader")
        try fs.writeString("/books/Book.reader/notes.md", rawNotes)

        var index = LibraryIndex()
        let opened = try SidecarStore.open(
            bookPath: bookPath,
            bookData: bookData,
            title: "Book",
            index: &index,
            applicationSupport: "/support",
            fs: fs
        )
        XCTAssertEqual(opened.package.notes.notes.map(\.id), ["n_good"])
        XCTAssertEqual(opened.package.notes.warnings.count, 2)
        XCTAssertNotNil(opened.notice, "Opening a sidecar with unreadable blocks must surface a warning notice")

        // Edit the valid note and add a new note, then save.
        var pkg = opened.package
        pkg.notes.notes[0].body = "Edited body."
        pkg.notes.notes.append(NoteEntry(id: "n_new", page: 4, quote: "new quote", prefix: "", suffix: "", body: "New note."))
        try pkg.write(to: opened.directory, fs: fs)

        let savedText = try fs.readString("/books/Book.reader/notes.md")
        XCTAssertTrue(savedText.contains("<!-- reader {\"id\":\"n_bad\", not valid json} -->\n> broken json quote\n\nKeep every single word of this body!"), "Damaged note block was deleted on save:\n\(savedText)")
        XCTAssertTrue(savedText.contains("> Hand-typed quote without anchor\n\nHand-typed thoughts that must survive save."), "Unanchored note block was deleted on save:\n\(savedText)")
        XCTAssertTrue(savedText.contains("Edited body."))
        XCTAssertTrue(savedText.contains("New note."))

        // Re-open and save again: idempotent and still preserved byte-for-byte.
        let reopened = try SidecarPackage.read(from: opened.directory, fs: fs)
        XCTAssertEqual(reopened.notes.notes.map(\.id), ["n_good", "n_new"])
        XCTAssertEqual(reopened.notes.warnings.count, 2)
        try reopened.write(to: opened.directory, fs: fs)
        let savedTwice = try fs.readString("/books/Book.reader/notes.md")
        XCTAssertEqual(savedTwice, savedText, "Repeated open/save with preserved unreadable blocks must be idempotent")
    }

    func testHighlightsWordsAndMarksPreserveUnreadableBlocksAcrossSave() throws {
        let fp = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

        let rawHighlights = """
        ---
        reader: highlights
        version: 1
        document: Book.pdf
        fingerprint: \(fp)
        ---

        # Highlights · Book

        ## p. 1
        <!-- reader {"color":1,"id":"h_bad" -->
        > broken highlight quote
        <!-- reader {"color":9,"id":"h_badcolor","page":1,"prefix":"","quote":"invalid color 9","suffix":""} -->
        > invalid color 9
        <!-- reader {"color":3,"id":"h_good","page":1,"prefix":"","quote":"valid highlight","suffix":""} -->
        > valid highlight
        """
        var highlightsDoc = HighlightsDocument.parse(rawHighlights)
        XCTAssertEqual(highlightsDoc.highlights.map(\.id), ["h_good"])
        XCTAssertEqual(highlightsDoc.warnings.count, 2)
        highlightsDoc.highlights.append(HighlightEntry(id: "h_new", color: 2, page: 2, quote: "added", prefix: "", suffix: ""))
        let renderedHighlights = highlightsDoc.render()
        XCTAssertTrue(renderedHighlights.contains("<!-- reader {\"color\":1,\"id\":\"h_bad\" -->\n> broken highlight quote"), "Damaged highlight deleted:\n\(renderedHighlights)")
        XCTAssertTrue(renderedHighlights.contains("<!-- reader {\"color\":9,\"id\":\"h_badcolor\",\"page\":1,\"prefix\":\"\",\"quote\":\"invalid color 9\",\"suffix\":\"\"} -->\n> invalid color 9"), "Invalid-color highlight deleted:\n\(renderedHighlights)")
        XCTAssertEqual(HighlightsDocument.parse(renderedHighlights).render(), renderedHighlights)

        let rawWords = """
        ---
        reader: words
        version: 1
        document: Book.pdf
        fingerprint: \(fp)
        ---

        # Words · Book

        ## broken
        <!-- reader {"id":"w_broken", truncated -->
        Definition under malformed meta comment.

        ## steady
        <!-- reader {"id":"w_steady","learned":false} -->
        Firmly fixed or balanced.

        - p. 1 · 2026-11-15 · "a **steady** pulse."
          <!-- reader {"lookup":"l_bad", broken -->

        - p. 2 · 2026-11-15 · "kept **steady** through noise."
          <!-- reader {"date":"2026-11-15","lookup":"l_good","page":2,"prefix":"kept ","quote":"steady","sentence":"kept steady through noise.","suffix":" through noise."} -->
        """
        var wordsDoc = WordsDocument.parse(rawWords)
        XCTAssertEqual(wordsDoc.words.map(\.id), ["w_steady"])
        XCTAssertFalse(wordsDoc.warnings.isEmpty)
        wordsDoc.words[0].learned = true
        let renderedWords = wordsDoc.render()
        XCTAssertTrue(renderedWords.contains("## broken\n<!-- reader {\"id\":\"w_broken\", truncated -->\nDefinition under malformed meta comment."), "Broken word section deleted:\n\(renderedWords)")
        XCTAssertTrue(renderedWords.contains("- p. 1 · 2026-11-15 · \"a **steady** pulse.\"\n  <!-- reader {\"lookup\":\"l_bad\", broken -->"), "Broken word sighting deleted:\n\(renderedWords)")
        XCTAssertEqual(WordsDocument.parse(renderedWords).render(), renderedWords)

        let rawMarks = """
        ---
        reader: marks
        version: 1
        document: Book.pdf
        fingerprint: \(fp)
        ---

        # Marks · Book

        ## x
        <!-- reader {"id":"m_bad", oops} -->
        > broken mark

        p. 1

        ## m
        <!-- reader {"id":"m_good","page":3,"quote":"valid mark","scope":"local","setAt":"2026-11-15T00:00:00Z","symbol":"m"} -->
        > valid mark

        p. 3
        """
        var marksDoc = MarksDocument.parse(rawMarks, forcedScope: .local)
        XCTAssertEqual(marksDoc.marks.map(\.id), ["m_good"])
        XCTAssertFalse(marksDoc.warnings.isEmpty)
        marksDoc.marks.append(MarkEntry(id: "m_b", symbol: "b", scope: .local, position: ReadingPosition(page: 5), setAt: "2026-11-16T00:00:00Z"))
        let renderedMarks = marksDoc.render()
        XCTAssertTrue(renderedMarks.contains("## x\n<!-- reader {\"id\":\"m_bad\", oops} -->\n> broken mark\n\np. 1"), "Broken mark section deleted:\n\(renderedMarks)")
        XCTAssertEqual(MarksDocument.parse(renderedMarks, forcedScope: .local).render(), renderedMarks)
    }

    func testSaveMergingExternalPreservesExternalEditsHandlesConflictsAndDeletions() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/books")
        let dir = "/books/Book.reader"
        let identity = FrontMatter(kind: "notes", document: "Book.pdf", fingerprint: "sha256:abc")

        let n1 = NoteEntry(id: "n_1", page: 1, quote: "q1", prefix: "", suffix: "", body: "original 1")
        let n2 = NoteEntry(id: "n_2", page: 2, quote: "q2", prefix: "", suffix: "", body: "original 2")
        let n3 = NoteEntry(id: "n_3", page: 3, quote: "q3", prefix: "", suffix: "", body: "original 3")
        let n4 = NoteEntry(id: "n_4", page: 4, quote: "q4", prefix: "", suffix: "", body: "original 4")
        let n5 = NoteEntry(id: "n_5", page: 5, quote: "q5", prefix: "", suffix: "", body: "original 5")

        var base = SidecarPackage.empty(identity: identity)
        base.notes.notes = [n1, n2, n3, n4, n5]
        try base.write(to: dir, fs: fs)
        let baseSnapshot = SidecarDiskSnapshot.capture(directory: dir, fs: fs)

        // Simulate external edits on disk while book is open:
        // - n_1 edited externally only -> external must win
        // - n_2 edited both externally and locally -> keep both copies
        // - n_3 deleted externally (local untouched) -> must stay deleted
        // - n_4 untouched externally (deleted locally) -> must stay deleted
        // - n_5 edited externally while deleted locally -> external edit must survive (modify/delete conflict)
        // - n_ext added externally -> must be kept
        var disk = try SidecarPackage.read(from: dir, fs: fs)
        disk.notes.notes = [
            NoteEntry(id: "n_1", page: 1, quote: "q1", prefix: "", suffix: "", body: "external edit 1"),
            NoteEntry(id: "n_2", page: 2, quote: "q2", prefix: "", suffix: "", body: "external edit 2"),
            n4,
            NoteEntry(id: "n_5", page: 5, quote: "q5", prefix: "", suffix: "", body: "external edit 5"),
            NoteEntry(id: "n_ext", page: 6, quote: "qext", prefix: "", suffix: "", body: "added externally"),
        ]
        try disk.write(to: dir, fs: fs)

        // Simulate local in-memory edits in Reader:
        // - n_1 untouched
        // - n_2 edited locally
        // - n_3 untouched
        // - n_4 deleted locally
        // - n_5 deleted locally
        // - n_loc added locally
        var local = base
        local.notes.notes = [
            n1,
            NoteEntry(id: "n_2", page: 2, quote: "q2", prefix: "", suffix: "", body: "local edit 2"),
            n3,
            NoteEntry(id: "n_loc", page: 7, quote: "qloc", prefix: "", suffix: "", body: "added locally"),
        ]

        var nextID = 0
        let saveResult = try SidecarMerge.saveMergingExternal(
            directory: dir,
            base: base,
            baseSnapshot: baseSnapshot,
            local: local,
            fs: fs,
            makeID: { prefix in
                nextID += 1
                return "\(prefix)_conflict_\(nextID)"
            }
        )

        XCTAssertTrue(saveResult.merge.didMergeExternalChanges)
        XCTAssertEqual(saveResult.merge.mergedExternalFiles, [.notes])
        XCTAssertEqual(saveResult.merge.conflictCount, 2, "Expected 1 both-edited conflict (n_2) + 1 modify/delete conflict (n_5)")

        let saved = try SidecarPackage.read(from: dir, fs: fs)
        let byID = Dictionary(uniqueKeysWithValues: saved.notes.notes.map { ($0.id, $0) })

        XCTAssertEqual(byID["n_1"]?.body, "external edit 1", "External edit must win when only disk changed")
        XCTAssertEqual(byID["n_2"]?.body, "local edit 2", "Local copy of conflicted note kept")
        XCTAssertEqual(byID["n_conflict_1"]?.body, "external edit 2", "External copy of conflicted note kept")
        XCTAssertNil(byID["n_3"], "External deletion must be respected when local did not edit")
        XCTAssertNil(byID["n_4"], "Local deletion must be respected when external did not edit")
        XCTAssertEqual(byID["n_5"]?.body, "external edit 5", "External edit must survive modify/delete conflict")
        XCTAssertEqual(byID["n_ext"]?.body, "added externally")
        XCTAssertEqual(byID["n_loc"]?.body, "added locally")
    }

    func testExternalMergeWorksForHighlightsWordsLookupsMarksAndRepairedAnchors() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory("/books")
        let dir = "/books/Book.reader"
        let identity = FrontMatter(kind: "notes", document: "Book.pdf", fingerprint: "sha256:abc")

        let l1 = LookupEntry(id: "l_1", page: 1, quote: "steady", prefix: "", suffix: "", sentence: "steady 1", date: "2026-11-15")
        let lLocal = LookupEntry(id: "l_loc", page: 2, quote: "steady", prefix: "", suffix: "", sentence: "steady 2", date: "2026-11-16")
        let lDisk = LookupEntry(id: "l_disk", page: 3, quote: "steady", prefix: "", suffix: "", sentence: "steady 3", date: "2026-11-16")

        var base = SidecarPackage.empty(identity: identity)
        base.highlights.highlights = [
            HighlightEntry(id: "h_1", color: 1, page: 1, quote: "q1", prefix: "", suffix: ""),
        ]
        base.words.words = [
            WordEntry(id: "w_steady", word: "steady", definition: "Balanced.", lookups: [l1]),
        ]
        base.marks.marks = [
            MarkEntry(id: "m_a", symbol: "a", scope: .local, position: ReadingPosition(page: 1), setAt: "2026-11-15"),
        ]
        // Also seed notes.md with a damaged block that the external user will repair on disk.
        try base.write(to: dir, fs: fs)
        let damagedNotes = base.notes.render() + "\n## p. 9\n<!-- reader {\"id\":\"n_fix\", oops} -->\n> fix me\n\nBody.\n"
        try fs.writeString(Paths.join(dir, "notes.md"), damagedNotes)
        base = try SidecarPackage.read(from: dir, fs: fs)
        XCTAssertEqual(base.notes.preservedBlocks.count, 1)
        let baseSnapshot = SidecarDiskSnapshot.capture(directory: dir, fs: fs)

        // External edits: repair notes.md anchor, change highlight color 1 -> 5, add lookup l_disk, add mark b.
        var disk = base
        disk.notes.preservedBlocks = []
        disk.notes.warnings = []
        disk.notes.notes = [NoteEntry(id: "n_fix", page: 9, quote: "fix me", prefix: "", suffix: "", body: "Body.")]
        disk.highlights.highlights[0].color = 5
        disk.words.words[0].lookups.append(lDisk)
        disk.marks.marks.append(MarkEntry(id: "m_b", symbol: "b", scope: .local, position: ReadingPosition(page: 4), setAt: "2026-11-16"))
        try disk.write(to: dir, fs: fs)

        // Local edits: add lookup l_loc to w_steady, change highlight color 1 -> 3 (conflict!), add local note.
        var local = base
        local.notes.notes.append(NoteEntry(id: "n_local", page: 2, quote: "loc", prefix: "", suffix: "", body: "Local."))
        local.highlights.highlights[0].color = 3
        local.words.words[0].lookups.append(lLocal)

        var counter = 0
        let result = try SidecarMerge.saveMergingExternal(
            directory: dir,
            base: base,
            baseSnapshot: baseSnapshot,
            local: local,
            fs: fs,
            makeID: { prefix in
                counter += 1
                return "\(prefix)_c\(counter)"
            }
        )

        XCTAssertEqual(result.merge.conflictCount, 1, "Only highlight color conflict should count")
        let saved = try SidecarPackage.read(from: dir, fs: fs)

        // Repaired anchor adopted and broken block NOT re-injected!
        XCTAssertEqual(Set(saved.notes.notes.map(\.id)), ["n_fix", "n_local"])
        XCTAssertTrue(saved.notes.preservedBlocks.isEmpty)
        XCTAssertTrue(saved.notes.warnings.isEmpty)

        // Highlight conflict kept both colors (3 and 5)
        XCTAssertEqual(Set(saved.highlights.highlights.map(\.color)), [3, 5])

        // Word lookups merged cleanly from both sides with zero conflict
        XCTAssertEqual(Set(saved.words.words.first?.lookups.map(\.id) ?? []), ["l_1", "l_loc", "l_disk"])

        // External mark kept
        XCTAssertEqual(Set(saved.marks.marks.map(\.symbol)), ["a", "b"])
    }

    func testDeletingWholeSidecarDirectoryRespectsExternalDeletionsAndKeepsLocalEdits() throws {
        let fs = MemoryFileSystem()
        let dir = "/books/essay.reader"
        let identity = FrontMatter(kind: "notes", document: "essay.pdf", fingerprint: "sha256:abc")
        var base = SidecarPackage.empty(identity: identity)
        base.notes.notes = [
            NoteEntry(id: "n_unchanged", page: 1, quote: "q1", prefix: "", suffix: "", body: "Old note"),
            NoteEntry(id: "n_edited", page: 2, quote: "q2", prefix: "", suffix: "", body: "Before local edit"),
        ]
        base.highlights.highlights = [
            HighlightEntry(id: "h_unchanged", color: 1, page: 1, quote: "q1", prefix: "", suffix: ""),
            HighlightEntry(id: "h_edited", color: 2, page: 2, quote: "q2", prefix: "", suffix: ""),
        ]
        try base.write(to: dir, fs: fs)
        let baseSnapshot = SidecarDiskSnapshot.capture(directory: dir, fs: fs)

        // Delete the entire `.reader` package directory while the book is open.
        try fs.remove(dir)
        XCTAssertFalse(fs.isDirectory(dir))

        // Local edits: edit n_edited and h_edited, add n_new; leave n_unchanged and h_unchanged untouched.
        var local = base
        local.notes.notes[1].body = "Locally edited after package deletion"
        local.notes.notes.append(NoteEntry(id: "n_new", page: 4, quote: "q4", prefix: "", suffix: "", body: "New note"))
        local.highlights.highlights[1].color = 5

        let result = try SidecarMerge.saveMergingExternal(
            directory: dir,
            base: base,
            baseSnapshot: baseSnapshot,
            local: local,
            fs: fs
        )

        XCTAssertTrue(result.merge.didMergeExternalChanges)
        XCTAssertEqual(result.merge.conflictCount, 2, "Locally edited note and highlight deleted externally should count as conflicts")
        let saved = try SidecarPackage.read(from: dir, fs: fs)
        // Unchanged old entries must NOT be resurrected.
        XCTAssertFalse(saved.notes.notes.contains(where: { $0.id == "n_unchanged" }))
        XCTAssertFalse(saved.highlights.highlights.contains(where: { $0.id == "h_unchanged" }))
        // Locally edited and newly added entries MUST be preserved.
        XCTAssertEqual(Set(saved.notes.notes.map(\.id)), ["n_edited", "n_new"])
        XCTAssertEqual(saved.notes.notes.first(where: { $0.id == "n_edited" })?.body, "Locally edited after package deletion")
        XCTAssertEqual(saved.highlights.highlights.map(\.id), ["h_edited"])
        XCTAssertEqual(saved.highlights.highlights.first?.color, 5)
    }

    func testDamagedBlocksPreserveCRLFBytesVerbatimAcrossSave() throws {
        // Notes with CRLF inside damaged block and heading
        let damagedNoteBlock = "## p. 3 · Chapter 1\r\n<!-- reader {\"id\":\"n_crlf\", broken -->\r\n> quoted CRLF line\r\n\r\nHand-written CRLF body.\r\n"
        let notesInput = "---\r\nreader: notes\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Notes · essay\r\n\r\n" + damagedNoteBlock
        var notesDoc = NotesDocument.parse(notesInput)
        XCTAssertEqual(notesDoc.warnings.count, 1)
        notesDoc.notes.append(NoteEntry(id: "n_valid", page: 1, quote: "valid", prefix: "", suffix: "", body: "OK"))
        let notesRendered = notesDoc.render()
        XCTAssertTrue(notesRendered.contains(damagedNoteBlock), "Damaged note CRLF bytes must survive save verbatim")
        // Second round-trip must be byte-identical
        let notesRendered2 = NotesDocument.parse(notesRendered).render()
        XCTAssertEqual(notesRendered2, notesRendered)

        // Highlights with CRLF inside damaged block
        let damagedHighlightBlock = "## p. 4\r\n<!-- reader {\"id\":\"h_crlf\", bad -->\r\n> crlf highlight\r\n"
        let highlightsInput = "---\r\nreader: highlights\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Highlights · essay\r\n\r\n" + damagedHighlightBlock
        let highlightsDoc = HighlightsDocument.parse(highlightsInput)
        let highlightsRendered = highlightsDoc.render()
        XCTAssertTrue(highlightsRendered.contains(damagedHighlightBlock), "Damaged highlight CRLF bytes must survive save verbatim")
        XCTAssertEqual(HighlightsDocument.parse(highlightsRendered).render(), highlightsRendered)

        // Words with CRLF inside damaged entry and sighting
        let damagedWordBlock = "## laconic\r\n<!-- reader {bad word -->\r\nUsing few words.\r\n"
        let damagedSighting = "- p. 2 — \"kept crlf\"\r\n  <!-- reader {bad sighting -->\r\n"
        let wordsInput = "---\r\nreader: words\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Words · essay\r\n\r\n## lucid\r\n<!-- reader {\"id\":\"w_lucid\",\"learned\":false} -->\r\nClear.\r\n\r\n" + damagedSighting + "\r\n" + damagedWordBlock
        let wordsDoc = WordsDocument.parse(wordsInput)
        let wordsRendered = wordsDoc.render()
        XCTAssertTrue(wordsRendered.contains(damagedWordBlock), "Damaged word CRLF bytes must survive save verbatim")
        XCTAssertTrue(wordsRendered.contains(damagedSighting), "Damaged word sighting CRLF bytes must survive save verbatim")
        XCTAssertEqual(WordsDocument.parse(wordsRendered).render(), wordsRendered)

        // Marks with CRLF inside damaged section
        let damagedMarkBlock = "## x\r\n<!-- reader {\"symbol\":\"x\", bad -->\r\n> crlf mark\r\n"
        let marksInput = "---\r\nreader: marks\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Marks · essay\r\n\r\n" + damagedMarkBlock
        let marksDoc = MarksDocument.parse(marksInput, forcedScope: .local)
        let marksRendered = marksDoc.render()
        XCTAssertTrue(marksRendered.contains(damagedMarkBlock), "Damaged mark CRLF bytes must survive save verbatim")
        XCTAssertEqual(MarksDocument.parse(marksRendered, forcedScope: .local).render(), marksRendered)
    }

    func testQuietViewStateSaveMergesExternalBookmarkAndRotationEdits() throws {
        let fs = MemoryFileSystem()
        let dir = "/books/essay.reader"
        let identity = FrontMatter(kind: "notes", document: "essay.pdf", fingerprint: "sha256:abc")
        var base = SidecarPackage.empty(identity: identity)
        let bmKeep = Bookmark(id: "b_keep", page: 2, title: "Intro")
        let bmRename = Bookmark(id: "b_rename", page: 5, title: "Old Title")
        let bmDelete = Bookmark(id: "b_del", page: 7, title: "Remove Me")
        base.state.page = 1
        base.state.zoom = 1.0
        base.state.bookmarks = [bmKeep, bmRename, bmDelete]
        base.state.rotations = ["1": 90]
        try base.write(to: dir, fs: fs)
        let baseDigest = SidecarDiskSnapshot.capture(directory: dir, fs: fs).digests[.state]

        // External edit to state.json while book is open: rename b_rename, delete b_del, add b_ext, rotate page 3.
        var diskState = base.state
        diskState.bookmarks = [
            bmKeep,
            Bookmark(id: "b_rename", page: 5, title: "External Title"),
            Bookmark(id: "b_ext", page: 9, title: "External Bookmark"),
        ]
        diskState.rotations["3"] = 180
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.write(Paths.join(dir, "state.json"), try encoder.encode(diskState))

        // Local scroll/zoom triggers quiet view-state save (page 1 -> 4, zoom 1.0 -> 1.5), bookmarks untouched locally.
        var localState = base.state
        localState.page = 4
        localState.zoom = 1.5

        let result = try SidecarMerge.saveStateMergingExternal(
            directory: dir,
            baseState: base.state,
            baseDigest: baseDigest,
            localState: localState,
            fs: fs
        )

        XCTAssertTrue(result.didMergeExternalChanges)
        XCTAssertEqual(result.conflictCount, 0)
        XCTAssertEqual(result.savedState.page, 4, "Live scroll page should be saved")
        XCTAssertEqual(result.savedState.zoom, 1.5, "Live zoom should be saved")
        XCTAssertEqual(Set(result.savedState.bookmarks.map { $0.id }), ["b_keep", "b_rename", "b_ext"])
        XCTAssertEqual(result.savedState.bookmarks.first(where: { $0.id == "b_rename" })?.title, "External Title")
        XCTAssertEqual(result.savedState.rotations, ["1": 90, "3": 180])

        // Re-read state.json from disk to verify persistence.
        let reloaded = try JSONDecoder().decode(ViewState.self, from: try fs.read(Paths.join(dir, "state.json")))
        XCTAssertEqual(reloaded, result.savedState)
    }

    func testDamagedBlocksPreserveTrailingWhitespaceLinesMixedEndingsAndEOFVerbatim() throws {
        // 1. Notes: QA reproduction — damaged note ending in a CRLF line containing a space and tab (" \t\r\n"),
        // plus mixed endings (\r\n, \n, \r) and EOF with no trailing newline.
        let damagedNoteCRLFWhitespace = "## p. 3 · Chapter 1\r\n<!-- reader {\"id\":\"n_ws\", broken -->\r\n> quoted line\n\r\nBody line 1\rBody line 2\r\n \t\r\n"
        let notesWithTrailingWS = "---\r\nreader: notes\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Notes · essay\r\n\r\n"
            + damagedNoteCRLFWhitespace
            + "\r\n## p. 4\r\n<!-- reader {\"id\":\"n_good\",\"page\":4,\"prefix\":\"\",\"quote\":\"ok\",\"suffix\":\"\"} -->\r\n> ok\r\n\r\nValid.\r\n"
        var notesDoc = NotesDocument.parse(notesWithTrailingWS)
        XCTAssertEqual(notesDoc.notes.map(\.id), ["n_good"])
        XCTAssertEqual(notesDoc.warnings.count, 1)
        notesDoc.notes[0].body = "Edited."
        let notesRendered = notesDoc.render()
        XCTAssertTrue(notesRendered.contains(damagedNoteCRLFWhitespace), "Damaged note trailing space+tab CRLF line and mixed endings were altered:\n\(notesRendered.debugDescription)")
        XCTAssertEqual(NotesDocument.parse(notesRendered).render(), notesRendered, "Notes round-trip must be idempotent")

        // Notes at EOF with no trailing newline (ending in space+tab without line break).
        let damagedNoteEOFNoNewline = "## p. 5\r\n<!-- reader {\"id\":\"n_eof\", broken -->\r\n> eof quote\n\nBody\r\n \t"
        let notesEOFInput = "---\nreader: notes\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Notes · essay\n\n" + damagedNoteEOFNoNewline
        let notesEOFDoc = NotesDocument.parse(notesEOFInput)
        let notesEOFRendered = notesEOFDoc.render()
        XCTAssertTrue(notesEOFRendered.hasSuffix(damagedNoteEOFNoNewline), "Damaged note at EOF without trailing newline lost bytes:\n\(notesEOFRendered.debugDescription)")
        XCTAssertEqual(NotesDocument.parse(notesEOFRendered).render(), notesEOFRendered)

        // 2. Highlights: trailing space+tab CRLF line, mixed endings, and EOF without newline.
        let damagedHighlightWS = "## p. 4\r\n<!-- reader {\"id\":\"h_ws\", bad -->\n> mixed quote\r\n \t\r\n"
        let damagedHighlightInvalidColorWS = "## p. 5\r\n<!-- reader {\"color\":99,\"id\":\"h_col\",\"page\":5,\"prefix\":\"\",\"quote\":\"bad color\",\"suffix\":\"\"} -->\r> bad color\n   \r\n"
        let highlightsInput = "---\r\nreader: highlights\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Highlights · essay\r\n\r\n"
            + damagedHighlightWS + "\r\n" + damagedHighlightInvalidColorWS
        let highlightsDoc = HighlightsDocument.parse(highlightsInput)
        let highlightsRendered = highlightsDoc.render()
        XCTAssertTrue(highlightsRendered.contains(damagedHighlightWS), "Damaged highlight trailing space+tab CRLF lost:\n\(highlightsRendered.debugDescription)")
        XCTAssertTrue(highlightsRendered.contains(damagedHighlightInvalidColorWS), "Invalid-color highlight trailing whitespace + mixed endings lost:\n\(highlightsRendered.debugDescription)")
        XCTAssertEqual(HighlightsDocument.parse(highlightsRendered).render(), highlightsRendered)

        let damagedHighlightEOF = "## p. 6\r\n<!-- reader {\"id\":\"h_eof\", bad -->\n> eof hl\r\n \t"
        let highlightsEOFInput = "---\nreader: highlights\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Highlights · essay\n\n" + damagedHighlightEOF
        let highlightsEOFRendered = HighlightsDocument.parse(highlightsEOFInput).render()
        XCTAssertTrue(highlightsEOFRendered.hasSuffix(damagedHighlightEOF), "Damaged highlight at EOF without newline lost bytes:\n\(highlightsEOFRendered.debugDescription)")
        XCTAssertEqual(HighlightsDocument.parse(highlightsEOFRendered).render(), highlightsEOFRendered)

        // 3. Words: damaged word section + damaged word sighting with trailing space+tab CRLF, mixed endings, and EOF.
        let damagedSightingWS = "- p. 2 — \"kept ws\"\r\n  <!-- reader {bad sighting -->\n \t\r\n"
        let damagedWordWS = "## laconic\r\n<!-- reader {bad word -->\nLine A\rLine B\r\n \t\r\n"
        let damagedWordEOF = "## terse\r\n<!-- reader {bad eof -->\nBrief.\r\n \t"
        let wordsInput = "---\r\nreader: words\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Words · essay\r\n\r\n## lucid\r\n<!-- reader {\"id\":\"w_lucid\",\"learned\":false} -->\r\nClear.\r\n\r\n"
            + damagedSightingWS + "\r\n" + damagedWordWS + "\r\n" + damagedWordEOF
        let wordsDoc = WordsDocument.parse(wordsInput)
        let wordsRendered = wordsDoc.render()
        XCTAssertTrue(wordsRendered.contains(damagedSightingWS), "Damaged word sighting trailing space+tab CRLF lost:\n\(wordsRendered.debugDescription)")
        XCTAssertTrue(wordsRendered.contains(damagedWordWS), "Damaged word section trailing space+tab CRLF + mixed endings lost:\n\(wordsRendered.debugDescription)")
        XCTAssertTrue(wordsRendered.hasSuffix(damagedWordEOF), "Damaged word at EOF without newline lost bytes:\n\(wordsRendered.debugDescription)")
        XCTAssertEqual(WordsDocument.parse(wordsRendered).render(), wordsRendered)

        // 4. Marks: damaged mark section with trailing space+tab CRLF, mixed endings, and EOF without newline.
        let damagedMarkWS = "## x\r\n<!-- reader {\"symbol\":\"x\", bad -->\n> mixed mark\r\n \t\r\n"
        let damagedMarkEOF = "## y\r\n<!-- reader {\"symbol\":\"y\", bad -->\r> eof mark\r\n \t"
        let marksInput = "---\r\nreader: marks\r\nversion: 1\r\ndocument: essay.pdf\r\nfingerprint: sha256:abc\r\n---\r\n\r\n# Marks · essay\r\n\r\n"
            + damagedMarkWS + "\r\n" + damagedMarkEOF
        let marksDoc = MarksDocument.parse(marksInput, forcedScope: .local)
        let marksRendered = marksDoc.render()
        XCTAssertTrue(marksRendered.contains(damagedMarkWS), "Damaged mark trailing space+tab CRLF + mixed endings lost:\n\(marksRendered.debugDescription)")
        XCTAssertTrue(marksRendered.hasSuffix(damagedMarkEOF), "Damaged mark at EOF without newline lost bytes:\n\(marksRendered.debugDescription)")
        // Ensure CRLF-terminated preserved blocks do not get a spurious extra LF appended before the next section.
        XCTAssertTrue(marksRendered.contains(damagedMarkWS + "\n" + damagedMarkEOF), "Spurious extra newline inserted after CRLF block:\n\(marksRendered.debugDescription)")
        XCTAssertEqual(MarksDocument.parse(marksRendered, forcedScope: .local).render(), marksRendered)

        // 5. Neighbouring edge cases: heading-less damaged block with CRLF space+tab, empty line before
        // trailing space+tab in notes, and arbitrary damaged highlight text with trailing space+tab.
        let headinglessNote = "Handwritten heading-less\r\n\r\n \t\r\n"
        let notesHeadinglessInput = "---\nreader: notes\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Notes · essay\n\n" + headinglessNote
        let notesHeadinglessRendered = NotesDocument.parse(notesHeadinglessInput).render()
        XCTAssertTrue(notesHeadinglessRendered.contains(headinglessNote), "Heading-less damaged note with empty line + space+tab CRLF lost:\n\(notesHeadinglessRendered.debugDescription)")
        XCTAssertEqual(NotesDocument.parse(notesHeadinglessRendered).render(), notesHeadinglessRendered)

        let arbitraryHighlight = "## p. 9\r\nRandom hand-written text\n \t\r\n"
        let arbitraryHighlightInput = "---\nreader: highlights\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Highlights · essay\n\n" + arbitraryHighlight
        let arbitraryHighlightRendered = HighlightsDocument.parse(arbitraryHighlightInput).render()
        XCTAssertTrue(arbitraryHighlightRendered.contains(arbitraryHighlight), "Arbitrary damaged highlight with trailing space+tab CRLF lost:\n\(arbitraryHighlightRendered.debugDescription)")
        XCTAssertEqual(HighlightsDocument.parse(arbitraryHighlightRendered).render(), arbitraryHighlightRendered)
    }

    func testDamagedBlocksPreserveSeparateHeadingsAndLeadingBlankLinesAcrossAllSidecarFiles() throws {
        // 1. Highlights (QA repro a): valid highlight and malformed highlight under separate "## p. 5" headings
        // with CRLF on the damaged one; changing valid highlight's color and saving must keep the damaged
        // block's own "## p. 5\r\n" heading, CRLF blank lines, and body byte-for-byte.
        let damagedHighlightSeparateHeading = "## p. 5\r\n<!-- reader {\"id\":\"h_bad\", broken -->\r\n> Broken highlight\r\n"
        let damagedHighlightHeadingBlankLine = "## p. 5\r\n\r\n<!-- reader {\"color\":99,\"id\":\"h_badcol\",\"page\":5,\"prefix\":\"\",\"quote\":\"bad col\",\"suffix\":\"\"} -->\r\n\r\n> bad col\r\n"
        let highlightsInput = """
        ---
        reader: highlights
        version: 1
        document: essay.pdf
        fingerprint: sha256:abc
        ---

        # Highlights · essay

        ## p. 5
        <!-- reader {"color":1,"id":"h_good","page":5,"prefix":"","quote":"Valid","suffix":""} -->
        > Valid

        """ + damagedHighlightSeparateHeading + "\r\n" + damagedHighlightHeadingBlankLine
        var highlightsDoc = HighlightsDocument.parse(highlightsInput)
        XCTAssertEqual(highlightsDoc.highlights.map(\.id), ["h_good"])
        XCTAssertEqual(highlightsDoc.warnings.count, 2)
        highlightsDoc.highlights[0].color = 4
        let highlightsRendered = highlightsDoc.render()
        XCTAssertTrue(
            highlightsRendered.contains("\"color\":4"),
            "Valid highlight color edit must be saved"
        )
        XCTAssertTrue(
            highlightsRendered.contains(damagedHighlightSeparateHeading),
            "Damaged highlight separate '## p. 5\\r\\n' heading was dropped or merged:\n\(highlightsRendered.debugDescription)"
        )
        XCTAssertTrue(
            highlightsRendered.contains(damagedHighlightHeadingBlankLine),
            "Damaged highlight CRLF blank lines after heading/comment were dropped:\n\(highlightsRendered.debugDescription)"
        )
        XCTAssertEqual(HighlightsDocument.parse(highlightsRendered).render(), highlightsRendered, "Highlights round-trip must be idempotent")

        // 2. Notes (QA repro b): CRLF blank line(s) between a damaged note's heading and metadata,
        // plus CRLF blank line between malformed metadata and blockquote, even when a valid note shares "## p. 5".
        let damagedNoteHeadingBlankLine = "## p. 5\r\n\r\n<!-- reader {\"id\":\"n_bad\", broken -->\r\n> Broken note quote\r\n\r\nDamaged body.\r\n"
        let damagedNoteMetaGap = "## p. 6\r\n\r\n\r\n<!-- reader {\"id\":\"n_bad2\", broken -->\r\n\r\n> Quote after CRLF blank\r\n\r\nSecond damaged body.\r\n"
        let notesInput = """
        ---
        reader: notes
        version: 1
        document: essay.pdf
        fingerprint: sha256:abc
        ---

        # Notes · essay

        ## p. 5
        <!-- reader {"id":"n_good","page":5,"prefix":"","quote":"Valid","suffix":""} -->
        > Valid

        Original.

        """ + damagedNoteHeadingBlankLine + "\r\n" + damagedNoteMetaGap
        var notesDoc = NotesDocument.parse(notesInput)
        XCTAssertEqual(notesDoc.notes.map(\.id), ["n_good"])
        XCTAssertEqual(notesDoc.warnings.count, 2)
        notesDoc.notes[0].body = "Updated."
        let notesRendered = notesDoc.render()
        XCTAssertTrue(
            notesRendered.contains(damagedNoteHeadingBlankLine),
            "Damaged note CRLF blank line between heading and metadata was dropped:\n\(notesRendered.debugDescription)"
        )
        XCTAssertTrue(
            notesRendered.contains(damagedNoteMetaGap),
            "Damaged note multiple CRLF blank lines after heading/comment were dropped:\n\(notesRendered.debugDescription)"
        )
        XCTAssertEqual(NotesDocument.parse(notesRendered).render(), notesRendered, "Notes round-trip must be idempotent")

        // 3. Words: CRLF blank line between damaged word heading and metadata, plus whitespace-only line after heading.
        let damagedWordHeadingBlankLine = "## laconic\r\n\r\n<!-- reader {\"id\":\"w_bad\", broken -->\r\nBrief.\r\n"
        let wordsInput = """
        ---
        reader: words
        version: 1
        document: essay.pdf
        fingerprint: sha256:abc
        ---

        # Words · essay

        ## lucid
        <!-- reader {"id":"w_lucid","learned":false} -->
        Clear.

        """ + damagedWordHeadingBlankLine
        var wordsDoc = WordsDocument.parse(wordsInput)
        XCTAssertEqual(wordsDoc.words.map(\.id), ["w_lucid"])
        wordsDoc.words[0].learned = true
        let wordsRendered = wordsDoc.render()
        XCTAssertTrue(
            wordsRendered.contains(damagedWordHeadingBlankLine),
            "Damaged word CRLF blank line between heading and metadata was dropped:\n\(wordsRendered.debugDescription)"
        )
        XCTAssertEqual(WordsDocument.parse(wordsRendered).render(), wordsRendered, "Words round-trip must be idempotent")

        // 4. Marks: CRLF blank line between damaged mark heading and metadata, including same heading as a valid mark.
        let damagedMarkHeadingBlankLine = "## a\r\n\r\n<!-- reader {\"symbol\":\"a\", broken -->\r\n> Colliding mark\r\n\r\np. 2\r\n"
        let damagedMarkSecond = "## b\r\n\r\n \t\r\n<!-- reader {\"symbol\":\"b\", broken -->\r\n> Second mark\r\n"
        let marksInput = """
        ---
        reader: marks
        version: 1
        document: essay.pdf
        fingerprint: sha256:abc
        ---

        # Marks · essay

        ## a
        <!-- reader {"id":"m_a","page":1,"quote":"valid","scope":"local","setAt":"2026-11-15T00:00:00Z","symbol":"a"} -->
        > valid

        p. 1

        """ + damagedMarkHeadingBlankLine + "\r\n" + damagedMarkSecond
        var marksDoc = MarksDocument.parse(marksInput, forcedScope: .local)
        XCTAssertEqual(marksDoc.marks.map(\.id), ["m_a"])
        marksDoc.marks[0].position.page = 9
        let marksRendered = marksDoc.render()
        XCTAssertTrue(
            marksRendered.contains(damagedMarkHeadingBlankLine),
            "Damaged mark CRLF blank line between heading and metadata was dropped:\n\(marksRendered.debugDescription)"
        )
        XCTAssertTrue(
            marksRendered.contains(damagedMarkSecond),
            "Damaged mark leading CRLF + whitespace-only line was dropped:\n\(marksRendered.debugDescription)"
        )
        XCTAssertEqual(MarksDocument.parse(marksRendered, forcedScope: .local).render(), marksRendered, "Marks round-trip must be idempotent")
    }

    func testPropertyRoundTripPreservesLineEndingsAndTrailingBlankLinesAcrossAllFourSidecarFiles() {
        let headingEndings = ["\n", "\r\n"]
        let leadingGaps = ["", "\n", "\r\n", "\r\n\r\n"]
        let trailingEndings = [
            "",
            "\n",
            "\r\n",
            "\n\n",
            "\r\n\r\n",
            "\r\n\n",
            "\n\r\n",
            "\r\n\r\n\r\n",
            "\r\n \t\r\n",
            "\r\n \t\r\n\r\n",
        ]

        let highlightsPrefix = "---\nreader: highlights\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Highlights · essay\n\n## p. 5\n<!-- reader {\"color\":1,\"id\":\"h_good\",\"page\":5,\"prefix\":\"\",\"quote\":\"Valid\",\"suffix\":\"\"} -->\n> Valid\n\n"
        let notesPrefix = "---\nreader: notes\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Notes · essay\n\n## p. 5\n<!-- reader {\"id\":\"n_good\",\"page\":5,\"prefix\":\"\",\"quote\":\"Valid\",\"suffix\":\"\"} -->\n> Valid\n\nOriginal.\n\n"
        let wordsPrefix = "---\nreader: words\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Words · essay\n\n## lucid\n<!-- reader {\"id\":\"w_lucid\",\"learned\":false} -->\nClear.\n\n"
        let marksPrefix = "---\nreader: marks\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Marks · essay\n\n## a\n<!-- reader {\"id\":\"m_a\",\"page\":1,\"quote\":\"valid\",\"scope\":\"local\",\"setAt\":\"2026-11-15T00:00:00Z\",\"symbol\":\"a\"} -->\n> valid\n\np. 1\n\n"

        for headingEnding in headingEndings {
            for gap in leadingGaps {
                for ending in trailingEndings {
                    let desc = "heading=\(headingEnding.debugDescription) gap=\(gap.debugDescription) ending=\(ending.debugDescription)"

                    // 1. Highlights (malformed comment + invalid color)
                    let damagedHighlight = "## p. 5\(headingEnding)\(gap)<!-- reader {\"id\":\"h_bad\", broken -->\(headingEnding)> Broken highlight\(ending)"
                    var hDoc = HighlightsDocument.parse(highlightsPrefix + damagedHighlight)
                    XCTAssertEqual(hDoc.highlights.count, 1, desc)
                    hDoc.highlights[0].color = 4
                    let hRendered = hDoc.render()
                    XCTAssertTrue(hRendered.hasSuffix(damagedHighlight), "Highlights lost bytes (\(desc)): tail=\(String(hRendered.suffix(40)).debugDescription)")
                    XCTAssertEqual(HighlightsDocument.parse(hRendered).render(), hRendered, "Highlights not idempotent (\(desc))")

                    let invalidColorHighlight = "## p. 5\(headingEnding)\(gap)<!-- reader {\"color\":99,\"id\":\"h_col\",\"page\":5,\"prefix\":\"\",\"quote\":\"Bad color\",\"suffix\":\"\"} -->\(headingEnding)> Bad color\(ending)"
                    var hColDoc = HighlightsDocument.parse(highlightsPrefix + invalidColorHighlight)
                    hColDoc.highlights[0].color = 3
                    let hColRendered = hColDoc.render()
                    XCTAssertTrue(hColRendered.hasSuffix(invalidColorHighlight), "Invalid-color highlight lost bytes (\(desc)): tail=\(String(hColRendered.suffix(40)).debugDescription)")
                    XCTAssertEqual(HighlightsDocument.parse(hColRendered).render(), hColRendered, "Invalid-color highlight not idempotent (\(desc))")

                    // 2. Notes
                    let damagedNote = "## p. 5\(headingEnding)\(gap)<!-- reader {\"id\":\"n_bad\", broken -->\(headingEnding)> Broken quote\(headingEnding)\(headingEnding)Broken body\(ending)"
                    var nDoc = NotesDocument.parse(notesPrefix + damagedNote)
                    XCTAssertEqual(nDoc.notes.count, 1, desc)
                    nDoc.notes[0].body = "Updated."
                    let nRendered = nDoc.render()
                    XCTAssertTrue(nRendered.hasSuffix(damagedNote), "Notes lost bytes (\(desc)): tail=\(String(nRendered.suffix(40)).debugDescription)")
                    XCTAssertEqual(NotesDocument.parse(nRendered).render(), nRendered, "Notes not idempotent (\(desc))")

                    // 3. Words (damaged word section)
                    let damagedWord = "## laconic\(headingEnding)\(gap)<!-- reader {\"id\":\"w_bad\", broken -->\(headingEnding)Brief.\(ending)"
                    var wDoc = WordsDocument.parse(wordsPrefix + damagedWord)
                    XCTAssertEqual(wDoc.words.count, 1, desc)
                    wDoc.words[0].learned = true
                    let wRendered = wDoc.render()
                    XCTAssertTrue(wRendered.hasSuffix(damagedWord), "Words lost bytes (\(desc)): tail=\(String(wRendered.suffix(40)).debugDescription)")
                    XCTAssertEqual(WordsDocument.parse(wRendered).render(), wRendered, "Words not idempotent (\(desc))")

                    // 4. Marks (damaged mark section, colliding heading "## a")
                    let damagedMark = "## a\(headingEnding)\(gap)<!-- reader {\"symbol\":\"a\", broken -->\(headingEnding)> Broken mark\(ending)"
                    var mDoc = MarksDocument.parse(marksPrefix + damagedMark, forcedScope: .local)
                    XCTAssertEqual(mDoc.marks.count, 1, desc)
                    mDoc.marks[0].position.page = 9
                    let mRendered = mDoc.render()
                    XCTAssertTrue(mRendered.hasSuffix(damagedMark), "Marks lost bytes (\(desc)): tail=\(String(mRendered.suffix(40)).debugDescription)")
                    XCTAssertEqual(MarksDocument.parse(mRendered, forcedScope: .local).render(), mRendered, "Marks not idempotent (\(desc))")
                }
            }
        }

        // Also check same-heading trailing damaged highlight (probe65 case), damaged word sighting at EOF inside a valid word, and heading-less blocks at EOF across all 4 files.
        for ending in trailingEndings {
            let sameHeadingHighlight = "<!-- reader {\"id\":\"h_bad\", broken -->\r\n> Broken highlight" + ending
            var hSameDoc = HighlightsDocument.parse(highlightsPrefix + sameHeadingHighlight)
            XCTAssertEqual(hSameDoc.highlights.count, 1)
            hSameDoc.highlights[0].color = 4
            let hSameRendered = hSameDoc.render()
            XCTAssertTrue(hSameRendered.hasSuffix(sameHeadingHighlight), "Same-heading highlight at EOF lost bytes (ending=\(ending.debugDescription)): tail=\(String(hSameRendered.suffix(40)).debugDescription)")
            XCTAssertEqual(HighlightsDocument.parse(hSameRendered).render(), hSameRendered)

            let sameHeadingNote = "<!-- reader {\"id\":\"n_bad\", broken -->\r\n> Broken quote\r\n\r\nBroken body" + ending
            var nSameDoc = NotesDocument.parse(notesPrefix + sameHeadingNote)
            XCTAssertEqual(nSameDoc.notes.count, 1)
            nSameDoc.notes[0].body = "Updated."
            let nSameRendered = nSameDoc.render()
            XCTAssertTrue(nSameRendered.hasSuffix(sameHeadingNote), "Same-heading note at EOF lost bytes (ending=\(ending.debugDescription)): tail=\(String(nSameRendered.suffix(40)).debugDescription)")
            XCTAssertEqual(NotesDocument.parse(nSameRendered).render(), nSameRendered)

            let sameHeadingMark = "<!-- reader {\"symbol\":\"a\", broken -->" + ending
            var mSameDoc = MarksDocument.parse(marksPrefix + sameHeadingMark, forcedScope: .local)
            XCTAssertEqual(mSameDoc.marks.count, 1)
            mSameDoc.marks[0].position.page = 9
            let mSameRendered = mSameDoc.render()
            XCTAssertTrue(mSameRendered.hasSuffix(sameHeadingMark), "Same-heading mark at EOF lost bytes (ending=\(ending.debugDescription)): tail=\(String(mSameRendered.suffix(40)).debugDescription)")
            XCTAssertEqual(MarksDocument.parse(mSameRendered, forcedScope: .local).render(), mSameRendered)

            let damagedSighting = "- p. 2 · \"broken\"\r\n  <!-- reader {bad sighting -->" + ending
            var wDoc = WordsDocument.parse(wordsPrefix + damagedSighting)
            wDoc.words[0].learned = true
            let wRendered = wDoc.render()
            XCTAssertTrue(wRendered.hasSuffix(damagedSighting), "Word sighting at EOF lost bytes (ending=\(ending.debugDescription)): tail=\(String(wRendered.suffix(40)).debugDescription)")
            XCTAssertEqual(WordsDocument.parse(wRendered).render(), wRendered)

            let bareBlock = "Handwritten bare block" + ending
            let nBare = NotesDocument.parse("---\nreader: notes\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Notes · essay\n\n" + bareBlock).render()
            XCTAssertTrue(nBare.hasSuffix(bareBlock), "Heading-less note at EOF lost bytes (ending=\(ending.debugDescription))")
            XCTAssertEqual(NotesDocument.parse(nBare).render(), nBare)

            let hBare = HighlightsDocument.parse("---\nreader: highlights\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Highlights · essay\n\n" + bareBlock).render()
            XCTAssertTrue(hBare.hasSuffix(bareBlock), "Heading-less highlight at EOF lost bytes (ending=\(ending.debugDescription))")
            XCTAssertEqual(HighlightsDocument.parse(hBare).render(), hBare)

            let wBare = WordsDocument.parse("---\nreader: words\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Words · essay\n\n" + bareBlock).render()
            XCTAssertTrue(wBare.hasSuffix(bareBlock), "Heading-less word at EOF lost bytes (ending=\(ending.debugDescription))")
            XCTAssertEqual(WordsDocument.parse(wBare).render(), wBare)

            let mBare = MarksDocument.parse("---\nreader: marks\nversion: 1\ndocument: essay.pdf\nfingerprint: sha256:abc\n---\n\n# Marks · essay\n\n" + bareBlock, forcedScope: .local).render()
            XCTAssertTrue(mBare.hasSuffix(bareBlock), "Heading-less mark at EOF lost bytes (ending=\(ending.debugDescription))")
            XCTAssertEqual(MarksDocument.parse(mBare, forcedScope: .local).render(), mBare)
        }
    }

    func testPreservedBlankLinesSurviveReorderingInsertAndDeleteAcrossAllFourSidecarFiles() {
        let trailingVariants = ["\n", "\r\n", "\n\n", "\r\n\r\n", "\n\n\n", "\r\n\r\n\r\n", "\r\n \t\r\n\r\n"]

        for ending in trailingVariants {
            let desc = "ending=\(ending.debugDescription)"

            // 1. Words: valid ## zulu before valid ## lucid ending with malformed sighting + trailing blank lines.
            // Save 1 reorders lucid before zulu; save 2 must match save 1 byte-for-byte, and deleting zulu must keep exact bytes.
            let damagedSighting = "<!-- reader {bad sighting -->" + ending
            let wordsReorderedInput = """
            ---
            reader: words
            version: 1
            document: essay.pdf
            fingerprint: sha256:abc
            ---

            # Words · essay

            ## zulu
            <!-- reader {"id":"w_zulu","learned":false} -->
            Last.

            ## lucid
            <!-- reader {"id":"w_lucid","learned":false} -->
            Clear.

            """ + damagedSighting
            let wSave1 = WordsDocument.parse(wordsReorderedInput).render()
            let wSave2 = WordsDocument.parse(wSave1).render()
            XCTAssertEqual(wSave2, wSave1, "Words reorder save1 != save2 (\(desc))")
            XCTAssertTrue(wSave1.contains(damagedSighting), "Words reorder lost sighting bytes (\(desc))")

            // Deleting zulu moves lucid back to EOF without losing trailing blank lines.
            var wAfterDelete = WordsDocument.parse(wSave1)
            wAfterDelete.words.removeAll { $0.id == "w_zulu" }
            let wDeleted1 = wAfterDelete.render()
            XCTAssertTrue(wDeleted1.hasSuffix(damagedSighting), "Words delete lost sighting bytes at EOF (\(desc))")
            XCTAssertEqual(WordsDocument.parse(wDeleted1).render(), wDeleted1, "Words delete not idempotent (\(desc))")

            // Damaged word section before a valid word (reordered to EOF on save 1), plus insert of another damaged word after it.
            let damagedWord = "## brokenword\r\n<!-- reader {bad word -->\r\nDef." + ending
            let wordsSectionInput = """
            ---
            reader: words
            version: 1
            document: essay.pdf
            fingerprint: sha256:abc
            ---

            # Words · essay

            """ + damagedWord + "\n## lucid\n<!-- reader {\"id\":\"w_lucid\",\"learned\":false} -->\nClear.\n"
            let ws1 = WordsDocument.parse(wordsSectionInput).render()
            let ws2 = WordsDocument.parse(ws1).render()
            XCTAssertEqual(ws2, ws1, "Words damaged section reorder save1 != save2 (\(desc))")
            XCTAssertTrue(ws1.hasSuffix(damagedWord), "Words damaged section lost bytes (\(desc))")

            // 2. Highlights: damaged block mid-file before valid highlight (moves to EOF on save 1), then insert new damaged block after it.
            let damagedHighlight = "## p. 9\r\n<!-- reader {bad hl -->\r\n> Broken highlight" + ending
            let hlInput = """
            ---
            reader: highlights
            version: 1
            document: essay.pdf
            fingerprint: sha256:abc
            ---

            # Highlights · essay

            """ + damagedHighlight + "\n## p. 1\n<!-- reader {\"color\":1,\"id\":\"h_1\",\"page\":1,\"prefix\":\"\",\"quote\":\"One\",\"suffix\":\"\"} -->\n> One\n"
            let hSave1 = HighlightsDocument.parse(hlInput).render()
            let hSave2 = HighlightsDocument.parse(hSave1).render()
            XCTAssertEqual(hSave2, hSave1, "Highlights reorder save1 != save2 (\(desc))")
            XCTAssertTrue(hSave1.hasSuffix(damagedHighlight), "Highlights reorder lost bytes (\(desc))")
            // Insert another damaged block after it so it moves from EOF back to mid-file.
            let hWithTrailing = hSave1 + "\n## p. 10\n> Tail\n"
            let hIns1 = HighlightsDocument.parse(hWithTrailing).render()
            let hIns2 = HighlightsDocument.parse(hIns1).render()
            XCTAssertEqual(hIns2, hIns1, "Highlights insert save1 != save2 (\(desc))")
            XCTAssertTrue(hIns1.contains(damagedHighlight), "Highlights insert lost bytes (\(desc))")

            // 3. Notes: damaged note mid-file before valid note (reorders to EOF), then insert trailing block and delete valid note.
            let damagedNote = "## p. 9\r\n<!-- reader {bad note -->\r\n> Q\r\n\r\nBody" + ending
            let noteInput = """
            ---
            reader: notes
            version: 1
            document: essay.pdf
            fingerprint: sha256:abc
            ---

            # Notes · essay

            """ + damagedNote + "\n## p. 1\n<!-- reader {\"id\":\"n_1\",\"page\":1,\"prefix\":\"\",\"quote\":\"One\",\"suffix\":\"\"} -->\n> One\n\nValid.\n"
            let nSave1 = NotesDocument.parse(noteInput).render()
            let nSave2 = NotesDocument.parse(nSave1).render()
            XCTAssertEqual(nSave2, nSave1, "Notes reorder save1 != save2 (\(desc))")
            XCTAssertTrue(nSave1.hasSuffix(damagedNote), "Notes reorder lost bytes (\(desc))")
            let nWithTrailing = nSave1 + "\n## p. 10\n> Tail\n"
            let nIns1 = NotesDocument.parse(nWithTrailing).render()
            let nIns2 = NotesDocument.parse(nIns1).render()
            XCTAssertEqual(nIns2, nIns1, "Notes insert save1 != save2 (\(desc))")
            XCTAssertTrue(nIns1.contains(damagedNote), "Notes insert lost bytes (\(desc))")

            // 4. Marks: damaged mark section before valid mark (reorders to EOF), plus insert trailing block and delete valid mark.
            let damagedMark = "## z\r\n<!-- reader {bad mark -->\r\n> Broken mark" + ending
            let markInput = """
            ---
            reader: marks
            version: 1
            document: essay.pdf
            fingerprint: sha256:abc
            ---

            # Marks · essay

            """ + damagedMark + "\n## a\n<!-- reader {\"id\":\"m_a\",\"page\":1,\"quote\":\"valid\",\"scope\":\"local\",\"setAt\":\"2026-11-15T00:00:00Z\",\"symbol\":\"a\"} -->\n> valid\n\np. 1\n"
            let mSave1 = MarksDocument.parse(markInput, forcedScope: .local).render()
            let mSave2 = MarksDocument.parse(mSave1, forcedScope: .local).render()
            XCTAssertEqual(mSave2, mSave1, "Marks reorder save1 != save2 (\(desc))")
            XCTAssertTrue(mSave1.hasSuffix(damagedMark), "Marks reorder lost bytes (\(desc))")
            let mWithTrailing = mSave1 + "\n## y\n<!-- reader {bad tail -->\n"
            let mIns1 = MarksDocument.parse(mWithTrailing, forcedScope: .local).render()
            let mIns2 = MarksDocument.parse(mIns1, forcedScope: .local).render()
            XCTAssertEqual(mIns2, mIns1, "Marks insert save1 != save2 (\(desc))")
            XCTAssertTrue(mIns1.contains(damagedMark), "Marks insert lost bytes (\(desc))")
        }
    }
}
