import Darwin
import Foundation
import ReaderCore

/// Unix domain socket implementation of `E2EDriver`.
/// Speaks newline-delimited JSON `{id, command, params}` -> `{id, ok, result, error}`
/// over a `0600`-permissioned Unix stream socket inside the run's scratch directory.
public final class SocketE2EDriver: E2EDriver, @unchecked Sendable {
    public let socketPath: String
    public let requestTimeoutSeconds: Double
    public let verifyPermissions: Bool

    private let lock = NSLock()
    private var nextID: Int = 1
    private var permissionsVerified = false

    public init(
        socketPath: String,
        requestTimeoutSeconds: Double = 15.0,
        verifyPermissions: Bool = true
    ) {
        self.socketPath = socketPath
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.verifyPermissions = verifyPermissions
    }

    public func tree(window: String?) throws -> ElementTreeResult {
        var params: [String: WireJSON] = [:]
        if let window { params["window"] = WireJSON(.string(window)) }
        return try send(.tree, params: params)
    }

    public func press(ref: String) throws -> PressResult {
        try send(.press, params: ["ref": WireJSON(.string(ref))])
    }

    public func click(
        ref: String?,
        point: ElementPoint?,
        window: String?,
        count: Int,
        button: ClickButton
    ) throws -> ClickResult {
        var params: [String: WireJSON] = [
            "count": WireJSON(.number(Double(count))),
            "button": WireJSON(.string(button.rawValue)),
        ]
        if let ref { params["ref"] = WireJSON(.string(ref)) }
        if let point {
            params["point"] = WireJSON(.object([
                "x": .number(point.x),
                "y": .number(point.y),
            ]))
        }
        if let window { params["window"] = WireJSON(.string(window)) }
        return try send(.click, params: params)
    }

    public func key(key: String, modifiers: [KeyModifier]) throws -> KeyResult {
        try send(.key, params: [
            "key": WireJSON(.string(key)),
            "modifiers": WireJSON(.array(modifiers.map { .string($0.rawValue) })),
        ])
    }

    public func text(string: String) throws -> TextResult {
        try send(.text, params: ["string": WireJSON(.string(string))])
    }

    public func menu(path: [String]) throws -> MenuResult {
        try send(.menu, params: ["path": WireJSON(.array(path.map { .string($0) }))])
    }

    public func openBook(path: String) throws -> OpenBookResult {
        try send(.openBook, params: ["path": WireJSON(.string(path))])
    }

    public func openURL(url: String) throws -> OpenURLResult {
        try send(.openURL, params: ["url": WireJSON(.string(url))])
    }

    public func linkVault(path: String) throws -> LinkVaultResult {
        try send(.linkVault, params: ["path": WireJSON(.string(path))])
    }

    public func selectQuote(
        quote: String,
        prefix: String?,
        suffix: String?,
        occurrence: Int?
    ) throws -> SelectQuoteResult {
        var params: [String: WireJSON] = ["quote": WireJSON(.string(quote))]
        if let prefix { params["prefix"] = WireJSON(.string(prefix)) }
        if let suffix { params["suffix"] = WireJSON(.string(suffix)) }
        if let occurrence { params["occurrence"] = WireJSON(.number(Double(occurrence))) }
        return try send(.selectQuote, params: params)
    }

    public func web(script: String, window: String?) throws -> WebQueryResult {
        var params: [String: WireJSON] = ["script": WireJSON(.string(script))]
        if let window { params["window"] = WireJSON(.string(window)) }
        return try send(.web, params: params)
    }

    public func signals(since: Int) throws -> SignalsResult {
        try send(.signals, params: ["since": WireJSON(.number(Double(since)))])
    }

    public func state() throws -> AppState {
        try send(.state, params: [:])
    }

    public func snapshot(window: String?) throws -> SnapshotResult {
        var params: [String: WireJSON] = [:]
        if let window { params["window"] = WireJSON(.string(window)) }
        return try send(.snapshot, params: params)
    }

    public func metrics() throws -> MetricsSnapshot {
        try metrics(timingsOnly: false)
    }

    public func metrics(timingsOnly: Bool) throws -> MetricsSnapshot {
        let params: [String: WireJSON] = timingsOnly ? ["timingsOnly": WireJSON(.bool(true))] : [:]
        return try send(.metrics, params: params)
    }

    public func appearance(mode: AppearanceMode) throws -> AppearanceResult {
        try send(.appearance, params: ["mode": WireJSON(.string(mode.rawValue))])
    }

    public func quit() throws -> QuitResult {
        try send(.quit, params: [:])
    }

    // MARK: - Transport

    private func allocateRequestID() -> String {
        lock.lock()
        defer { lock.unlock() }
        let id = "req-\(nextID)"
        nextID += 1
        return id
    }

    private struct TypedResponseEnvelope<ResultType: Decodable>: Decodable {
        var id: String
        var ok: Bool
        var result: ResultType?
        var error: E2EWireError?
    }

