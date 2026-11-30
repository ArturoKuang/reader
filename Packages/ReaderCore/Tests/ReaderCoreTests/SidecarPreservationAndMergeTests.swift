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
}
