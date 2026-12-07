import CZLIB
import Foundation
import ReaderModels

public struct ZipEntry: Equatable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public enum ZipError: LocalizedError, Equatable, CustomStringConvertible {
    case truncated
    case signature
    case inflate(Int32)
    case deflate(Int32)
    case unsafePath(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case .truncated: return "The ZIP archive is truncated."
        case .signature: return "The ZIP signature is missing."
        case .inflate(let code): return "Could not inflate a ZIP entry (\(code))."
        case .deflate(let code): return "Could not deflate a ZIP entry (\(code))."
        case .unsafePath(let path): return "Refusing to extract \(path)."
        case .unsupported(let message): return message
        }
    }

    public var errorDescription: String? { description }
    public var failureReason: String? { description }
}

public enum ZipArchive {
    private static let maxInflateBytes = 256 * 1024 * 1024

    public static func read(_ rawData: Data) throws -> [ZipEntry] {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let directory = try centralDirectory(data)
        var entries: [ZipEntry] = []
        entries.reserveCapacity(directory.count)
        for item in directory {
            let local = try localHeader(data, offset: item.offset)
            let (payloadEnd, overflow) = local.dataStart.addingReportingOverflow(item.compressedSize)
            guard !overflow, item.compressedSize >= 0, payloadEnd <= data.count else {
                throw ZipError.truncated
            }
            let payload = data.subdata(in: local.dataStart..<payloadEnd)
            let bytes: Data
            switch item.method {
            case 0:
                bytes = payload
            case 8:
                bytes = try inflateRaw(payload, expected: item.uncompressedSize)
            default:
                throw ZipError.unsupported("ZIP method \(item.method) is not supported.")
            }
            entries.append(ZipEntry(name: item.name, data: bytes))
        }
        return entries
    }

    public static func extract(_ data: Data, to directory: String, fs: FileSystem) throws {
        let entries = try read(data)
        try fs.createDirectory(directory)
        for entry in entries {
            if entry.name.hasSuffix("/") { continue }
            try assertSafe(entry.name)
            let path = Paths.join(directory, entry.name)
            try fs.createDirectory(Paths.parent(path))
            try fs.write(path, entry.data)
        }
    }

    private struct Item {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var offset: Int
    }

    private static func centralDirectory(_ data: Data) throws -> [Item] {
        guard let eocd = findEOCD(data) else { throw ZipError.signature }
        guard eocd >= 0, eocd + 22 <= data.count else { throw ZipError.truncated }
        let count = Int(readU16(data, eocd + 10))
        let offset = Int(readU32(data, eocd + 16))
        guard offset >= 0, offset <= data.count else { throw ZipError.truncated }
        var cursor = offset
        var items: [Item] = []
        items.reserveCapacity(min(count, 4096))
        for _ in 0..<count {
            guard cursor >= 0, cursor + 46 <= data.count else { throw ZipError.truncated }
            guard readU32(data, cursor) == 0x02014b50 else { throw ZipError.signature }
            let method = readU16(data, cursor + 10)
            let compressed = Int(readU32(data, cursor + 20))
            let uncompressed = Int(readU32(data, cursor + 24))
            let nameLength = Int(readU16(data, cursor + 28))
            let extraLength = Int(readU16(data, cursor + 30))
            let commentLength = Int(readU16(data, cursor + 32))
            let local = Int(readU32(data, cursor + 42))
            let nameStart = cursor + 46
            let (nameEnd, o1) = nameStart.addingReportingOverflow(nameLength)
            let (afterExtra, o2) = nameEnd.addingReportingOverflow(extraLength)
            let (nextCursor, o3) = afterExtra.addingReportingOverflow(commentLength)
            guard !o1, !o2, !o3, nameEnd <= data.count, nextCursor <= data.count else {
                throw ZipError.truncated
            }
            let name = String(data: data.subdata(in: nameStart..<nameEnd), encoding: .utf8) ?? ""
            items.append(Item(name: name, method: method, compressedSize: compressed, uncompressedSize: uncompressed, offset: local))
            cursor = nextCursor
        }
        return items
    }

    private static func localHeader(_ data: Data, offset: Int) throws -> (dataStart: Int, method: UInt16) {
        guard offset >= 0, offset + 30 <= data.count else { throw ZipError.truncated }
        guard readU32(data, offset) == 0x04034b50 else { throw ZipError.signature }
        let method = readU16(data, offset + 8)
        let nameLength = Int(readU16(data, offset + 26))
        let extraLength = Int(readU16(data, offset + 28))
        let (headerSize, o1) = (30 + nameLength).addingReportingOverflow(extraLength)
        let (start, o2) = offset.addingReportingOverflow(headerSize)
        guard !o1, !o2, start <= data.count else { throw ZipError.truncated }
        return (start, method)
    }

    private static func findEOCD(_ data: Data) -> Int? {
        let minimum = 22
        if data.count < minimum { return nil }
        let limit = min(data.count, minimum + 65_535)
        var offset = data.count - minimum
        let start = data.count - limit
        while offset >= start {
            if readU32(data, offset) == 0x06054b50 { return offset }
            if offset == 0 { break }
            offset -= 1
        }
        return nil
    }

    private static func assertSafe(_ name: String) throws {
        if name.isEmpty || name.hasPrefix("/") || name.contains("\\") || name.contains("\0") {
            throw ZipError.unsafePath(name)
        }
        if name.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            throw ZipError.unsafePath(name)
        }
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func inflateRaw(_ data: Data, expected: Int) throws -> Data {
        var stream = z_stream()
        let version = zlibVersion()
        let size = Int32(MemoryLayout<z_stream>.size)
        let status = inflateInit2_(&stream, -15, version, size)
        guard status == Z_OK else { throw ZipError.inflate(status) }
        defer { inflateEnd(&stream) }
        return try data.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: Bytef.self).baseAddress
            stream.next_in = UnsafeMutablePointer(mutating: input)
            stream.avail_in = uInt(data.count)
            let capped = min(max(expected, data.count * 2 + 64), max(data.count * 8, 65_536))
            let initialCapacity = min(capped, maxInflateBytes)
            var output = Data(count: initialCapacity)
            var produced = 0
            var code: Int32 = Z_OK
            while code != Z_STREAM_END {
                if produced == output.count {
                    if output.count >= maxInflateBytes {
                        throw ZipError.unsupported("ZIP entry exceeds maximum supported size.")
                    }
                    let grow = min(output.count, maxInflateBytes - output.count)
                    output.append(Data(count: max(grow, 64)))
                }
                let capacity = output.count
                let written: Int = try output.withUnsafeMutableBytes { outRaw in
                    let base = outRaw.bindMemory(to: Bytef.self).baseAddress!
                    stream.next_out = base.advanced(by: produced)
                    stream.avail_out = uInt(capacity - produced)
                    code = CZLIB.inflate(&stream, Z_NO_FLUSH)
                    if code == Z_BUF_ERROR && stream.avail_out == 0 {
                        return capacity - produced
                    }
                    if code != Z_OK && code != Z_STREAM_END {
                        throw ZipError.inflate(code)
                    }
                    return (capacity - produced) - Int(stream.avail_out)
                }
                produced += written
                if produced > maxInflateBytes {
                    throw ZipError.unsupported("ZIP entry exceeds maximum supported size.")
                }
                if stream.avail_in == 0 && code == Z_OK && stream.avail_out != 0 && written == 0 {
                    break
                }
            }
            output.removeSubrange(produced..<output.count)
            return output
        }
    }
}
