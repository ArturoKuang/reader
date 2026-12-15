import Foundation
import ReaderCore
import XCTest
@testable import Reader

final class AccessibilityIDTests: XCTestCase {
    func testAllStaticAccessibilityIdentifiersAreNonEmptyUniqueAndKebabCase() throws {
        let all = AccessibilityID.allCases.map(\.rawValue)
        XCTAssertGreaterThanOrEqual(all.count, 50, "AccessibilityID.allCases must cover all static UI controls")
        XCTAssertEqual(Set(all).count, all.count, "AccessibilityID cases must have unique raw values")

        let kebab = try NSRegularExpression(pattern: "^[a-z][a-z0-9]*(-[a-z0-9]+)*$")
        for id in all {
            XCTAssertFalse(id.isEmpty, "Accessibility identifier must not be empty")
            let range = NSRange(id.startIndex..<id.endIndex, in: id)
            XCTAssertNotNil(kebab.firstMatch(in: id, range: range), "Accessibility identifier '\(id)' must be kebab-case")
        }

        // Cross-platform shared identifiers (Mac + phone contract).
        let unique = Set(all)
        for color in 1...HighlightPalette.count {
            XCTAssertTrue(unique.contains("highlight-color-\(color)"))
            XCTAssertEqual(AccessibilityID.highlightColor(color).rawValue, "highlight-color-\(color)")
            XCTAssertEqual(AccessibilityID.noteColor(color).rawValue, "note-color-\(color)")
        }
        XCTAssertTrue(unique.contains("reader-surface"))
        XCTAssertTrue(unique.contains("sync-status-chip"))
        XCTAssertTrue(unique.contains("highlight-note-input"))
        XCTAssertTrue(unique.contains("remove-highlight"))
        XCTAssertEqual(AccessibilityID.settingsProviderTest("claude").rawValue, "settings-provider-test-claude")
        XCTAssertEqual(AccessibilityID.marginNoteCard("h_1").rawValue, "margin-note-card-h_1")
    }
}
