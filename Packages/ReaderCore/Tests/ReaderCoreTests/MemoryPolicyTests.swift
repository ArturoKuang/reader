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
}
