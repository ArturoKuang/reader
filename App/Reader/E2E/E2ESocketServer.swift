#if READER_E2E
import AppKit
import Darwin
import Foundation
import ReaderCore

/// Debug-only Unix domain socket server for the in-app E2E driver (spec §7.5.2).
/// Binds ONLY when `READER_TEST_MODE=1` AND `READER_E2E_SOCKET` resolves inside `READER_QA_ROOT`.
final class E2ESocketServer {
    static let shared = E2ESocketServer()

    private static let socketEnvKey = "READER_E2E_SOCKET"
    private let stateLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.reader.e2e.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.reader.e2e.client", qos: .userInitiated, attributes: .concurrent)

    private var listenFD: Int32 = -1
    private var boundSocketPath: String?
    private var allowedRootPath: String?
    private var running = false

    private init() {}

    /// Starts the Unix socket server if `READER_TEST_MODE=1` and `READER_E2E_SOCKET` are configured
    /// and validated to stay strictly inside `READER_QA_ROOT`. Fails closed on any violation.
    func startIfConfigured(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let rawSocket = environment[Self.socketEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawSocket.isEmpty else { return }

        guard AppEnvironment.current.isTestMode else {
            fputs("Reader E2E error: \(Self.socketEnvKey) is set, but READER_TEST_MODE=1 is not active; refusing to start driver.\n", stderr)
            fflush(stderr)
            return
        }

        guard let rawRoot = environment[ProcessEnvironmentResolver.qaRootKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRoot.isEmpty,
              rawRoot.hasPrefix("/") else {
            fputs("Reader E2E error: \(Self.socketEnvKey) requires READER_QA_ROOT to be an absolute scratch directory.\n", stderr)
            fflush(stderr)
            return
        }

        guard rawSocket.hasPrefix("/") else {
            fputs("Reader E2E error: \(Self.socketEnvKey) must be an absolute path, got '\(rawSocket)'.\n", stderr)
            fflush(stderr)
            return
        }

        let canonicalRoot = ProcessEnvironmentResolver.canonicalizePath(rawRoot)
        guard ProcessEnvironmentResolver.defaultIsDirectory(canonicalRoot), canonicalRoot != "/" else {
            fputs("Reader E2E error: READER_QA_ROOT '\(canonicalRoot)' is not a valid scratch directory.\n", stderr)
            fflush(stderr)
            return
        }

        let canonicalSocket = ProcessEnvironmentResolver.canonicalizePath(rawSocket)
        guard canonicalSocket != canonicalRoot,
              ProcessEnvironmentResolver.isSameOrDescendant(canonicalSocket, of: canonicalRoot) else {
            fputs("Reader E2E error: \(Self.socketEnvKey) ('\(canonicalSocket)') escapes READER_QA_ROOT ('\(canonicalRoot)'); refusing to bind.\n", stderr)
            fflush(stderr)
            return
        }

        do {
            try startListening(socketPath: canonicalSocket, rootPath: canonicalRoot)
        } catch {
            fputs("Reader E2E error: failed to start socket server at '\(canonicalSocket)': \(error.localizedDescription)\n", stderr)
            fflush(stderr)
        }
    }

    func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        let path = boundSocketPath
        let root = allowedRootPath
        boundSocketPath = nil
        allowedRootPath = nil
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if let path, let root,
           path != root,
           ProcessEnvironmentResolver.isSameOrDescendant(path, of: root) {
            _ = Darwin.unlink(path)
        }
        if wasRunning {
            DispatchQueue.main.async {
                E2EIdleTracker.shared.stop()
            }
        }
    }

    private func startListening(socketPath: String, rootPath: String) throws {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < maxLen else {
            throw NSError(domain: "ReaderE2E", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unix socket path exceeds sun_path limit (\(maxLen - 1) bytes): \(socketPath)",
            ])
        }

        let parent = Paths.parent(socketPath)
        if !parent.isEmpty && parent != "." {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        }

        // Only unlink a stale file if it resolves inside READER_QA_ROOT.
        if FileManager.default.fileExists(atPath: socketPath),
           ProcessEnvironmentResolver.isSameOrDescendant(socketPath, of: rootPath) {
            _ = Darwin.unlink(socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (index, byte) in pathBytes.enumerated() {
                buf[index] = byte
            }
            buf[pathBytes.count] = 0
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        // Restrict socket permissions to owner-only before accepting connections.
        guard Darwin.chmod(socketPath, 0o600) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        stateLock.lock()
        listenFD = fd
        boundSocketPath = socketPath
        allowedRootPath = rootPath
        running = true
        stateLock.unlock()

        DispatchQueue.main.async {
            E2EIdleTracker.shared.start()
        }

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while isRunning() {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                if !isRunning() { break }
                continue
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func isRunning() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private func handleClient(fd: Int32) {
        guard let requestData = readLine(fd: fd), !requestData.isEmpty else {
            Darwin.close(fd)
            return
        }

        let request: E2ERequestEnvelope
        do {
            request = try JSONDecoder().decode(E2ERequestEnvelope.self, from: requestData)
        } catch {
            let reply = E2EResponseEnvelope(
                id: "",
                ok: false,
                result: nil,
                error: E2EWireError(code: "bad_request", message: "Invalid JSON request: \(error.localizedDescription)")
            )
            sendReply(reply, to: fd)
            Darwin.close(fd)
            return
        }

        let isQuit = request.command == "quit"
        let semaphore = DispatchSemaphore(value: 0)
        var capturedResponse: E2EResponseEnvelope?

        E2EDriverRouter.shared.handle(request) { response in
            capturedResponse = response
            semaphore.signal()
        }

        _ = semaphore.wait(timeout: .now() + 30.0)
        let response = capturedResponse ?? E2EResponseEnvelope(
            id: request.id,
            ok: false,
            result: nil,
            error: E2EWireError(code: "timeout", message: "Driver timed out handling '\(request.command)'")
        )
        sendReply(response, to: fd)
        Darwin.close(fd)

        if isQuit && response.ok {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    private func readLine(fd: Int32) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let maxBytes = 4 * 1024 * 1024
        while buffer.count < maxBytes {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received < 0 {
                if errno == EINTR { continue }
                return nil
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
        return buffer.isEmpty ? nil : buffer
    }

    private func sendReply(_ envelope: E2EResponseEnvelope, to fd: Int32) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(envelope) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if written == 0 { return }
                offset += written
            }
        }
    }
}
#endif
