import XCTest
import Foundation
import ReaderSync

/// Integration tests against the local HTTP fake sync server (`apps/mobile/scripts/fake-sync-server.ts`).
/// Skipped unless `READER_SYNC_FAKE_URL` is set (for example by `Scripts/synce2e.sh`).
final class FakeServerIntegrationTests: XCTestCase {
    private var fakeURL: URL?

    override func setUpWithError() throws {
        let raw = ProcessInfo.processInfo.environment["READER_SYNC_FAKE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try XCTSkipUnless(
            !raw.isEmpty,
            "Set READER_SYNC_FAKE_URL to run FakeServerIntegrationTests against fake-sync-server.ts"
        )
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            XCTFail("READER_SYNC_FAKE_URL is not a valid HTTP(S) URL: \(raw)")
            return
        }
        fakeURL = url
    }

    func testFakeServerPairRegisterUploadRoundTripConflictAndOffline() async throws {
        guard let url = fakeURL else {
            XCTFail("Missing fake server URL")
            return
        }
        try await runSyncServerIntegrationScenario(baseURL: url)
    }
}
