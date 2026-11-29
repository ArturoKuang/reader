import Darwin
import Foundation
import ReaderCore
@testable import ReaderE2ECore

/// Deterministic clock for unit tests: advances instantly on `sleep` with zero real waiting.
final class VirtualClock: RunnerClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private(set) var sleepCallCount: Int = 0
    private(set) var totalSleptSeconds: Double = 0

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func sleep(seconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        sleepCallCount += 1
        totalSleptSeconds += seconds
        current = current.addingTimeInterval(seconds)
    }
}

/// In-memory fake implementation of `E2EDriver` for deterministic unit testing.
final class FakeE2EDriver: E2EDriver, @unchecked Sendable {
    private let lock = NSLock()
    var recordedCommands: [String] = []
    var recordedKeys: [(key: String, modifiers: [KeyModifier])] = []
    var recordedTexts: [String] = []
    var recordedMenus: [[String]] = []
    var recordedOpenedBooks: [String] = []
    var recordedOpenedURLs: [String] = []
    var recordedLinkedVaults: [String] = []
    var recordedQuotes: [String] = []
    var recordedPresses: [String] = []
    var recordedClicks: [(ref: String?, count: Int, button: ClickButton)] = []

    var treeHandler: ((String?) throws -> ElementTreeResult)?
    var stateHandler: (() throws -> AppState)?
    var signalsHandler: ((Int) throws -> SignalsResult)?
    var webHandler: ((String, String?) throws -> WebQueryResult)?
    var metricsHandler: (() throws -> MetricsSnapshot)?
    var snapshotHandler: ((String?) throws -> SnapshotResult)?
    var selectQuoteHandler: ((String, String?, String?, Int?) throws -> SelectQuoteResult)?
    var openBookHandler: ((String) throws -> OpenBookResult)?

