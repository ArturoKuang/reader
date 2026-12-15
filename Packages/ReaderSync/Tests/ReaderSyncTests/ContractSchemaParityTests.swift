import Foundation
import ReaderCore
import ReaderSync
import XCTest

final class ContractSchemaParityTests: XCTestCase {
    func testRecordAdapterPayloadsConformToGeneratedSchema() {
        let highlight = HighlightEntry(
            id: "h_1",
            color: 3,
            page: 4,
            cfi: "epubcfi(/6/4!/4/2/1:0)",
            quote: "Call me Ishmael.",
            prefix: "Chapter 1. ",
            suffix: " Some years ago",
            section: "Chapter 1",
            rects: [[10, 20, 100, 32]],
            noteID: "n_1",
            extras: ["custom": .bool(true)]
        )
        assertPayload(RecordAdapter.highlightPayload(highlight), conformsTo: .highlight)

        let note = NoteEntry(
            id: "n_1",
            page: 4,
            cfi: "epubcfi(/6/4!/4/2/1:0)",
            quote: "Call me Ishmael.",
            prefix: "Chapter 1. ",
            suffix: " Some years ago",
            section: "Chapter 1",
            created: "2026-12-01T00:00:00Z",
            updated: "2026-12-01T00:05:00Z",
            ai: true,
            provider: "claude",
            scope: "passage",
            body: "Opening line.",
            extras: [:]
        )
        assertPayload(RecordAdapter.notePayload(note, highlightId: "h_1"), conformsTo: .note)

        let word = WordEntry(
            id: "w_ishmael",
            word: "ishmael",
            definition: "Narrator",
            explanation: "Biblical reference",
            explanationProvider: "claude",
            pronunciation: "/ˈɪʃmeɪəl/",
            partOfSpeech: "noun",
            learned: false,
            lookups: [],
            extras: [:]
        )
        assertPayload(RecordAdapter.wordPayload(word), conformsTo: .word)

        let lookup = LookupEntry(
            id: "l_1",
            page: 1,
            cfi: nil,
            section: "Chapter 1",
            quote: "ishmael",
            prefix: "Call me ",
            suffix: ".",
            sentence: "Call me Ishmael.",
            date: "2026-12-01T00:00:00Z",
            extras: [:]
        )
        assertPayload(RecordAdapter.lookupPayload(lookup, wordId: "w_ishmael"), conformsTo: .lookup)

        let fp = "sha256:" + String(repeating: "a", count: 64)
        for locator in [
            SyncLocator.pdf(page: 1, point: PDFPoint(x: 12, y: 34)),
            SyncLocator.epub(cfi: "epubcfi(/6/4!/4/2/1:0)", progression: 0.5),
            SyncLocator.markdown(anchor: "mdloc(s=0,a=intro)", progression: 0.25),
        ] {
            assertPayload(
                RecordAdapter.positionPayload(bookId: fp, deviceId: "dev_mac", locator: locator),
                conformsTo: .position
            )
            XCTAssertNotNil(SyncBookFormat(rawValue: locator.format))
        }

        XCTAssertEqual(SyncContractSchema.highlightColorMin, 1)
        XCTAssertEqual(SyncContractSchema.highlightColorMax, HighlightPalette.count)
    }

    func testSyncChipPriorityMatchesGeneratedTokens() {
        XCTAssertEqual(SyncChipState.priority.map(\.rawValue), SharedTokens.SyncStatus.priority)
        XCTAssertEqual(Set(SyncChipState.priority), Set(SyncChipState.allCases))
    }

    private func assertPayload(_ payload: JSONObject, conformsTo kind: RecordKind, file: StaticString = #filePath, line: UInt = #line) {
        let keys = Set(payload.keys)
        let missing = SyncContractSchema.requiredKeys(for: kind).subtracting(keys)
        let extra = keys.subtracting(SyncContractSchema.allowedKeys(for: kind))
        XCTAssertTrue(missing.isEmpty, "\(kind.rawValue) missing required schema keys: \(missing)", file: file, line: line)
        XCTAssertTrue(extra.isEmpty, "\(kind.rawValue) emitted disallowed schema keys: \(extra)", file: file, line: line)
    }
}
