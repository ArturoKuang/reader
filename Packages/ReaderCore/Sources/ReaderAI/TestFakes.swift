#if DEBUG
import Foundation
import ReaderModels
import ReaderStorage

/// Optional JSON script format loaded from `$READER_TEST_AI_SCRIPT` in test mode.
public struct TestAIScript: Codable, Equatable, Sendable {
    public struct HTTPStub: Codable, Equatable, Sendable {
        public var status: Int
        public var body: String
        /// Optional substring matched against `HTTPRequest.url`. Nil matches any request.
        public var urlContains: String?

        public init(status: Int = 200, body: String, urlContains: String? = nil) {
            self.status = status
            self.body = body
            self.urlContains = urlContains
        }
    }

    public struct CommandStub: Codable, Equatable, Sendable {
        public var exitCode: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool
        public var cancelled: Bool
        /// Optional substring matched against executable + arguments. Nil matches any command.
        public var match: String?

        public init(
            exitCode: Int32 = 0,
            stdout: String,
            stderr: String = "",
            timedOut: Bool = false,
            cancelled: Bool = false,
            match: String? = nil
        ) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
            self.timedOut = timedOut
            self.cancelled = cancelled
            self.match = match
        }
    }

    public var http: [HTTPStub]
    public var commands: [CommandStub]
    public var defaultHTTP: HTTPStub?
    public var defaultCommand: CommandStub?

    public init(
        http: [HTTPStub] = [],
        commands: [CommandStub] = [],
        defaultHTTP: HTTPStub? = nil,
        defaultCommand: CommandStub? = nil
    ) {
        self.http = http
        self.commands = commands
        self.defaultHTTP = defaultHTTP
        self.defaultCommand = defaultCommand
    }

    public static func load(from path: String, fs: FileSystem = LocalFileSystem()) throws -> TestAIScript {
        let data = try fs.read(path)
        return try JSONDecoder().decode(TestAIScript.self, from: data)
    }
}

/// Test-mode `HTTPTransport` that records every outgoing AI request and replies with scripted
/// answers (from `$READER_TEST_AI_SCRIPT` or programmatic C4 test configuration). Never uses the network.
public final class FakeAITransport: HTTPTransport, @unchecked Sendable {
    public typealias RequestHandler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    private enum QueuedOutcome {
        case response(HTTPResponse)
        case error(Error)
    }

    private let lock = NSLock()
    private var _recordedRequests: [HTTPRequest] = []
    private var queue: [QueuedOutcome] = []
    private var scriptStubs: [TestAIScript.HTTPStub] = []
    private var defaultStub: TestAIScript.HTTPStub?
    private var handler: RequestHandler?

    public init(
        stubs: [TestAIScript.HTTPStub] = [],
        defaultStub: TestAIScript.HTTPStub? = nil
    ) {
        self.scriptStubs = stubs
        self.defaultStub = defaultStub
    }

    /// Snapshot of all HTTP requests sent through this transport, in order.
    public var recordedRequests: [HTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _recordedRequests
    }

    public func setHandler(_ handler: RequestHandler?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    public func enqueue(_ response: HTTPResponse) {
        lock.lock()
        queue.append(.response(response))
        lock.unlock()
    }

    public func enqueue(status: Int = 200, body: String) {
        enqueue(HTTPResponse(status: status, body: Data(body.utf8)))
    }

    public func enqueueOpenAI(text: String, status: Int = 200) {
        let payload: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": text]]
            ]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        enqueue(HTTPResponse(status: status, body: data))
    }

    public func enqueueAnthropic(text: String, status: Int = 200) {
        let payload: [String: Any] = [
            "content": [
                ["type": "text", "text": text]
            ]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        enqueue(HTTPResponse(status: status, body: data))
    }

    public func enqueueError(_ error: Error) {
        lock.lock()
        queue.append(.error(error))
        lock.unlock()
    }

    public func loadScript(_ stubs: [TestAIScript.HTTPStub], defaultStub: TestAIScript.HTTPStub? = nil) {
        lock.lock()
        self.scriptStubs = stubs
        self.defaultStub = defaultStub
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        _recordedRequests.removeAll()
        queue.removeAll()
        scriptStubs.removeAll()
        defaultStub = nil
        handler = nil
        lock.unlock()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        enum Decision {
            case runHandler(RequestHandler)
            case outcome(QueuedOutcome)
            case unscripted
        }

        let decision: Decision = lock.withLock {
            _recordedRequests.append(request)
            if let handler {
                return .runHandler(handler)
            }
            if !queue.isEmpty {
                return .outcome(queue.removeFirst())
            }
            if let idx = scriptStubs.firstIndex(where: { stub in
                guard let needle = stub.urlContains, !needle.isEmpty else { return true }
                return request.url.contains(needle)
            }) {
                let stub = scriptStubs.remove(at: idx)
                return .outcome(.response(HTTPResponse(status: stub.status, body: Data(stub.body.utf8))))
            }
            if let defaultStub {
                return .outcome(.response(HTTPResponse(status: defaultStub.status, body: Data(defaultStub.body.utf8))))
            }
            return .unscripted
        }

        switch decision {
        case .runHandler(let handler):
            return try await handler(request)
        case .outcome(.response(let response)):
            return response
        case .outcome(.error(let error)):
            throw error
        case .unscripted:
            throw ReaderFailure("FakeAITransport: no scripted response configured for \(request.url)")
        }
    }
}

/// Test-mode `CommandRunning` that records every `CLIInvocation` (executable + argv) and returns
/// scripted output without spawning `agy`, `claude`, `codex`, or any subprocess.
public final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    public typealias CommandHandler = @Sendable (CLIInvocation, TimeInterval, (String) -> Void) throws -> CommandResult

