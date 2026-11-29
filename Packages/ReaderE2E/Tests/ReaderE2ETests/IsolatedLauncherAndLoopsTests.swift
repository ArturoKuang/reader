import Foundation
import XCTest
@testable import ReaderE2ECore

final class IsolatedLauncherAndLoopsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = URL(fileURLWithPath: "/private/tmp")
            .appendingPathComponent("reader-iso-test-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testPrepareSessionSetsUpSidecarFallbackAndVaultIsolation() throws {
        let bookURL = tempRoot.appendingPathComponent("demo.pdf")
        try Data("%PDF-1.4 demo content".utf8).write(to: bookURL)
        let book = CorpusBook(id: "pdf-demo", file: "demo.pdf", format: .pdf, tier: "S")

        let launcher = IsolatedAppLauncher(appBundlePath: "/nonexistent/Reader.app", tmpRoot: tempRoot.path)
        let fm = FileManager.default

        // Sidecar mode: writable book directory, tracked SHA-256
        let sidecarSession = try launcher.prepareSession(label: "sc", book: book, corpusRoot: tempRoot.path, storage: .sidecar)
        defer { launcher.cleanup(session: sidecarSession, keepEvidence: false) }
        XCTAssertTrue(sidecarSession.scratchDir.hasPrefix("/private/tmp"))
        XCTAssertTrue(fm.isWritableFile(atPath: URL(fileURLWithPath: try XCTUnwrap(sidecarSession.primaryBookPath)).deletingLastPathComponent().path))
        XCTAssertTrue(try launcher.verifyBookHashes(session: sidecarSession).passed)

        // Fallback mode: parent directory is read-only (0555)
        let fallbackSession = try launcher.prepareSession(label: "fb", book: book, corpusRoot: tempRoot.path, storage: .fallback)
        let roParent = URL(fileURLWithPath: try XCTUnwrap(fallbackSession.primaryBookPath)).deletingLastPathComponent().path
        let attrs = try fm.attributesOfItem(atPath: roParent)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o555)
        launcher.cleanup(session: fallbackSession, keepEvidence: false)
        XCTAssertFalse(fm.fileExists(atPath: fallbackSession.scratchDir))

        // Vault mode: .obsidian/ exists and notes/ exists beside book
        let vaultSession = try launcher.prepareSession(label: "vl", book: book, corpusRoot: tempRoot.path, storage: .vault)
        defer { launcher.cleanup(session: vaultSession, keepEvidence: false) }
        let vaultRoot = try XCTUnwrap(vaultSession.vaultDir)
        XCTAssertTrue(fm.fileExists(atPath: vaultRoot + "/.obsidian"))
        let bookParent = URL(fileURLWithPath: try XCTUnwrap(vaultSession.primaryBookPath)).deletingLastPathComponent().path
        XCTAssertTrue(fm.fileExists(atPath: bookParent + "/notes"))
    }

    func testProcessOwnsScratchRefusesUnrelatedPIDs() {
        let launcher = IsolatedAppLauncher(appBundlePath: "/nonexistent/Reader.app", tmpRoot: tempRoot.path)
        XCTAssertFalse(launcher.processOwnsScratch(pid: 1, scratchDir: "/private/tmp/reader-e2e-unique-99999"))
        XCTAssertFalse(launcher.processOwnsScratch(pid: ProcessInfo.processInfo.processIdentifier, scratchDir: "/private/tmp/reader-e2e-definitely-not-in-argv"))
    }

    func testSoakLoopDetectsUnboundedMemoryGrowthAndWritesEvidence() throws {
        let mb: UInt64 = 1024 * 1024
        var sampleIndex = 0
        let driver = FakeE2EDriver()
        driver.metricsHandler = {
            defer { sampleIndex += 1 }
            // After 3 warm-up cycles, leak 2 MB per cycle.
            let footprint = UInt64(80 + max(0, sampleIndex - 3) * 2) * mb
            return MetricsSnapshot(
                processes: [ProcessFootprint(pid: 4242, name: "Reader", role: "app", footprintBytes: footprint)]
            )
        }

        let flow = try FlowParser.parse(yaml: """
        name: Open close soak
        tags: [soak]
        ---
        - launchApp
        - repeat:
            times: 8
            commands:
              - sampleMemory: cycle
        """, sourcePath: "soak.yaml")

        let logDir = tempRoot.appendingPathComponent("logs").path
        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false, logDirectory: logDir, keepScratchOnFailure: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.memorySamples.count, 8)
        XCTAssertEqual(result.memoryReport?.passed, false)
        let evidenceDir = try XCTUnwrap(result.evidencePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: evidenceDir + "/memory-series.json"))
    }

    func testInteractionStepsMenuScrollUntilVisibleRepeatWhileAndMetrics() throws {
        let driver = FakeE2EDriver()
        var scrollCount = 0
        var stillShowingBanner = 2

        driver.treeHandler = { _ in
            var children: [ElementNode] = [
                ElementNode(ref: "btn-hl-3", role: "AXButton", title: "Blue", identifier: "highlight-color-3", frame: ElementRect(x: 10, y: 10, width: 40, height: 24)),
            ]
            if scrollCount >= 2 {
                children.append(ElementNode(ref: "ch2", role: "AXStaticText", title: "Chapter 2", frame: ElementRect(x: 20, y: 100, width: 200, height: 24)))
            }
            if stillShowingBanner > 0 {
                children.append(ElementNode(ref: "banner", role: "AXButton", title: "Dismiss", identifier: "banner-btn", frame: ElementRect(x: 20, y: 20, width: 80, height: 24)))
            }
            return ElementTreeResult(windows: [
                WindowTree(
                    title: "Book.pdf",
                    isKey: true,
                    frame: ElementRect(x: 0, y: 0, width: 1000, height: 800),
                    root: ElementNode(ref: "root", role: "AXWindow", frame: ElementRect(x: 0, y: 0, width: 1000, height: 800), children: children)
                ),
            ])
        }

        // Intercept key/press side-effects via a lightweight wrapper or check recorded commands
        let flow = try FlowParser.parse(yaml: """
        - launchApp
        - doubleTapOn:
            id: highlight-color-3
        - longPressOn:
            id: highlight-color-3
        - tapOn:
            menu: [File, Save]
        - inputText: "Draft"
        - eraseText: 2
        - eraseText
        - setAppearance: dark
        - recordMetrics: warmup
        - takeScreenshot: final
        - assertVisible:
            id: banner-btn
        - extendedWaitUntil:
            notVisible:
              id: nonexistent
            timeout: 1
        """, sourcePath: "interactions.yaml")

        let launcher = FakeAppLauncher(driver: driver, baseTmpDir: tempRoot.path)
        let runner = FlowRunner(
            launcher: launcher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )
        let result = runner.runCase(ExpandedFlowCase(flow: flow, book: nil, storage: .sidecar))
        XCTAssertTrue(result.passed, "Expected interactions to pass, got: \(result.errorMessage ?? "nil")")
        XCTAssertEqual(driver.recordedClicks.count, 2)
        XCTAssertEqual(driver.recordedClicks[0].count, 2)
        XCTAssertEqual(driver.recordedClicks[0].button, .left)
        XCTAssertEqual(driver.recordedClicks[1].count, 1)
        XCTAssertEqual(driver.recordedClicks[1].button, .right)
        XCTAssertEqual(driver.recordedMenus, [["File", "Save"]])
        XCTAssertEqual(driver.recordedTexts, ["Draft"])
        XCTAssertEqual(driver.currentState.appearance, .dark)
        XCTAssertNotNil(result.recordedMetrics["warmup"])
        XCTAssertEqual(result.screenshots.first?.name, "final")

        // Also test scrollUntilVisible by advancing scrollCount on pageDown keys
        scrollCount = 0
        stillShowingBanner = 0
        let scrollDriver = ScrollTrackingDriver(base: driver) { key in
            if key == "pageDown" { scrollCount += 1 }
        }
        let scrollFlow = try FlowParser.parse(yaml: """
        - launchApp
        - scrollUntilVisible:
            element:
              text: "Chapter 2"
            direction: down
            maxAttempts: 5
        """, sourcePath: "scroll.yaml")
        let scrollLauncher = CustomDriverLauncher(driver: scrollDriver, baseTmpDir: tempRoot.path)
        let scrollRunner = FlowRunner(
            launcher: scrollLauncher,
            leaksRunner: FakeLeaksRunner(),
            clock: VirtualClock(),
            config: FlowRunnerConfiguration(runLeaksBeforeStop: false)
        )
        let scrollResult = scrollRunner.runCase(ExpandedFlowCase(flow: scrollFlow, book: nil, storage: .sidecar))
        XCTAssertTrue(scrollResult.passed, "Expected scrollUntilVisible to pass, got: \(scrollResult.errorMessage ?? "nil")")
        XCTAssertEqual(scrollCount, 2)
    }
}

