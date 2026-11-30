import XCTest
@testable import ReaderE2ECore

final class MemoryAndLeaksTests: XCTestCase {
    func testLeaksAllowlistAllowsAppleFrameworkLeaksAndRejectsReaderLeaks() {
        let allowlistText = """
        # Known macOS framework leaks
        com.apple.AppKit # AppKit cursor cache leak
        re:NSApplication.*_initCursor # macOS 26 cursor init
        """
        let allowlist = LeaksAllowlist.parse(allowlistText)
        XCTAssertEqual(allowlist.rules.count, 2)

        let allowlistedOutput = """
        Process 1234: 1 leak for 64 total leaked bytes.
        Leak: 0x600001234000  size=64  zone: MallocHelperZone
        \tCall stack: 0x180001000 com.apple.AppKit -[NSCursor _realize] | 0x180002000 start
        """
        let evalPass = LeaksChecker.evaluate(output: allowlistedOutput, allowlist: allowlist)
        XCTAssertTrue(evalPass.passed)
        XCTAssertEqual(evalPass.allowed.count, 1)
        XCTAssertEqual(evalPass.unallowed.count, 0)

        let unallowedOutput = """
        Process 1234: 2 leaks for 192 total leaked bytes.
        Leak: 0x600001234000  size=64  zone: MallocHelperZone
        \tCall stack: 0x180001000 com.apple.AppKit -[NSCursor _realize]
        Leak: 0x600005678000  size=128  zone: DefaultMallocZone
        \tCall stack: 0x100004200 Reader ReaderSession.loadHighlights() | 0x100001000 main
        """
        let evalFail = LeaksChecker.evaluate(output: unallowedOutput, allowlist: allowlist)
        XCTAssertFalse(evalFail.passed)
        XCTAssertEqual(evalFail.allowed.count, 1)
        XCTAssertEqual(evalFail.unallowed.count, 1)
        XCTAssertTrue(evalFail.failureSummary.contains("1 unallowed leak"))

        // Fail closed when leaks reports > 0 leaks without recognizable leak records
        let unparsedOutput = "Process 1234: 3 leaks for 512 total leaked bytes.\n(details truncated)\n"
        let evalClosed = LeaksChecker.evaluate(output: unparsedOutput, allowlist: allowlist)
        XCTAssertFalse(evalClosed.passed)

        // Fail closed when leaks cannot attach or emits no summary line at all
        let attachFailure = "leaks[9999]: cannot examine process 1234 (permission denied)\n"
        let evalAttach = LeaksChecker.evaluate(output: attachFailure, allowlist: allowlist)
        XCTAssertFalse(evalAttach.passed)
        XCTAssertFalse(evalAttach.summaryFound)
    }

