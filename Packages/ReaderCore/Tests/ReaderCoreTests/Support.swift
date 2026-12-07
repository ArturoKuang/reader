import Foundation
import ReaderCore
import XCTest

final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

func sync<T>(_ work: @escaping () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await work()) }
        catch { box.result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return try box.result!.get()
}

func temporaryDirectory() throws -> String {
    let path = Paths.join(FileManager.default.temporaryDirectory.path, "reader-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

final class MemoryFileSystem: FileSystem {
    enum Node {
        case file(Data)
        case directory
        case link(String)
    }

    private var nodes: [String: Node] = ["/": .directory]
    var readOnly: Set<String> = []

    func exists(_ path: String) -> Bool {
        resolve(path) != nil
    }

    func isDirectory(_ path: String) -> Bool {
        if case .directory = resolve(path) { return true }
        return false
    }

    func isWritable(_ path: String) -> Bool {
        !readOnly.contains(Paths.normalize(path))
    }

    func list(_ path: String) throws -> [String] {
        let directory = Paths.normalize(path)
        guard case .directory = nodes[directory] else { throw ReaderFailure("Not a directory") }
        let prefix = directory == "/" ? "/" : directory + "/"
        var names: Set<String> = []
        for key in nodes.keys where key != directory && key.hasPrefix(prefix) {
            let rest = key.dropFirst(prefix.count)
            if let name = rest.split(separator: "/").first {
                names.insert(String(name))
            }
        }
        return names.sorted()
    }

    func read(_ path: String) throws -> Data {
        guard let node = resolve(path) else { throw ReaderFailure("Missing \(path)") }
        if case .file(let data) = node { return data }
        throw ReaderFailure("Not a file \(path)")
    }

    func write(_ path: String, _ data: Data) throws {
        let normalized = Paths.normalize(path)
        let parent = Paths.parent(normalized)
        if readOnly.contains(parent) { throw ReaderFailure("unwritable") }
        guard case .directory = nodes[parent] else { throw ReaderFailure("No parent \(parent)") }
        nodes[normalized] = .file(data)
    }

    func createDirectory(_ path: String) throws {
        let normalized = Paths.normalize(path)
        var current = ""
        for part in normalized.split(separator: "/") {
            let parent = current.isEmpty ? "/" : current
            current = parent == "/" ? "/" + part : parent + "/" + part
            if let existing = nodes[current] {
                guard case .directory = existing else { throw ReaderFailure("File in the way") }
                continue
            }
            if readOnly.contains(parent) { throw ReaderFailure("unwritable") }
            nodes[current] = .directory
        }
    }

    func remove(_ path: String) throws {
        let normalized = Paths.normalize(path)
        nodes.keys.filter { $0 == normalized || $0.hasPrefix(normalized + "/") }.forEach { nodes[$0] = nil }
    }

    func move(_ from: String, _ to: String) throws {
        let source = Paths.normalize(from)
        let destination = Paths.normalize(to)
        guard nodes[source] != nil else { throw ReaderFailure("Missing \(from)") }
        let keys = nodes.keys.filter { $0 == source || $0.hasPrefix(source + "/") }
        var moving: [String: Node] = [:]
        for key in keys {
            moving[key] = nodes[key]
            nodes[key] = nil
        }
        for (key, node) in moving {
            let suffix = String(key.dropFirst(source.count))
            nodes[destination + suffix] = node
        }
    }

    func symlink(target: String, linkAt: String) throws {
        nodes[Paths.normalize(linkAt)] = .link(target)
    }

    private func resolve(_ path: String) -> Node? {
        let normalized = Paths.normalize(path)
        if case .link(let target) = nodes[normalized] {
            return nodes[Paths.normalize(target)]
        }
        return nodes[normalized]
    }
}

final class FakeTransport: HTTPTransport {
    var request: HTTPRequest?
    var body: String
    init(body: String) { self.body = body }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        self.request = request
        return HTTPResponse(status: 200, body: Data(body.utf8))
    }
}

final class FakeRunner: CommandRunning {
    var invocation: CLIInvocation?
    func cancel() {}
    func run(_ invocation: CLIInvocation, timeout: TimeInterval, onStdout: @escaping (String) -> Void) throws -> CommandResult {
        self.invocation = invocation
        let stdout = "{\"type\":\"result\",\"result\":\"Because they share the same food.\",\"is_error\":false}\n"
        onStdout(stdout)
        return CommandResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false, cancelled: false)
    }
}

