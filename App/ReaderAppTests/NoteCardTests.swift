import AppKit
import ReaderCore
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

final class NoteCardTests: XCTestCase {
    @MainActor
    func testCardPointerFollowsThePassageWithoutCrossingTheCorners() {
        let card = NoteCardSurface(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        card.wantsLayer = true
        card.style(.note)
        card.point(to: NSRect(x: 100, y: 168, width: 60, height: 10), below: true)
        XCTAssertEqual(card.pointerX, 130)
        card.point(to: NSRect(x: 314, y: -22, width: 6, height: 10), below: false)
        XCTAssertEqual(card.pointerX, 299)
        card.point(to: card.bounds, below: false)
        XCTAssertNil(card.pointerX)
    }

    func testUnfoldFitsBelowAndFlipsAboveOnlyAtTheEdge() throws {
        let viewport = NSRect(x: 0, y: 0, width: 450, height: 500)
        for flipped in [true, false] {
            func place(_ y: CGFloat) -> NoteCardPlacement? {
                let rect = NSRect(x: 360, y: y, width: 48, height: 18)
                return NoteCardPlacement.place(anchor: rect, viewport: viewport, flipped: flipped, preferredHeight: 196)
            }
            let center = try XCTUnwrap(place(218))
            XCTAssertTrue(center.below)
            XCTAssertEqual(center.frame.maxX, viewport.maxX - 8)
            XCTAssertEqual(center.frame.minY, flipped ? 244 : 14)
            let edge = try XCTUnwrap(place(flipped ? 480 : 2))
            XCTAssertFalse(edge.below)
            XCTAssertEqual(edge.frame.minY, flipped ? 276 : 28)
            XCTAssertNil(place(510))
            XCTAssertNil(place(-25))
        }
    }

    func testNarrowPanePreservesPassageAndConstrainsWidth() throws {
        let viewport = NSRect(x: 25, y: 120, width: 262, height: 246)
        let rect = NSRect(x: 100, y: 160, width: 53, height: 22)
        let placement = try XCTUnwrap(NoteCardPlacement.place(anchor: rect, viewport: viewport, flipped: true, preferredHeight: 196))
        XCTAssertEqual(placement.frame, NSRect(x: 33, y: 190, width: 246, height: 168))
    }

    func testCompactNotePrefersAboveWhenOnlyTheHeaderFitsBelow() throws {
        let placement = try XCTUnwrap(NoteCardPlacement.place(
            anchor: NSRect(x: 50, y: 412, width: 112, height: 18),
            viewport: NSRect(x: 0, y: 0, width: 450, height: 500),
            flipped: true, preferredHeight: 84
        ))
        XCTAssertFalse(placement.below)
        XCTAssertEqual(placement.frame.height, 84)
    }

    func testTinySplitUsesCenterAreaOnlyForVisiblePassage() throws {
        let pane = NSRect(x: 380, y: 0, width: 120, height: 540)
        let center = NSRect(x: 0, y: 0, width: 500, height: 540)
        let passage = NSRect(x: 412, y: 200, width: 54, height: 16)
        func place(_ anchor: NSRect) -> NoteCardPlacement? {
            NoteCardPlacement.place(anchor: anchor, viewport: pane, flipped: true, preferredHeight: 160, fallback: center)
        }
        let card = try XCTUnwrap(place(passage))
        XCTAssertEqual(card.frame.maxX, center.maxX - 8)
        XCTAssertEqual(card.frame.minY, passage.maxY + 8)
        XCTAssertNil(place(passage.offsetBy(dx: -200, dy: 0)))
    }

    func testCardLeavesWebMarginNotesClickable() throws {
        let card = try XCTUnwrap(NoteCardPlacement.place(
            anchor: NSRect(x: 305, y: 25, width: 19, height: 18),
            viewport: NSRect(x: 0, y: 0, width: 534, height: 600),
            flipped: true, preferredHeight: 160, marginX: 345
        ))
        XCTAssertEqual(card.frame.maxX, 337)
        XCTAssertEqual(card.frame.minX, 8)
    }

    func testNoteCardPersistsWhenFocusChangesAndClosesWithoutLosingEdits() throws {
        for format in [CorpusFormat.pdf, .markdown] {
            try exerciseNote(on: format)
        }
    }

    private func exerciseNote(on format: CorpusFormat) throws {
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: format, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "note-card-\(format.rawValue)")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(
            ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20
        ))
        let host = try XCTUnwrap(wc.pdfController?.noteHostView ?? wc.webController?.noteHostView)
        if let web = wc.webController?.webView {
            try verifyWebSelectionSurvivesPaint(web)
        }
        session.selection = SelectionContext(
            text: quote.quote, page: quote.page, cfi: session.isPDF ? nil : session.currentLocation(),
            section: session.sectionTitle, prefix: quote.prefix, suffix: quote.suffix,
            sentence: quote.sentence, rects: [], ttsStart: nil
        )
        // A note on a highlight can change its color. A note on plain words has none.
        let colored = format == .pdf
        if colored { session.highlight(color: 2) }
        session.addNote(body: "First thought")
        let id = try XCTUnwrap(session.lastAnnotationHit)
        func surface() -> NoteCardSurface? { wc.paneHost.view.subviews.compactMap { $0 as? NoteCardSurface }.first }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 8) { wc.notePopover.activeID(in: host) == id })
        let card = try XCTUnwrap(surface())
        let editor = try XCTUnwrap(card.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        let close = try XCTUnwrap(card.subviews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == AccessibilityID.notePopoverCloseButton.rawValue
        })
        let edit = try XCTUnwrap(card.subviews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == AccessibilityID.notePopoverEditButton.rawValue
        })
        let colors = try XCTUnwrap(card.subviews.compactMap { $0 as? NSStackView }.first {
            $0.arrangedSubviews.first is SwatchControl
        })
        XCTAssertEqual(editor.string, "First thought")
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(edit.title, "Edit")
        XCTAssertTrue(colors.isHidden)
        let compactHeight = card.frame.height
        let window = try XCTUnwrap(host.window)
        edit.performClick(nil)
        XCTAssertEqual(edit.title, "Save")
        XCTAssertEqual(colors.isHidden, !colored)
        XCTAssertGreaterThan(card.frame.height, compactHeight)
        let sample = "Would a faster throw keep the stone up longer?"
        editor.insertText(sample, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertTrue(edit.accessibilityPerformPress())
        XCTAssertTrue(colors.isHidden)
        XCTAssertEqual(edit.title, "Edit")
        XCTAssertEqual(session.annotation(matching: id)?.body, sample)
        card.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let textContainer = try XCTUnwrap(editor.textContainer)
        let layout = try XCTUnwrap(editor.layoutManager)
        layout.ensureLayout(for: textContainer)
        XCTAssertLessThanOrEqual(layout.usedRect(for: textContainer).height, scroll.contentSize.height)
        window.makeFirstResponder(host)
        XCTAssertEqual(wc.notePopover.activeID(in: host), id)
        // Text entry in a compact card starts editing without a second click.
        let revision = "The beacon gives the crew a warning even when the sound of a bell cannot reach them."
        editor.insertText(revision, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertEqual(edit.title, "Save")
        XCTAssertEqual(colors.isHidden, !colored)
        card.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.frame.width, scroll.contentSize.width, accuracy: 1)
        XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 1)
        layout.ensureLayout(for: textContainer)
        XCTAssertGreaterThan(layout.usedRect(for: textContainer).height, 25)
        let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        XCTAssertNotNil(wc.notePopover.ownerPoint(at: point))
        close.performClick(nil)
        XCTAssertNil(wc.notePopover.activeID(in: host))
        XCTAssertNil(wc.notePopover.ownerPoint(at: point))
        let container = wc.paneHost.view
        let hit = try XCTUnwrap(container.hitTest(container.superview?.convert(point, from: nil) ?? point))
        XCTAssertFalse(hit.isDescendant(of: card))
        XCTAssertEqual(session.annotation(matching: id)?.body, revision)
        // Reopen an existing note from the page during the close animation.
        try clickNote(wc, id: id, viaGlyph: true)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 8) { wc.notePopover.activeID(in: host) == id })
        XCTAssertTrue(surface() === card)
        XCTAssertEqual(editor.string, revision)
        XCTAssertTrue(colors.isHidden)
        XCTAssertEqual(edit.title, "Edit")
        try clickNote(wc, id: id, viaGlyph: false)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 4) { wc.notePopover.activeID(in: host) == nil })
        try clickNote(wc, id: id, viaGlyph: false)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 8) { wc.notePopover.activeID(in: host) == id })
        XCTAssertTrue(wc.notePopover.handleEscape())
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 4) { surface() == nil })
        try session.saveNow()
        let stored = try AppEnvironment.current.fs.readString(Paths.join(session.directory, "notes.md"))
        XCTAssertTrue(stored.contains(revision))
        try staged.hashGuard.verify()
    }

    private func verifyWebSelectionSurvivesPaint(_ web: WKWebView) throws {
        let result = try AppTestHarness.evaluateJS("""
            (() => {
                const probe = document.createElement("p");
                probe.textContent = "wharf beacon and wharf beacon";
                document.body.appendChild(probe);
                const selection = document.getSelection();
                selection.setBaseAndExtent(probe.firstChild, 29, probe.firstChild, 17);
                const before = window.readerSelection().text;
                const mark = { id: "probe", quote: "wharf beacon", prefix: "and ", color: 2 };
                window.readerPaint([mark]);
                window.readerPaint([{ ...mark, color: 3 }]);
                const after = window.readerSelection()?.text;
                const part = document.createRange();
                part.selectNodeContents(probe);
                part.setEnd(selection.focusNode, selection.focusOffset);
                const position = part.toString().length;
                selection.removeAllRanges();
                probe.remove();
                return [before, after, String(position)];
            })()
            """, in: web)
        XCTAssertEqual(result as? [String], ["wharf beacon", "wharf beacon", "17"])
    }

    private func clickNote(_ wc: ReaderWindowController, id: String, viaGlyph: Bool) throws {
        if let pdf = wc.pdfController {
            let rect = try XCTUnwrap(pdf.noteRect(for: id))
            let point = NSPoint(x: rect.midX, y: rect.midY)
            let hit = try XCTUnwrap(pdf.pdfView.highlightIDAt?(point))
            XCTAssertEqual(hit, id)
            pdf.pdfView.onOpenHighlight?(hit, false)
        } else {
            let web = try XCTUnwrap(wc.webController?.webView)
            let selector = viaGlyph ? ".reader-glyph" : "span.reader-noted"
            let result = try AppTestHarness.evaluateJS("""
                (() => {
                    window.getSelection().removeAllRanges();
                    const target = document.querySelector('\(selector)');
                    target.click();
                    return target.dataset.id || target.dataset.annotationId;
                })()
                """, in: web)
            XCTAssertEqual(result as? String, id)
        }
    }
}