    func testMemoryGrowthPassesAfterWarmupSpike() {
        let mb: UInt64 = 1024 * 1024
        // First 3 warm-up cycles jump by +40 MB, then memory stays flat around 100 MB.
        let valuesMB: [UInt64] = [60, 80, 100, 100, 101, 100, 101, 100, 100, 101]
        let samples = valuesMB.enumerated().map { idx, val in
            MemorySample(
                cycle: idx,
                processes: [ProcessFootprint(pid: 100, name: "Reader", footprintBytes: val * mb)]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertTrue(report.passed, "Expected warm-up spike to be ignored: \(report.failureSummary)")
        XCTAssertEqual(report.results.first?.evaluatedSamples, 7)
    }

    func testMemoryGrowthFailsOnLinearSlopeAboveHalfMBPerCycle() {
        let mb: UInt64 = 1024 * 1024
        // After 3 warm-up cycles, grows by 1 MB/cycle (slope = 1.0 > 0.5), total growth 9 MB (< 25 MB).
        let samples = (0..<13).map { cycle in
            let footprint = UInt64(100 + max(0, cycle - 3)) * mb
            return MemorySample(
                cycle: cycle,
                processes: [ProcessFootprint(pid: 100, name: "Reader", footprintBytes: footprint)]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.results[0].slopeMBPerCycle, 1.0, accuracy: 0.01)
        XCTAssertTrue(report.failureSummary.contains("growth trend"))
    }

    func testMemoryGrowthFailsOnTotalGrowthAbove25MBPerProcess() {
        let kb: UInt64 = 1024
        // Gentle slope of 0.4 MB/cycle (< 0.5 limit) over 70 post-warmup cycles -> 27.6 MB total (> 25 MB limit).
        let samples = (0..<73).map { cycle in
            let webKB = UInt64(50_000) + UInt64(max(0, cycle - 3)) * 410 // ~0.4 MB/cycle
            return MemorySample(
                cycle: cycle,
                processes: [
                    ProcessFootprint(pid: 100, name: "Reader", footprintBytes: 80 * 1024 * kb),
                    ProcessFootprint(pid: 101, name: "WebContent", role: "webkit", footprintBytes: webKB * kb),
                ]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertFalse(report.passed)
        XCTAssertTrue(report.results.first { $0.name == "Reader" }?.passed == true)
        let web = report.results.first { $0.name == "WebContent" }
        XCTAssertEqual(web?.passed, false)
        XCTAssertTrue(report.failureSummary.contains("WebContent"))
        XCTAssertTrue(report.failureSummary.contains("total growth"))
    }

    func testMauiTTSSupportAllowlistMatchesSpecificLoadVQFrameAndRejectsStacklessOrOtherLeaks() {
        let allowlist = LeaksAllowlist.parse("""
        (com.apple.ax.MauiTTSSupport) loadVQQuantizedCepFile # macOS 26.2 system TTS one-time calloc
        """)

        let capturedMauiLeak = """
        Process 10187: 1 leak for 96 total leaked bytes.
        Leak: 0x7393b3e40  size=96  zone: MallocStackLoggingLiteZone_0x1033d0000   calloc in loadVQQuantizedCepFile  C  TextToSpeechMauiSupport
        \tCall stack: 0x2740e2940 (com.apple.ax.MauiTTSSupport) -[TTSMauiSpeechEngine initWithVoice:] | 0x27440ff30 (com.apple.ax.MauiTTSSupport) loadVQQuantizedCepFile | 0x188cc584c (libsystem_malloc.dylib) _calloc
        """
        let passEval = LeaksChecker.evaluate(output: capturedMauiLeak, allowlist: allowlist)
        XCTAssertTrue(passEval.passed)
        XCTAssertEqual(passEval.allowed.count, 1)

        // Stackless 80-byte leak (when MallocStackLogging=0) must fail closed, never be allowlisted.
        let stacklessLeak = """
        Process 10351: 1 leak for 80 total leaked bytes.
        Leak: 0xa13f5c500  size=80  zone: DefaultMallocZone_0x103360000
        """
        let stacklessEval = LeaksChecker.evaluate(output: stacklessLeak, allowlist: allowlist)
        XCTAssertFalse(stacklessEval.passed)
        XCTAssertEqual(stacklessEval.unallowed.count, 1)

        // Any other leak in Reader or another framework frame must still fail.
        let otherLeak = """
        Process 10187: 1 leak for 80 total leaked bytes.
        Leak: 0x7393b3f00  size=80  zone: MallocStackLoggingLiteZone_0x1033d0000
        \tCall stack: 0x106100000 (Reader.debug.dylib) TTSEngine.speakWithSystemVoice | 0x188cc584c (libsystem_malloc.dylib) _calloc
        """
        let otherEval = LeaksChecker.evaluate(output: otherLeak, allowlist: allowlist)
        XCTAssertFalse(otherEval.passed)
        XCTAssertEqual(otherEval.unallowed.count, 1)
    }

    func testProductionAllowlistBoundsMauiRuleBySizeCountAndNeverSuppressesReaderFrames() throws {
        // Locate the repo's real Tests/E2E/leaks-allowlist.txt relative to this test file.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ReaderE2ETests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ReaderE2E
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let allowlistPath = repoRoot.appendingPathComponent("Tests/E2E/leaks-allowlist.txt").path
        let allowlist = try LeaksAllowlist.load(from: allowlistPath)

        let apple = "0x27440ff30 (com.apple.ax.MauiTTSSupport) loadVQQuantizedCepFile | 0x188cc584c (libsystem_malloc.dylib) _calloc"
        let reader = "0x106100000 (Reader) Reader.SystemVoiceController.render"

        // 1. Single known 96-byte (lite logging) or 80-byte (raw) Apple-only allocation passes.
        for knownSize in [80, 96] {
            let knownOutput = """
            Process 10187: 1 leak for \(knownSize) total leaked bytes.
            Leak: 0x1000  size=\(knownSize)  zone: MallocStackLoggingLiteZone
            \tCall stack: \(apple)
            """
            let eval = LeaksChecker.evaluate(output: knownOutput, allowlist: allowlist)
            XCTAssertTrue(eval.passed, "Expected single \(knownSize)B Apple-only Maui allocation to pass: \(eval.failureSummary)")
            XCTAssertEqual(eval.allowed.count, 1)
            XCTAssertEqual(eval.unallowed.count, 0)
        }

        // 2. Stack containing BOTH Maui and a Reader frame MUST be rejected (even at 96B or 512B).
        for size in [96, 512] {
            let mixedOutput = """
            Process 10187: 1 leak for \(size) total leaked bytes.
            Leak: 0x1000  size=\(size)  zone: MallocStackLoggingLiteZone
            \tCall stack: \(apple) | \(reader)
            """
            let eval = LeaksChecker.evaluate(output: mixedOutput, allowlist: allowlist)
            XCTAssertFalse(eval.passed, "Stack containing a Reader frame must never be allowlisted (size=\(size))")
            XCTAssertEqual(eval.allowed.count, 0)
            XCTAssertEqual(eval.unallowed.count, 1)
        }

        // 3. Any ReaderCore / ReaderSync / Reader.debug.dylib frame alongside ANY allowlisted Apple frame must fail.
        for readerFrame in [
            "0x1000 (Reader.debug.dylib) ReaderSession.save()",
            "0x1000 (ReaderCore) SidecarStore.open()",
            "0x1000 (ReaderSync) SyncEngine.sync()",
            "0x1000 Reader ReaderSession.loadHighlights()",
        ] {
            let mixedSavePanel = """
            Process 10187: 1 leak for 176 total leaked bytes.
            Leak: 0x1000  size=176  zone: DefaultMallocZone
            \tCall stack: 0x1800 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | \(readerFrame)
            """
            let eval = LeaksChecker.evaluate(output: mixedSavePanel, allowlist: allowlist)
            XCTAssertFalse(eval.passed, "Reader frame '\(readerFrame)' must never be suppressed by an Apple allowlist rule")
            XCTAssertEqual(eval.allowed.count, 0)
        }

        // 4. Oversized or undersized Maui allocation (e.g. 512B or 32B) MUST be rejected.
        for badSize in [32, 512] {
            let badSizeOutput = """
            Process 10187: 1 leak for \(badSize) total leaked bytes.
            Leak: 0x1000  size=\(badSize)  zone: MallocStackLoggingLiteZone
            \tCall stack: \(apple)
            """
            let eval = LeaksChecker.evaluate(output: badSizeOutput, allowlist: allowlist)
            XCTAssertFalse(eval.passed, "Unexpected size=\(badSize) Maui allocation must not be allowlisted")
            XCTAssertEqual(eval.allowed.count, 0)
            XCTAssertEqual(eval.unallowed.count, 1)
        }

        // 5. Two matching 96-byte Maui allocations MUST fail (bounded to max_count=1).
        let twoLeaksOutput = """
        Process 10187: 2 leaks for 192 total leaked bytes.
        Leak: 0x1000  size=96  zone: MallocStackLoggingLiteZone
        \tCall stack: \(apple)
        Leak: 0x1001  size=96  zone: MallocStackLoggingLiteZone
        \tCall stack: \(apple)
        """
        let twoEval = LeaksChecker.evaluate(output: twoLeaksOutput, allowlist: allowlist)
        XCTAssertFalse(twoEval.passed, "Second matching Maui allocation must exceed max_count=1 and fail")
        XCTAssertEqual(twoEval.allowed.count, 1)
        XCTAssertEqual(twoEval.unallowed.count, 1)

        // 6. Grouped STACK OF 2 INSTANCES without a bounded size must also fail closed.
        let groupedOutput = """
        Process 10187: 2 leaks for 192 total leaked bytes.
        STACK OF 2 INSTANCES OF 'ROOT LEAK: malloc':
        1   com.apple.ax.MauiTTSSupport  0x27440ff30 loadVQQuantizedCepFile + 12
        """
        let groupedEval = LeaksChecker.evaluate(output: groupedOutput, allowlist: allowlist)
        XCTAssertFalse(groupedEval.passed, "Grouped multi-instance or unsized stack must fail closed")

        // 7. Apple symbol containing 'Reader' substring (e.g. CGPDFReader) must NOT false-positive as a Reader app frame.
        let appleSubstrOutput = """
        Process 10187: 1 leak for 96 total leaked bytes.
        Leak: 0x1000  size=96  zone: MallocStackLoggingLiteZone
        \tCall stack: 0x1800 (com.apple.CoreGraphics) CGPDFReaderCreate | \(apple)
        """
        let appleSubstrEval = LeaksChecker.evaluate(output: appleSubstrOutput, allowlist: allowlist)
        XCTAssertTrue(appleSubstrEval.passed, "Apple symbol CGPDFReaderCreate should not be misclassified as a Reader frame")
    }
}
