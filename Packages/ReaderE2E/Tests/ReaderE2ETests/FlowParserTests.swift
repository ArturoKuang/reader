import XCTest
@testable import ReaderE2ECore

final class FlowParserTests: XCTestCase {
    func testParsesSpecHighlightSaveReopenFlow() throws {
        let yaml = """
        appId: com.reader.Reader
        name: Highlight, save, reopen
        tags: [pr, annotations]
        books:
          formats: [pdf, epub, markdown]
          tier: S
          tags: [text-layer]
        storage: [sidecar, fallback, vault]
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
        - stopApp
        - launchApp
        - runFlow: common/open-book.yaml
        - assertState:
            highlights: 1
        - assertVisible:
            web: { highlights: 1 }
            when: { format: [epub, markdown] }
        - assertBookUnchanged
        """

        let flow = try FlowParser.parse(yaml: yaml, sourcePath: "highlight-save-reopen.yaml")
        XCTAssertEqual(flow.header.appId, "com.reader.Reader")
        XCTAssertEqual(flow.header.name, "Highlight, save, reopen")
        XCTAssertEqual(flow.header.tags, ["pr", "annotations"])
        XCTAssertEqual(flow.header.books?.formats, [.pdf, .epub, .markdown])
        XCTAssertEqual(flow.header.books?.tiers, ["S"])
        XCTAssertEqual(flow.header.books?.tags, ["text-layer"])
        XCTAssertEqual(flow.header.storage, [.sidecar, .fallback, .vault])
        XCTAssertEqual(flow.steps.count, 13)

        XCTAssertEqual(flow.steps[0].kind, .launchApp(clearState: true, arguments: [], env: [:]))
        XCTAssertEqual(flow.steps[1].kind, .runFlow(file: "common/open-book.yaml", inlineSteps: nil, env: [:]))
        XCTAssertEqual(flow.steps[2].kind, .selectQuote(quote: "${book.quote}", prefix: nil, suffix: nil, occurrence: nil, timeout: nil))
        XCTAssertEqual(flow.steps[4].kind, .pressKey(key: "s", modifiers: [.cmd], count: 1))
        XCTAssertEqual(flow.steps[5].kind, .waitForSignal(name: "reader.sidecar.saved", timeout: nil))
        XCTAssertEqual(flow.steps[11].when?.formats, [.epub, .markdown])
        if case .assertVisible(let selector, _) = flow.steps[11].kind {
            XCTAssertEqual(selector.web?.highlights, 1)
        } else {
            XCTFail("Expected assertVisible at step 11")
        }
        XCTAssertEqual(flow.steps[12].kind, .assertBookUnchanged)
    }

    func testParsesAllMaestroAndReaderSteps() throws {
        let yaml = """
        - launchApp
        - openBook: ${book.path}
        - doubleTapOn:
            id: word-target
        - longPressOn:
            text: "Highlight.*"
        - tapOn:
            menu: [File, Save]
        - inputText: "My margin note"
        - eraseText: 4
        - extendedWaitUntil:
            visible:
              id: note-popover
            timeout: 5
        - scroll:
            direction: down
            times: 2
        - scrollUntilVisible:
            element:
              text: "Chapter 2"
            direction: down
            maxAttempts: 5
        - repeat:
            times: 3
            commands:
              - sampleMemory: cycle
        - takeScreenshot: after-note
        - editBookFile:
            append: "\\n## Extra"
        - setAppearance: dark
        - recordMetrics: open-warm
        - checkLeaks
        - assertNotVisible:
            id: error-banner
        - stopApp
        """

        let flow = try FlowParser.parse(yaml: yaml, sourcePath: "subflow.yaml")
        XCTAssertEqual(flow.steps.count, 18)
        if case .tapOn(let selector, _) = flow.steps[4].kind {
            XCTAssertEqual(selector.menu, ["File", "Save"])
        } else {
            XCTFail("Expected menu tapOn")
        }
        XCTAssertEqual(flow.steps[13].kind, .setAppearance(.dark))
        XCTAssertEqual(flow.steps[14].kind, .recordMetrics(name: "open-warm"))
        XCTAssertEqual(flow.steps[15].kind, .checkLeaks(allowlistPath: nil))
    }

