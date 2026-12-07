import Foundation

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
