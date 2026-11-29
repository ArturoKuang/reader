import Foundation
import ReaderTestSupport
import XCTest

final class ReaderTestSupportTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("reader-test-support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testManifestCodableRoundTripAndTOCFormatting() throws {
        let manifest = CorpusManifest(
            version: 1,
            annotationCounts: [0, 50, 2000],
            books: [
                CorpusBook(
                    id: "pdf-sample",
                    file: "small/sample.pdf",
                    format: .pdf,
                    tier: .small,
                    platforms: [.mac, .phone],
                    tags: ["text-layer", "outline"],
                    sha256: "abc123",
                    variants: CorpusVariants(newEdition: "pdf-sample-v2"),
                    expect: CorpusExpectations(
                        opens: true,
                        pages: 10,
                        toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Section 1.1", depth: 1)],
                        text: [CorpusTextCheck(page: 3, contains: "brown fox")],
                        quotes: [CorpusQuote(page: 3, quote: "brown fox", prefix: "The quick ", suffix: " jumps")]
                    )
                ),
                CorpusBook(
                    id: "pdf-sample-v2",
                    file: "small/sample-v2.pdf",
                    format: .pdf,
                    tier: .small,
                    platforms: [.mac, .phone],
                    tags: ["text-layer", "new-edition"],
                    sha256: "def456",
                    expect: CorpusExpectations(
                        opens: true,
                        pages: 11,
                        reanchor: CorpusReanchor(
                            from: "pdf-sample",
                            results: [
                                CorpusReanchorResult(
                                    quote: "brown fox",
                                    prefix: "The quick ",
                                    suffix: " jumps",
                                    page: 3,
                                    outcome: .exactContext,
                                    newPage: 4
                                ),
                            ]
                        )
                    )
                ),
                CorpusBook(
                    id: "pdf-broken",
                    file: "small/broken.pdf",
                    format: .pdf,
                    tier: .small,
                    platforms: [.mac, .phone],
                    tags: ["broken"],
                    sha256: "000000",
                    expect: .broken("invalid-pdf")
                ),
            ]
        )

        let data = try manifest.encoded()
        let jsonText = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(jsonText.contains("\"Chapter 1\""), "depth-0 TOC entry should encode as plain string")
        XCTAssertTrue(jsonText.contains("\"depth\" : 1"), "nested TOC entry should encode depth")

        let decoded = try CorpusManifest.decode(data)
        XCTAssertEqual(decoded, manifest)
        XCTAssertEqual(decoded.newEdition(for: manifest.books[0])?.id, "pdf-sample-v2")
        XCTAssertEqual(manifest.books[0].expect.quotes?.first?.sentence, "The quick brown fox jumps")
    }

    func testFiltering() {
        let books = [
            CorpusBook(id: "pdf-s", file: "small/a.pdf", format: .pdf, tier: .small, platforms: [.mac, .phone], tags: ["text-layer", "outline"], expect: CorpusExpectations(opens: true)),
            CorpusBook(id: "pdf-l", file: "generated/b.pdf", format: .pdf, tier: .large, platforms: [.mac, .phone], tags: ["text-layer", "large"], expect: CorpusExpectations(opens: true)),
            CorpusBook(id: "epub-broken", file: "small/c.epub", format: .epub, tier: .small, platforms: [.mac, .phone], tags: ["broken"], expect: .broken("invalid-zip")),
            CorpusBook(id: "md-s", file: "small/d.md", format: .markdown, tier: .small, platforms: [.mac], tags: ["text-layer", "front-matter"], expect: CorpusExpectations(opens: true)),
            CorpusBook(id: "reader-s", file: "small/e.reader", format: .readerNotes, tier: .small, platforms: [.mac], tags: ["direct-open"], expect: CorpusExpectations(opens: true)),
        ]
        let manifest = CorpusManifest(annotationCounts: [0, 50, 2000], books: books)

        XCTAssertEqual(manifest.books(format: .pdf, tier: .small).map(\.id), ["pdf-s"])
        XCTAssertEqual(manifest.books(tier: .large).map(\.id), ["pdf-l"])
        XCTAssertEqual(manifest.books(tags: ["text-layer"], platform: .phone).map(\.id), ["pdf-s", "pdf-l"])
        XCTAssertEqual(manifest.books(tags: ["text-layer"], excludedTags: ["large"]).map(\.id), ["pdf-s", "md-s"])
        XCTAssertEqual(manifest.books(opens: false).map(\.id), ["epub-broken"])
        XCTAssertEqual(manifest.books(format: .readerNotes).map(\.id), ["reader-s"])
    }

    func testCorpusPathsResolution() {
        let repo = URL(fileURLWithPath: "/tmp/example-repo")
        let defaultPaths = CorpusPaths(repoRoot: repo, environment: [:])
        XCTAssertEqual(defaultPaths.generatedRoot.path, "/tmp/example-repo/build/corpus")

        let relativeEnv = CorpusPaths(repoRoot: repo, environment: ["READER_CORPUS_DIR": "custom/out"])
        XCTAssertEqual(relativeEnv.generatedRoot.path, "/tmp/example-repo/custom/out")

        let absoluteEnv = CorpusPaths(repoRoot: repo, environment: ["READER_CORPUS_DIR": "/var/tmp/corpus"])
        XCTAssertEqual(absoluteEnv.generatedRoot.path, "/var/tmp/corpus")

        let smallBook = CorpusBook(id: "pdf-s", file: "small/text-10p.pdf", format: .pdf, tier: .small, platforms: [.mac], tags: [], expect: CorpusExpectations(opens: true))
        let largeBook = CorpusBook(id: "pdf-l", file: "generated/large-1200p.pdf", format: .pdf, tier: .large, platforms: [.mac], tags: [], expect: CorpusExpectations(opens: true))

        XCTAssertEqual(absoluteEnv.url(for: smallBook).path, "/tmp/example-repo/testdata/corpus/small/text-10p.pdf")
        XCTAssertEqual(absoluteEnv.url(for: largeBook).path, "/var/tmp/corpus/generated/large-1200p.pdf")
        XCTAssertEqual(absoluteEnv.annotationPackageURL(for: smallBook, entryCount: 50).path, "/var/tmp/corpus/annotations/pdf-s/50.reader")
    }

    func testSHA256FileDirectoryAndSymlinkRejection() throws {
        let dir = try makeTempDir()
        let file = dir.appendingPathComponent("hello.txt")
        let payload = Data("hello reader\n".utf8)
        try payload.write(to: file)

        let expected = sha256(of: payload)
        XCTAssertEqual(try sha256(of: file), expected)
        XCTAssertEqual(try CorpusHash.sha256(of: file), expected)

        let pkg = dir.appendingPathComponent("Book.reader")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: pkg.appendingPathComponent("notes.md"))
        try Data("{}".utf8).write(to: pkg.appendingPathComponent("state.json"))
        let dirHash1 = try sha256(of: pkg)
        let dirHash2 = try sha256(of: pkg)
        XCTAssertEqual(dirHash1, dirHash2)

        try Data("notes edited".utf8).write(to: pkg.appendingPathComponent("notes.md"))
        let dirHash3 = try sha256(of: pkg)
        XCTAssertNotEqual(dirHash1, dirHash3)

        let link = dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try sha256(of: link)) { error in
            XCTAssertEqual(error as? CorpusHashError, .unsupportedFileType(link.path))
        }

        let missing = dir.appendingPathComponent("missing.txt")
        XCTAssertThrowsError(try sha256(of: missing)) { error in
            XCTAssertEqual(error as? CorpusHashError, .notFound(missing.path))
        }
    }

    func testBookHashGuardDirectoryAndFileSetModes() throws {
        let dir = try makeTempDir()
        let bookA = dir.appendingPathComponent("a.pdf")
        let bookB = dir.appendingPathComponent("b.epub")
        try Data("PDF-A".utf8).write(to: bookA)
        try Data("EPUB-B".utf8).write(to: bookB)

        // Directory mode detects modified, removed, and added files.
        let dirGuard = try BookHashGuard.snapshot(dir)
        try dirGuard.verify()

        let sidecar = dir.appendingPathComponent("a.reader")
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: true)
        try Data("note".utf8).write(to: sidecar.appendingPathComponent("notes.md"))
        let addedChanges = try dirGuard.changes()
        XCTAssertEqual(addedChanges.added, ["a.reader/notes.md"])
        XCTAssertTrue(addedChanges.modified.isEmpty)

        // File-set mode ignores sibling sidecar additions while catching book modifications and deletions.
        let fileGuard = try BookHashGuard.snapshot(books: [bookA, bookB], root: dir)
        try Data("more notes".utf8).write(to: sidecar.appendingPathComponent("highlights.md"))
        try fileGuard.verify()

        try Data("PDF-A-mutated".utf8).write(to: bookA)
        try FileManager.default.removeItem(at: bookB)
        let bookChanges = try fileGuard.changes()
        XCTAssertEqual(bookChanges.modified, ["a.pdf"])
        XCTAssertEqual(bookChanges.removed, ["b.epub"])
        XCTAssertTrue(bookChanges.added.isEmpty)
        XCTAssertThrowsError(try fileGuard.verify()) { error in
            XCTAssertEqual(error as? BookHashChanges, bookChanges)
        }
    }

    func testCommittedCorpusManifestMatchesTierSFiles() throws {
        let packageFile = URL(fileURLWithPath: #filePath)
        guard let repoRoot = CorpusManifest.findRepoRoot(startingAt: packageFile) else {
            XCTFail("Could not locate repository root containing testdata/corpus/manifest.json")
            return
        }
        let paths = CorpusPaths(repoRoot: repoRoot)
        let manifest = try paths.loadManifest()
        XCTAssertGreaterThan(manifest.books.count, 10, "Manifest should contain all required corpus books")
        XCTAssertEqual(manifest.annotationCounts, [0, 50, 2000])

        let tierS = manifest.books(tier: .small)
        XCTAssertFalse(tierS.isEmpty)
        for book in tierS {
            let expectedHash = try XCTUnwrap(book.sha256, "Tier S book \(book.id) must record sha256")
            let url = paths.url(for: book)
            XCTAssertEqual(try sha256(of: url), expectedHash, "Hash mismatch for \(book.id)")
            for resource in book.resources {
                let resURL = paths.url(for: resource, tier: book.tier)
                XCTAssertEqual(try sha256(of: resURL), resource.sha256, "Resource hash mismatch for \(resource.file)")
            }
            if let nextID = book.variants?.newEdition {
                let next = try XCTUnwrap(manifest.newEdition(for: book), "\(book.id) references missing newEdition \(nextID)")
                XCTAssertEqual(next.expect.reanchor?.from, book.id, "New edition \(next.id) should point back to \(book.id)")
            }
        }
    }
}
