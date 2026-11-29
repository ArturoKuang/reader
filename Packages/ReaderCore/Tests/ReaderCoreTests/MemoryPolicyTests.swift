import XCTest
import ReaderCore

final class MemoryPolicyTests: XCTestCase {
    private let policy = KokoroMemoryPolicy()
    private let over: UInt64 = 3_000_000_000

    private func recycles(_ footprint: UInt64, inFlight: Int = 0, sinceLoad: Int = 1, before: Bool = false) -> Bool {
        policy.shouldRecycle(footprintBytes: footprint, inFlightSyntheses: inFlight, synthesesSinceLoad: sinceLoad, hasRecycledBefore: before)
    }

    func testRecyclesOnlyAboveTheBudget() {
        XCTAssertFalse(recycles(policy.footprintBudgetBytes))
        XCTAssertTrue(recycles(policy.footprintBudgetBytes + 1))
        XCTAssertFalse(recycles(0))
    }

    func testNeverRecyclesUnderASynthesisOrAnUnusedModel() {
        XCTAssertFalse(recycles(20_000_000_000, inFlight: 1, sinceLoad: 100))
        XCTAssertFalse(recycles(over, sinceLoad: 0))
    }

    func testAFootprintThatStaysHighDoesNotReloadEveryClip() {
        XCTAssertFalse(recycles(over, sinceLoad: policy.minimumSynthesesBetweenRecycles - 1, before: true))
        XCTAssertTrue(recycles(over, sinceLoad: policy.minimumSynthesesBetweenRecycles, before: true))
        XCTAssertTrue(recycles(policy.hardLimitBytes + 1, sinceLoad: 1, before: true))
    }

    func testThumbnailSizesRoundUpToBucketsAndAreCapped() {
        XCTAssertEqual(ThumbnailSpec.bucket(1), 32)
        XCTAssertEqual(ThumbnailSpec.bucket(32), 32)
        XCTAssertEqual(ThumbnailSpec.bucket(32.5), 64)
        XCTAssertEqual(ThumbnailSpec.bucket(50_000), ThumbnailSpec.maximumPixels)
        XCTAssertEqual(ThumbnailSpec.bucket(.nan), 32)
        XCTAssertEqual(ThumbnailSpec.bucket(-4), 32)
    }

    func testThumbnailKeyIdentifiesDocumentPageRotationAndBucket() {
        func spec(_ document: String = "a", page: Int = 0, rotation: Int = 0, width: Double = 100) -> ThumbnailSpec {
            ThumbnailSpec(documentID: document, pageIndex: page, rotation: rotation, pointWidth: width, pointHeight: 140, scale: 2)
        }
        XCTAssertEqual(spec(width: 97).cacheKey, spec(width: 112).cacheKey)
        let keys = [spec(), spec("b"), spec(page: 1), spec(rotation: 90), spec(width: 130)].map(\.cacheKey)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(spec().byteCost, 224 * 288 * 4)
    }

    func testShelfSummariesReportVaultLinkAndSavedPage() throws {
        let fs = MemoryFileSystem()
        func entry(_ name: String, vault: String? = nil) -> LibraryEntry {
            LibraryEntry(fingerprint: name, pdfID: nil, epubID: nil, title: name, bookPath: "/b/\(name).pdf", sidecarPath: "/b/\(name).reader", placement: .sibling, updated: "", vaultBookFolder: vault)
        }
        var state = ViewState.fresh
        state.page = 7
        try fs.createDirectory("/b/read.reader")
        try fs.write("/b/read.reader/state.json", JSONEncoder().encode(state))
        let index = LibraryIndex(documents: [entry("read"), entry("linked", vault: "/vault/linked")])

        let summaries = LibraryShelfSummary.summaries(for: ["/b/read.pdf", "/b/linked.pdf", "/b/unknown.pdf"], index: index, fs: fs)

        XCTAssertEqual(summaries, [
            "/b/read.pdf": LibraryShelfSummary(vaultBacked: false, page: 7),
            "/b/linked.pdf": LibraryShelfSummary(vaultBacked: true, page: nil),
        ])
    }

    func testShelfSummariesFallBackToTheVaultStateFile() throws {
        let fs = MemoryFileSystem()
        var view = ViewState.fresh
        view.page = 4
        try fs.createDirectory("/b/moved.reader")
        try fs.write("/b/moved.reader/.reader-state.json", JSONEncoder().encode(VaultBookSettings(view: view)))
        let entry = LibraryEntry(fingerprint: "moved", pdfID: nil, epubID: nil, title: "moved", bookPath: "/b/moved.pdf", sidecarPath: "/b/moved.reader", placement: .sibling, updated: "")

        let summaries = LibraryShelfSummary.summaries(for: ["/b/moved.pdf"], index: LibraryIndex(documents: [entry]), fs: fs)

        XCTAssertEqual(summaries, ["/b/moved.pdf": LibraryShelfSummary(vaultBacked: true, page: 4)])
    }
}
