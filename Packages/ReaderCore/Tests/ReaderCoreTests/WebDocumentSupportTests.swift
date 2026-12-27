import Foundation
import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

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
        XCTAssertEqual(original.background, "light-dark(#ffffff, #191918)", "A page that is not a PDF follows dark mode")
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
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "tts-stale"]), .ttsContentStale)
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "line", "text": "Bees. Honey.", "at": 6]), .line(text: "Bees. Honey.", offset: 6))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "line", "at": 6]))
        let box: [String: Any] = ["x": 10.0, "y": 20.0, "width": 300.0, "height": 24.0]
        let rect = WebCSSRect(x: 10, y: 20, width: 300, height: 24)
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "help-place", "line": box, "passage": box, "edge": 700]), .helpPlace(line: rect, passage: rect, edge: 700))
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "help-place", "line": NSNull(), "passage": NSNull(), "edge": 700]), .helpPlace(line: nil, passage: nil, edge: 700))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "help-place", "edge": Double.nan]))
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

    func testNoteAnchorDistinguishesOffscreenFromMalformedGeometry() {
        let visible = ["x": -4.5, "y": 12.0, "width": 46.0, "height": 15.0]
        func message(_ rect: Any) -> WebBridgeMessage? {
            WebBridgeMessage.parse(["kind": "note-anchor", "id": "h1", "rect": rect])
        }
        XCTAssertEqual(message(visible), .noteAnchor(id: "h1", rect: WebCSSRect(x: -4.5, y: 12, width: 46, height: 15)))
        let withMargin: [String: Any] = ["kind": "note-anchor", "id": "h1", "rect": visible, "marginX": 416.5]
        XCTAssertEqual(WebBridgeMessage.parse(withMargin), .noteAnchor(
            id: "h1", rect: WebCSSRect(x: -4.5, y: 12, width: 46, height: 15), marginX: 416.5
        ))
        XCTAssertEqual(WebBridgeMessage.parse(withMargin.merging(["marginX": Double.nan]) { _, new in new }), message(visible))
        XCTAssertEqual(message(NSNull()), .noteAnchor(id: "h1", rect: nil))
        XCTAssertNil(message(visible.merging(["y": .infinity]) { _, new in new }))
        XCTAssertNil(message(visible.merging(["width": 0]) { _, new in new }))
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "trace", "id": "w_mode", "rect": visible]),
            .trace(id: "w_mode", rect: WebCSSRect(x: -4.5, y: 12, width: 46, height: 15))
        )
        XCTAssertNil(WebBridgeMessage.parse(["kind": "trace", "id": "w_mode"]))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "trace", "rect": visible]))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "note-anchor", "rect": visible]))
        XCTAssertNil(WebBridgeMessage.parse(["kind": "note-anchor", "id": "h1"]))
    }

    func testWebBridgeMessageParsesClickSeekAndClearedSelection() {
        XCTAssertEqual(WebBridgeMessage.parse(["kind": "selection-cleared"]), .selectionCleared)
        XCTAssertEqual(
            WebBridgeMessage.parse([
                "kind": "tts-click-seek", "position": ["sectionIndex": 2, "offset": 17], "sectionIndex": 2,
                "text": "word", "prefix": "a ", "suffix": " b",
            ]),
            .ttsClickSeek(WebTTSHit(
                position: TTSTextPosition(pageOrSection: 2, utf16Offset: 17), sectionIndex: 2,
                text: "word", prefix: "a ", suffix: " b"
            ))
        )
        // Without a position the word itself is still a usable fallback.
        XCTAssertEqual(
            WebBridgeMessage.parse(["kind": "tts-click-seek", "text": "word"]),
            .ttsClickSeek(WebTTSHit(text: "word"))
        )
    }

    func testSpineSectionHeadingIsSkippedByReadAloudOnlyForUnnamedOrEmptyItems() throws {
        func file(_ name: String, _ text: String) -> ZipEntry { ZipEntry(name: name, data: Data(text.utf8)) }
        let book = try EPUBBook(data: ZipArchive.write([
            file("META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"c.opf\"/></rootfiles></container>"),
            file("c.opf", """
            <package><metadata><dc:title>Book</dc:title></metadata><manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="a" href="named.xhtml" media-type="application/xhtml+xml"/>
            <item id="b" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="c" href="unnamed.xhtml" media-type="application/xhtml+xml"/>
            </manifest><spine><itemref idref="a"/><itemref idref="b"/><itemref idref="c"/></spine></package>
            """),
            file("nav.xhtml", """
            <html><body><nav epub:type="toc"><ol>
            <li><a href="named.xhtml">Named</a></li><li><a href="cover.xhtml">Cover</a></li>
            </ol></nav></body></html>
            """),
            file("named.xhtml", "<html><body><p>Some text.</p></body></html>"),
            file("cover.xhtml", "<html><head><title>Cover</title></head><body><img src=\"c.png\"/></body></html>"),
            file("unnamed.xhtml", "<html><body><p>More text.</p></body></html>"),
        ], compressed: false))
        let headings = book.spine.map { item in
            let html = WebHTMLBuilder.spineSectionHTML(item, in: book)
            return String(html[..<(html.range(of: ">")?.upperBound ?? html.endIndex)])
        }
        XCTAssertEqual(headings, ["<h2>", "<h2 data-tts-exclude=\"true\">", "<h2 data-tts-exclude=\"true\">"])
    }

    #if canImport(ObjectiveC)
    /// Returns true when a 64-bit Swift `String` is backed by a bridged Cocoa `NSString`/`CFString`
    /// (`Builtin.BridgeObject` bit 62 set on the second word, outside small-string inline storage).
    private func isBridgedCocoaString(_ value: String) -> Bool {
        precondition(MemoryLayout<String>.size == 16)
        let words = unsafeBitCast(value, to: (UInt64, UInt64).self)
        let isSmall = (words.1 & 0xE000_0000_0000_0000) == 0xE000_0000_0000_0000
        return !isSmall && (words.1 & 0x4000_0000_0000_0000) != 0
    }

    /// Allocates a genuine CoreFoundation `__NSCFString` (via `__CFStringCreateImmutableFunnel3`)
    /// rather than `NSString(string:)`, which on macOS 26 can wrap a Swift literal natively.
    private func makeCFString(_ value: String) throws -> NSString {
        let bytes = Array(value.utf8)
        let cf: CFString? = bytes.withUnsafeBufferPointer { buf in
            CFStringCreateWithBytes(
                kCFAllocatorDefault,
                buf.baseAddress,
                buf.count,
                CFStringBuiltInEncodings.UTF8.rawValue,
                false
            )
        }
        return try XCTUnwrap(cf) as NSString
    }

    func testWebBridgeMessageDetachesBridgedNSStringStorage() throws {
        let rawText = try makeCFString("Chapter 1 — “dawn barometer” selected passage longer than 15 bytes")
        let rawCFI = try makeCFString("epubcfi(/6/2!/4,/1:23,/1:40)")
        let rawPrefix = try makeCFString("Earlier context prefix exceeding fifteen bytes ")
        let rawSuffix = try makeCFString(" trailing suffix context exceeding fifteen bytes")
        let rawSentence = try makeCFString("The full sentence containing “dawn barometer” and more text.")
        let rawCode = try makeCFString("let copiedCodeSnippet = \"longer than fifteen bytes\"")
        let rawID = try makeCFString("h_0123456789abcdef0123456789")

        // Prove the inputs really start as bridged Cocoa CFStrings before parsing.
        XCTAssertTrue(isBridgedCocoaString(rawText as String))
        XCTAssertTrue(isBridgedCocoaString(rawCFI as String))

        let selection = WebBridgeMessage.parseSelection([
            "text": rawText,
            "index": 1,
            "cfi": rawCFI,
            "prefix": rawPrefix,
            "suffix": rawSuffix,
            "sentence": rawSentence,
        ])
        XCTAssertEqual(selection?.text, rawText as String)
        XCTAssertEqual(selection?.cfi, rawCFI as String)
        XCTAssertEqual(selection?.prefix, rawPrefix as String)
        XCTAssertEqual(selection?.suffix, rawSuffix as String)
        XCTAssertEqual(selection?.sentence, rawSentence as String)
        XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(selection?.text)))
        XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(selection?.cfi)))
        XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(selection?.prefix)))
        XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(selection?.suffix)))
        XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(selection?.sentence)))

        if case .copy(let code)? = WebBridgeMessage.parse(["kind": "copy", "code": rawCode]) {
            XCTAssertEqual(code, rawCode as String)
            XCTAssertFalse(isBridgedCocoaString(code))
        } else {
            XCTFail("Expected .copy message")
        }

        if case .openAnnotation(let id, _)? = WebBridgeMessage.parse(["kind": "note", "id": rawID]) {
            XCTAssertEqual(id, rawID as String)
            XCTAssertFalse(isBridgedCocoaString(id))
        } else {
            XCTFail("Expected .openAnnotation message")
        }

        if case .contextHighlight(let id)? = WebBridgeMessage.parse(["kind": "context-highlight", "id": rawID]) {
            XCTAssertEqual(id, rawID as String)
            XCTAssertFalse(isBridgedCocoaString(try XCTUnwrap(id)))
        } else {
            XCTFail("Expected .contextHighlight message")
        }

        let hit = WebBridgeMessage.parseTTSHit([
            "text": rawText,
            "prefix": rawPrefix,
            "suffix": rawSuffix,
        ])
        XCTAssertEqual(hit.text, rawText as String)
        XCTAssertFalse(isBridgedCocoaString(hit.text))
        XCTAssertFalse(isBridgedCocoaString(hit.prefix))
        XCTAssertFalse(isBridgedCocoaString(hit.suffix))
    }

    func testNativeUTF8CopyPreservesContentAndDetachesBridgedStorage() throws {
        let samples = try [
            makeCFString(""),
            makeCFString("short"),
            makeCFString("epubcfi(/6/2!/4,/1:23,/1:40)"),
            makeCFString("Chapter 1 — “dawn barometer” café 🚀"),
            makeCFString("embedded\0null\0bytes_longer_than_15"),
        ]
        for ns in samples {
            let bridged = ns as String
            let native = bridged.nativeUTF8Copy
            XCTAssertEqual(native, bridged)
            XCTAssertFalse(isBridgedCocoaString(native))
        }
    }

    func testISO8601ClockProducesNativeSwiftStringsMatchingFormatter() {
        let wholeFormatter = ISO8601DateFormatter()
        let fracFormatter = ISO8601DateFormatter()
        fracFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let intervals: [TimeInterval] = [
            0,
            0.1,
            0.999,
            1.0,
            -0.1,
            -0.5,
            -1.0,
            -1.5,
            -86_400.0,
            -86_400.9,
            951_782_399.9, // 2000-02-28T23:59:59Z
            951_782_400.0, // 2000-02-29T00:00:00Z (leap day)
            1_700_000_000.345,
            1_709_164_800.0, // 2024-02-29T00:00:00Z
            2_149_504_496.345,
            4_107_542_399.0, // 2100-02-28T23:59:59Z
            4_107_542_400.0, // 2100-03-01T00:00:00Z (non-leap century)
            -2_208_988_800.0, // 1900-01-01T00:00:00Z
        ]

        for interval in intervals {
            let date = Date(timeIntervalSince1970: interval)
            let whole = ISO8601Clock.string(from: date)
            XCTAssertEqual(whole, wholeFormatter.string(from: date), "whole mismatch for \(interval)")
            XCTAssertFalse(isBridgedCocoaString(whole), "whole timestamp must not be bridged CFString")

            let frac = ISO8601Clock.fractionalString(from: date)
            XCTAssertEqual(frac, fracFormatter.string(from: date), "fractional mismatch for \(interval)")
            XCTAssertFalse(isBridgedCocoaString(frac), "fractional timestamp must not be bridged CFString")
        }

        // Millisecond rounding carry across second boundary.
        XCTAssertEqual(
            ISO8601Clock.fractionalString(from: Date(timeIntervalSince1970: 1_700_000_000.9999)),
            "2023-11-14T22:13:21.000Z"
        )

        // Extreme dates fall back safely and still stay native.
        let future = ISO8601Clock.string(from: .distantFuture)
        XCTAssertEqual(future, "4001-01-01T00:00:00Z")
        XCTAssertFalse(isBridgedCocoaString(future))
    }

    func testNoteEditBufferDetachesBridgedNoteBody() throws {
        let identity = FrontMatter(kind: "notes", document: "book.epub", fingerprint: "sha256:abc")
        var package = SidecarPackage.empty(identity: identity)
        let anchor = AnnotationAnchor(text: "selected quote text", cfi: "epubcfi(/6/2!/4,/1:0,/1:10)")
        let now = ISO8601Clock.string()
        _ = AnnotationEdit.addNote(toSelection: anchor, color: 1, highlightID: "h1", noteID: "h1", now: now, package: &package)

        var buffer = NoteEditBuffer()
        guard let begun = buffer.begin(id: "h1", newNoteID: "h1", package: &package, now: now) else {
            return XCTFail("Expected NoteEditBuffer.begin to succeed")
        }
        let rawBody = try makeCFString("E2E popover note verification text exceeding fifteen bytes")
        XCTAssertTrue(isBridgedCocoaString(rawBody as String))
        XCTAssertTrue(buffer.queue(begun.token, body: rawBody as String))
        XCTAssertTrue(buffer.flush(package: &package, now: ISO8601Clock.string()))
        let storedBody = package.notes.notes.first?.body ?? ""
        XCTAssertEqual(storedBody, rawBody as String)
        XCTAssertFalse(isBridgedCocoaString(storedBody))
    }
    #endif

    func testWebZoomMagnifiesInOutSymmetricallyAndClamps() {
        let zoomedIn = WebZoom.magnified(from: 1.0, delta: 0.25)
        XCTAssertGreaterThan(zoomedIn, 1.0)
        XCTAssertEqual(zoomedIn, exp(0.25), accuracy: 0.0001)

        // Pinching out by +d and back in by -d returns to the exact starting scale.
        let roundTrip = WebZoom.magnified(from: zoomedIn, delta: -0.25)
        XCTAssertEqual(roundTrip, 1.0, accuracy: 0.0001)

        // Pinching in zooms below 100% down to the minimum floor, never zero or negative.
        let zoomedOut = WebZoom.magnified(from: 1.0, delta: -0.3)
        XCTAssertLessThan(zoomedOut, 1.0)
        XCTAssertGreaterThanOrEqual(zoomedOut, WebZoom.minScale)
        XCTAssertEqual(WebZoom.magnified(from: 1.0, delta: -10.0), WebZoom.minScale)
        XCTAssertEqual(WebZoom.magnified(from: 1.0, delta: 10.0), WebZoom.maxScale)

        // Non-finite inputs stay safely clamped.
        XCTAssertEqual(WebZoom.clamp(.nan), WebZoom.defaultScale)
        XCTAssertEqual(WebZoom.magnified(from: 1.2, delta: .nan), 1.2, accuracy: 0.0001)
        XCTAssertEqual(WebZoom.stepped(from: 1.2, factor: -1), 1.2, accuracy: 0.0001)
        XCTAssertEqual(WebZoom.stepped(from: 1.0, factor: 1.15), 1.15, accuracy: 0.0001)
        XCTAssertEqual(WebZoom.smartToggled(from: 1.0), WebZoom.smartZoomScale)
        XCTAssertEqual(WebZoom.smartToggled(from: 1.6), WebZoom.defaultScale)
        XCTAssertEqual(WebZoom.percentageLabel(for: 1.15), "115%")
    }
}
