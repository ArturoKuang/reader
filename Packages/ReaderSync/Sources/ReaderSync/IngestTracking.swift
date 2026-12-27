import Foundation
import ReaderCore

/// Everything `SyncEngine.ingest` reads from a snapshot, with the file's bytes
/// replaced by its stamp. Equal signatures mean ingesting again would add nothing.
public struct BookIngestSignature: Equatable, Sendable {
    private let file: BookFileStamp
    private let fileURL: URL
    private let sha256: String
    private let fileSize: Int
    private let format: String
    private let title: String
    private let docId: String?
    private let highlights: [HighlightEntry]
    private let notes: [NoteEntry]
    private let words: [WordEntry]
    private let locator: SyncLocator
    /// Not when it was read, which is always later.
    private let line: String?
    private let section: String?

    /// Never reads the book's bytes.
    public init(file: BookFileStamp, snapshot: BookSyncSnapshot) {
        self.file = file
        fileURL = snapshot.fileURL
        sha256 = snapshot.sha256
        fileSize = snapshot.fileSize
        format = snapshot.format
        title = snapshot.title
        docId = snapshot.docId
        highlights = snapshot.highlights
        notes = snapshot.notes
        words = snapshot.words
        locator = snapshot.locator
        line = snapshot.place?.line
        section = snapshot.place?.section
    }
}

extension SyncEngine {
    /// True when an unchanged book still has to be ingested again: its upload is waiting
    /// for space, or a local change is dirty with nothing left in the outbox to send it.
    public func needsReingest(sha256: String) -> Bool {
        guard let bookId = store.bookId(forSha256: sha256) else { return true }
        if store.waitingBooks().contains(where: { $0.sha256 == sha256 }) { return true }
        let queued = Set(store.outbox().filter { $0.bookId == bookId }.map { "\($0.kind.rawValue)/\($0.recordId)" })
        return store.records(bookId: bookId).contains { $0.dirty && !queued.contains("\($0.kind.rawValue)/\($0.recordId)") }
    }
}