    private func send<ResultType: Decodable>(
        _ command: E2ECommandName,
        params: [String: WireJSON]
    ) throws -> ResultType {
        if verifyPermissions {
            lock.lock()
            let alreadyVerified = permissionsVerified
            lock.unlock()
            if !alreadyVerified {
                try checkSocketPermissions()
                lock.lock()
                permissionsVerified = true
                lock.unlock()
            }
        }
        let reqID = allocateRequestID()
        let envelope = E2ERequestEnvelope(id: reqID, command: command, params: params)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payload = try encoder.encode(envelope)
        payload.append(0x0A) // newline delimiter

        let replyLine = try exchange(payload: payload, command: command.rawValue)
        let decoder = JSONDecoder()
        let response: TypedResponseEnvelope<ResultType>
        do {
            response = try decoder.decode(TypedResponseEnvelope<ResultType>.self, from: replyLine)
        } catch {
            if let fallback = try? decoder.decode(E2EResponseEnvelope.self, from: replyLine) {
                guard fallback.id == reqID else {
                    throw E2EDriverError.mismatchedResponseID(expected: reqID, actual: fallback.id)
                }
                if !fallback.ok {
                    let err = fallback.error ?? E2EWireError(code: "error", message: "Unknown driver error")
                    throw E2EDriverError.remoteError(command: command.rawValue, code: err.code, message: err.message)
                }
            }
            let preview = String(data: replyLine.prefix(240), encoding: .utf8) ?? "<binary>"
            throw E2EDriverError.malformedResponse("Failed to decode result for '\(command.rawValue)': \(error) (\(preview))")
        }

        guard response.id == reqID else {
            throw E2EDriverError.mismatchedResponseID(expected: reqID, actual: response.id)
        }
        guard response.ok else {
            let err = response.error ?? E2EWireError(code: "error", message: "Unknown driver error")
            throw E2EDriverError.remoteError(command: command.rawValue, code: err.code, message: err.message)
        }
        if let result = response.result {
            return result
        }
        do {
            return try decoder.decode(ResultType.self, from: Data("{}".utf8))
        } catch {
            throw E2EDriverError.malformedResponse(
                "Failed to decode result for '\(command.rawValue)': \(error)"
            )
        }
    }

    private func checkSocketPermissions() throws {
        var st = stat()
        guard stat(socketPath, &st) == 0 else {
            throw E2EDriverError.connectionFailed(
                path: socketPath,
                reason: String(cString: strerror(errno))
            )
        }
        let mode = UInt16(st.st_mode & 0o777)
        if (mode & 0o077) != 0 {
            throw E2EDriverError.insecureSocketPermissions(path: socketPath, mode: mode)
        }
    }

    private func exchange(payload: Data, command: String) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw E2EDriverError.connectionFailed(
                path: socketPath,
                reason: "socket(): \(String(cString: strerror(errno)))"
            )
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        try applySocketTimeout(fd: fd)
        try connectUnix(fd: fd, path: socketPath)
        try writeAll(fd: fd, data: payload, command: command)
        return try readLine(fd: fd, command: command)
    }

    private func applySocketTimeout(fd: Int32) throws {
        let wholeSeconds = Int(requestTimeoutSeconds)
        let micros = Int32((requestTimeoutSeconds - Double(wholeSeconds)) * 1_000_000)
        var tv = timeval(tv_sec: wholeSeconds, tv_usec: max(0, micros))
        let len = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, len)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, len)
    }

    private func connectUnix(fd: Int32, path: String) throws {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < maxLen else {
            throw E2EDriverError.invalidSocketPath(path)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (index, byte) in pathBytes.enumerated() {
                buf[index] = byte
            }
            buf[pathBytes.count] = 0
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard rc == 0 else {
            throw E2EDriverError.connectionFailed(
                path: path,
                reason: String(cString: strerror(errno))
            )
        }
    }

    private func writeAll(fd: Int32, data: Data, command: String) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw E2EDriverError.timeout(command: command, timeoutSeconds: requestTimeoutSeconds)
                    }
                    throw E2EDriverError.ioFailed("send(\(command)): \(String(cString: strerror(errno)))")
                }
                if written == 0 {
                    throw E2EDriverError.ioFailed("send(\(command)): connection closed")
                }
                offset += written
            }
        }
    }

    private func readLine(fd: Int32, command: String) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw E2EDriverError.timeout(command: command, timeoutSeconds: requestTimeoutSeconds)
                }
                throw E2EDriverError.ioFailed("recv(\(command)): \(String(cString: strerror(errno)))")
            }
            if received == 0 {
                break
            }
            if let newlineIdx = chunk[0..<received].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<received])
        }
        guard !buffer.isEmpty else {
            throw E2EDriverError.ioFailed("recv(\(command)): EOF before response")
        }
        return buffer
    }
}
