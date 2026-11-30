import Foundation
import ReaderCore
import XCTest
@testable import ReaderE2ECore

final class FlowRunnerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: "/private/tmp")
            .appendingPathComponent("reader-e2e-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testFullFlowWithSubflowSidecarVerificationAndWhenCondition() throws {
        // Create a real corpus book on disk
        let bookURL = tempRoot.appendingPathComponent("sample.epub")
        try Data("fake epub content bytes".utf8).write(to: bookURL)

        let book = CorpusBook(
            id: "epub-v3",
            file: "sample.epub",
            format: .epub,
            tier: "S",
            expect: CorpusExpect(opens: true, pages: 5, quotes: [CorpusQuote(quote: "brown fox")])
        )

        // Write a real subflow file
        let flowsDir = tempRoot.appendingPathComponent("flows")
        let commonDir = flowsDir.appendingPathComponent("common")
        try FileManager.default.createDirectory(at: commonDir, withIntermediateDirectories: true)
        try """
        - openBook: ${book.path}
        - waitForSignal: reader.page.firstDrawn
        """.write(to: commonDir.appendingPathComponent("open-book.yaml"), atomically: true, encoding: .utf8)

        let mainFlowPath = flowsDir.appendingPathComponent("highlight-save-reopen.yaml").path
        let flow = try FlowParser.parse(yaml: """
        name: Highlight save reopen
        tags: [pr]
        storage: [sidecar]
        ---
        - launchApp:
            clearState: true
        - runFlow: common/open-book.yaml
        - selectQuote: ${book.quote}
        - tapOn:
            id: highlight-color-3
        - pressKey:
            key: s
            modifiers: [cmd]
        - waitForSignal: reader.sidecar.saved
        - assertSidecar:
            highlights: 1
            highlightColor: 3
            quote: brown fox
        - stopApp
        - launchApp
        - runFlow: common/open-book.yaml
        - assertState:
            highlights: 1
            pageCount: 5
        - assertVisible:
            web: { highlights: 1 }
            when: { format: [epub, markdown] }
        - assertVisible:
            id: pdf-only-control
            when: { format: [pdf] }
        - assertBookUnchanged
        """, sourcePath: mainFlowPath)

        let driver = FakeE2EDriver()
        driver.webHighlightCount = 1
        driver.emitSignal("reader.page.firstDrawn")
        driver.emitSignal("reader.sidecar.saved")

        let clock = VirtualClock()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        launcher.onLaunch = { session, _ in
            guard let bookPath = session.primaryBookPath else { return }
            let sidecarDir = Paths.join(Paths.parent(bookPath), Paths.stem(bookPath) + ".reader")
            driver.currentState.documents = [
                DocumentState(
                    bookPath: bookPath,
                    kind: "epub",
                    page: 1,
                    pageCount: 5,
                    highlights: 1,
                    sidecarFolder: sidecarDir,
                    storageMode: "sidecar"
                ),
            ]
            // Write a real ReaderCore SidecarPackage to disk so assertSidecar parses it with ReaderCore!
            let fm = FrontMatter(kind: "notes", document: "sample.epub", fingerprint: "sha256:abc")
            var pkg = SidecarPackage.empty(identity: fm)
            pkg.highlights.highlights = [
                HighlightEntry(id: "h1", color: 3, page: 1, quote: "The quick brown fox"),
            ]
            try? pkg.write(to: sidecarDir, fs: LocalFileSystem())
            driver.emitSignal("reader.page.firstDrawn")
        }

        let leaksRunner = FakeLeaksRunner()
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: leaksRunner,
            clock: clock,
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 2.0, runLeaksBeforeStop: true)
        )

        let flowCase = ExpandedFlowCase(flow: flow, book: book, storage: .sidecar, corpusRoot: tempRoot.path)
        let result = runner.runCase(flowCase)

        XCTAssertTrue(result.passed, "Expected flow to pass, got error: \(result.errorMessage ?? "nil")")
        XCTAssertEqual(launcher.launchCount, 2)
        XCTAssertEqual(driver.recordedQuotes, ["brown fox"])
        XCTAssertEqual(driver.recordedPresses, ["btn-hl-3"])
        XCTAssertEqual(driver.recordedKeys.first?.key, "s")
        XCTAssertEqual(driver.recordedKeys.first?.modifiers, [.cmd])
        XCTAssertEqual(leaksRunner.calledPIDs, [4242])
        // The PDF-only step must have been skipped for EPUB
        XCTAssertTrue(result.steps.contains { $0.status == .skipped })
    }

    func testSettleAndRetryLoopWaitsUntilIdleAndElementAppears() throws {
        let driver = FakeE2EDriver()
        let clock = VirtualClock()
        var stateCalls = 0
        var treeCalls = 0

        driver.stateHandler = {
            stateCalls += 1
            // First 2 polls are unsettled (webLoading / animating), 3rd poll is settled.
            if stateCalls <= 2 {
                return AppState(
                    pid: 4242,
                    idle: IdleState(settled: false, mainRunLoopIdleMs: 10, webLoading: true, animating: true)
                )
            }
            return AppState(
                pid: 4242,
                idle: IdleState(settled: true, mainRunLoopIdleMs: 120, webLoading: false, animating: false)
            )
        }
        driver.treeHandler = { _ in
            treeCalls += 1
            // Element appears on the 3rd tree fetch!
            let children: [ElementNode] = treeCalls >= 3
                ? [ElementNode(ref: "btn-ok", role: "AXButton", title: "Ready", identifier: "ready-btn", frame: ElementRect(x: 10, y: 10, width: 80, height: 30))]
                : []
            return ElementTreeResult(windows: [
                WindowTree(
                    title: "Main",
                    isKey: true,
                    frame: ElementRect(x: 0, y: 0, width: 800, height: 600),
                    root: ElementNode(ref: "root", role: "AXWindow", frame: ElementRect(x: 0, y: 0, width: 800, height: 600), children: children)
                ),
            ])
        }

        let flow = try FlowParser.parse(yaml: """
        - launchApp
        - tapOn:
            id: ready-btn
            timeout: 5
        """, sourcePath: "retry.yaml")

        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: clock,
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 5.0, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertTrue(result.passed, "Expected retry to succeed, got \(result.errorMessage ?? "nil")")
        XCTAssertGreaterThanOrEqual(stateCalls, 3)
        XCTAssertEqual(treeCalls, 3)
        XCTAssertEqual(driver.recordedPresses, ["btn-ok"])
        XCTAssertGreaterThan(clock.sleepCallCount, 0)
    }

    func testTimeoutFailsCleanlyWhenElementNeverAppears() throws {
        let driver = FakeE2EDriver()
        driver.currentTree = ElementTreeResult(windows: [
            WindowTree(
                title: "Main",
                isKey: true,
                frame: ElementRect(x: 0, y: 0, width: 800, height: 600),
                root: ElementNode(ref: "root", role: "AXWindow", frame: ElementRect(x: 0, y: 0, width: 800, height: 600))
            ),
        ])
        let clock = VirtualClock()
        let flow = try FlowParser.parse(yaml: """
        - launchApp
        - assertVisible:
            id: never-exists
            timeout: 0.5
        """, sourcePath: "timeout.yaml")

        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: clock,
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 1.0, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.errorMessage?.contains("never-exists") == true)
        XCTAssertGreaterThanOrEqual(clock.totalSleptSeconds, 0.5)
    }

    func testAssertBookUnchangedCatchesMutatedBookByte() throws {
        let bookURL = tempRoot.appendingPathComponent("immutable.pdf")
        try Data("%PDF-1.4 original bytes".utf8).write(to: bookURL)

        let book = CorpusBook(id: "pdf-imm", file: "immutable.pdf", format: .pdf, tier: "S")
        let flow = try FlowParser.parse(yaml: """
        - launchApp
        - openBook
        - stopApp
        """, sourcePath: "hash-check.yaml")

        let driver = FakeE2EDriver()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        launcher.onLaunch = { session, _ in
            // Simulate a rogue app modifying one byte of the book file!
            if let copyPath = session.primaryBookPath {
                try? Data("%PDF-1.4 MUTATED! bytes".utf8).write(to: URL(fileURLWithPath: copyPath))
            }
        }

        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: book, storage: .sidecar, corpusRoot: tempRoot.path))
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.errorMessage?.contains("Book file bytes changed") == true)
    }

    func testEditBookFileUpdatesExpectedHashWithoutTouchingCorpusSource() throws {
        let bookURL = tempRoot.appendingPathComponent("notes.md")
        try "# Chapter 1\nHello world\n".write(to: bookURL, atomically: true, encoding: .utf8)

        let book = CorpusBook(id: "md-live", file: "notes.md", format: .markdown, tier: "S")
        let flow = try FlowParser.parse(yaml: """
        - launchApp
        - openBook
        - editBookFile:
            append: "\\n## Live Reload Section\\n"
        - assertBookUnchanged
        """, sourcePath: "live-reload.yaml")

        let driver = FakeE2EDriver()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: book, storage: .sidecar, corpusRoot: tempRoot.path))
        XCTAssertTrue(result.passed, "Expected editBookFile flow to pass, got: \(result.errorMessage ?? "nil")")
        // Original corpus file must remain completely untouched
        let originalAfter = try String(contentsOf: bookURL, encoding: .utf8)
        XCTAssertEqual(originalAfter, "# Chapter 1\nHello world\n")
    }

    func testSidecarVerifierChecksVaultOwnedBlocksAndBrokenBookAbsence() throws {
        let vaultBookDir = tempRoot.appendingPathComponent("vault/BookOne")
        let notesDir = vaultBookDir.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)

        let block = VaultNoteBlock(
            id: "n1",
            quote: "The beginning of infinity",
            body: "Important insight",
            color: 2,
            link: ReaderLink(path: "BookOne.pdf", location: "page=1", id: "n1")
        )
        let md = VaultNoteFile.upsert("# Hand-written header\n", block: block)
        try md.write(to: notesDir.appendingPathComponent("Chapter 1.md"), atomically: true, encoding: String.Encoding.utf8)

        let session = IsolatedSession(
            scratchDir: tempRoot.path,
            bundleID: "com.reader.Reader.test",
            homeDir: tempRoot.path,
            supportDir: tempRoot.path,
            cachesDir: tempRoot.path,
            tmpDir: tempRoot.path,
            booksDir: tempRoot.path,
            vaultDir: tempRoot.appendingPathComponent("vault").path,
            logPath: tempRoot.appendingPathComponent("app.log").path,
            metricsPath: tempRoot.appendingPathComponent("metrics.jsonl").path,
            socketPath: tempRoot.appendingPathComponent("e2e.sock").path,
            primaryBookPath: vaultBookDir.appendingPathComponent("BookOne.pdf").path
        )

        let vaultOK = try SidecarVerifier.verify(
            assertion: SidecarAssertion(highlights: 1, notes: 1, highlightColor: 2, quote: "beginning of infinity", noteBody: "Important insight"),
            session: session,
            storage: .vault,
            driverState: nil
        )
        XCTAssertTrue(vaultOK.passed, "Vault verification failed: \(vaultOK.failures)")

        let missingSidecar = try SidecarVerifier.verify(
            assertion: SidecarAssertion(path: tempRoot.appendingPathComponent("broken.reader").path, exists: false),
            session: session,
            storage: .sidecar,
            driverState: nil
        )
        XCTAssertTrue(missingSidecar.passed)
    }

    func testOpenURLLinkVaultBrokenBookAndVariantEditResolution() throws {
        let v1URL = tempRoot.appendingPathComponent("book-v1.md")
        let v2URL = tempRoot.appendingPathComponent("book-v2.md")
        try "# Edition 1\nOriginal quote.\n".write(to: v1URL, atomically: true, encoding: .utf8)
        try "# Edition 2\nPreface.\nOriginal quote.\n".write(to: v2URL, atomically: true, encoding: .utf8)

        let v1Book = CorpusBook(
            id: "md-v1",
            file: "book-v1.md",
            format: .markdown,
            tier: "S",
            variants: ["newEdition": "md-v2"]
        )
        let v2Book = CorpusBook(
            id: "md-v2",
            file: "book-v2.md",
            format: .markdown,
            tier: "S"
        )
        let brokenBook = CorpusBook(
            id: "md-broken",
            file: "broken.md",
            format: .markdown,
            tier: "S",
            expect: CorpusExpect(opens: false)
        )
        try Data([0xFF, 0xFE, 0x00]).write(to: tempRoot.appendingPathComponent("broken.md"))

        let flow = try FlowParser.parse(yaml: """
        name: Deep link, vault, variant, and broken book
        tags: [pr]
        storage: [sidecar]
        ---
        - launchApp:
            clearState: true
        - openBook:
            bookId: md-broken
            expectError: true
        - openBook
        - linkVault: ${scratch.dir}/vault/${book.stem}
        - openURL: "reader://open?path=${book.path.encoded}&id=h_1"
        - editBookFile:
            variant: newEdition
        - assertBookUnchanged
        """, sourcePath: "deep-link-vault.yaml")

        let driver = FakeE2EDriver()
        var openCount = 0
        driver.openBookHandler = { path in
            openCount += 1
            if path.contains("broken.md") {
                return OpenBookResult(opened: false, path: path, error: "Corrupted file")
            }
            return OpenBookResult(opened: true, path: path)
        }
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )
        let flowCase = ExpandedFlowCase(
            flow: flow,
            book: v1Book,
            storage: .sidecar,
            corpusRoot: tempRoot.path,
            manifestBooks: [v1Book, v2Book, brokenBook]
        )
        let result = runner.runCase(flowCase)
        XCTAssertTrue(result.passed, "Expected flow to pass, got: \(result.errorMessage ?? "nil")")
        XCTAssertEqual(openCount, 2)
        XCTAssertEqual(driver.recordedLinkedVaults.count, 1)
        XCTAssertTrue(driver.recordedLinkedVaults[0].hasSuffix("/vault/book-v1"))
        XCTAssertEqual(driver.recordedOpenedURLs.count, 1)
        XCTAssertTrue(driver.recordedOpenedURLs[0].hasPrefix("reader://open?path="))
        XCTAssertTrue(driver.recordedOpenedURLs[0].hasSuffix("&id=h_1"))
        // Original corpus v1 file must remain byte-for-byte unchanged after editBookFile(variant:)
        XCTAssertEqual(try String(contentsOf: v1URL, encoding: .utf8), "# Edition 1\nOriginal quote.\n")
    }

    func testLaunchAppFailsBeforeLaunchWhenSyncURLUnresolvedOrInvalid() throws {
        let driver = FakeE2EDriver()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )

        let unresolvedFlow = try FlowParser.parse(yaml: """
        - launchApp:
            clearState: true
            env:
              READER_TEST_SYNC_URL: "${env.READER_TEST_SYNC_URL_DEFINITELY_UNSET}"
        """, sourcePath: "sync-missing.yaml")
        let unresolvedResult = runner.runCase(ExpandedFlowCase(flow: unresolvedFlow, book: nil, storage: .sidecar))
        XCTAssertFalse(unresolvedResult.passed)
        XCTAssertEqual(launcher.launchCount, 0, "Must fail before launching the app when env var is missing")
        XCTAssertTrue(unresolvedResult.errorMessage?.contains("unresolved placeholder") == true)

        let nonLoopbackFlow = try FlowParser.parse(yaml: """
        - launchApp:
            clearState: true
            env:
              READER_TEST_SYNC_URL: "https://example.com/v1/reader"
        """, sourcePath: "sync-remote.yaml")
        let remoteResult = runner.runCase(ExpandedFlowCase(flow: nonLoopbackFlow, book: nil, storage: .sidecar))
        XCTAssertFalse(remoteResult.passed)
        XCTAssertEqual(launcher.launchCount, 0, "Must fail before launching the app when READER_TEST_SYNC_URL is non-loopback")
    }

    func testAssertSyncServerPollsUntilRecordsReachServerAndFailsOnValidationError() throws {
        final class FakeSyncFetcher: SyncServerStateFetching, @unchecked Sendable {
            var states: [SyncServerState]
            var calls = 0
            init(states: [SyncServerState]) { self.states = states }
            func fetchAdminState(syncBaseURL: URL) throws -> SyncServerState {
                calls += 1
                let idx = min(calls - 1, states.count - 1)
                return states[idx]
            }
        }

        let driver = FakeE2EDriver()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let okFetcher = FakeSyncFetcher(states: [
            SyncServerState(serverId: "srv_fake", seq: 0, books: 0, devices: 1, records: 0, blobs: 0, validationFailures: 0),
            SyncServerState(serverId: "srv_fake", seq: 2, books: 1, devices: 1, records: 1, blobs: 1, validationFailures: 0),
        ])
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            syncServerFetcher: okFetcher,
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 2.0, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let flow = try FlowParser.parse(yaml: """
        - launchApp:
            clearState: true
            env:
              READER_TEST_SYNC_URL: "http://127.0.0.1:43123/v1/reader"
        - assertSyncServer:
            url: "http://127.0.0.1:43123/v1/reader"
            minRecords: 1
            minBooks: 1
            timeout: 2
        """, sourcePath: "sync-ok.yaml")
        let passResult = runner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertTrue(passResult.passed, "Expected assertSyncServer to pass, got: \(passResult.errorMessage ?? "nil")")
        XCTAssertEqual(okFetcher.calls, 2)

        let badFetcher = FakeSyncFetcher(states: [
            SyncServerState(serverId: "srv_fake", seq: 2, books: 1, devices: 1, records: 1, blobs: 1, validationFailures: 1),
        ])
        let badRunner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            syncServerFetcher: badFetcher,
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 0.5, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let failResult = badRunner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertFalse(failResult.passed)
        XCTAssertTrue(failResult.errorMessage?.contains("validationFailures") == true)
    }

    func testAssertSyncServerRejectsReadingPositionOnlyWhenHighlightIsRequired() throws {
        final class FakeSyncFetcher: SyncServerStateFetching, @unchecked Sendable {
            var states: [SyncServerState]
            var calls = 0
            init(states: [SyncServerState]) { self.states = states }
            func fetchAdminState(syncBaseURL: URL) throws -> SyncServerState {
                calls += 1
                let idx = min(calls - 1, states.count - 1)
                return states[idx]
            }
        }

        let driver = FakeE2EDriver()
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)

        let flow = try FlowParser.parse(yaml: """
        appId: com.reader.Reader
        name: Sync Highlight Assertion
        ---
        - assertSyncServer:
            url: "http://127.0.0.1:43210/v1/reader"
            minRecords: 1
            minBooks: 1
            minHighlights: 1
            highlightQuoteContains: "brown fox"
            timeout: 0.3
        """, sourcePath: "sync-highlight.yaml")

        // A server that only synced a reading position satisfies minRecords/minBooks,
        // but must fail minHighlights and highlightQuoteContains.
        let positionOnlyFetcher = FakeSyncFetcher(states: [
            SyncServerState(
                serverId: "srv_fake",
                seq: 2,
                books: 1,
                devices: 1,
                records: 1,
                blobs: 1,
                validationFailures: 0,
                recordCountsByKind: ["reading_position": 1],
                recordSummaries: [
                    SyncServerRecordSummary(bookId: "b_1", kind: "reading_position", id: "rp_1", deleted: false, quote: nil),
                ]
            ),
        ])
        let positionOnlyRunner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            syncServerFetcher: positionOnlyFetcher,
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 0.3, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let positionOnlyResult = positionOnlyRunner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertFalse(positionOnlyResult.passed)
        XCTAssertTrue(positionOnlyResult.errorMessage?.contains("highlights") == true, "Expected highlight mismatch, got: \(positionOnlyResult.errorMessage ?? "nil")")
        XCTAssertTrue(positionOnlyResult.errorMessage?.contains("highlightQuoteContains") == true)

        // A deleted highlight must also fail.
        let deletedFetcher = FakeSyncFetcher(states: [
            SyncServerState(
                serverId: "srv_fake",
                seq: 3,
                books: 1,
                devices: 1,
                records: 2,
                blobs: 1,
                validationFailures: 0,
                recordCountsByKind: ["reading_position": 1],
                recordSummaries: [
                    SyncServerRecordSummary(bookId: "b_1", kind: "reading_position", id: "rp_1", deleted: false, quote: nil),
                    SyncServerRecordSummary(bookId: "b_1", kind: "highlight", id: "h_1", deleted: true, quote: "brown fox"),
                ]
            ),
        ])
        let deletedRunner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            syncServerFetcher: deletedFetcher,
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 0.3, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        XCTAssertFalse(deletedRunner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar)).passed)

        // A live highlight containing the expected quote must pass.
        let okFetcher = FakeSyncFetcher(states: [
            SyncServerState(
                serverId: "srv_fake",
                seq: 4,
                books: 1,
                devices: 1,
                records: 2,
                blobs: 1,
                validationFailures: 0,
                recordCountsByKind: ["reading_position": 1, "highlight": 1],
                recordSummaries: [
                    SyncServerRecordSummary(bookId: "b_1", kind: "reading_position", id: "rp_1", deleted: false, quote: nil),
                    SyncServerRecordSummary(bookId: "b_1", kind: "highlight", id: "h_1", deleted: false, quote: "The quick brown fox"),
                ]
            ),
        ])
        let okRunner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            syncServerFetcher: okFetcher,
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(defaultTimeoutSeconds: 0.3, pollIntervalSeconds: 0.1, runLeaksBeforeStop: false)
        )
        let okResult = okRunner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertTrue(okResult.passed, "Expected live highlight to pass, got: \(okResult.errorMessage ?? "nil")")
    }
}
