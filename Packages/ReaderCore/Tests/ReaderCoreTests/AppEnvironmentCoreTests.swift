import Foundation
import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class AppEnvironmentCoreTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("reader-env-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: base)
        }
        return base
    }

    // MARK: - Live mode resolution

    func testLiveModeNoEnvMatchesDefaultPaths() throws {
        let resolved = try ProcessEnvironmentResolver.resolve(
            environment: [:],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )
        XCTAssertFalse(resolved.isTestMode)
        XCTAssertEqual(resolved.paths.support, "/Users/alice/Library/Application Support/Reader")
        XCTAssertEqual(resolved.paths.caches, "/Users/alice/Library/Caches/Reader")
        XCTAssertEqual(resolved.paths.settingsFile, "/Users/alice/Library/Application Support/Reader/settings.json")
        XCTAssertEqual(resolved.paths.indexFile, "/Users/alice/Library/Application Support/Reader/index.json")
        XCTAssertEqual(resolved.updater, .live)
        XCTAssertEqual(resolved.sync, .live)
        XCTAssertEqual(resolved.tts, .live)
        XCTAssertTrue(resolved.allowsCLIDiscovery)
        XCTAssertTrue(resolved.showsWelcomeOnEmptyLaunch)
        XCTAssertTrue(resolved.showsFirstRunTips)
    }

    func testLiveModeHonorsQAOverridesWithoutTestMode() throws {
        let resolved = try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_QA_SUPPORT": "/private/tmp/smoke/support",
                "READER_QA_CACHES": "/private/tmp/smoke/caches",
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )
        XCTAssertFalse(resolved.isTestMode)
        XCTAssertEqual(resolved.paths.support, "/private/tmp/smoke/support")
        XCTAssertEqual(resolved.paths.caches, "/private/tmp/smoke/caches")
        XCTAssertEqual(resolved.updater, .live)
        XCTAssertEqual(resolved.sync, .live)
    }

    // MARK: - Test mode fail-closed validation

    func testTestModeFailsClosedWithoutScratchFolders() {
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: ["READER_TEST_MODE": "1"],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            XCTAssertEqual(error as? TestModeEnvironmentError, .missingRoot)
        }
    }

    func testTestModeRejectsRelativeOrMissingRoot() {
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": "relative/scratch",
                "READER_QA_SUPPORT": "/tmp/s",
                "READER_QA_CACHES": "/tmp/c",
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            XCTAssertEqual(error as? TestModeEnvironmentError, .rootNotAbsolute("relative/scratch"))
        }

        let missingPath = "/private/tmp/reader-definitely-missing-\(UUID().uuidString)"
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": missingPath,
                "READER_QA_SUPPORT": missingPath + "/support",
                "READER_QA_CACHES": missingPath + "/caches",
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            XCTAssertEqual(error as? TestModeEnvironmentError, .rootDoesNotExist(missingPath))
        }
    }

    func testTestModeRejectsRootInsideRealUserLibrary() throws {
        let fakeHome = try makeTempDirectory()
        let fakeLibrary = fakeHome.appendingPathComponent("Library/Application Support/Reader", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeLibrary, withIntermediateDirectories: true)

        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": fakeLibrary.path,
                "READER_QA_SUPPORT": fakeLibrary.appendingPathComponent("support").path,
                "READER_QA_CACHES": fakeLibrary.appendingPathComponent("caches").path,
            ],
            defaultSupport: fakeLibrary.path,
            defaultCaches: fakeHome.appendingPathComponent("Library/Caches/Reader").path,
            realHomeDirectory: fakeHome.path
        )) { error in
            guard case .rootInsideUserLibrary = error as? TestModeEnvironmentError else {
                return XCTFail("Expected rootInsideUserLibrary, got \(error)")
            }
        }
    }

    func testTestModeRejectsSymlinkEscapeAndSiblingPrefix() throws {
        let scratch = try makeTempDirectory()
        let root = scratch.appendingPathComponent("root", isDirectory: true)
        let outside = scratch.appendingPathComponent("outside", isDirectory: true)
        let sibling = scratch.appendingPathComponent("root2", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let symlinkSupport = root.appendingPathComponent("support-link")
        try FileManager.default.createSymbolicLink(at: symlinkSupport, withDestinationURL: outside)

        // Direct symlink pointing outside root
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": root.path,
                "READER_QA_SUPPORT": symlinkSupport.path,
                "READER_QA_CACHES": root.appendingPathComponent("caches").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            guard case .supportOutsideRoot = error as? TestModeEnvironmentError else {
                return XCTFail("Expected supportOutsideRoot, got \(error)")
            }
        }

        // Non-existent child under a symlink that escapes root
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": root.path,
                "READER_QA_SUPPORT": symlinkSupport.appendingPathComponent("nested-new-dir").path,
                "READER_QA_CACHES": root.appendingPathComponent("caches").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            guard case .supportOutsideRoot = error as? TestModeEnvironmentError else {
                return XCTFail("Expected supportOutsideRoot for non-existent child of symlink, got \(error)")
            }
        }

        // Sibling directory sharing string prefix (/root2 vs /root)
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": root.path,
                "READER_QA_SUPPORT": root.appendingPathComponent("support").path,
                "READER_QA_CACHES": sibling.appendingPathComponent("caches").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            guard case .cachesOutsideRoot = error as? TestModeEnvironmentError else {
                return XCTFail("Expected cachesOutsideRoot for sibling prefix, got \(error)")
            }
        }

        // Dot-dot traversal escaping root
        XCTAssertThrowsError(try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": root.path,
                "READER_QA_SUPPORT": root.path + "/../outside/support",
                "READER_QA_CACHES": root.appendingPathComponent("caches").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )) { error in
            guard case .supportOutsideRoot = error as? TestModeEnvironmentError else {
                return XCTFail("Expected supportOutsideRoot for .. traversal, got \(error)")
            }
        }
    }

    func testTestModeValidScratchAndOptionalPolicies() throws {
        let scratch = try makeTempDirectory()
        let kokoroDir = scratch.appendingPathComponent("kokoro-ro", isDirectory: true)
        try FileManager.default.createDirectory(at: kokoroDir, withIntermediateDirectories: true)

        let baseResolved = try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": scratch.path,
                "READER_QA_SUPPORT": scratch.appendingPathComponent("support").path,
                "READER_QA_CACHES": scratch.appendingPathComponent("caches").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )
        XCTAssertTrue(baseResolved.isTestMode)
        XCTAssertEqual(baseResolved.updater, .disabled)
        XCTAssertEqual(baseResolved.sync, .disabled)
        XCTAssertEqual(baseResolved.tts, .systemOnly)
        XCTAssertFalse(baseResolved.allowsCLIDiscovery)
        XCTAssertFalse(baseResolved.showsWelcomeOnEmptyLaunch)
        XCTAssertFalse(baseResolved.showsFirstRunTips)

        let perPidResolved = try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": scratch.path,
                "READER_QA_SUPPORT": scratch.appendingPathComponent("support").path,
                "READER_QA_CACHES": scratch.appendingPathComponent("caches").path,
                "READER_TEST_SIGNALS": scratch.appendingPathComponent("signals.jsonl").path,
                "READER_QA_PER_PID": "1",
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )
        let expectedPidTag = "pid-\(getpid())"
        XCTAssertTrue(perPidResolved.paths.support.hasSuffix("/\(expectedPidTag)"))
        XCTAssertTrue(perPidResolved.paths.caches.hasSuffix("/\(expectedPidTag)"))
        XCTAssertTrue(perPidResolved.signalsFilePath?.hasSuffix("/\(expectedPidTag)-signals.jsonl") == true)
        let canonicalRoot = ProcessEnvironmentResolver.canonicalizePath(scratch.path)
        XCTAssertTrue(ProcessEnvironmentResolver.isSameOrDescendant(perPidResolved.paths.support, of: canonicalRoot))
        XCTAssertTrue(ProcessEnvironmentResolver.isSameOrDescendant(perPidResolved.paths.caches, of: canonicalRoot))

        let fullResolved = try ProcessEnvironmentResolver.resolve(
            environment: [
                "READER_TEST_MODE": "1",
                "READER_QA_ROOT": scratch.path,
                "READER_QA_SUPPORT": scratch.appendingPathComponent("support").path,
                "READER_QA_CACHES": scratch.appendingPathComponent("caches").path,
                "READER_TEST_SYNC_URL": "http://127.0.0.1:43123/v1/reader",
                "READER_TEST_KOKORO_MODELS": kokoroDir.path,
                "READER_TEST_SIGNALS": scratch.appendingPathComponent("signals.jsonl").path,
                "READER_TEST_AI_SCRIPT": scratch.appendingPathComponent("ai.json").path,
            ],
            defaultSupport: "/Users/alice/Library/Application Support/Reader",
            defaultCaches: "/Users/alice/Library/Caches/Reader",
            realHomeDirectory: "/Users/alice"
        )
        XCTAssertEqual(fullResolved.sync, .testServer(URL(string: "http://127.0.0.1:43123/v1/reader")!))
        XCTAssertEqual(fullResolved.tts, .kokoro(modelsDirectory: kokoroDir.path))
        XCTAssertEqual(fullResolved.signalsFilePath, scratch.appendingPathComponent("signals.jsonl").path)
        XCTAssertEqual(fullResolved.aiScriptPath, scratch.appendingPathComponent("ai.json").path)
    }

    // MARK: - Readiness Signals

    func testReaderSignalLogRecordsMonotonicEventsAndWritesJSONL() throws {
        let scratch = try makeTempDirectory()
        let signalsFile = scratch.appendingPathComponent("signals.jsonl").path
        let center = NotificationCenter()
        let log = ReaderSignalLog(filePath: signalsFile)

        var observedNames: [Notification.Name] = []
        let tokens = ReaderSignals.allNames.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { note in
                observedNames.append(note.name)
            }
        }
        defer { tokens.forEach { center.removeObserver($0) } }

        let e1 = ReaderSignals.post(
            ReaderSignals.documentOpened,
            document: "/tmp/book.pdf",
            info: ["kind": "pdf"],
            log: log,
            center: center
        )
        let e2 = ReaderSignals.post(
            ReaderSignals.pageFirstDrawn,
            document: "/tmp/book.pdf",
            info: ["page": "1"],
            log: log,
            center: center
        )

        XCTAssertEqual(e1.seq, 1)
        XCTAssertEqual(e2.seq, 2)
        XCTAssertGreaterThan(e1.timestampNs, 0)
        XCTAssertGreaterThanOrEqual(e2.timestampNs, e1.timestampNs)
        XCTAssertEqual(log.latestSeq, 2)
        XCTAssertEqual(log.events(since: 0), [e1, e2])
        XCTAssertEqual(log.events(since: 1), [e2])
        XCTAssertEqual(log.events(since: 2), [])
        XCTAssertEqual(observedNames, [ReaderSignals.documentOpened, ReaderSignals.pageFirstDrawn])

        // Verify JSONL file on disk
        let contents = try String(contentsOfFile: signalsFile, encoding: .utf8)
        let lines = contents.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        let decoded = try lines.map { try JSONDecoder().decode(ReaderSignalEvent.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded, [e1, e2])
    }

    // MARK: - AI Test Fakes

    func testFakeAITransportAndFakeCommandRunnerRecordAndReplay() async throws {
        let transport = FakeAITransport()
        transport.enqueueOpenAI(text: "Scripted OpenAI answer")
        let runner = FakeCommandRunner()
        runner.enqueueClaude(text: "Scripted Claude CLI answer")

        let fs = MemoryFileSystem()
        var settings = AISettings.default
        settings.claudeCLIPath = "/fake/claude"

        let router = AIRouter(
            settings: settings,
            openAIKey: "sk-test",
            anthropicKey: nil,
            transport: transport,
            runner: runner
        )
        let book = BookText(title: "Test", pages: [BookPage(marker: "p. 1", text: "Hello world.", page: 1)])

        let httpResult = try await router.answer(
            book: book,
            focus: nil,
            purpose: .ask("What does it say?"),
            provider: .openai,
            cliDirectory: "/tmp/cli",
            fs: fs
        )
        XCTAssertEqual(httpResult.text, "Scripted OpenAI answer")
        XCTAssertEqual(transport.recordedRequests.count, 1)
        XCTAssertEqual(transport.recordedRequests.first?.url, "https://api.openai.com/v1/chat/completions")

        let cliResult = try await router.answer(
            book: book,
            focus: nil,
            purpose: .ask("Explain."),
            provider: .claudeCLI,
            cliDirectory: "/tmp/cli",
            fs: fs
        )
        XCTAssertEqual(cliResult.text, "Scripted Claude CLI answer")
        XCTAssertEqual(runner.recordedInvocations.count, 1)
        XCTAssertEqual(runner.recordedInvocations.first?.executable, "/fake/claude")
        XCTAssertTrue(runner.recordedInvocations.first?.arguments.contains("--permission-mode") == true)

        // Unscripted follow-up fails closed without hitting the network or spawning a process
        do {
            _ = try await transport.send(HTTPRequest(url: "https://api.openai.com/v1/chat/completions", method: "POST", headers: [:], body: Data()))
            XCTFail("Expected unscripted FakeAITransport call to throw")
        } catch {
            XCTAssertEqual(transport.recordedRequests.count, 2)
        }
    }

    func testTestAIScriptJSONLoadsIntoFakes() async throws {
        let scratch = try makeTempDirectory()
        let scriptPath = scratch.appendingPathComponent("script.json").path
        let script = TestAIScript(
            http: [
                TestAIScript.HTTPStub(
                    status: 200,
                    body: #"{"choices":[{"message":{"role":"assistant","content":"From JSON"}}]}"#,
                    urlContains: "openai.com"
                )
            ],
            commands: [
                TestAIScript.CommandStub(
                    stdout: #"{"type":"result","is_error":false,"result":"CLI from JSON"}"# + "\n",
                    match: "claude"
                )
            ]
        )
        let data = try JSONEncoder().encode(script)
        try data.write(to: URL(fileURLWithPath: scriptPath))

        let loaded = try TestAIScript.load(from: scriptPath)
        let transport = FakeAITransport(stubs: loaded.http, defaultStub: loaded.defaultHTTP)
        let runner = FakeCommandRunner(stubs: loaded.commands, defaultStub: loaded.defaultCommand)

        let resp = try await transport.send(HTTPRequest(url: "https://api.openai.com/v1/chat/completions", method: "POST", headers: [:], body: Data()))
        XCTAssertEqual(try OpenAIProvider.parse(resp.text), "From JSON")

        let cmd = try runner.run(CLIInvocation(executable: "/fake/claude", arguments: ["--print"]), timeout: 5) { _ in }
        XCTAssertEqual(try CLIOutput.parseClaude(cmd.stdout), "CLI from JSON")
    }
}
