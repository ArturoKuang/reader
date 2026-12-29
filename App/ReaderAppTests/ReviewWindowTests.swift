import AppKit
import ReaderCore
import XCTest
@testable import Reader

final class ReviewWindowTests: XCTestCase {
    private func elements(in window: NSWindow) -> [E2EElementNode] {
        func collect(_ node: E2EElementNode) -> [E2EElementNode] {
            [node] + node.children.flatMap(collect)
        }
        let tree = E2ETreeWalker.shared.buildTree(windowFilter: window.title)
        return tree.windows.flatMap { collect($0.root) }
    }

    func testLongAnswersScrollAboveAllFourGradesAtMinimumSize() throws {
        let controller = ReviewWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.present()
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        AppTestHarness.drainRunLoop()
        let frame = window.frame
        let quote = "With each throw it lands a little farther away."
        let body = String(repeating: "The ground curves away as the stone falls. ", count: 50)
        let note = NoteEntry(id: "n_gravity", quote: quote, body: body)
        let store = controller.store
        store.dueItems = [DueReviewEntry(
            bookFingerprint: "sample", bookTitle: "Gravity", bookPath: "", sidecarPath: "",
            vaultBookFolder: nil, card: .initial(id: note.id, itemKind: .note, now: 0), note: note
        )]
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            self.elements(in: window).contains { $0.value?.contains(quote) == true }
        })
        XCTAssertFalse(elements(in: window).contains { $0.value == body })
        store.recallInput = String(repeating: "I remember the mountain. ", count: 40)
        store.revealed = true
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            self.elements(in: window).contains { $0.value == body }
        })
        let nodes = elements(in: window)
        let page = try XCTUnwrap(nodes.first { $0.role == "AXScrollArea" }?.frame)
        let answer = try XCTUnwrap(nodes.first { $0.value == body }?.frame)
        XCTAssertGreaterThan(answer.height, page.height)
        let grades: [AccessibilityID] = [.reviewGradeForgot, .reviewGradeHard, .reviewGradeGood, .reviewGradeEasy]
        for grade in grades {
            let button = try XCTUnwrap(nodes.first { $0.identifier == grade.rawValue })
            XCTAssertTrue(button.enabled)
            let rect = button.frame
            XCTAssertLessThanOrEqual(rect.y + rect.height, page.y)
            XCTAssertTrue(frame.contains(NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)))
        }
        XCTAssertEqual(window.frame, frame)
    }
}