private final class ScrollTrackingDriver: E2EDriver, @unchecked Sendable {
    let base: FakeE2EDriver
    let onKey: (String) -> Void

    init(base: FakeE2EDriver, onKey: @escaping (String) -> Void) {
        self.base = base
        self.onKey = onKey
    }

    func tree(window: String?) throws -> ElementTreeResult { try base.tree(window: window) }
    func press(ref: String) throws -> PressResult { try base.press(ref: ref) }
    func click(ref: String?, point: ElementPoint?, window: String?, count: Int, button: ClickButton) throws -> ClickResult {
        try base.click(ref: ref, point: point, window: window, count: count, button: button)
    }
    func key(key: String, modifiers: [KeyModifier]) throws -> KeyResult {
        onKey(key)
        return try base.key(key: key, modifiers: modifiers)
    }
    func text(string: String) throws -> TextResult { try base.text(string: string) }
    func menu(path: [String]) throws -> MenuResult { try base.menu(path: path) }
    func openBook(path: String) throws -> OpenBookResult { try base.openBook(path: path) }
    func openURL(url: String) throws -> OpenURLResult { try base.openURL(url: url) }
    func linkVault(path: String) throws -> LinkVaultResult { try base.linkVault(path: path) }
    func selectQuote(quote: String, prefix: String?, suffix: String?, occurrence: Int?) throws -> SelectQuoteResult {
        try base.selectQuote(quote: quote, prefix: prefix, suffix: suffix, occurrence: occurrence)
    }
    func web(script: String, window: String?) throws -> WebQueryResult { try base.web(script: script, window: window) }
    func signals(since: Int) throws -> SignalsResult { try base.signals(since: since) }
    func state() throws -> AppState { try base.state() }
    func snapshot(window: String?) throws -> SnapshotResult { try base.snapshot(window: window) }
    func metrics() throws -> MetricsSnapshot { try base.metrics() }
    func appearance(mode: AppearanceMode) throws -> AppearanceResult { try base.appearance(mode: mode) }
    func quit() throws -> QuitResult { try base.quit() }
}

