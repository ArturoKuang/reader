import Foundation
import ReaderCore
import ReaderSync
import ReaderTestSupport
import XCTest
@testable import Reader

final class IsolationTests: XCTestCase {
    func testAppEnvironmentIsIsolatedInTestMode() throws {
        let env = AppEnvironment.current
        XCTAssertTrue(env.isTestMode, "ReaderAppTests must run with READER_TEST_MODE=1")
        XCTAssertNotNil(env.inMemorySecretBackend, "Test mode must use InMemorySecretBackend")
        XCTAssertNotNil(env.fakeHTTPTransport, "Test mode must install FakeAITransport")
        XCTAssertNotNil(env.fakeCommandRunner, "Test mode must install FakeCommandRunner")
        XCTAssertEqual(env.updater, .disabled, "Updater must be disabled in test mode")
        XCTAssertEqual(env.sync, .disabled, "Sync must be disabled when READER_TEST_SYNC_URL is unset")
        XCTAssertFalse(env.allowsCLIDiscovery, "CLI discovery must be off in test mode")
        XCTAssertFalse(env.showsWelcomeOnEmptyLaunch, "Welcome window must be off in test mode")
        XCTAssertFalse(env.showsFirstRunTips, "First-run tips must be off in test mode")

        let qaRoot = try XCTUnwrap(ProcessInfo.processInfo.environment["READER_QA_ROOT"])
        let canonicalRoot = ProcessEnvironmentResolver.canonicalizePath(qaRoot)
        let canonicalSupport = ProcessEnvironmentResolver.canonicalizePath(env.paths.support)
        let canonicalCaches = ProcessEnvironmentResolver.canonicalizePath(env.paths.caches)
        XCTAssertTrue(
            ProcessEnvironmentResolver.isSameOrDescendant(canonicalSupport, of: canonicalRoot),
            "support path \(canonicalSupport) must be inside READER_QA_ROOT \(canonicalRoot)"
        )
        XCTAssertTrue(
            ProcessEnvironmentResolver.isSameOrDescendant(canonicalCaches, of: canonicalRoot),
            "caches path \(canonicalCaches) must be inside READER_QA_ROOT \(canonicalRoot)"
        )

        let backend = try XCTUnwrap(env.inMemorySecretBackend)
        XCTAssertEqual(backend.readCount, 0, "Startup in test mode must make zero Keychain/secret reads")
        XCTAssertEqual(backend.writeCount, 0, "Startup in test mode must make zero Keychain/secret writes")
        XCTAssertEqual(backend.removeCount, 0, "Startup in test mode must make zero Keychain/secret deletes")
        XCTAssertEqual(backend.totalCallCount, 0, "Startup in test mode must make zero Keychain/secret calls")
    }
}