    func testStrictlyRejectsUnknownStep() {
        let yaml = """
        name: Typo test
        ---
        - launchApp
        - tapon:
            id: highlight-color-1
        """
        XCTAssertThrowsError(try FlowParser.parse(yaml: yaml, sourcePath: "bad.yaml")) { error in
            guard case FlowParseError.unknownStep(let path, let idx, let name) = error else {
                XCTFail("Expected unknownStep error, got \(error)")
                return
            }
            XCTAssertEqual(path, "bad.yaml")
            XCTAssertEqual(idx, 1)
            XCTAssertEqual(name, "tapon")
        }
    }

    func testStrictlyRejectsUnknownHeaderAndStepKeys() {
        let badHeader = """
        name: Bad header
        unknownHeaderField: 123
        ---
        - launchApp
        """
        XCTAssertThrowsError(try FlowParser.parse(yaml: badHeader, sourcePath: "h.yaml")) { error in
            guard case FlowParseError.unknownHeaderKey(_, let key) = error else {
                XCTFail("Expected unknownHeaderKey, got \(error)")
                return
            }
            XCTAssertEqual(key, "unknownHeaderField")
        }

        let badStepKey = """
        - assertSidecar:
            highlights: 1
            bogusField: true
        """
        XCTAssertThrowsError(try FlowParser.parse(yaml: badStepKey, sourcePath: "s.yaml")) { error in
            guard case FlowParseError.unknownStepKey(_, _, let step, let key) = error else {
                XCTFail("Expected unknownStepKey, got \(error)")
                return
            }
            XCTAssertEqual(step, "assertSidecar")
            XCTAssertEqual(key, "bogusField")
        }
    }

    func testParsesOpenURLLinkVaultBrokenOpenBookAndDynamicRepeat() throws {
        let yaml = """
        - openBook:
            bookId: pdf-outline
            expectError: true
        - openURL: "reader://open?path=${book.path.encoded}&id=${state.firstHighlightID}"
        - linkVault
        - repeat:
            times: "${env.SOAK_CYCLES}"
            commands:
              - sampleMemory: soak
        - assertState:
            panes: 2
            activePane: 1
            ttsStatus: playing
            syncState: synced
            needsReanchor: true
            notice: "Re-anchor"
        """
        let flow = try FlowParser.parse(yaml: yaml, sourcePath: "ext.yaml")
        XCTAssertEqual(flow.steps.count, 5)
        XCTAssertEqual(flow.steps[0].kind, .openBook(path: nil, bookId: "pdf-outline", expectError: true, timeout: nil))
        XCTAssertEqual(flow.steps[1].kind, .openURL(url: "reader://open?path=${book.path.encoded}&id=${state.firstHighlightID}", timeout: nil))
        XCTAssertEqual(flow.steps[2].kind, .linkVault(path: nil))
        if case .repeatSteps(let times, let expr, _, _, _) = flow.steps[3].kind {
            XCTAssertNil(times)
            XCTAssertEqual(expr, "${env.SOAK_CYCLES}")
        } else {
            XCTFail("Expected repeatSteps")
        }
        if case .assertState(let assertion, _) = flow.steps[4].kind {
            XCTAssertEqual(assertion.panes, 2)
            XCTAssertEqual(assertion.activePane, 1)
            XCTAssertEqual(assertion.ttsStatus, "playing")
            XCTAssertEqual(assertion.syncState, "synced")
            XCTAssertEqual(assertion.needsReanchor, true)
            XCTAssertEqual(assertion.notice, "Re-anchor")
        } else {
            XCTFail("Expected assertState")
        }
    }

