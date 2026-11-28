import Foundation
import XCTest
@testable import ReaderCore

final class AuditRegressionTests: XCTestCase {
    func testSHA256HardwareMatchesPureSwiftFallbackAndStreaming() throws {
        let samples = [
            Data(),
            Data("hello world".utf8),
            Data(repeating: 0xAB, count: 131_077),
        ]
        for sample in samples {
            XCTAssertEqual(SHA256.digest(sample), SHA256.pureSwiftDigest(sample))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-sha-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("payload.bin")
        try samples[2].write(to: file)
        XCTAssertEqual(try SHA256.hex(fileAt: file), SHA256.hex(samples[2]))
    }

    func testLocalFileSystemAtomicWriteLeavesNoTempFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = LocalFileSystem()
        let path = dir.appendingPathComponent("state.json").path
        try fs.writeString(path, "{\"v\":1}")
        try fs.writeString(path, "{\"v\":2}")
        XCTAssertEqual(try fs.readString(path), "{\"v\":2}")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(remaining, ["state.json"])
    }

    func testJSONValueSurrogatePairsOverflowAndDepthCap() {
        let emoji = JSONValue.parse(#"{"face":"\uD83D\uDE00"}"#)
        XCTAssertEqual(emoji?["face"]?.string, "😀")

        let huge = JSONValue.number(Double(Int.max))
        XCTAssertNil(huge.int)
        let exact = JSONValue.number(42)
        XCTAssertEqual(exact.int, 42)
        let nan = JSONValue.number(.nan)
        XCTAssertNil(nan.int)

        let deep = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
        XCTAssertNil(JSONValue.parse(deep))
    }

    func testConceptMatchingUnicodeCaseFoldReturnsValidRange() {
        // Turkish capital dotted I expands when lowercased on some locales; range must stay valid in `text`.
        let text = "İstanbul concept appears right here."
        let range = ConceptMatching.range(of: "concept", in: text)
        XCTAssertNotNil(range)
        if let range {
            XCTAssertEqual(String(text[range]), "concept")
        }
    }

    func testZipArchiveRejectsTruncatedAndUnsafePathsAllowsDoubleDotFilename() throws {
        // Malformed / truncated buffer throws instead of trapping.
        let truncated = Data([0x50, 0x4b, 0x05, 0x06] + Array(repeating: UInt8(0xFF), count: 20))
        XCTAssertThrowsError(try ZipArchive.read(truncated))

        // Filename containing `..` inside a component is valid; `../` path traversal is rejected.
        let safeZip = try ZipArchive.write([
            ZipEntry(name: "OEBPS/chapter..1.xhtml", data: Data("<p>ok</p>".utf8)),
        ])
        let fs = MemoryFileSystem()
        try ZipArchive.extract(safeZip, to: "/book", fs: fs)
        XCTAssertEqual(try fs.readString("/book/OEBPS/chapter..1.xhtml"), "<p>ok</p>")

        let unsafeZip = try ZipArchive.write([
            ZipEntry(name: "OEBPS/../../etc/passwd", data: Data("nope".utf8)),
        ])
        XCTAssertThrowsError(try ZipArchive.extract(unsafeZip, to: "/book2", fs: fs))
    }

    func testEPUBUniqueIdentifierAndXMLCommentsWithAngleBrackets() throws {
        let container = """
        <?xml version="1.0"?>
        <!-- comment with > inside -->
        <container version="1.0">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0"?>
        <package unique-identifier="pub-id">
          <metadata>
            <!-- a > b > c -->
            <dc:title>Spec Book</dc:title>
            <dc:identifier id="other-id">urn:uuid:wrong</dc:identifier>
            <dc:identifier id="pub-id">urn:isbn:9780140449136</dc:identifier>
          </metadata>
          <manifest>
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        let data = try ZipArchive.write([
            ZipEntry(name: "mimetype", data: Data("application/epub+zip".utf8)),
            ZipEntry(name: "META-INF/container.xml", data: Data(container.utf8)),
            ZipEntry(name: "OEBPS/content.opf", data: Data(opf.utf8)),
            ZipEntry(name: "OEBPS/c1.xhtml", data: Data("<html><body><!-- x > y --><p>Hello</p></body></html>".utf8)),
        ])
        let book = try EPUBBook(data: data)
        XCTAssertEqual(book.identifier, "urn:isbn:9780140449136")
        XCTAssertEqual(book.title, "Spec Book")
        XCTAssertEqual(book.bookText().pages.first?.text, "Hello")
    }

    func testFastLookupRouterCancellationStopsImmediatelyWithoutFallback() throws {
        final class CancellingRunner: CommandRunning {
            var calls = 0
            func run(_ invocation: CLIInvocation, timeout: TimeInterval, onStdout: @escaping (String) -> Void) throws -> CommandResult {
                calls += 1
                return CommandResult(exitCode: 15, stdout: "", stderr: "", timedOut: false, cancelled: true)
            }
            func cancel() {}
        }
        let router = FastLookupRouter()
        let candidates = router.candidates(claudePath: "/bin/claude", codexPath: "/bin/codex", geminiPath: nil, codexSolModel: "gpt-6.2-sol")
        let runner = CancellingRunner()
        XCTAssertThrowsError(try router.lookup(word: "test", sentence: "a test", bookTitle: nil, section: nil, candidates: candidates, workingDirectory: NSTemporaryDirectory(), runner: runner))
        XCTAssertEqual(runner.calls, 1)
        // Cancelled provider must NOT be put into cooldown behind the second candidate.
        let after = router.candidates(claudePath: "/bin/claude", codexPath: "/bin/codex", geminiPath: nil, codexSolModel: "gpt-6.2-sol")
        XCTAssertEqual(after.first?.provider, .claudeCLI)
    }

    func testDomainValueTypesRejectIllegalStatesAndStayOpenAtBoundaries() {
        // HighlightColor rejects out-of-range indices and clamps safely.
        XCTAssertNil(HighlightColor(rawValue: 0))
        XCTAssertNil(HighlightColor(rawValue: 7))
        XCTAssertEqual(HighlightColor(rawValue: 3), .blue)
        XCTAssertEqual(HighlightColor.clamping(99), .yellow)
        XCTAssertEqual(HighlightColor.orange.hex, "F2994A")

        // Annotation failable initializer rejects illegal (nil, nil) state.
        XCTAssertNil(Annotation(highlight: nil, note: nil))
        let h = HighlightEntry(id: "h1", color: 2, quote: "q")
        let n = NoteEntry(id: "h1", quote: "q", body: "note")
        XCTAssertEqual(Annotation(highlight: h).content, .highlight(h))
        XCTAssertEqual(Annotation(highlight: h, note: n).content, .annotated(h, n))
        XCTAssertEqual(Annotation(orphanNote: n).content, .orphanNote(n))

        // Open sidecar/note boundary enums preserve unknown future values losslessly.
        XCTAssertEqual(SidecarKind(rawValue: "bookmarks"), .other("bookmarks"))
        XCTAssertEqual(SidecarKind.other("bookmarks").rawValue, "bookmarks")
        XCTAssertEqual(NoteScope(rawValue: "margin"), .other("margin"))
        var note = n
        note.origin = .ai(provider: "claude")
        XCTAssertTrue(note.ai)
        XCTAssertEqual(note.provider, "claude")
        note.origin = .reader
        XCTAssertFalse(note.ai)
        XCTAssertNil(note.provider)

        // JSONObject literal expressibility and canonical sorted-key RFC 8259 encoding.
        let obj: JSONObject = ["b": 2, "a": "x--y", "c": .number(.nan)]
        XCTAssertEqual(String(data: obj.canonicalJSONData(), encoding: .utf8), #"{"a":"x--y","b":2,"c":null}"#)
    }
}
