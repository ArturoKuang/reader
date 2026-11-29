import Foundation
import ReaderCore
import XCTest
@testable import ReaderE2ECore

final class SocketAndReportingTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: "/private/tmp")
            .appendingPathComponent("reader-sock-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testSocketE2EDriverRoundTripsAll15CommandsOverUnixDomainSocket() throws {
        let socketPath = tempRoot.appendingPathComponent("e2e.sock").path
        var seenCommands: [String] = []
        let lock = NSLock()

        let server = try LoopbackUnixSocketServer(socketPath: socketPath, permissions: 0o600) { req in
            lock.lock()
            seenCommands.append(req.command)
            lock.unlock()

            switch req.command {
            case "tree":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object([
                    "windows": .array([
                        .object([
                            "title": .string("Demo.pdf"),
                            "isKey": .bool(true),
                            "frame": .object(["x": .number(0), "y": .number(0), "width": .number(800), "height": .number(600)]),
                            "root": .object([
                                "ref": .string("e1"),
                                "role": .string("AXWindow"),
                                "title": .string("Demo.pdf"),
                                "frame": .object(["x": .number(0), "y": .number(0), "width": .number(800), "height": .number(600)]),
                                "enabled": .bool(true),
                                "focused": .bool(false),
                                "children": .array([]),
                            ]),
                        ]),
                    ]),
                ])))
            case "press":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["performed": .string("accessibilityPress")])))
            case "click":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["clicked": .bool(true)])))
            case "key":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["sent": .bool(true)])))
            case "text":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["inserted": .bool(true)])))
            case "menu":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["invoked": .bool(true), "title": .string("Save")])))
            case "openBook":
                let p = req.params["path"]?.value.string ?? ""
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["opened": .bool(true), "path": .string(p)])))
            case "openURL":
                let u = req.params["url"]?.value.string ?? ""
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["opened": .bool(true), "url": .string(u)])))
            case "linkVault":
                let p = req.params["path"]?.value.string ?? ""
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["linked": .bool(true), "path": .string(p)])))
            case "selectQuote":
                let q = req.params["quote"]?.value.string ?? ""
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["selected": .bool(true), "matchedText": .string(q), "page": .number(2)])))
            case "web":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["value": .number(3)])))
            case "signals":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object([
                    "latestSeq": .number(1),
                    "signals": .array([
                        .object(["seq": .number(1), "name": .string("reader.page.firstDrawn"), "timestamp": .number(1.5)]),
                    ]),
                ])))
            case "state":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object([
                    "pid": .number(999),
                    "appearance": .string("dark"),
                    "idle": .object(["settled": .bool(true), "mainRunLoopIdleMs": .number(120), "webLoading": .bool(false), "animating": .bool(false)]),
                    "windows": .array([]),
                    "documents": .array([]),
                ])))
            case "snapshot":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object([
                    "snapshots": .array([.object(["window": .string("Demo.pdf"), "pngBase64": .string("AQID")])]),
                ])))
            case "metrics":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object([
                    "timings": .array([.object(["name": .string("open.cold"), "durationMs": .number(55.5), "timestamp": .number(1)])]),
                    "processes": .array([.object(["pid": .number(999), "name": .string("Reader"), "role": .string("app"), "footprintBytes": .number(1048576)])]),
                ])))
            case "appearance":
                let mode = req.params["mode"]?.value.string ?? "light"
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["mode": .string(mode)])))
            case "quit":
                return E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["quitting": .bool(true)])))
            default:
                return E2EResponseEnvelope(id: req.id, ok: false, error: E2EWireError(code: "unknown", message: "unknown command"))
            }
        }
        defer { server.stop() }

        let driver = SocketE2EDriver(socketPath: socketPath, requestTimeoutSeconds: 5.0)

        let tree = try driver.tree(window: nil)
        XCTAssertEqual(tree.windows.first?.title, "Demo.pdf")
        XCTAssertEqual(try driver.press(ref: "e1").performed, "accessibilityPress")
        XCTAssertTrue(try driver.click(ref: "e1", point: nil, window: "Demo.pdf", count: 2, button: .left).clicked)
        XCTAssertTrue(try driver.key(key: "s", modifiers: [.cmd]).sent)
        XCTAssertTrue(try driver.text(string: "hello").inserted)
        XCTAssertTrue(try driver.menu(path: ["File", "Save"]).invoked)
        XCTAssertEqual(try driver.openBook(path: "/tmp/a.pdf").path, "/tmp/a.pdf")
        XCTAssertTrue(try driver.openURL(url: "reader://open?path=/tmp/a.pdf").opened)
        XCTAssertTrue(try driver.linkVault(path: "/tmp/vault/book").linked)
        XCTAssertEqual(try driver.selectQuote(quote: "fox", prefix: nil, suffix: nil, occurrence: 1).page, 2)
        XCTAssertEqual(try driver.web(script: "1+2", window: nil).value.value.int, 3)
        XCTAssertEqual(try driver.signals(since: 0).signals.first?.name, "reader.page.firstDrawn")
        XCTAssertEqual(try driver.state().appearance, .dark)
        XCTAssertEqual(try driver.snapshot(window: nil).snapshots.first?.pngBase64, "AQID")
        XCTAssertEqual(try driver.metrics().processes.first?.footprintBytes, 1_048_576)
        XCTAssertEqual(try driver.appearance(mode: .dark).mode, .dark)
        XCTAssertTrue(try driver.quit().quitting)

        XCTAssertEqual(Set(seenCommands), Set(E2ECommandName.allCases.map(\.rawValue)))
    }

    func testSocketDriverRejectsInsecurePermissionsAndRemoteErrors() throws {
        let insecurePath = tempRoot.appendingPathComponent("open.sock").path
        let insecureServer = try LoopbackUnixSocketServer(socketPath: insecurePath, permissions: 0o644) { req in
            E2EResponseEnvelope(id: req.id, ok: true, result: WireJSON(.object(["quitting": .bool(true)])))
        }
        defer { insecureServer.stop() }

        let strictDriver = SocketE2EDriver(socketPath: insecurePath, verifyPermissions: true)
        XCTAssertThrowsError(try strictDriver.quit()) { err in
            guard case E2EDriverError.insecureSocketPermissions = err else {
                XCTFail("Expected insecureSocketPermissions, got \(err)")
                return
            }
        }

        let errPath = tempRoot.appendingPathComponent("err.sock").path
        let errServer = try LoopbackUnixSocketServer(socketPath: errPath, permissions: 0o600) { req in
            E2EResponseEnvelope(id: req.id, ok: false, error: E2EWireError(code: "not_found", message: "menu disabled"))
        }
        defer { errServer.stop() }

        let driver = SocketE2EDriver(socketPath: errPath)
        XCTAssertThrowsError(try driver.menu(path: ["File", "Export"])) { err in
            guard case E2EDriverError.remoteError(let cmd, let code, let msg) = err else {
                XCTFail("Expected remoteError, got \(err)")
                return
            }
            XCTAssertEqual(cmd, "menu")
            XCTAssertEqual(code, "not_found")
            XCTAssertEqual(msg, "menu disabled")
        }
    }

    func testJUnitXMLAndFailureEvidenceBundleGeneration() throws {
        let flow = try FlowParser.parse(yaml: "- launchApp\n- assertVisible: Missing", sourcePath: "smoke.yaml")
        let book = CorpusBook(id: "pdf-text-10p", file: "small/text-10p.pdf", format: .pdf, tier: "S")
        let passCase = ExpandedFlowCase(flow: flow, book: book, storage: .sidecar)
        let failCase = ExpandedFlowCase(flow: flow, book: book, storage: .fallback)

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let evidence = FailureEvidence(
            failedStepName: "assertVisible",
            failedStepIndex: 1,
            selector: "text=/Missing/",
            expected: "element to be visible",
            actual: "element is not visible",
            elementTree: ElementTreeResult(windows: []),
            lastState: AppState(pid: 42),
            snapshots: [WindowSnapshot(window: "Main", pngBase64: pngBytes)],
            appLog: "log line 1\n",
            sidecarSummary: "Directory: /tmp/s.reader",
            leaksOutput: "0 leaks",
            memorySamples: [MemorySample(cycle: 0, processes: [])],
            memoryReport: MemoryGrowthReport(thresholds: .default, results: []),
            metrics: ["open": MetricsSnapshot()]
        )

        let logDir = tempRoot.appendingPathComponent("logs").path
        let writtenDir = try FailureBundleWriter.write(baseLogDir: logDir, flowCase: failCase, evidence: evidence)
        let fm = FileManager.default
        for expectedFile in [
            "summary.txt",
            "element-tree.json",
            "element-tree.txt",
            "last-state.json",
            "window-1.png",
            "app.log",
            "sidecar-diff.txt",
            "leaks.txt",
            "memory-series.json",
            "metrics.json",
        ] {
            XCTAssertTrue(
                fm.fileExists(atPath: writtenDir + "/" + expectedFile),
                "Missing expected evidence file \(expectedFile) in \(writtenDir)"
            )
        }
        let summary = try String(contentsOfFile: writtenDir + "/summary.txt", encoding: .utf8)
        XCTAssertTrue(summary.contains("book_id: pdf-text-10p"))
        XCTAssertTrue(summary.contains("storage_mode: fallback"))
        XCTAssertTrue(summary.contains("selector: text=/Missing/"))

        let suite = SuiteRunResult(
            results: [
                FlowCaseResult(flowCase: passCase, passed: true, durationSeconds: 0.42, steps: []),
                FlowCaseResult(
                    flowCase: failCase,
                    passed: false,
                    durationSeconds: 1.25,
                    steps: [],
                    errorMessage: "Expected <visible> & \"ready\"",
                    evidencePath: writtenDir
                ),
            ],
            totalDurationSeconds: 1.67,
            coveredCells: ["mac-pdf-sidecar"]
        )

        let xml = JUnitReporter.render(suite)
        XCTAssertTrue(xml.contains(#"tests="2" failures="1""#))
        XCTAssertTrue(xml.contains("Expected &lt;visible&gt; &amp; &quot;ready&quot;"))
        XCTAssertTrue(xml.contains(writtenDir))

        let consoleSummary = ConsoleReporter.formatSuiteSummary(suite)
        XCTAssertTrue(consoleSummary.contains("1/2 passed, 1 failed"))
        XCTAssertTrue(consoleSummary.contains("mac-pdf-sidecar"))
    }

    func testMetricsOutputJSONLAndOutOfOrderSignalsAndRepeatedRecordMetrics() throws {
        let yaml = """
        appId: com.reader.Reader
        name: Perf Repeat Test
        tags: [perf, pr]
        ---
        - repeat:
            times: 2
            commands:
              - launchApp:
                  clearState: true
              - openBook
              - waitForSignal: reader.page.firstDrawn
              - waitForSignal: reader.bookText.ready
              - recordMetrics: cold-open
              - stopApp:
                  checkLeaks: false
        """
        let flow = try FlowParser.parse(yaml: yaml, sourcePath: "perf-open-cold.yaml")
        let bookFile = tempRoot.appendingPathComponent("text-10p.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: bookFile)
        let book = CorpusBook(id: "pdf-text-10p", file: "text-10p.pdf", format: .pdf, tier: "S")
        let flowCase = ExpandedFlowCase(flow: flow, book: book, storage: .sidecar, corpusRoot: tempRoot.path)

        let driver = FakeE2EDriver()
        // Emit bookText.ready BEFORE page.firstDrawn to prove out-of-order signal waiting succeeds.
        driver.signalQueue = [
            SignalEvent(seq: 1, name: "reader.bookText.ready", timestamp: 1.0),
            SignalEvent(seq: 2, name: "reader.page.firstDrawn", timestamp: 1.1),
        ]
        driver.currentMetrics = MetricsSnapshot(timings: [
            TimingMetric(name: "launch", durationMs: 250.0, timestamp: 1.0),
            TimingMetric(name: "open.cold", durationMs: 120.0, timestamp: 1.1),
        ])

        let launcher = FakeAppLauncher(driver: driver)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 2.0, pollIntervalSeconds: 0.001, runLeaksBeforeStop: false)
        )
        let result = runner.runCase(flowCase)
        XCTAssertTrue(result.passed, "Expected flow to pass, got error: \(result.errorMessage ?? "nil")")
        // 2 launches * 2 timings each = 4 collected samples without overwriting across repeat iterations.
        XCTAssertEqual(result.collectedTimingSamples.count, 4)
        XCTAssertEqual(result.collectedTimingSamples.filter { $0.name == "open.cold" }.count, 2)

        let metricsOut = tempRoot.appendingPathComponent("perf-samples.jsonl").path
        let suite = SuiteRunResult(results: [result], totalDurationSeconds: 1.0)
        try ReaderFlowCLI.writeTimingSamples(suite: suite, to: metricsOut)
        let text = try String(contentsOfFile: metricsOut, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 4)
        let first = try JSONDecoder().decode(RecordedTimingSample.self, from: Data(lines[0].utf8))
        XCTAssertEqual(first.bookId, "pdf-text-10p")
        XCTAssertEqual(first.flow, "perf-open-cold")
    }
}
