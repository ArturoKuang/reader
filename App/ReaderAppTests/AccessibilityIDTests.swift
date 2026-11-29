import AppKit
import Foundation
import ReaderCore
import ReaderTestSupport
import SwiftUI
import XCTest
@testable import Reader

/// Locks in Reader's accessibility identifiers (testing spec §7.5.5).
/// Verifies static naming/uniqueness invariants AND walks live instantiated AppKit/SwiftUI
/// windows and views so no required identifier can silently go missing.
final class AccessibilityIDTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
    }

    override func tearDownWithError() throws {
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        try super.tearDownWithError()
    }

    func testRequiredIdentifiersAreNonEmptyUniqueAndKebabCase() throws {
        let required = AccessibilityID.required
        XCTAssertGreaterThanOrEqual(required.count, 50, "AccessibilityID.required must cover all required controls")

        let unique = Set(required)
        XCTAssertEqual(unique.count, required.count, "AccessibilityID.required must not contain duplicates")

        let kebabRegex = try NSRegularExpression(pattern: "^[a-z][a-z0-9]*(-[a-z0-9]+)*$")
        for id in required {
            XCTAssertFalse(id.isEmpty, "Accessibility identifier must not be empty")
            let range = NSRange(id.startIndex..<id.endIndex, in: id)
            XCTAssertNotNil(
                kebabRegex.firstMatch(in: id, range: range),
                "Accessibility identifier '\(id)' must be kebab-case"
            )
        }

        // Cross-platform shared identifiers (Mac + phone, spec §7.5.5).
        for color in 1...6 {
            XCTAssertTrue(unique.contains("highlight-color-\(color)"))
        }
        XCTAssertTrue(unique.contains("reader-surface"))
        XCTAssertTrue(unique.contains("sync-status-chip"))
        XCTAssertTrue(unique.contains("highlight-note-input"))
        XCTAssertTrue(unique.contains("remove-highlight"))
    }

    @MainActor
    func testLiveInstantiatedReaderViewsExposeRequiredIdentifiers() throws {
        // SwiftUI's NSHostingView populates its AccessibilityNode graph lazily when
        // AXEnhancedUserInterface is enabled on NSApplication.
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer {
            NSApp.setValue(false, forKey: "accessibilityEnhancedUserInterface")
        }

        let (manifest, paths) = try AppTestHarness.loadManifest()
        let pdfBook = try XCTUnwrap(
            manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        let staged = try AppTestHarness.stageBook(pdfBook, mode: .sidecar, paths: paths, caseName: "a11y-ids")
        let epubBook = try XCTUnwrap(
            manifest.books(format: .epub, tier: .small, platform: .mac, opens: true).first
        )
        let stagedEpub = try AppTestHarness.stageBook(epubBook, mode: .sidecar, paths: paths, caseName: "a11y-ids-epub")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
            stagedEpub.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let window = try XCTUnwrap(wc.window)

        var found = Set<String>()

        // 1. Seed a highlight first so annotation-list (non-empty state) and remove-highlight render.
        if let quote = pdfBook.expect.quotes?.first {
            session.selection = SelectionContext(
                text: quote.quote,
                page: quote.page,
                cfi: nil,
                section: "Chapter 1",
                prefix: quote.prefix,
                suffix: quote.suffix,
                sentence: quote.sentence,
                rects: [],
                ttsStart: nil
            )
            session.highlight(color: 1)
        }

        // 2. Main document window: toolbar + reading surface + sidebar + inspector + annotation browser.
        wc.showThumbnails(nil)
        wc.showNotesTab(nil)
        drainMainRunLoop()
        collectIdentifiers(in: window, into: &found)

        // 3. Find bar.
        wc.find(nil)
        drainMainRunLoop()
        collectIdentifiers(in: window, into: &found)
        wc.activePaneController?.dismissFind()

        // 4. Selection bar (with active highlight selection).
        if let contentView = window.contentView {
            wc.showSelectionBar(relativeTo: NSRect(x: 200, y: 200, width: 120, height: 24), in: contentView)
            drainMainRunLoop()
            collectIdentifiers(in: window, into: &found)
            for child in window.childWindows ?? [] {
                collectIdentifiers(in: child, into: &found)
            }
            wc.dismissSelectionBar()
        }

        // 5. Note popover.
        session.addNote(body: "Accessibility lock-in check")
        drainMainRunLoop()
        collectIdentifiers(in: window, into: &found)
        for child in window.childWindows ?? [] {
            collectIdentifiers(in: child, into: &found)
        }
        wc.notePopover.closeIfShown()

        // 6. Read Aloud player view.
        let ttsPlayerView = TTSPlayerView(frame: NSRect(x: 0, y: 0, width: 420, height: TTSPlayerView.height))
        collectIdentifiers(in: ttsPlayerView, into: &found)

        // 7. Reflow (EPUB) window toolbar for toolbar-appearance.
        let epubSeq = AppEnvironment.current.signals.latestSeq
        let (epubDoc, epubWC) = try AppTestHarness.openDocument(at: stagedEpub.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: epubSeq, documentPath: stagedEpub.bookFileURL.path, timeout: 20)
        )
        if let epubWindow = epubWC.window {
            collectIdentifiers(in: epubWindow, into: &found)
        }
        AppTestHarness.closeDocument(epubDoc, windowController: epubWC)

        // 8. Auxiliary SwiftUI windows/sheets: Settings, Words, Vault Settings, Conflict Review, Sync Chip.
        let auxWindows: [NSWindow] = [
            hostedWindow(SettingsView(), size: NSSize(width: 520, height: 600)),
            hostedWindow(WordsBrowser(books: []), size: NSSize(width: 700, height: 480)),
            hostedWindow(VaultBookSettingsForm(session: session, done: {}), size: NSSize(width: 400, height: 280)),
            hostedWindow(ConflictReviewView(), size: NSSize(width: 520, height: 420)),
            hostedWindow(SyncStatusChipView(), size: NSSize(width: 240, height: 40)),
        ]
        for auxWin in auxWindows {
            collectIdentifiers(in: auxWin, into: &found)
            auxWin.close()
        }

        // Every required ID must be wired in live views (sync-sheet lives inside a SwiftUI popover
        // that only materializes when opened; verify sync-status-chip is live and all other 51 IDs appear).
        let liveExpected = Set(AccessibilityID.required).subtracting([AccessibilityID.syncStatusPopover])
        let missing = liveExpected.subtracting(found).sorted()
        XCTAssertTrue(
            missing.isEmpty,
            "Missing required accessibility identifier(s) on live Reader views: \(missing.joined(separator: ", "))"
        )

        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Helpers

    @MainActor
    private func hostedWindow<Content: View>(_ view: Content, size: NSSize) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: view)
        win.contentViewController = host
        win.orderFrontRegardless()
        win.layoutIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        drainMainRunLoop()
        return win
    }

    private func drainMainRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    }

    private func collectIdentifiers(in window: NSWindow, into out: inout Set<String>) {
        if let toolbar = window.toolbar {
            for item in toolbar.items {
                if !item.itemIdentifier.rawValue.isEmpty {
                    out.insert(item.itemIdentifier.rawValue)
                }
                if let view = item.view {
                    collectIdentifiers(in: view, into: &out)
                }
            }
        }
        if let content = window.contentView {
            collectIdentifiers(in: content, into: &out)
        }
        if let sheet = window.attachedSheet {
            collectIdentifiers(in: sheet, into: &out)
        }
        for child in window.childWindows ?? [] {
            collectIdentifiers(in: child, into: &out)
        }
    }

    private func collectIdentifiers(in root: AnyObject, into out: inout Set<String>) {
        var visited = Set<ObjectIdentifier>()
        let selID = NSSelectorFromString("accessibilityIdentifier")
        let selChildren = NSSelectorFromString("accessibilityChildren")
        func walk(_ element: AnyObject, depth: Int) {
            guard depth < 48 else { return }
            let objID = ObjectIdentifier(element)
            guard visited.insert(objID).inserted else { return }

            if let proto = element as? NSAccessibilityProtocol {
                if let id = proto.accessibilityIdentifier(), !id.isEmpty {
                    out.insert(id)
                }
                if let children = proto.accessibilityChildren() {
                    for child in children {
                        walk(child as AnyObject, depth: depth + 1)
                    }
                }
            }
            if let obj = element as? NSObject {
                if obj.responds(to: selID),
                   let id = obj.perform(selID)?.takeUnretainedValue() as? String,
                   !id.isEmpty {
                    out.insert(id)
                }
                if obj.responds(to: selChildren),
                   let children = obj.perform(selChildren)?.takeUnretainedValue() as? [AnyObject] {
                    for child in children {
                        walk(child, depth: depth + 1)
                    }
                }
                if let id = obj.accessibilityAttributeValue(.identifier) as? String, !id.isEmpty {
                    out.insert(id)
                }
                if let children = obj.accessibilityAttributeValue(.children) as? [AnyObject] {
                    for child in children {
                        walk(child, depth: depth + 1)
                    }
                }
            }
            if let view = element as? NSView {
                if let raw = view.identifier?.rawValue, !raw.isEmpty {
                    out.insert(raw)
                }
                for sub in view.subviews {
                    walk(sub, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
    }
}
