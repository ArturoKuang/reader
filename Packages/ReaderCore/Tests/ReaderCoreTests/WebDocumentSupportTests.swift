import Foundation
import XCTest
@testable import ReaderCore

final class WebDocumentSupportTests: XCTestCase {
    func testWebAppearanceMapsThemesFontsAndClampsIndices() {
        let paper = WebAppearance(theme: "paper", fontName: "New York", lineIndex: -5, marginIndex: 99, justify: true)
        XCTAssertEqual(paper.fontCSS, "\"New York\", serif")
        XCTAssertEqual(paper.lineHeight, "1.4")
        XCTAssertEqual(paper.marginPx, 80)
        XCTAssertEqual(paper.background, "#f4ecd8")
        XCTAssertEqual(paper.foreground, "#2b2118")
        XCTAssertEqual(paper.align, "justify")
        XCTAssertEqual(paper.backgroundHex, 0xF4ECD8)
        XCTAssertFalse(paper.highlightCSS.contains("prefers-color-scheme"))

        let night = WebAppearance(theme: "night", fontName: "Iowan", lineIndex: 2, marginIndex: 0, justify: false)
        XCTAssertEqual(night.fontCSS, "\"Iowan Old Style\", serif")
        XCTAssertEqual(night.lineHeight, "1.9")
        XCTAssertEqual(night.marginPx, 24)
        XCTAssertEqual(night.backgroundHex, 0x1C1C1E)
        XCTAssertEqual(night.highlightCSS, HighlightAppearance.css(dark: true))

        let original = WebAppearance(theme: "original", fontName: "Original", lineIndex: 1, marginIndex: 1, justify: false)
        XCTAssertEqual(original.fontCSS, "")
        XCTAssertNil(original.backgroundHex)
        XCTAssertTrue(original.highlightCSS.contains("@media (prefers-color-scheme: dark)"))
        XCTAssertEqual(original.markdownVariables(fontScale: 1.25)["--font-family"], "-apple-system, sans-serif")
        XCTAssertEqual(original.markdownVariables(fontScale: 1.25)["--page-margin"], "48px")
    }

    func testJavaScriptStringEscapesQuotesAndLineSeparators() {
        let escaped = WebHTMLBuilder.javaScriptString("a\"b\nc\u{2028}d\u{2029}e")
        XCTAssertTrue(escaped.hasPrefix("\""))
        XCTAssertTrue(escaped.hasSuffix("\""))
        XCTAssertTrue(escaped.contains("\\\""))
        XCTAssertTrue(escaped.contains("\\n"))
        XCTAssertTrue(escaped.contains("\\u2028"))
        XCTAssertTrue(escaped.contains("\\u2029"))
    }

    func testWebBridgeMessageParsesAllKindsAndRejectsMalformedPayloads() {
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "tts-manual-scroll"]), .ttsManualScroll)
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "dismiss-bar"]), .dismissBar)
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "copy", "code": "let x = 1"]), .copy(code: "let x = 1"))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "copy"]))

        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "note", "id": "n1", "option": true]),
            .openAnnotation(id: "n1", option: true)
        )
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "open-highlight", "id": "h1"]),
            .openAnnotation(id: "h1", option: false)
        )
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "scroll", "scrollY": 0.42, "index": 3]),
            .scroll(scrollY: 0.42, index: 3)
        )
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "context-highlight", "id": "h9"]),
            .contextHighlight(id: "h9")
        )
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "context-highlight"]),
            .contextHighlight(id: nil)
        )
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "spine", "index": 2]), .spine(index: 2))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "spine"]))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "unknown"]))

        let sel = WebBridgeMessage.parse([
            "text": "hello",
            "index": 1,
            "cfi": "epubcfi(/6/4!/4)",
            "prefix": "say ",
            "suffix": " world",
            "sentence": "say hello world",
            "tts": ["sectionIndex": 1, "offset": 4],
            "rect": ["x": 10.0, "y": 20.0, "width": 50.0, "height": 14.0],
        ])
        XCTAssertEqual(
            sel,
            .selection(WebSelectionPayload(
                text: "hello",
                index: 1,
                cfi: "epubcfi(/6/4!/4)",
                prefix: "say ",
                suffix: " world",
                sentence: "say hello world",
                ttsStart: TTSTextPosition(pageOrSection: 1, utf16Offset: 4),
                rect: WebCSSRect(x: 10, y: 20, width: 50, height: 14)
            ))
        )

        // Rects <= 1px are rejected.
        XCTAssertNil(WebBridgeMessage.parseRect(["x": 0.0, "y": 0.0, "width": 1.0, "height": 10.0]))
    }
}
