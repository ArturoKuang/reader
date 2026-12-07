import XCTest
@testable import ReaderCore

final class ShortcutsTests: XCTestCase {
    func testEveryShortcutIDHasExactlyOneDefinition() {
        let ids = AppShortcuts.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "Duplicate ShortcutID entries found in AppShortcuts.all")
        XCTAssertEqual(Set(ids), Set(ShortcutID.allCases), "Every ShortcutID case must be registered in AppShortcuts.all")
    }

    func testNoDuplicateGlobalMenuBindings() {
        let duplicates = AppShortcuts.duplicateGlobalBindings()
        let report = duplicates.map { "\($0.0.displayString): \($0.1.map(\.rawValue).joined(separator: ", "))" }
        XCTAssertTrue(duplicates.isEmpty, "Conflicting global shortcuts found: \(report.joined(separator: "; "))")
    }

    func testSplitHorizontallyUsesCommandMinusAndZoomOutDoesNotConflict() {
        let splitHoriz = AppShortcuts.definition(for: .splitHorizontally)
        XCTAssertEqual(splitHoriz.binding, KeyBinding("-", .command))
        XCTAssertEqual(splitHoriz.displayKeys, "⌘-")

        let splitSide = AppShortcuts.definition(for: .splitSideBySide)
        XCTAssertEqual(splitSide.binding, KeyBinding("\\", .command))
        XCTAssertEqual(splitSide.displayKeys, "⌘\\")

        let zoomOut = AppShortcuts.definition(for: .zoomOut)
        XCTAssertEqual(zoomOut.binding, KeyBinding("-", [.command, .option]))
        XCTAssertEqual(zoomOut.displayKeys, "⌥⌘-")
        XCTAssertNotEqual(zoomOut.binding, splitHoriz.binding)
    }

    func testSpecialKeyAndModifierFormatting() {
        XCTAssertEqual(AppShortcuts.display(.redo), "⇧⌘Z")
        XCTAssertEqual(AppShortcuts.display(.delete), "⌘⌫")
        XCTAssertEqual(AppShortcuts.display(.focusNextPane), "⌃⇥")
        XCTAssertEqual(AppShortcuts.display(.focusPreviousPane), "⌃⇧⇥")
        XCTAssertEqual(AppShortcuts.display(.nextPage), "⌥⌘↓")
        XCTAssertEqual(AppShortcuts.display(.previousPage), "⌥⌘↑")
        XCTAssertEqual(AppShortcuts.display(.nextChapter), "⌥⌘→")
        XCTAssertEqual(AppShortcuts.display(.previousChapter), "⌥⌘←")
        XCTAssertEqual(AppShortcuts.display(.dismissOverlay), "Esc")
        XCTAssertEqual(AppShortcuts.display(.ttsPlayPause), "Space")
        XCTAssertEqual(AppShortcuts.display(.saveNote), "⌘↩")
    }

    func testTooltipFormatting() {
        XCTAssertEqual(AppShortcuts.tooltip("Zoom Out", for: .zoomOut), "Zoom Out (⌥⌘-)")
        XCTAssertEqual(AppShortcuts.tooltip("Toggle Inspector", for: .toggleInspector), "Toggle Inspector (⌘I)")
        XCTAssertEqual(AppShortcuts.tooltip("Add Note", for: .addNote), "Add Note (⇧⌘N)")
    }

    func testSectionFilteringMatchesTitleKeysAndCategory() {
        let allSections = AppShortcuts.sections()
        XCTAssertEqual(allSections.map(\.category), ShortcutCategory.allCases)

        let splitMatches = AppShortcuts.sections(matching: "horizontally").flatMap(\.items).map(\.id)
        XCTAssertTrue(splitMatches.contains(.splitHorizontally))
        XCTAssertTrue(splitMatches.contains(.paneChordSplitHorizontally))

        let keyMatches = AppShortcuts.sections(matching: "⌘-").flatMap(\.items).map(\.id)
        XCTAssertTrue(keyMatches.contains(.splitHorizontally))

        let categoryMatches = AppShortcuts.sections(matching: "Vim Marks").flatMap(\.items)
        XCTAssertFalse(categoryMatches.isEmpty)
        XCTAssertTrue(categoryMatches.allSatisfy { $0.category == .marks })
    }
}
