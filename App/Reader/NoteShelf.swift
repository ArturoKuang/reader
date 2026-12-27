import AppKit
import ReaderCore

/// The reader's notes from every book, read when a page first needs them.
final class NoteShelf {
    static let shared = NoteShelf()
    private let queue = DispatchQueue(label: "com.reader.note-shelf", qos: .userInitiated)
    private var entries: [LibraryEntry] = []
    private var stored: [EarlierNote] = []
    /// `stored`, with the newest edits of open books in place of what was saved.
    private var latest: [EarlierNote] = []
    private var loadedAt = Date.distantPast

    /// Other books' files can change under a sync, so they are read again now and then.
    private func refresh() {
        let index = LibraryIndexRepository.shared.load()
        guard index.documents != entries || Date().timeIntervalSince(loadedAt) > 30 else { return }
        entries = index.documents
        stored = NoteLibrary.notes(in: index, fs: AppEnvironment.current.fs)
        loadedAt = Date()
    }

    /// Every note and kept word, on the shelf's own queue.
    private func read(with session: ReaderSession?, then use: @escaping ([EarlierNote]) -> Void) {
        let open = NSDocumentController.shared.documents.compactMap { ($0 as? ReaderDocument)?.session }.filter { $0 !== session }
        let books = ([session].compactMap(\.self) + open).filter { !$0.isClosed }
        let own = books.flatMap(\.earlierNotes)
        let here = Set(books.map(\.fingerprint))
        queue.async { [self] in
            refresh()
            latest = own + stored.filter { !here.contains($0.fingerprint) }
            use(latest)
        }
    }

    func all(with session: ReaderSession? = nil, done: @escaping ([EarlierNote]) -> Void) {
        read(with: session) { notes in DispatchQueue.main.async { done(notes) } }
    }

    func find(for passage: String, in session: ReaderSession, limit: Int = 2, done: @escaping ([RelatedNote]) -> Void) {
        let here = session.fingerprint
        read(with: session) { notes in
            let found = RelatedNotes.find(for: passage, in: notes, here: here, limit: limit)
            DispatchQueue.main.async { done(found) }
        }
    }

    /// The notes on either end of this note's connections.
    func connected(to note: EarlierNote) async -> [EarlierNote] {
        await withCheckedContinuation { reply in
            queue.async { [self] in reply.resume(returning: latest.connected(to: note)) }
        }
    }

    func echoes(in session: ReaderSession, book: BookText, done: @escaping ([NoteEcho]) -> Void) {
        let here = session.fingerprint
        read(with: session) { notes in
            // Reading a whole book takes a moment, and must not hold up the notes beside a selection.
            DispatchQueue.global(qos: .utility).async {
                let written = notes.contains { $0.word == nil }
                let found = written ? NoteEchoes.find(in: NoteEchoes.sentences(in: book), notes: notes, here: here) : []
                DispatchQueue.main.async { done(found) }
            }
        }
    }
}

extension ReaderSession {
    var bookTitle: String { bookURL.deletingPathExtension().lastPathComponent }

    /// Where the reader is, in words: "Struggle for existence", or "Page 62" in a book without chapters.
    var placeName: String {
        let page = isPDF ? "Page \(page)" : nil
        return [sectionTitle == bookTitle ? nil : sectionTitle, page].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// This book's notes and words as the other books see them.
    var earlierNotes: [EarlierNote] {
        NoteLibrary.notes(notes, words: words, book: bookTitle, path: bookURL.path, fingerprint: fingerprint)
    }

    /// Looks again for lines that touch earlier notes, once the reader has paused.
    func refreshEchoes() {
        echoRefresh?.cancel()
        guard bookText != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let bookText = self.bookText else { return }
            NoteShelf.shared.echoes(in: self, book: bookText) { [weak self] found in
                guard let self, found != self.echoes else { return }
                self.echoes = found
                self.publishAnnotationsChanged()
            }
        }
        echoRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Takes a connection out of the note it is written in.
    func disconnect(_ noteID: String, from connection: NoteConnection) {
        guard let note = notes.first(where: { $0.id == noteID }) else { return }
        editAnnotations("Disconnect Notes") {
            let body = NoteText(note.body).toggling(connection).markdown
            AnnotationEdit.updateNoteBody(id: noteID, body: body, now: ISO8601Clock.string(), package: &package)
        }
    }
}
