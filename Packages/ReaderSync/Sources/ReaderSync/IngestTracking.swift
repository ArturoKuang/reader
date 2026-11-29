import Foundation
import ReaderCore

/// A book file's identity on disk, read from its metadata without reading its bytes.
public struct BookFileStamp: Equatable, Sendable {
    public var size: Int
    public var modified: Date
    public var inode: UInt64

    public init(size: Int, modified: Date, inode: UInt64) {
        self.size = size
        self.modified = modified
        self.inode = inode
    }

    /// Nil when the file is missing or its metadata cannot be read.
    public init?(url: URL) {
        let path = url.resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        self.init(size: size, modified: modified, inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
    }
}

/// Everything `SyncEngine.ingest` reads from a snapshot, with the file's bytes
/// replaced by its stamp. Equal signatures mean ingesting again would add nothing.
public struct BookIngestSignature: Equatable, Sendable {
    private let file: BookFileStamp
    private let fileURL: URL
    private let format: String
    private let title: String
    private let docId: String?
    private let highlights: [HighlightEntry]
    private let notes: [NoteEntry]
    private let words: [WordEntry]
    private let isPDF: Bool
    private let page: Int?
    private let pointX: Double?
    private let pointY: Double?
    private let cfi: String?

    /// `snapshot.fileData` is ignored and may be empty.
    public init(file: BookFileStamp, snapshot: BookSyncSnapshot) {
        self.file = file
        fileURL = snapshot.fileURL
        format = snapshot.format
        title = snapshot.title
        docId = snapshot.docId
        highlights = snapshot.highlights
        notes = snapshot.notes
        words = snapshot.words
        isPDF = snapshot.isPDF
        page = snapshot.page
        pointX = snapshot.pdfPoint?.x
        pointY = snapshot.pdfPoint?.y
        cfi = snapshot.cfi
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