// MARK: - Test-only ZIP writer (moved out of production ReaderFormats)

import CZLIB

extension ZipArchive {
    static func write(_ entries: [ZipEntry], compressed: Bool = true) throws -> Data {
        var locals = Data()
        var central = Data()
        var records: [(name: Data, crc: UInt32, compressed: Data, method: UInt16, offset: UInt32, rawSize: UInt32)] = []
        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = entry.data.withUnsafeBytes { raw in
                UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(entry.data.count)))
            }
            let payload: Data
            let method: UInt16
            if compressed, !entry.data.isEmpty, entry.name != "mimetype" {
                payload = try deflateRaw(entry.data)
                method = 8
            } else {
                payload = entry.data
                method = 0
            }
            let offset = UInt32(locals.count)
            records.append((name, crc, payload, method, offset, UInt32(entry.data.count)))
            var lh = Data()
            lh.appendLE32(0x04034b50); lh.appendLE16(20); lh.appendLE16(1 << 11); lh.appendLE16(method)
            lh.appendLE16(0); lh.appendLE16(0); lh.appendLE32(crc); lh.appendLE32(UInt32(payload.count))
            lh.appendLE32(UInt32(entry.data.count)); lh.appendLE16(UInt16(name.count)); lh.appendLE16(0)
            locals.append(lh); locals.append(name); locals.append(payload)
        }
        let centralStart = UInt32(locals.count)
        for rec in records {
            var ch = Data()
            ch.appendLE32(0x02014b50); ch.appendLE16(20); ch.appendLE16(20); ch.appendLE16(1 << 11)
            ch.appendLE16(rec.method); ch.appendLE16(0); ch.appendLE16(0); ch.appendLE32(rec.crc)
            ch.appendLE32(UInt32(rec.compressed.count)); ch.appendLE32(rec.rawSize)
            ch.appendLE16(UInt16(rec.name.count)); ch.appendLE16(0); ch.appendLE16(0)
            ch.appendLE16(0); ch.appendLE16(0); ch.appendLE32(0); ch.appendLE32(rec.offset); ch.append(rec.name)
            central.append(ch)
        }
        var eocd = Data()
        eocd.appendLE32(0x06054b50); eocd.appendLE16(0); eocd.appendLE16(0)
        eocd.appendLE16(UInt16(records.count)); eocd.appendLE16(UInt16(records.count))
        eocd.appendLE32(UInt32(central.count)); eocd.appendLE32(centralStart); eocd.appendLE16(0)
        var archive = Data()
        archive.append(locals); archive.append(central); archive.append(eocd)
        return archive
    }

    private static func deflateRaw(_ data: Data) throws -> Data {
        var stream = z_stream()
        let status = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ZipError.deflate(status) }
        defer { deflateEnd(&stream) }
        return try data.withUnsafeBytes { raw in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            var output = Data(count: max(data.count + 64, 64))
            var produced = 0
            var code: Int32 = Z_OK
            while code != Z_STREAM_END {
                if produced == output.count { output.append(Data(count: max(output.count, 64))) }
                let capacity = output.count
                let written: Int = try output.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress!.advanced(by: produced)
                    stream.avail_out = uInt(capacity - produced)
                    code = CZLIB.deflate(&stream, Z_FINISH)
                    if code == Z_BUF_ERROR && stream.avail_out == 0 { return capacity - produced }
                    if code != Z_OK && code != Z_STREAM_END { throw ZipError.deflate(code) }
                    return (capacity - produced) - Int(stream.avail_out)
                }
                produced += written
            }
            output.removeSubrange(produced..<output.count)
            return output
        }
    }
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) { append(UInt8(v & 0xff)); append(UInt8((v >> 8) & 0xff)) }
    mutating func appendLE32(_ v: UInt32) {
        append(UInt8(v & 0xff)); append(UInt8((v >> 8) & 0xff))
        append(UInt8((v >> 16) & 0xff)); append(UInt8((v >> 24) & 0xff))
    }
}
