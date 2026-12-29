import AppKit
import PDFKit
import ReaderCore

/// What the home window shows: the shelf, the notes from every book, and what a search finds.
@MainActor
final class HomeModel: ObservableObject {
    enum Place: Hashable { case library, notes }

    struct Found {
        var notes: [EarlierNote] = []
        var books: [LibraryEntry] = []
        var lines: [BookLine] = []
        /// Books are still being read through.
        var reading = false

        var isEmpty: Bool { notes.isEmpty && books.isEmpty && lines.isEmpty }
    }

    @Published var place = Place.library
    @Published var query = "" { didSet { if query != oldValue { search() } } }
    @Published private(set) var books: [LibraryEntry] = []
    @Published private(set) var notes: [EarlierNote] = []
    @Published private(set) var ideas: [NoteIdea] = []
    @Published private(set) var found = Found()
    @Published private(set) var dueReviewCount = 0
    /// Nothing is said about an empty library until it has been looked at.
    @Published private(set) var loaded = false
    /// Raised by Find.
    @Published var searchFocus = 0

    private var searching: Task<Void, Never>?

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Reads the shelf and the notes again. Files can change while the window is behind a book.
    func refresh() async {
        // The book behind this window is still open, so its place has not been written down yet.
        NSApp.orderedWindows.lazy.compactMap { $0.windowController as? ReaderWindowController }.first?.rememberPlaces()
        await refreshShelf()
        guard !Task.isCancelled else { return }
        let all = await withCheckedContinuation { reply in NoteShelf.shared.all { reply.resume(returning: $0) } }
        guard !Task.isCancelled, all != notes else { return }
        let grouped = await Task.detached(priority: .userInitiated) { NoteIdeas.group(all) }.value
        notes = all
        ideas = grouped
        if isSearching { search() }
    }

    /// Another device may have gone on in a book since.
    func refreshShelf() async {
        let index = await Task.detached(priority: .userInitiated) { LibraryIndexRepository.shared.load() }.value
        let elsewhere = SyncController.shared.placesElsewhere(in: index.documents.map(\.fingerprint))
        let shelf = await Task.detached(priority: .userInitiated) { index.shelf(fs: AppEnvironment.current.fs, elsewhere: elsewhere) }.value
        let due = await Task.detached(priority: .userInitiated) {
            LibraryLearningIndex.loadAllDueItems(index: index, now: Date().timeIntervalSince1970, fs: AppEnvironment.current.fs).count
        }.value
        guard !Task.isCancelled else { return }
        if shelf != books { books = shelf }
        dueReviewCount = due
        loaded = true
    }

    /// Notes in the order of the book, one group a book, the last one read first.
    var byBook: [NoteIdea] {
        let groups = Dictionary(grouping: notes, by: \.fingerprint)
        let order = books.map(\.fingerprint)
        return groups.values.map { NoteIdea(name: $0[0].bookTitle, notes: $0.inReadingOrder()) }.sorted {
            (order.firstIndex(of: $0.notes[0].fingerprint) ?? .max, $0.name) < (order.firstIndex(of: $1.notes[0].fingerprint) ?? .max, $1.name)
        }
    }

    func hide(_ entry: LibraryEntry) {
        LibraryIndexRepository.shared.mutate { index, _ in index.hide(fingerprint: entry.fingerprint) }
        books.removeAll { $0.fingerprint == entry.fingerprint }
    }

    /// Notes and titles answer at once. The text of the books follows as each one is read.
    private func search() {
        searching?.cancel()
        guard isSearching else {
            found = Found()
            Task { await LibraryTexts.shared.forget() }
            return
        }
        let query = query, shelf = books
        found = Found(notes: LibrarySearch.notes(query, in: notes), books: shelf.filter { LibrarySearch.matches(query, $0.title) }, reading: true)
        searching = Task { [weak self] in
            // Reading through the books can wait for the end of the word.
            try? await Task.sleep(for: .milliseconds(180))
            var loose: [BookLine] = []
            for entry in shelf {
                guard !Task.isCancelled, let self, self.found.lines.count < 24 else { break }
                let lines = await LibraryTexts.shared.lines(query, in: entry)
                guard !Task.isCancelled else { return }
                loose += lines.filter { !$0.exact }
                let exact = lines.filter(\.exact)
                if !exact.isEmpty { self.found.lines += exact }
            }
            guard !Task.isCancelled, let self else { return }
            if self.found.lines.count < 6 { self.found.lines += loose.prefix(6 - self.found.lines.count) }
            self.found.reading = false
        }
    }
}

