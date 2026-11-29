import XCTest
import ReaderSync

/// Live tests against the Mac mini loopback test server. Run with READER_SYNC_LIVE=1.
final class LiveIntegrationTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["READER_SYNC_LIVE"] == "1",
            "Set READER_SYNC_LIVE=1 to run live tests against http://127.0.0.1:8789/v1/reader"
        )
    }

    func testLivePairRegisterUploadRoundTripConflictAndOffline() async throws {
        try await runSyncServerIntegrationScenario(baseURL: SyncClientConfiguration.loopbackTestURL)
    }
}
