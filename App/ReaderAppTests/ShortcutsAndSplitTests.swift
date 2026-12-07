import AppKit
import ReaderCore
import ReaderTestSupport
import XCTest
@testable import Reader

final class ShortcutsAndSplitTests: XCTestCase {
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

    func testMainMenuMatchesUnifiedShortcutsWithZeroConflicts() throws {
        let mainMenu = try XCTUnwrap(NSApp.mainMenu, "NSApp.mainMenu must be constructed")
        let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

        var seen: [String: [String]] = [:]
        var actualBindings: Set<String> = []

        func walk(_ menu: NSMenu, path: String) {
            for item in menu.items {
                if let submenu = item.submenu {
                    walk(submenu, path: path.isEmpty ? item.title : "\(path) > \(item.title)")
                    continue
                }
                guard !item.isSeparatorItem, !item.keyEquivalent.isEmpty, !item.isAlternate else { continue }
                if item.isHidden && !item.allowsKeyEquivalentWhenHidden { continue }
                var mods = item.keyEquivalentModifierMask.intersection(relevant)
                var key = item.keyEquivalent
                // AppKit encodes Shift via an uppercase single-character keyEquivalent on system-injected items (e.g. File > Duplicate = "S").
                if key.count == 1, key != key.lowercased() {
                    mods.insert(.shift)
                    key = key.lowercased()
                }
                let signature = "\(mods.rawValue):\(key.lowercased())"
                seen[signature, default: []].append("\(path) > \(item.title)")
                actualBindings.insert(signature)
            }
        }
        walk(mainMenu, path: "")

        let conflicts = seen.filter { $0.value.count > 1 }
        XCTAssertTrue(conflicts.isEmpty, "Main menu has conflicting key equivalents: \(conflicts)")

        for entry in AppShortcuts.all where entry.isGlobalMenuShortcut {
            var expected: [KeyBinding] = []
            if let primary = entry.binding { expected.append(primary) }
            expected.append(contentsOf: entry.aliases)
            for binding in expected {
                let sig = "\(binding.modifiers.nsEventFlags.intersection(relevant).rawValue):\(binding.key.menuKeyEquivalent.lowercased())"
                XCTAssertTrue(
                    actualBindings.contains(sig),
                    "Main menu missing unified shortcut '\(entry.title)' (\(binding.displayString))"
                )
            }
        }

        let viewMenu = try XCTUnwrap(mainMenu.item(withTitle: "View")?.submenu)
        let splitHoriz = try XCTUnwrap(viewMenu.items.first { $0.title == "Split Horizontally" })
        XCTAssertEqual(splitHoriz.keyEquivalent, "-")
        XCTAssertEqual(splitHoriz.keyEquivalentModifierMask.intersection(relevant), [.command])

        let zoomOut = try XCTUnwrap(viewMenu.items.first { $0.title == "Zoom Out" })
        XCTAssertEqual(zoomOut.keyEquivalent, "-")
        XCTAssertEqual(zoomOut.keyEquivalentModifierMask.intersection(relevant), [.command, .option])
    }

    func testSplitHorizontallyEqualizesVisibleHeightsAndSurvivesResize() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "split-horizontally")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let window = try XCTUnwrap(wc.window)

        _ = try E2EInputActions.key(key: "-", modifiers: ["command"])

        XCTAssertTrue(
            AppTestHarness.waitUntil(timeout: 3) { wc.readingPanes.count == 2 },
            "⌘- must open a second reading pane"
        )
        guard wc.readingPanes.count == 2 else { return }
        XCTAssertFalse(wc.paneHost.split.isVertical, "Split Horizontally must orient NSSplitView horizontally (stacked top/bottom)")
        XCTAssertFalse(wc.paneHost.preferredSideBySide, "Split Horizontally must record preferredSideBySide == false")

        // Allow async equalization and layout pass to settle.
        AppTestHarness.drainRunLoop(cycles: 6)
        wc.paneHost.view.layoutSubtreeIfNeeded()

        let pane0View = wc.readingPanes[0].viewController.view
        let pane1View = wc.readingPanes[1].viewController.view
        let topInWindow = wc.paneHost.split.convert(wc.paneHost.split.bounds, to: nil).maxY
        let toolbarOverlap = max(0, topInWindow - window.contentLayoutRect.maxY)
        let pane0VisibleHeight = pane0View.frame.height - toolbarOverlap
        let pane1VisibleHeight = pane1View.frame.height

        XCTAssertGreaterThan(pane0VisibleHeight, 200, "Top pane must not collapse behind the toolbar (frame=\(pane0View.frame), overlap=\(toolbarOverlap))")
        XCTAssertGreaterThan(pane1VisibleHeight, 200, "Bottom pane must have substantial height (frame=\(pane1View.frame))")
        XCTAssertEqual(pane0VisibleHeight, pane1VisibleHeight, accuracy: 24, "Top and bottom panes should split visible reading height equally")

        // Resizing the window while wide must NOT snap an explicit horizontal split back to side-by-side.
        var resized = window.frame
        resized.size.width = max(resized.size.width + 80, 1100)
        window.setFrame(resized, display: true)
        AppTestHarness.drainRunLoop(cycles: 4)
        XCTAssertFalse(wc.paneHost.split.isVertical, "Resizing a wide window must preserve an explicit horizontal split")

        wc.closePaneOrWindow(nil)
        XCTAssertEqual(wc.readingPanes.count, 1, "Closing active pane must keep the remaining pane open")
        doc.close()
        try staged.hashGuard.verify()
    }

    func testZoomOutShortcutDoesNotSplitPane() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "zoom-out-shortcut")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session = try XCTUnwrap(doc.session)

        wc.zoomIn(nil)
        wc.zoomIn(nil)
        let zoomedIn = session.zoom

        _ = try E2EInputActions.key(key: "-", modifiers: ["command", "option"])
        AppTestHarness.drainRunLoop(cycles: 3)

        XCTAssertEqual(wc.readingPanes.count, 1, "⌥⌘- must zoom out without splitting panes")
        XCTAssertLessThan(session.zoom, zoomedIn, "⌥⌘- must decrease PDF zoom")

        doc.close()
        try staged.hashGuard.verify()
    }
}