private final class CustomDriverLauncher: AppLauncher, @unchecked Sendable {
    let driver: E2EDriver
    let baseTmpDir: String

    init(driver: E2EDriver, baseTmpDir: String) {
        self.driver = driver
        self.baseTmpDir = baseTmpDir
    }

    func prepareSession(label: String, book: CorpusBook?, corpusRoot: String, storage: StorageMode) throws -> IsolatedSession {
        try IsolatedAppLauncher(appBundlePath: "/nonexistent/Reader.app", tmpRoot: baseTmpDir)
            .prepareSession(label: label, book: book, corpusRoot: corpusRoot, storage: storage)
    }

    func launch(session: inout IsolatedSession, clearState: Bool, arguments: [String], env: [String: String]) throws -> E2EDriver {
        session.pid = 4242
        return driver
    }

    func stop(session: inout IsolatedSession, driver: E2EDriver?) throws { session.pid = nil }
    func verifyBookHashes(session: IsolatedSession) throws -> BookHashCheckResult {
        BookHashCheckResult(checkedCount: 0, violations: [])
    }
    func refreshBookHash(session: inout IsolatedSession, bookPath: String) throws {}
    func cleanup(session: IsolatedSession, keepEvidence: Bool) {
        try? FileManager.default.removeItem(atPath: session.scratchDir)
    }
}