    private enum QueuedOutcome {
        case result(CommandResult)
        case error(Error)
    }

    private let lock = NSLock()
    private var _recordedInvocations: [CLIInvocation] = []
    private var _cancelCount = 0
    private var queue: [QueuedOutcome] = []
    private var scriptStubs: [TestAIScript.CommandStub] = []
    private var defaultStub: TestAIScript.CommandStub?
    private var handler: CommandHandler?

    public init(
        stubs: [TestAIScript.CommandStub] = [],
        defaultStub: TestAIScript.CommandStub? = nil
    ) {
        self.scriptStubs = stubs
        self.defaultStub = defaultStub
    }

    /// Snapshot of all CLI invocations attempted through this runner, in order.
    public var recordedInvocations: [CLIInvocation] {
        lock.lock()
        defer { lock.unlock() }
        return _recordedInvocations
    }

    public var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cancelCount
    }

    public func setHandler(_ handler: CommandHandler?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    public func enqueue(_ result: CommandResult) {
        lock.lock()
        queue.append(.result(result))
        lock.unlock()
    }

    public func enqueue(
        stdout: String,
        stderr: String = "",
        exitCode: Int32 = 0,
        timedOut: Bool = false,
        cancelled: Bool = false
    ) {
        enqueue(CommandResult(
            exitCode: exitCode,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOut,
            cancelled: cancelled
        ))
    }

    /// Enqueues an Agy stream-json result line carrying `text` (and optional `conversationID`).
    public func enqueueAgy(text: String, conversationID: String? = nil) {
        let resultObj: [String: Any] = [
            "conversation_id": conversationID ?? "",
            "status": "SUCCESS",
            "response": text,
        ]
        let obj: [String: Any] = ["event": "result", "result": resultObj]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        enqueue(stdout: String(decoding: data, as: UTF8.self) + "\n")
    }

    /// Enqueues a Claude Code stream-json result line carrying `text` (and optional `sessionID`).
    public func enqueueClaude(text: String, sessionID: String? = nil) {
        var obj: [String: Any] = ["type": "result", "is_error": false, "result": text]
        if let sessionID { obj["session_id"] = sessionID }
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        enqueue(stdout: String(decoding: data, as: UTF8.self) + "\n")
    }

    /// Enqueues a Codex JSONL agent_message line carrying `text`.
    public func enqueueCodex(text: String) {
        let obj: [String: Any] = [
            "type": "item.completed",
            "item": ["type": "agent_message", "text": text],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        enqueue(stdout: String(decoding: data, as: UTF8.self) + "\n")
    }

    public func enqueueError(_ error: Error) {
        lock.lock()
        queue.append(.error(error))
        lock.unlock()
    }

    public func loadScript(_ stubs: [TestAIScript.CommandStub], defaultStub: TestAIScript.CommandStub? = nil) {
        lock.lock()
        self.scriptStubs = stubs
        self.defaultStub = defaultStub
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        _recordedInvocations.removeAll()
        _cancelCount = 0
        queue.removeAll()
        scriptStubs.removeAll()
        defaultStub = nil
        handler = nil
        lock.unlock()
    }

    public func run(
        _ invocation: CLIInvocation,
        timeout: TimeInterval,
        onStdout: @escaping (String) -> Void
    ) throws -> CommandResult {
        enum Decision {
            case runHandler(CommandHandler)
            case outcome(QueuedOutcome)
            case unscripted
        }

        let decision: Decision = lock.withLock {
            _recordedInvocations.append(invocation)
            if let handler {
                return .runHandler(handler)
            }
            if !queue.isEmpty {
                return .outcome(queue.removeFirst())
            }
            let joined = ([invocation.executable] + invocation.arguments).joined(separator: " ")
            if let idx = scriptStubs.firstIndex(where: { stub in
                guard let needle = stub.match, !needle.isEmpty else { return true }
                return joined.contains(needle)
            }) {
                let stub = scriptStubs.remove(at: idx)
                return .outcome(.result(CommandResult(
                    exitCode: stub.exitCode,
                    stdout: stub.stdout,
                    stderr: stub.stderr,
                    timedOut: stub.timedOut,
                    cancelled: stub.cancelled
                )))
            }
            if let defaultStub {
                return .outcome(.result(CommandResult(
                    exitCode: defaultStub.exitCode,
                    stdout: defaultStub.stdout,
                    stderr: defaultStub.stderr,
                    timedOut: defaultStub.timedOut,
                    cancelled: defaultStub.cancelled
                )))
            }
            return .unscripted
        }

        switch decision {
        case .runHandler(let handler):
            return try handler(invocation, timeout, onStdout)
        case .outcome(.result(let result)):
            if !result.stdout.isEmpty {
                onStdout(result.stdout)
            }
            return result
        case .outcome(.error(let error)):
            throw error
        case .unscripted:
            throw ReaderFailure("FakeCommandRunner: no scripted output configured for \(invocation.executable)")
        }
    }

    public func cancel() {
        lock.lock()
        _cancelCount += 1
        lock.unlock()
    }
}
#endif