    var currentTree = ElementTreeResult(windows: [
        WindowTree(
            title: "Book.pdf",
            isKey: true,
            frame: ElementRect(x: 0, y: 0, width: 1000, height: 800),
            root: ElementNode(
                ref: "root",
                role: "AXWindow",
                title: "Book.pdf",
                frame: ElementRect(x: 0, y: 0, width: 1000, height: 800),
                children: [
                    ElementNode(
                        ref: "btn-hl-3",
                        role: "AXButton",
                        title: "Blue Highlight",
                        identifier: "highlight-color-3",
                        frame: ElementRect(x: 100, y: 100, width: 40, height: 24)
                    ),
                ]
            )
        ),
    ])
    var currentState = AppState(
        pid: 4242,
        appearance: .light,
        idle: IdleState(settled: true, mainRunLoopIdleMs: 150, webLoading: false, animating: false),
        windows: [WindowInfo(title: "Book.pdf", isKey: true, frame: ElementRect(x: 0, y: 0, width: 1000, height: 800))],
        documents: []
    )
    var signalQueue: [SignalEvent] = []
    var currentMetrics = MetricsSnapshot(
        timings: [TimingMetric(name: "open.cold", durationMs: 42.0)],
        processes: [ProcessFootprint(pid: 4242, name: "Reader", role: "app", footprintBytes: 50 * 1024 * 1024)]
    )
    var webHighlightCount: Int = 0
    var fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).base64EncodedString()

    func emitSignal(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        let nextSeq = (signalQueue.last?.seq ?? 0) + 1
        signalQueue.append(SignalEvent(seq: nextSeq, name: name, timestamp: Double(nextSeq)))
    }

    func tree(window: String?) throws -> ElementTreeResult {
        lock.lock()
        recordedCommands.append("tree")
        let handler = treeHandler
        let fallback = currentTree
        lock.unlock()
        if let handler { return try handler(window) }
        return fallback
    }

    func press(ref: String) throws -> PressResult {
        lock.lock()
        recordedCommands.append("press:\(ref)")
        recordedPresses.append(ref)
        lock.unlock()
        return PressResult(performed: "accessibilityPress")
    }

    func click(ref: String?, point: ElementPoint?, window: String?, count: Int, button: ClickButton) throws -> ClickResult {
        lock.lock()
        recordedCommands.append("click:\(ref ?? "point"):\(count):\(button.rawValue)")
        recordedClicks.append((ref: ref, count: count, button: button))
        lock.unlock()
        return ClickResult(clicked: true)
    }

    func key(key: String, modifiers: [KeyModifier]) throws -> KeyResult {
        lock.lock()
        recordedCommands.append("key:\(key)")
        recordedKeys.append((key: key, modifiers: modifiers))
        lock.unlock()
        return KeyResult(sent: true)
    }

    func text(string: String) throws -> TextResult {
        lock.lock()
        recordedCommands.append("text:\(string)")
        recordedTexts.append(string)
        lock.unlock()
        return TextResult(inserted: true)
    }

    func menu(path: [String]) throws -> MenuResult {
        lock.lock()
        recordedCommands.append("menu:\(path.joined(separator: ">"))")
        recordedMenus.append(path)
        lock.unlock()
        return MenuResult(invoked: true, title: path.last)
    }

    func openBook(path: String) throws -> OpenBookResult {
        lock.lock()
        recordedCommands.append("openBook:\(path)")
        recordedOpenedBooks.append(path)
        let handler = openBookHandler
        lock.unlock()
        if let handler { return try handler(path) }
        return OpenBookResult(opened: true, path: path)
    }

    func openURL(url: String) throws -> OpenURLResult {
        lock.lock()
        recordedCommands.append("openURL:\(url)")
        recordedOpenedURLs.append(url)
        lock.unlock()
        return OpenURLResult(opened: true, url: url)
    }

    func linkVault(path: String) throws -> LinkVaultResult {
        lock.lock()
        recordedCommands.append("linkVault:\(path)")
        recordedLinkedVaults.append(path)
        lock.unlock()
        return LinkVaultResult(linked: true, path: path, notice: "Linked")
    }

    func selectQuote(quote: String, prefix: String?, suffix: String?, occurrence: Int?) throws -> SelectQuoteResult {
        lock.lock()
        recordedCommands.append("selectQuote:\(quote)")
        recordedQuotes.append(quote)
        let handler = selectQuoteHandler
        lock.unlock()
        if let handler { return try handler(quote, prefix, suffix, occurrence) }
        return SelectQuoteResult(selected: true, matchedText: quote, page: 1)
    }

    func web(script: String, window: String?) throws -> WebQueryResult {
        lock.lock()
        recordedCommands.append("web")
        let handler = webHandler
        let hlCount = webHighlightCount
        lock.unlock()
        if let handler { return try handler(script, window) }
        if script.contains("reader-highlight") {
            return WebQueryResult(json: .number(Double(hlCount)))
        }
        return WebQueryResult(json: .bool(true))
    }

    func signals(since: Int) throws -> SignalsResult {
        lock.lock()
        recordedCommands.append("signals:\(since)")
        let handler = signalsHandler
        let queue = signalQueue
        lock.unlock()
        if let handler { return try handler(since) }
        let newer = queue.filter { $0.seq > since }
        return SignalsResult(latestSeq: queue.last?.seq ?? since, signals: newer)
    }

    func state() throws -> AppState {
        lock.lock()
        recordedCommands.append("state")
        let handler = stateHandler
        let fallback = currentState
        lock.unlock()
        if let handler { return try handler() }
        return fallback
    }

    func snapshot(window: String?) throws -> SnapshotResult {
        lock.lock()
        recordedCommands.append("snapshot")
        let handler = snapshotHandler
        let png = fakePNG
        lock.unlock()
        if let handler { return try handler(window) }
        return SnapshotResult(snapshots: [WindowSnapshot(window: window ?? "Book.pdf", pngBase64: png)])
    }

    func metrics() throws -> MetricsSnapshot {
        lock.lock()
        recordedCommands.append("metrics")
        let handler = metricsHandler
        let fallback = currentMetrics
        lock.unlock()
        if let handler { return try handler() }
        return fallback
    }

    func appearance(mode: AppearanceMode) throws -> AppearanceResult {
        lock.lock()
        recordedCommands.append("appearance:\(mode.rawValue)")
        currentState.appearance = mode
        lock.unlock()
        return AppearanceResult(mode: mode)
    }

    func quit() throws -> QuitResult {
        lock.lock()
        recordedCommands.append("quit")
        lock.unlock()
        return QuitResult(quitting: true)
    }
}

final class FakeLeaksRunner: LeaksRunning, @unchecked Sendable {
    var output: String
    var calledPIDs: [Int32] = []

