import XCTest
@testable import ReaderCore

final class HTMLDocumentTests: XCTestCase {
    func testBookTextUsesDocumentTitleForPreambleAndHeadingForSection() throws {
        let document = try JSONDecoder().decode(HTMLDocument.self, from: Data("""
        {"title":"Notes","sections":[
          {"heading":"","level":0,"text":"Introduction"},
          {"heading":"Été","level":2,"text":"Été in Paris"}
        ]}
        """.utf8))
        let text = document.bookText(fallbackTitle: "file")
        XCTAssertEqual(text.title, "Notes")
        XCTAssertEqual(text.pages, [
            BookPage(marker: "section 1", section: "Notes", text: "Introduction"),
            BookPage(marker: "section 2", section: "Été", text: "Été in Paris")
        ])
    }

    func testUntitledPageUsesFirstHeadingOrFileName() throws {
        for heading in ["Heading", ""] {
            let json = """
            {"title":"","sections":[{"heading":"\(heading)","level":1,"text":"Text"}]}
            """
            let document = try JSONDecoder().decode(HTMLDocument.self, from: Data(json.utf8))
            let text = document.bookText(fallbackTitle: "file")
            XCTAssertEqual(text.title, heading.isEmpty ? "file" : heading)
            XCTAssertEqual(text.pages.first?.section, text.title)
        }
    }
}
