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

    func testWordReviewFocusesTheAnswerAndUsesTheMatchingSource() throws {
        let controller = ReviewWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.present()
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        AppTestHarness.drainRunLoop()
        let sentence = "Throw it, then throw it farther."
        let word = WordEntry(
            id: "w_throw", word: "throw", definition: "A throw sends a ball through the air.",
            lookups: [
                LookupEntry(id: "l_other", page: 2, quote: "toss", sentence: "He tossed it.", date: ""),
                LookupEntry(id: "l_2", page: 3, quote: "Throw", sentence: sentence, date: ""),
            ]
        )
        let store = controller.store
        let card = FSRSCard.initial(id: word.id, itemKind: .word, now: 0)
        store.dueItems = [DueReviewEntry(
            bookFingerprint: "sample", bookTitle: "Gravity", bookPath: "", sidecarPath: "",
            vaultBookFolder: nil, card: card, word: word
        )]
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            self.elements(in: window).contains { $0.identifier == AccessibilityID.reviewClozeInput.rawValue && $0.focused }
        })
        let prompt = elements(in: window)
        XCTAssertTrue(prompt.contains { $0.value == "blank it, then blank it farther." })
        XCTAssertFalse(prompt.contains { "\($0.value ?? "") \($0.label ?? "")".localizedCaseInsensitiveContains("throw") })
        store.clozeInput = "Throw"
        store.checkCloze()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            self.elements(in: window).contains { $0.value == sentence }
        })
        let result = elements(in: window)
        XCTAssertTrue(result.contains { $0.role == "AXHeading" && $0.label == word.word })
        XCTAssertTrue(result.contains { $0.value == word.definition })
        XCTAssertTrue(result.contains { $0.identifier == AccessibilityID.reviewGradeGood.rawValue && $0.enabled })
        XCTAssertEqual(store.currentEntry?.card, card)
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
        // This synthetic card has no library entry. A failed grade keeps both
        // answers in the window and the same four buttons in reach.
        store.grade(try XCTUnwrap(store.currentEntry), grade: .good)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            self.elements(in: window).contains { $0.value?.contains("Couldn’t save “Good”") == true }
        })
        XCTAssertTrue(store.revealed)
        XCTAssertNil(store.receipt)
        let failed = elements(in: window)
        XCTAssertTrue(failed.contains { $0.value == body })
        for grade in grades {
            let original = try XCTUnwrap(nodes.first { $0.identifier == grade.rawValue })
            let retry = try XCTUnwrap(failed.first { $0.identifier == grade.rawValue })
            XCTAssertTrue(retry.enabled)
            XCTAssertEqual(retry.frame.y, original.frame.y, accuracy: 1)
        }
        XCTAssertEqual(window.frame, frame)
    }
}
