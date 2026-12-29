import AppKit
import PDFKit
import ReaderCore
import ReaderTestSupport
import XCTest
@testable import Reader

/// Help with a selected passage, from the offer to the note on disk.
final class PassageHelpTests: XCTestCase {
    private var staged: StagedBook?
    private var document: ReaderDocument?
    private var windowController: ReaderWindowController?

    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        let env = AppEnvironment.current
        var settings = env.settings.load()
        settings.claudeCLIPath = "/fake/bin/claude"
        settings.defaultProvider = .claudeCLI
        env.settings.save(settings)
        FastLookupRouter.shared.resetCooldowns()
    }

    override func tearDownWithError() throws {
        AppTestHarness.closeAllOpenDocuments()
        staged?.cleanup()
        staged = nil
        AppTestHarness.resetIsolatedAppState()
        try super.tearDownWithError()
    }

    private func open(_ id: String, named name: String) throws -> (session: ReaderSession, window: ReaderWindowController, pane: any ReadingPaneContent) {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let staged = try AppTestHarness.stageBook(try XCTUnwrap(manifest.book(id: id)), mode: .sidecar, paths: paths, caseName: name)
        self.staged = staged
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL)
        document = doc
        windowController = wc
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path))
        wc.window?.setContentSize(NSSize(width: 1240, height: 800))
        wc.window?.makeKeyAndOrderFront(nil)
        AppTestHarness.drainRunLoop(cycles: 4)
        return (try XCTUnwrap(doc.session), wc, try XCTUnwrap(wc.activePaneController))
    }

    /// Selects the page's text from `first` to the end of `last`, as a finished drag would.
    private func select(from first: String, to last: String, page number: Int, in pdf: PDFContainerViewController) throws -> String {
        let page = try XCTUnwrap(pdf.pdfView.document?.page(at: number - 1))
        let text = try XCTUnwrap(page.string) as NSString
        let start = text.range(of: first)
        let end = text.range(of: last, range: NSRange(location: start.location, length: text.length - start.location))
        let selection = try XCTUnwrap(page.selection(for: NSUnionRange(start, end)))
        pdf.pdfView.go(to: selection)
        pdf.pdfView.setCurrentSelection(selection, animate: false)
        AppTestHarness.drainRunLoop(cycles: 2)
        pdf.captureSelection()
        return selection.string ?? ""
    }

    private var tutor: FakeCommandRunner { AppEnvironment.current.fakeCommandRunner! }

    func testASentenceIsExplainedBesideThePageAndTheReadersWordsReachTheDisk() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-sentence")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        let help = try XCTUnwrap(wc.helpCard.model)
        XCTAssertEqual(help.phase, .offer)
        XCTAssertEqual(help.size, .sentence)
        XCTAssertTrue(tutor.recordedInvocations.isEmpty, "The tutor never speaks first")
        let width = pdf.pdfView.frame.width

        tutor.enqueueClaude(text: "> brown\nThe color of the animal.\n\n> lazy\nIt does not want to move.")
        XCTAssertTrue(wc.helpCard.handleReturn())
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { help.phase == .answer && !help.pieces.isEmpty })
        XCTAssertEqual(help.pieces.map(\.quote), ["brown", "lazy"])
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { wc.helpCard.isBeside })
        XCTAssertLessThan(pdf.pdfView.frame.width, width, "The page makes room for the card")
        XCTAssertEqual(pdf.helpOverlay.marks.count, 2)
        XCTAssertTrue(pdf.helpOverlay.marks.allSatisfy { !$0.rects.isEmpty && $0.number == nil })

        tutor.enqueueClaude(text: "It is an animal story.")
        help.draft = "What is this about?"
        help.sendQuestion()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { help.turns.last?.answer != nil })

        help.write()
        XCTAssertEqual(help.question, "What is this about?", "The heading is the reader's last question")
        XCTAssertFalse(help.hasDraftNote)
        help.words = "A quick one jumps over a slow one."
        help.compare()
        XCTAssertTrue(help.comparing)
        help.keep()
        XCTAssertFalse(wc.helpCard.isShowing)
        XCTAssertEqual(pdf.pdfView.frame.width, width - CGFloat(MarginLayout.pdfGutterWidth(containerWidth: Double(width), showMarginNotes: true)), accuracy: 1, "The page gives up only the margin its new note is in")
        let note = try XCTUnwrap(session.notes.last)
        XCTAssertEqual(NoteQuestion.split(note.body).question, "What is this about?")

        try session.saveNow()
        let onDisk = try String(contentsOfFile: Paths.join(session.directory, "notes.md"), encoding: .utf8)
        XCTAssertTrue(onDisk.contains("A quick one jumps over a slow one."), onDisk)
        try staged?.hashGuard.verify()
    }

    func testAnArgumentsStepsAreNumberedOnThePageAndRememberedForNextTime() throws {
        let (_, wc, pane) = try open("markdown-journal", named: "help-argument")
        let web = try XCTUnwrap(pane as? WebDocumentContainerViewController)
        let webView = try XCTUnwrap(web.webView)
        let first = try XCTUnwrap(try AppTestHarness.evaluateJS("""
        (() => {
          const block = [...document.querySelectorAll("p")].sort((a, b) => b.textContent.length - a.textContent.length)[0];
          const range = document.createRange();
          range.selectNodeContents(block);
          getSelection().removeAllRanges();
          getSelection().addRange(range);
          return block.textContent.trim();
        })()
        """, in: webView) as? String)
        let words = first.split(separator: " ").map(String.init)
        let selection = SelectionContext(text: first, page: nil, cfi: nil, section: nil, prefix: "", suffix: "", sentence: first, rects: [], ttsStart: nil)
        let session = try XCTUnwrap(document?.session)
        tutor.enqueueClaude(text: "> \(words.prefix(2).joined(separator: " "))\nIt opens.\n\n> \(words.suffix(2).joined(separator: " "))\nIt closes.")
        let help = PassageHelpModel(selection: selection, session: session, size: .argument)
        wc.helpCard.open(help, in: web, window: wc)
        help.start()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { help.phase == .answer })
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            (try? AppTestHarness.evaluateJS("[...document.querySelectorAll('.reader-help-number')].map(node => node.textContent).join()", in: webView) as? String) == "1,2"
        }, "Both steps must be numbered beside the text")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.helpCard.isBeside })

        XCTAssertTrue(wc.helpCard.handleEscape())
        XCTAssertFalse(wc.helpCard.isShowing)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            (try? AppTestHarness.evaluateJS("document.querySelectorAll('.reader-help-number').length", in: webView) as? Int) == 0
        }, "Nothing is left on the page once help closes")

        let again = PassageHelpModel(selection: selection, session: session, size: .argument)
        again.start()
        XCTAssertEqual(again.phase, .answer)
        XCTAssertEqual(again.pieces, help.pieces)
        XCTAssertEqual(tutor.recordedInvocations.count, 1)
    }

    func testAnEPUBMakesRoomAndTakesItBack() throws {
        let (session, wc, pane) = try open("epub-v3-nav", named: "help-epub")
        let web = try XCTUnwrap(pane as? WebDocumentContainerViewController)
        let webView = try XCTUnwrap(web.webView)
        func left() -> Double { (try? AppTestHarness.evaluateJS("document.querySelector('p').getBoundingClientRect().left", in: webView) as? Double) ?? -1 }
        let before = left()
        let text = "Morning crews open the tidal observatory at six."
        let selection = SelectionContext(text: text, page: nil, cfi: nil, section: nil, prefix: "", suffix: "", sentence: text, rects: [], ttsStart: nil)
        let help = PassageHelpModel(selection: selection, session: session)
        wc.helpCard.open(help, in: web, window: wc)
        AppTestHarness.drainRunLoop(cycles: 4)
        XCTAssertEqual(left(), before, "An offer never moves the page")
        tutor.enqueueClaude(text: "> tidal observatory\nA place for watching the sea's rise and fall.")
        help.start()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.helpCard.isBeside })
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { left() < before - 1 }, "The text slides left to make room")
        wc.helpCard.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { abs(left() - before) < 1 })
    }

    func testEveryOfferFitsItsButtonsAndOpensANoteWithoutCallingTheTutor() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-write")
        let window = try XCTUnwrap(wc.window)
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        let selection = try XCTUnwrap(session.selection)
        let walker = E2ETreeWalker.shared
        func button(_ id: AccessibilityID, in node: E2EElementNode) -> String? {
            if node.identifier == id.rawValue { return node.ref }
            for child in node.children {
                if let ref = button(id, in: child) { return ref }
            }
            return nil
        }
        for size in [HelpSize.word, .sentence, .argument] {
            let help = PassageHelpModel(selection: selection, session: session, size: size)
            wc.helpCard.open(help, in: pdf, window: wc)
            // Let SwiftUI replace the initial 60pt frame with the measured single row.
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
                (wc.helpCard.cardFrame?.height ?? .infinity) < 60
            })
            AppTestHarness.drainRunLoop()
            let tree = try XCTUnwrap(walker.buildTree(windowFilter: nil).windows.first(where: \.isKey))
            let card = window.convertToScreen(try XCTUnwrap(wc.helpCard.cardFrame))
            let controls = try [AccessibilityID.helpStartButton, .helpWriteButton, .helpMoreButton].map { id in
                let ref = try XCTUnwrap(button(id, in: tree.root), id.rawValue)
                let frame = try XCTUnwrap(walker.target(for: ref)?.screenFrame)
                XCTAssertTrue(card.contains(frame), "\(size) clips \(id.rawValue) at \(frame) in \(card)")
                XCTAssertGreaterThanOrEqual(frame.height, 32)
                return (ref: ref, frame: frame)
            }
            XCTAssertGreaterThanOrEqual(controls[1].frame.width, 46)
            XCTAssertGreaterThanOrEqual(controls[2].frame.width, 36)
            let row = controls.map(\.frame).sorted { $0.minX < $1.minX }
            for (left, right) in zip(row, row.dropFirst()) {
                XCTAssertGreaterThanOrEqual(right.minX - left.maxX, 4)
            }
            // Keep the same margin fit for every primary label. The secondary
            // controls, two gaps and outer insets need 100 points in total.
            // Allow one more for the integral window frame.
            XCTAssertLessThanOrEqual(card.width - controls[0].frame.width, 101)
            _ = try E2EInputActions.press(ref: controls[1].ref)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { help.phase == .writing })
            XCTAssertTrue(wc.helpCard.handleEscape())
            XCTAssertEqual(help.phase, .offer)
        }
        wc.helpCard.close()
        XCTAssertTrue(tutor.recordedInvocations.isEmpty)
        try staged?.hashGuard.verify()
    }

    func testHelpConnectorClearsTheFirstLineBesideADropCap() throws {
        let (_, _, pane) = try open("markdown-journal", named: "help-drop-cap")
        let web = try XCTUnwrap(pane as? WebDocumentContainerViewController)
        let webView = try XCTUnwrap(web.webView)
        let quote = "Imagine throwing a stone."
        let width = try XCTUnwrap(try AppTestHarness.evaluateJS("""
            (() => {
                const p = document.querySelector('#reader-md-article p');
                const cap = document.createElement('span');
                cap.className = 'reader-initial';
                cap.textContent = 'I';
                const rest = document.createTextNode('magine throwing a stone. With each throw it lands a little farther away.');
                p.replaceChildren(cap, rest);
                getSelection().removeAllRanges();
                const line = document.createRange();
                line.selectNodeContents(rest);
                return line.getClientRects()[0].width;
            })()
            """, in: webView) as? Double)
        XCTAssertGreaterThan(width, 300)
        let selection = SelectionContext(text: quote, page: nil, cfi: nil, section: nil, prefix: "", suffix: "",
                                         sentence: quote, rects: [], ttsStart: nil)
        var placement: HelpPlace?
        web.beginHelp(selection) { placement = $0 }
        defer { web.endHelp() }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { placement != nil })
        let actual = try XCTUnwrap(placement)
        XCTAssertGreaterThanOrEqual(actual.line.width, width - 1)
        XCTAssertGreaterThan(actual.line.maxX, actual.passage.maxX + 50)
        XCTAssertLessThan(actual.line.height, actual.passage.height)
        try staged?.hashGuard.verify()
    }

    func testCompactOfferFollowsTheColumnAsTheAvailableMarginChanges() throws {
        let (session, wc, pane) = try open("markdown-journal", named: "help-compact-margin")
        let web = try XCTUnwrap(pane as? WebDocumentContainerViewController)
        let webView = try XCTUnwrap(web.webView)
        let passage = "Compute drift velocity across the channel narrows."
        let selection = SelectionContext(text: passage, page: nil, cfi: nil, section: nil, prefix: "", suffix: "",
                                         sentence: passage, rects: [], ttsStart: nil)
        let help = PassageHelpModel(selection: selection, session: session, size: .sentence)
        wc.helpCard.open(help, in: web, window: wc)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) {
            (wc.helpCard.cardFrame?.height ?? .infinity) < 60
        })
        let before = try AppTestHarness.evaluateJS("[scrollX, scrollY, innerWidth]", in: webView) as? [Double]
        let move = try XCTUnwrap(web.onHelpMove)
        let bounds = webView.convert(web.view.visibleRect, from: web.view)
        let line = NSRect(x: bounds.midX - 100, y: bounds.midY, width: 180, height: 20)
        for margin in [288.0, 215.0, 360.0, 288.0] {
            let edge = bounds.maxX - margin
            move(HelpPlace(line: line, passage: line, edge: edge))
            AppTestHarness.drainRunLoop()
            let card = webView.convert(try XCTUnwrap(wc.helpCard.cardFrame), from: nil)
            XCTAssertEqual(wc.helpCard.isBeside, margin > 215, "Available margin \(margin)")
            XCTAssertTrue(bounds.contains(card))
            XCTAssertFalse(line.intersects(card))
            if wc.helpCard.isBeside {
                XCTAssertGreaterThan(card.minX, edge)
                XCTAssertLessThan(card.width, HelpCardController.width)
            }
        }
        let after = try AppTestHarness.evaluateJS("[scrollX, scrollY, innerWidth]", in: webView) as? [Double]
        XCTAssertNotNil(before)
        XCTAssertEqual(before, after)
        XCTAssertTrue(help.isBareOffer)
        let away = line.offsetBy(dx: 0, dy: bounds.height * 2)
        move(HelpPlace(line: away, passage: away, edge: bounds.maxX - 288))
        XCTAssertFalse(wc.helpCard.handleReturn(), "An offscreen offer must not ask the tutor")
        move(HelpPlace(line: line, passage: line, edge: bounds.maxX - 288))
        XCTAssertTrue(help.isBareOffer)
        XCTAssertTrue(tutor.recordedInvocations.isEmpty)
        wc.helpCard.close()
    }

    func testOpeningStudyRetiresTheSelectionOfferAndPreservesAnOpenEditor() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-study")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        let quote = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        XCTAssertTrue(try XCTUnwrap(wc.helpCard.model).isBareOffer)
        wc.checkMyWords(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { session.learning.honestCheckFocus?.text == quote })
        XCTAssertFalse(wc.helpCard.isShowing)

        _ = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        XCTAssertTrue(wc.helpCard.isShowing)
        wc.wrapUpChapter(nil)
        XCTAssertFalse(wc.helpCard.isShowing)

        _ = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        let writing = try XCTUnwrap(wc.helpCard.model)
        writing.write()
        writing.words = "An unfinished thought"
        wc.checkMyWords(nil)
        AppTestHarness.drainRunLoop(cycles: 3)
        XCTAssertTrue(wc.helpCard.model === writing)
        XCTAssertEqual(writing.words, "An unfinished thought")
        XCTAssertTrue(session.notes.isEmpty)
        XCTAssertTrue(tutor.recordedInvocations.isEmpty)
        try staged?.hashGuard.verify()
    }

    func testEditorFocusWaitsForItsWindowAndRunsOnce() throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let other = NSTextView(frame: frame)
        host.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(other))
        for editor: ReaderInputTextView in [ComposerNSTextView(frame: frame), PlaceholderLearningNSTextView(frame: frame)] {
            editor.string = "A draft 📚"
            editor.requestFocus(at: .end)
            AppTestHarness.drainRunLoop()
            XCTAssertTrue(window.firstResponder === other)
            host.addSubview(editor)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { window.firstResponder === editor })
            XCTAssertEqual(editor.selectedRange().location, editor.string.utf16.count)
            XCTAssertTrue(window.makeFirstResponder(other))
            editor.removeFromSuperview()
            host.addSubview(editor)
            AppTestHarness.drainRunLoop()
            XCTAssertTrue(window.firstResponder === other)
        }
    }

    func testHonestCheckKeepsTheDraftAndActionsInReachWithLongFeedback() throws {
        let (session, controller, pane) = try open("pdf-text-10p", named: "study-layout")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        let window = try XCTUnwrap(controller.window)
        let study = session.learning
        _ = try select(from: "brown", to: "lazy", page: 3, in: pdf)
        var selection = try XCTUnwrap(session.selection)
        selection.text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12)
        study.openHonestCheck(focus: selection)
        controller.applyChrome()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { controller.panelItem?.isCollapsed == false })
        study.honestCheckDraft = "The dog jumped."
        let claims = (1...12).map { index in
            HonestCheckClaim(
                id: "claim-\(index)", claim: "The fox jumped over the dog.",
                quote: "The quick brown fox jumps over the lazy dog.",
                status: index == 1 ? .inverted : .missing,
                explanation: "It was the fox that moved. The dog stayed still."
            )
        }
        let result = HonestCheckResult(draft: study.honestCheckDraft, passageQuote: selection.text,
                                       rubricClaims: claims, providerLabel: "Fixture", checkedAt: 0)
        func collect(_ node: E2EElementNode) -> [E2EElementNode] {
            [node] + node.children.flatMap(collect)
        }
        for (width, height) in [(820.0, 480.0), (1240.0, 800.0)] {
            window.setContentSize(NSSize(width: width, height: height))
            for (step, title) in ["Compare", "Passage", "Compare", "Feedback"].enumerated() {
                study.honestCheckPhase = step >= 2 ? .done(result) : .idle
                study.localCompareOpen = step == 1 || step == 3
                let controls: [AccessibilityID] = [
                    .honestCheckDraftInput, .honestCheckRunButton, .honestCheckKeepButton, .honestCheckCompareButton,
                ]
                // The split view animates its inspector into place. Wait for its actual
                // on-screen position before checking vertical overflow in each state.
                var nodes: [E2EElementNode] = []
                XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
                    let tree = E2ETreeWalker.shared.buildTree(windowFilter: window.title)
                    nodes = tree.windows.flatMap { collect($0.root) }
                    guard let field = nodes.first(where: { $0.identifier == AccessibilityID.honestCheckDraftInput.rawValue }),
                          field.value == study.honestCheckDraft,
                          field.frame.x + field.frame.width <= window.frame.maxX else { return false }
                    let toggle = nodes.first { $0.identifier == AccessibilityID.honestCheckCompareButton.rawValue }
                    let checklist = nodes.contains { $0.identifier == AccessibilityID.honestCheckClause(0).rawValue && $0.role == "AXCheckBox" }
                    let audit = nodes.contains { $0.identifier == AccessibilityID.honestCheckAuditDisclosure.rawValue }
                    return toggle?.label == title && checklist == study.localCompareOpen && audit == (step == 2)
                })
                for id in controls {
                    let node = try XCTUnwrap(nodes.first { $0.identifier == id.rawValue })
                    let frame = node.frame
                    if id == .honestCheckDraftInput {
                        XCTAssertEqual(node.value, study.honestCheckDraft)
                    } else {
                        XCTAssertTrue(node.enabled, id.rawValue)
                    }
                    XCTAssertTrue(window.frame.contains(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)),
                                  "\(id.rawValue) in step \(step) at height \(height) has \(frame) in \(window.frame)")
                }
            }
        }
    }

    func testHonestCheckDistinguishesRepeatedPassagesAndResumesAQuestionByItself() throws {
        let (session, _, pane) = try open("pdf-text-10p", named: "study-anchors")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let first = try XCTUnwrap(session.selection)
        // The same sentence can appear twice, for example in a later recap.
        var repeated = first
        repeated.page = 5
        let study = session.learning
        study.openHonestCheck(focus: first)
        study.honestCheckQuestion = "What colour is the fox?"
        study.stashHonestCheckDraft()
        study.loadState()
        XCTAssertEqual(study.unfinishedPassageDrafts.first?.question, "What colour is the fox?")
        study.openHonestCheck(focus: first)
        XCTAssertEqual(study.honestCheckQuestion, "What colour is the fox?")
        study.honestCheckDraft = "A brown fox."
        study.stashHonestCheckDraft()
        study.openHonestCheck(focus: repeated)
        XCTAssertEqual(study.honestCheckDraft, "")
        XCTAssertEqual(study.honestCheckQuestion, "")
        study.honestCheckDraft = "This is the same animal again."
        study.stashHonestCheckDraft()
        study.loadState()
        study.openHonestCheck(focus: first)
        XCTAssertEqual(study.honestCheckDraft, "A brown fox.")
        XCTAssertEqual(study.unfinishedPassageDrafts.count, 2)
        study.keepHonestCheckDraft()
        let note = try XCTUnwrap(session.notes.first)
        XCTAssertEqual(note.extras["question"]?.string, "What colour is the fox?")
        study.honestCheckQuestion = "Which animal?"
        study.stashHonestCheckDraft()
        study.loadState()
        study.openHonestCheck(focus: first, noteID: note.id)
        XCTAssertEqual(study.honestCheckQuestion, "Which animal?")
        XCTAssertEqual(session.notes.first?.extras["question"]?.string, "What colour is the fox?")
        study.keepHonestCheckDraft()
        XCTAssertEqual(session.notes.first?.extras["question"]?.string, "Which animal?")
        XCTAssertEqual(study.unfinishedPassageDrafts.map(\.body), ["This is the same animal again."])
    }

    func testHonestCheckReusesAnOlderDraftOnlyAtItsOriginalLocation() throws {
        let (session, _, pane) = try open("pdf-text-10p", named: "study-legacy-draft")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let original = try XCTUnwrap(session.selection)
        let study = session.learning
        let key = "passage:\(SHA256.hex(Data(original.text.utf8)).prefix(16))"
        study.state.drafts[key] = UnfinishedDraft(
            id: key, kind: .passage, quote: original.text, question: "Which animal?",
            body: "The fox.", page: original.page, updatedAt: 1
        )
        study.saveState()
        study.loadState()
        var elsewhere = original
        elsewhere.page = 5
        study.openHonestCheck(focus: elsewhere)
        XCTAssertTrue(study.honestCheckDraft.isEmpty)
        study.openHonestCheck(focus: original)
        XCTAssertTrue(study.honestCheckRestoredFromDraft)
        XCTAssertEqual(study.honestCheckDraft, "The fox.")
        XCTAssertEqual(study.honestCheckQuestion, "Which animal?")
        study.keepHonestCheckDraft()
        study.loadState()
        XCTAssertTrue(study.state.drafts.isEmpty)
        XCTAssertEqual(session.notes.first?.body, "The fox.")

        var passage = original
        passage.cfi = EPUBCFI.make(spineIndex: 1, start: 0, end: original.text.count).value
        study.openHonestCheck(focus: passage)
        study.honestCheckDraft = "The first occurrence."
        study.stashHonestCheckDraft()
        var repeated = passage
        repeated.cfi = EPUBCFI.make(spineIndex: 1, start: 60, end: 60 + original.text.count).value
        study.openHonestCheck(focus: repeated)
        XCTAssertTrue(study.honestCheckDraft.isEmpty)
        passage.page = 4
        study.openHonestCheck(focus: passage)
        XCTAssertEqual(study.honestCheckDraft, "The first occurrence.")
    }

    func testTwoPassageDraftsWithTheSameWordsOnOnePageResumeIndependently() throws {
        let (session, _, pane) = try open("pdf-text-10p", named: "study-repeated-draft")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let study = session.learning
        let first = try XCTUnwrap(session.selection)
        var second = first
        second.prefix = "An entirely different"
        second.suffix = "came around the corner."
        // The first draft predates the context fields.
        let oldKey = "passage:\(SHA256.hex(Data("3\n\(first.text)".utf8)).prefix(16))"
        study.state.drafts[oldKey] = UnfinishedDraft(
            id: oldKey, kind: .passage, quote: first.text, body: "First.", page: 3, updatedAt: 1
        )
        study.openHonestCheck(focus: first)
        XCTAssertEqual(study.honestCheckDraft, "First.")
        study.honestCheckDraft = "Still the first."
        study.stashHonestCheckDraft()
        study.openHonestCheck(focus: second)
        XCTAssertTrue(study.honestCheckDraft.isEmpty)
        study.honestCheckDraft = "The other one."
        study.stashHonestCheckDraft()
        study.loadState()
        XCTAssertEqual(study.unfinishedPassageDrafts.count, 2)
        let saved = try XCTUnwrap(study.unfinishedPassageDrafts.first { $0.body == "The other one." })
        study.resumeUnfinishedDraft(saved)
        XCTAssertEqual(study.honestCheckFocus?.prefix, second.prefix)
        XCTAssertEqual(study.honestCheckFocus?.suffix, second.suffix)
        study.keepHonestCheckDraft()
        XCTAssertEqual(session.notes.first?.prefix, second.prefix)
        XCTAssertEqual(session.notes.first?.suffix, second.suffix)
        study.openHonestCheck(focus: first)
        XCTAssertEqual(study.honestCheckDraft, "Still the first.")
        XCTAssertEqual(study.unfinishedPassageDrafts.map(\.id), [oldKey])
    }

    func testRewritingATravelingGuessKeepsTheWordsEvenBeforeAnotherKeystroke() throws {
        let (session, _, pane) = try open("pdf-text-10p", named: "study-guess-draft")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let study = session.learning
        study.openHonestCheck(focus: session.selection)
        study.honestCheckDraft = "I saw a dog."
        study.stashHonestCheckDraft()
        let originalKey = study.currentDraftKey
        study.preReadQuestion = "What crosses the path?"
        study.reentryGuessDraft = "It might be a fox."
        study.commitTravelingGuess()
        study.rewriteGuessAsNote()
        XCTAssertEqual(study.honestCheckDraft, "It might be a fox.")
        study.loadState()
        XCTAssertNil(study.state.reentry.travelingGuess)
        XCTAssertEqual(study.unfinishedPassageDrafts.count, 2)
        let draft = try XCTUnwrap(study.unfinishedPassageDrafts.first { $0.id != originalKey })
        XCTAssertEqual(draft.body, "It might be a fox.")
        XCTAssertEqual(draft.question, "What crosses the path?")
        XCTAssertTrue(session.notes.isEmpty)
        study.resumeUnfinishedDraft(draft)
        study.keepHonestCheckDraft()
        XCTAssertEqual(session.notes.first?.body, "It might be a fox.")
        XCTAssertEqual(study.unfinishedPassageDrafts.map(\.body), ["I saw a dog."])
    }

    func testStartingAnotherPassageCancelsThePreviousCheckAndResetsItsQuestion() throws {
        let env = AppEnvironment.current
        let fake = try XCTUnwrap(env.fakeHTTPTransport)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        env.settings.save(settings)
        let (session, _, pane) = try open("pdf-text-10p", named: "study-draft")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { session.bookText != nil })
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let first = try XCTUnwrap(session.selection)
        _ = try select(from: "harbor", to: "beacon", page: 5, in: pdf)
        let next = try XCTUnwrap(session.selection)
        let study = session.learning
        study.openHonestCheck(focus: first, initialDraft: "The fox is brown.", initialQuestion: "What colour?")
        fake.reset()
        fake.enqueueOpenAI(text: #"{"claims":[{"id":"fox","claim":"The fox is brown.","quote":"brown fox","trap":""}]}"#)
        fake.enqueueOpenAI(text: #"{"evaluations":[{"id":"fox","status":"holds","explanation":"Matches the words."}]}"#)
        study.runHonestCheck()
        let pending = try XCTUnwrap(study.checkTask)
        XCTAssertTrue(study.honestCheckPhase.isBusy)
        study.openHonestCheck(focus: next, initialDraft: "A light in the harbour.")
        XCTAssertTrue(pending.isCancelled)
        AppTestHarness.drainRunLoop(cycles: 10)
        XCTAssertEqual(study.honestCheckPhase, .idle)
        XCTAssertEqual(study.honestCheckQuestion, "")
        XCTAssertEqual(study.honestCheckDraft, "A light in the harbour.")
        XCTAssertEqual(study.honestCheckFocus?.text, next.text)
        study.localCompareOpen = true
        study.checkedLocalClauses = [0]
        study.resumeUnfinishedDraft(try XCTUnwrap(study.unfinishedPassageDrafts.first { $0.page == 3 }))
        XCTAssertFalse(study.localCompareOpen)
        XCTAssertTrue(study.checkedLocalClauses.isEmpty)
        XCTAssertEqual(study.honestCheckQuestion, "What colour?")
    }

    func testReentryResumesOnlyTheRecallForTheSelectedNote() throws {
        let (session, _, pane) = try open("pdf-text-10p", named: "reentry-recall")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        for (page, first, last) in [(3, "brown", "fox"), (5, "harbor", "beacon")] {
            _ = try select(from: first, to: last, page: page, in: pdf)
            let focus = try XCTUnwrap(session.selection)
            session.addNote(to: focus, body: "About the \(focus.text)", ai: false, provider: nil)
        }
        let learning = session.learning
        func openRecall(page: Int) {
            session.page = page
            learning.showReentryCue()
            learning.startReentryRecall()
            XCTAssertEqual(learning.reentryNote?.page, page)
        }
        learning.state.reentry.recallDraft = "From an earlier version"
        learning.saveState()
        learning.loadState()
        openRecall(page: 3)
        XCTAssertEqual(learning.reentryRecallDraft, "From an earlier version")
        learning.updateReentryRecall("The first fox.")
        learning.dismissReentry()
        openRecall(page: 5)
        XCTAssertEqual(learning.reentryRecallDraft, "")
        learning.updateReentryRecall("The beacon blinked.")
        learning.dismissReentry()
        learning.loadState()
        openRecall(page: 3)
        XCTAssertEqual(learning.reentryRecallDraft, "The first fox.")
        learning.updateReentryRecall("")
        learning.dismissReentry()
        learning.loadState()
        openRecall(page: 5)
        XCTAssertEqual(learning.reentryRecallDraft, "The beacon blinked.")
    }

    func testReentryKeepsTheQuestionThatTheReaderBeganAnswering() throws {
        let env = AppEnvironment.current
        let fake = try XCTUnwrap(env.fakeHTTPTransport)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        env.settings.save(settings)
        let (session, _, _) = try open("pdf-text-10p", named: "reentry-question")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { session.bookText != nil })
        let learning = session.learning
        learning.showReentryCue()
        fake.reset()
        fake.enqueueOpenAI(text: #"{"question":"Which animal appears?"}"#)
        learning.startReentryGuess()
        XCTAssertTrue(learning.reentryPreReadLoading)
        let initial = learning.preReadQuestion
        learning.reentryGuessDraft = "There will be a chase."
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { !learning.reentryPreReadLoading })
        XCTAssertEqual(learning.preReadQuestion, initial)
        XCTAssertEqual(learning.reentryGuessDraft, "There will be a chase.")
        learning.commitTravelingGuess()
        XCTAssertEqual(learning.state.reentry.travelingGuess?.question, initial)
        learning.dismissTravelingGuess()

        learning.showReentryCue()
        fake.enqueueOpenAI(text: #"{"question":"How does the fox move?"}"#)
        learning.startReentryGuess()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { !learning.reentryPreReadLoading })
        XCTAssertEqual(learning.preReadQuestion, "How does the fox move?")
        learning.dismissReentry()

        learning.showReentryCue()
        fake.enqueueOpenAI(text: #"{"question":"Dismissed"}"#)
        learning.startReentryGuess()
        let pending = try XCTUnwrap(learning.preReadTask)
        learning.dismissReentry()
        XCTAssertTrue(pending.isCancelled)
        XCTAssertFalse(learning.reentryPreReadLoading)
        AppTestHarness.drainRunLoop(cycles: 5)
        XCTAssertNotEqual(learning.preReadQuestion, "Dismissed")
    }

    func testReentryEditorsAcceptTypingOnlyAfterChoosingRecallOrGuess() throws {
        let (session, controller, pane) = try open("pdf-text-10p", named: "reentry-input")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "fox", page: 3, in: pdf)
        let focus = try XCTUnwrap(session.selection)
        session.addNote(to: focus, body: "The animal is a fox.", ai: false, provider: nil)
        let window = try XCTUnwrap(controller.window)
        let learning = session.learning
        func editor() -> String? {
            (window.firstResponder as? NSTextView)?.accessibilityIdentifier()
        }
        learning.showReentryCue()
        AppTestHarness.drainRunLoop(cycles: 6)
        XCTAssertNotEqual(editor(), AccessibilityID.reentryRecallInput.rawValue)
        learning.startReentryRecall()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { editor() == AccessibilityID.reentryRecallInput.rawValue })
        _ = E2EInputActions.insertText("A brown")
        AppTestHarness.drainRunLoop()
        _ = E2EInputActions.insertText(" fox")
        AppTestHarness.drainRunLoop()
        XCTAssertEqual(learning.reentryRecallDraft, "A brown fox")
        XCTAssertEqual(learning.state.reentry.recallDraft, "A brown fox")
        learning.dismissReentry()
        AppTestHarness.drainRunLoop(cycles: 6)
        learning.showReentryCue()
        learning.startReentryGuess()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { editor() == AccessibilityID.reentryGuessInput.rawValue })
        _ = E2EInputActions.insertText("It jumps.")
        AppTestHarness.drainRunLoop()
        XCTAssertEqual(learning.reentryGuessDraft, "It jumps.")
        XCTAssertEqual(learning.reentryRecallDraft, "A brown fox")
        try staged?.hashGuard.verify()
    }

    func testChapterConnectionReceivesKeyboardInputOnEntry() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-connect")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        for word in ["brown", "lazy"] {
            _ = try select(from: word, to: word, page: 3, in: pdf)
            let focus = try XCTUnwrap(session.selection)
            session.addNote(to: focus, body: "About \(word)", ai: false, provider: nil)
        }
        wc.wrapUpChapter(nil)
        AppTestHarness.drainRunLoop(cycles: 8)
        session.learning.wrapStep = .connect
        let window = try XCTUnwrap(wc.window)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            let editor = window.firstResponder as? NSTextView
            return editor?.accessibilityIdentifier() == AccessibilityID.chapterWrapSynthesisInput.rawValue
        })
        _ = E2EInputActions.insertText("These are both descriptions.")
        AppTestHarness.drainRunLoop()
        XCTAssertEqual(session.learning.wrapSynthesisDraft, "These are both descriptions.")
        try staged?.hashGuard.verify()
    }

    func testTheMenuHighlightsWritesAndWidensTheSelection() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-menu")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        let word = try select(from: "brown", to: "brown", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        func choose(_ title: String) throws {
            let menu = try XCTUnwrap(wc.helpCard.moreMenu())
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }

        try choose("Select the Whole Paragraph")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { (wc.helpCard.model?.selection.text.count ?? 0) > word.count })
        XCTAssertTrue(wc.helpCard.model?.selection.text.contains(word) == true)

        try choose("Write a Note")
        let help = try XCTUnwrap(wc.helpCard.model)
        XCTAssertEqual(help.phase, .writing)
        XCTAssertTrue(wc.helpCard.handleEscape())
        XCTAssertEqual(help.phase, .offer, "Escape goes back one step at a time")
        help.peeking = RelatedNote(
            note: EarlierNote(id: "n", bookTitle: "Malthus", bookPath: "", fingerprint: "", quote: "", body: "Hunger.", position: ReadingPosition(), updated: ""),
            reason: "", score: 1
        )
        XCTAssertTrue(wc.helpCard.handleEscape())
        XCTAssertNil(help.peeking)
        XCTAssertTrue(wc.helpCard.isShowing, "Escape closes the preview first")

        let swatches = try XCTUnwrap(wc.helpCard.moreMenu()?.items.first?.view)
        let yellow = try XCTUnwrap(swatches.subviews.compactMap { $0 as? NSControl }.first { $0.tag == 1 })
        yellow.sendAction(yellow.action, to: yellow.target)
        XCTAssertEqual(session.highlights.map(\.color), [1])
        XCTAssertFalse(wc.helpCard.isShowing)
        XCTAssertTrue(tutor.recordedInvocations.isEmpty)
    }

    func testAFailedAnswerSaysWhyAndCanBeTriedAgain() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-failure")
        let selection = SelectionContext(text: "The quick brown fox jumps over it.", page: 3, cfi: nil, section: nil, prefix: "", suffix: "", sentence: "", rects: [], ttsStart: nil)
        let help = PassageHelpModel(selection: selection, session: session)
        wc.helpCard.open(help, in: pane, window: wc)
        tutor.enqueue(stdout: "", stderr: "Error: Not logged in. Please run `claude login`.", exitCode: 1)
        help.start()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { help.failure != nil })
        XCTAssertEqual(help.phase, .answer)
        tutor.enqueueClaude(text: "> quick brown fox\nA fast animal.")
        help.start()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !help.pieces.isEmpty })
        XCTAssertNil(help.failure)
    }

    func testWordsStillBeingWrittenSurviveANewSelection() throws {
        let (_, wc, pane) = try open("pdf-text-10p", named: "help-draft")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "brown", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        let help = try XCTUnwrap(wc.helpCard.model)
        help.write()
        help.words = "Not finished"
        _ = try select(from: "lazy", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        XCTAssertTrue(wc.helpCard.model === help)
        XCTAssertEqual(help.words, "Not finished")
    }

    func testUnfinishedWordsAreNeverLost() throws {
        let (session, wc, pane) = try open("pdf-text-10p", named: "help-unfinished")
        let pdf = try XCTUnwrap(pane as? PDFContainerViewController)
        _ = try select(from: "brown", to: "brown", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        wc.helpCard.model?.write()
        wc.helpCard.model?.words = "Put aside"
        XCTAssertTrue(wc.helpCard.handleEscape())
        XCTAssertTrue(wc.helpCard.handleEscape())
        XCTAssertFalse(wc.helpCard.isShowing)
        XCTAssertTrue(session.notes.isEmpty, "Closing help is not keeping")
        wc.offerHelp(in: pdf)
        XCTAssertEqual(wc.helpCard.model?.words, "Put aside")

        wc.helpCard.model?.write()
        session.lookUp()
        XCTAssertEqual(session.notes.map(\.body), ["Put aside"], "Another command keeps the words")
        XCTAssertEqual(wc.helpCard.model?.words, "")

        _ = try select(from: "lazy", to: "lazy", page: 3, in: pdf)
        wc.offerHelp(in: pdf)
        wc.helpCard.model?.write()
        wc.helpCard.model?.words = "Written as the window closed"
        AppTestHarness.closeDocument(document, windowController: wc)
        document = nil
        let notes = try String(contentsOfFile: Paths.join(session.directory, "notes.md"), encoding: .utf8)
        XCTAssertTrue(notes.contains("Put aside") && notes.contains("Written as the window closed"))
    }

    func testTheCardStaysInViewWhereverThePassageIs() {
        let view = NSRect(x: 0, y: 0, width: 700, height: 600)
        let top = HelpCardController.under(NSRect(x: 40, y: 0, width: 200, height: 20), in: view, width: 228, height: 44, small: true)
        XCTAssertEqual(top.minY, 29, "No room above, so the offer goes below")
        let middle = HelpCardController.under(NSRect(x: 40, y: 300, width: 200, height: 20), in: view, width: 228, height: 44, small: true)
        XCTAssertEqual(middle.maxY, 291)
        for passage in [NSRect(x: 640, y: 560, width: 50, height: 20), NSRect(x: 0, y: 0, width: 700, height: 600), NSRect(x: -20, y: 250, width: 300, height: 90)] {
            for height in [44.0, 300, 900] {
                let frame = HelpCardController.under(passage, in: view, width: 380, height: height, small: false)
                XCTAssertTrue(view.contains(frame), "\(frame) for \(passage)")
            }
        }
    }
}
