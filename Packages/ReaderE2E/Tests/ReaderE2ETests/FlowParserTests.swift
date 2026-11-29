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
}
