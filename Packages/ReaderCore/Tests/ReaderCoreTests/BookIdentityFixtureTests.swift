import Foundation
import ReaderCore
import XCTest

/// The phone registers phone-added books with the same `docId` Reader computes here.
/// `apps/mobile/src/contract/bookIdentity.test.ts` asserts the same fixture.
final class BookIdentityFixtureTests: XCTestCase {
    private static func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    func testDocIdsMatchSharedFixture() throws {
        let root = Self.repoRoot()
        let fixture = root.appendingPathComponent("docs/sync-design/spec/fixtures/book-identity/docids.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 20)
        for item in cases {
            let file = try XCTUnwrap(item["file"] as? String)
            let format = try XCTUnwrap(item["format"] as? String)
            let expected = item["docId"] as? String
            let data = try Data(contentsOf: root.appendingPathComponent(file))
            let raw: String? = format == "pdf" ? PDFIdentity.scan(data) : (try? EPUBBook(data: data).identifier)
            let wire = (raw?.isEmpty ?? true) ? nil : raw
            XCTAssertEqual(wire, expected, file)
        }
    }
}
