import Foundation
import ReaderCore

public struct BookSyncSnapshot: Sendable {
    public var fileURL: URL
    public var fileData: Data
    public var format: String
    public var title: String
    public var docId: String?
    public var highlights: [HighlightEntry]
    public var notes: [NoteEntry]
    public var words: [WordEntry]
    public var isPDF: Bool
    public var page: Int?
    public var pdfPoint: (x: Double, y: Double)?
    public var cfi: String?

    public init(
        fileURL: URL,
        fileData: Data,
        format: String,
        title: String,
        docId: String?,
        highlights: [HighlightEntry],
        notes: [NoteEntry],
        words: [WordEntry],
        isPDF: Bool,
        page: Int?,
        pdfPoint: (x: Double, y: Double)?,
        cfi: String?
    ) {
        self.fileURL = fileURL
        self.fileData = fileData
        self.format = format
        self.title = title
        self.docId = docId
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.isPDF = isPDF
        self.page = page
        self.pdfPoint = pdfPoint
        self.cfi = cfi
    }

    public var sha256: String { SHA256.hex(fileData) }
    public var fingerprint: String { SHA256.fingerprint(fileData) }
}

public protocol SyncVaultWriting: AnyObject {
    /// Project accepted records into the Mac vault. Must never write conflict-copy files.
    func applyAcceptedRecords(_ records: [RecordEnvelope], vaultRoot: URL?) throws
}