/// The text of the books on the shelf, for searching. Kept only while the reader is searching.
actor LibraryTexts {
    static let shared = LibraryTexts()
    private var texts: [String: BookText?] = [:]

    func forget() { texts = [:] }

    func lines(_ query: String, in entry: LibraryEntry) -> [BookLine] {
        guard let text = text(of: entry) else { return [] }
        return LibrarySearch.lines(query, in: text, entry: entry)
    }

    private func text(of entry: LibraryEntry) -> BookText? {
        if let known = texts[entry.fingerprint] { return known }
        let text = read(entry)
        texts[entry.fingerprint] = .some(text)
        return text
    }

    private func read(_ entry: LibraryEntry) -> BookText? {
        let env = AppEnvironment.current
        let caches = env.ensureDirectory(env.paths.caches)
        let kind = BookKind.from(path: entry.bookPath)
        // A Markdown file is small and may have been edited since.
        if kind == .markdown {
            guard let data = try? env.fs.read(entry.bookPath) else { return nil }
            return MarkdownDocumentModel.parse(source: String(decoding: data, as: UTF8.self), fileName: Paths.name(entry.bookPath)).bookText()
        }
        if let cached = BookTextCache.load(caches: caches, fingerprint: entry.fingerprint, fs: env.fs) { return cached }
        guard kind != .html, let data = try? env.fs.read(entry.bookPath) else { return nil }
        let text = kind == .epub ? (try? EPUBBook(data: data))?.bookText() : Self.pdfText(data, title: entry.title)
        if let text { try? BookTextCache.save(text, caches: caches, fingerprint: entry.fingerprint, fs: env.fs) }
        return text
    }

    private static func pdfText(_ data: Data, title: String) -> BookText? {
        guard let document = PDFDocument(data: data), !document.isLocked else { return nil }
        let sections = WordPositionResolver.sectionByPage(outline: ReaderSession.outline(of: document), count: document.pageCount)
        return BookText(title: title, pages: (0..<document.pageCount).map { index in
            autoreleasepool {
                BookPage(marker: "p. \(index + 1)", section: sections[index], text: document.page(at: index)?.string ?? "", page: index + 1)
            }
        })
    }
}

/// Opens a book from the home window, at a place in it if there is one.
@MainActor
enum LibraryOpener {
    static func open(path: String, at position: ReadingPosition? = nil) {
        let url = URL(fileURLWithPath: path)
        if let document = NSDocumentController.shared.document(for: url) as? ReaderDocument, let session = document.session {
            let windows = NSApp.windows.compactMap { $0.windowController as? ReaderWindowController }
            guard let owner = windows.first(where: { $0.readingPanes.contains { $0.session === session } }) else { return document.showWindows() }
            owner.window?.makeKeyAndOrderFront(nil)
            guard let pane = owner.readingPanes.first(where: { $0.session === session }) else { return }
            if let position {
                pane.controller.reveal(position)
            } else if let place = SyncController.shared.placeSince(session) {
                // The library shows where another device went on, and this window is still at the place before.
                session.recordJump(from: pane.controller.currentPosition(), to: place.position)
                pane.controller.reveal(place.position)
                session.showToast("Where you left off on \(place.device)", seconds: 3)
            }
            return
        }
        if let position { MarkOpenQueue.store(path: url.path, position: position) }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    static func openSample() {
        do { open(path: try ReaderSample.prepare().path) } catch { NSApp.presentError(error) }
    }
}