    func testDiscoverFlowsRecursesSubdirectoriesAndSkipsCommon() throws {
        let root = URL(fileURLWithPath: "/private/tmp/reader-e2e-discover-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("common"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("soak"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try "- launchApp\n".write(to: root.appendingPathComponent("smoke.yaml"), atomically: true, encoding: .utf8)
        try "- openBook\n".write(to: root.appendingPathComponent("common/open-book.yaml"), atomically: true, encoding: .utf8)
        try "- launchApp\n".write(to: root.appendingPathComponent("soak/open-close-30x.yaml"), atomically: true, encoding: .utf8)

        let discovered = try ReaderFlowCLI.discoverFlows(at: root.path)
        XCTAssertEqual(discovered.count, 2)
        XCTAssertTrue(discovered.contains { $0.hasSuffix("/smoke.yaml") })
        XCTAssertTrue(discovered.contains { $0.hasSuffix("/soak/open-close-30x.yaml") })
        XCTAssertFalse(discovered.contains { $0.contains("/common/") })
    }

    func testVariableSubstitution() {
        let vars = [
            "book.path": "/private/tmp/book.pdf",
            "book.id": "pdf-text-10p",
            "book.quote": "brown fox",
            "book.format": "pdf",
            "storage": "sidecar",
            "CUSTOM": "hello",
        ]
        let rendered = FlowParser.substitute(
            "${book.id}|${book.format}|${storage}|${book.quote}|${env.CUSTOM}|${env.SYS_VAR}|${unknown}",
            variables: vars,
            environment: ["SYS_VAR": "from-env"]
        )
        XCTAssertEqual(rendered, "pdf-text-10p|pdf|sidecar|brown fox|hello|from-env|${unknown}")
    }

    func testParsesAssertSyncServerStep() throws {
        let yaml = """
        - assertSyncServer:
            url: "${env.READER_TEST_SYNC_URL}"
            minRecords: 1
            minBooks: 1
            maxValidationFailures: 0
            timeout: 15
        """
        let flow = try FlowParser.parse(yaml: yaml, sourcePath: "sync.yaml")
        XCTAssertEqual(flow.steps.count, 1)
        if case .assertSyncServer(let assertion, let timeout) = flow.steps[0].kind {
            XCTAssertEqual(assertion.url, "${env.READER_TEST_SYNC_URL}")
            XCTAssertEqual(assertion.minRecords, 1)
            XCTAssertEqual(assertion.minBooks, 1)
            XCTAssertEqual(assertion.maxValidationFailures, 0)
            XCTAssertEqual(timeout, 15)
        } else {
            XCTFail("Expected assertSyncServer step")
        }
    }

    func testValidateIncludesDetectsMissingTargetsNestedInRepeatAndCycles() throws {
        let root = URL(fileURLWithPath: "/private/tmp/reader-e2e-includes-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("common"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("soak"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try "- openBook\n".write(to: root.appendingPathComponent("common/open-book.yaml"), atomically: true, encoding: .utf8)

        let badSoak = root.appendingPathComponent("soak/broken.yaml")
        try """
        - repeat:
            times: 2
            commands:
              - runFlow: common/open-book.yaml
        """.write(to: badSoak, atomically: true, encoding: .utf8)
        let badFlow = try FlowParser.parseFile(at: badSoak.path)
        XCTAssertThrowsError(try FlowParser.validateIncludes(for: badFlow)) { error in
            guard case FlowParseError.missingIncludedFlow(_, _, let include, let resolved) = error else {
                XCTFail("Expected missingIncludedFlow, got \(error)")
                return
            }
            XCTAssertEqual(include, "common/open-book.yaml")
            XCTAssertTrue(resolved.hasSuffix("/soak/common/open-book.yaml"))
        }

        let goodSoak = root.appendingPathComponent("soak/good.yaml")
        try """
        - repeat:
            times: 2
            commands:
              - runFlow: ../common/open-book.yaml
        """.write(to: goodSoak, atomically: true, encoding: .utf8)
        let goodFlow = try FlowParser.parseFile(at: goodSoak.path)
        XCTAssertNoThrow(try FlowParser.validateIncludes(for: goodFlow))

        let cycleA = root.appendingPathComponent("cycle-a.yaml")
        let cycleB = root.appendingPathComponent("cycle-b.yaml")
        try "- runFlow: cycle-b.yaml\n".write(to: cycleA, atomically: true, encoding: .utf8)
        try "- runFlow: cycle-a.yaml\n".write(to: cycleB, atomically: true, encoding: .utf8)
        let cycleFlow = try FlowParser.parseFile(at: cycleA.path)
        XCTAssertThrowsError(try FlowParser.validateIncludes(for: cycleFlow)) { error in
            guard case FlowParseError.cyclicFlowInclude = error else {
                XCTFail("Expected cyclicFlowInclude, got \(error)")
                return
            }
        }
    }

    func testAllRepositoryE2EFlowsParseAndHaveValidIncludes() throws {
        // Repo root is 4 levels above Packages/ReaderE2E/Tests/ReaderE2ETests/FlowParserTests.swift
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let flowsDir = repoRoot.appendingPathComponent("Tests/E2E/flows").path
        let flowPaths = try ReaderFlowCLI.discoverFlows(at: flowsDir)
        XCTAssertFalse(flowPaths.isEmpty, "Expected E2E flows under \(flowsDir)")
        for path in flowPaths {
            let flow = try FlowParser.parseFile(at: path)
            try FlowParser.validateIncludes(for: flow)
        }
    }
}