    init(output: String = "Process 4242: 0 leaks for 0 total leaked bytes.\n") {
        self.output = output
    }

    func runLeaks(pid: Int32) throws -> String {
        calledPIDs.append(pid)
        return output
    }
}

/// Uses real temp scratch folders and real SHA-256 book hashing, while injecting `FakeE2EDriver` on launch.
final class FakeAppLauncher: AppLauncher, @unchecked Sendable {
    let driver: FakeE2EDriver
    let baseTmpDir: String
    var onLaunch: ((IsolatedSession, Bool) -> Void)?
    var launchCount: Int = 0
    var stopCount: Int = 0
    var lastSession: IsolatedSession?

    init(driver: FakeE2EDriver, baseTmpDir: String = "/private/tmp") {
        self.driver = driver
        self.baseTmpDir = baseTmpDir
    }

    func prepareSession(
        label: String,
        book: CorpusBook?,
        corpusRoot: String,
        storage: StorageMode
    ) throws -> IsolatedSession {
        let real = IsolatedAppLauncher(appBundlePath: "/nonexistent/Reader.app", tmpRoot: baseTmpDir)
        let session = try real.prepareSession(label: label, book: book, corpusRoot: corpusRoot, storage: storage)
        try "fake app log line\n".write(toFile: session.logPath, atomically: true, encoding: .utf8)
        lastSession = session
        return session
    }

    func launch(
        session: inout IsolatedSession,
        clearState: Bool,
        arguments: [String],
        env: [String: String]
    ) throws -> E2EDriver {
        launchCount += 1
        session.pid = 4242
        lastSession = session
        onLaunch?(session, clearState)
        return driver
    }

    func stop(session: inout IsolatedSession, driver: E2EDriver?) throws {
        stopCount += 1
        _ = try? driver?.quit()
        session.pid = nil
        lastSession = session
    }

    func verifyBookHashes(session: IsolatedSession) throws -> BookHashCheckResult {
        var violations: [BookHashViolation] = []
        for (path, expected) in session.trackedBookHashes.sorted(by: { $0.key < $1.key }) {
            let actual = try? BookHasher.sha256(at: path)
            if actual != expected {
                violations.append(BookHashViolation(path: path, expectedSHA256: expected, actualSHA256: actual))
            }
        }
        return BookHashCheckResult(checkedCount: session.trackedBookHashes.count, violations: violations)
    }

    func refreshBookHash(session: inout IsolatedSession, bookPath: String) throws {
        session.trackedBookHashes[bookPath] = try BookHasher.sha256(at: bookPath)
        lastSession = session
    }

    func cleanup(session: IsolatedSession, keepEvidence: Bool) {
        if !keepEvidence {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: session.booksDir + "/readonly")
            try? FileManager.default.removeItem(atPath: session.scratchDir)
        }
    }
}

/// Tiny loopback Unix domain socket server for testing `SocketE2EDriver` over real sockets in `/private/tmp`.
final class LoopbackUnixSocketServer: @unchecked Sendable {
    let socketPath: String
    private let listenFD: Int32
    private var stopped = false
    private let queue = DispatchQueue(label: "reader.e2e.test.socket.server")
    private let handler: (E2ERequestEnvelope) -> E2EResponseEnvelope

    init(
        socketPath: String,
        permissions: mode_t = 0o600,
        handler: @escaping (E2ERequestEnvelope) -> E2EResponseEnvelope
    ) throws {
        self.socketPath = socketPath
        self.handler = handler
        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        self.listenFD = fd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        chmod(socketPath, permissions)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        stopped = true
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        unlink(socketPath)
    }

    private func acceptLoop() {
        while !stopped {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 { break }
            handleClient(fd: clientFD)
            Darwin.close(clientFD)
        }
    }

    private func handleClient(fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            if let nl = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<nl])
                break
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard let req = try? JSONDecoder().decode(E2ERequestEnvelope.self, from: buffer) else {
            return
        }
        let resp = handler(req)
        guard var out = try? JSONEncoder().encode(resp) else { return }
        out.append(0x0A)
        out.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < out.count {
                let w = Darwin.send(fd, base.advanced(by: offset), out.count - offset, 0)
                if w <= 0 { break }
                offset += w
            }
        }
    }
}
