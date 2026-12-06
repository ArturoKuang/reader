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

    /// The committed allowlist covers the macOS 26.2 NSVisualEffectView/CATransition teardown leak seen on
    /// CI (PRs #64, #68) without covering a Reader leak in the same report.
    func testRepoAllowlistCoversVisualEffectViewTransitionLeakButNotReaderLeaks() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let allowlist = try LeaksAllowlist.load(from: root.appendingPathComponent("Tests/E2E/leaks-allowlist.txt").path)

        let ciOutput = """
        Process 94943: 4 leaks for 176 total leaked bytes.

        Leak: 0x71fbf48d0  size=48  zone: MallocStackLoggingLiteZone_0x1030d0000   CATransition  ObjC  QuartzCore
        \tCall stack: 0x188ae9d54 (dyld) start | 0x10519434c (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x1050bd364 (Reader.debug.dylib) autoreleasepool<A, B>(invoking:)  /<compiler-generated>:0 | 0x105194404 (Reader.debug.dylib) closure #1 in   main.swift:13 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run] | 0x188f2267c (com.apple.CoreFoundation) _CFAutoreleasePoolPop | 0x18d3b3a64 (com.apple.AppKit) -[NSVisualEffectView dealloc] | 0x18d382cd8 (com.apple.AppKit) -[NSView dealloc] | 0x192c28784 (com.apple.QuartzCore) CA::Layer::remove_sublayer(CA::Transaction*, CALayer*) | 0x192e9d4ec (com.apple.QuartzCore) -[CALayer addAnimation:forKey:] | 0x192ede568 (com.apple.QuartzCore) -[CAAnimation copyWithZone:] | 0x188cc584c (libsystem_malloc.dylib) _calloc

        Leak: 0x7214a0e40  size=32  zone: QuartzCore_0x103238000   non-object in zone QuartzCore_0x103238000    <unknown>
        Leak: 0x721970050  size=80  zone: QuartzCore_0x103238000   non-object in zone QuartzCore_0x103238000    <unknown>
        Leak: 0x72268c7f0  size=16  zone: QuartzCore_0x103238000   CATransition._attr (malloc)  C  QuartzCore
        """
        let allowed = LeaksChecker.evaluate(output: ciOutput, allowlist: allowlist)
        XCTAssertTrue(allowed.passed, allowed.failureSummary)
        XCTAssertEqual(allowed.allowed.count, 4)

        let withReaderLeak = ciOutput.replacingOccurrences(of: "4 leaks for 176", with: "5 leaks for 304") + """

        Leak: 0x600005678000  size=128  zone: MallocStackLoggingLiteZone_0x1030d0000   CALayer  ObjC  QuartzCore
        \tCall stack: 0x188ae9d54 (dyld) start | 0x100004200 (Reader.debug.dylib) SelectionBarController.show(session:relativeTo:of:) | 0x188a69ff0 (libobjc.A.dylib) _objc_rootAllocWithZone
        """
        let rejected = LeaksChecker.evaluate(output: withReaderLeak, allowlist: allowlist)
        XCTAssertFalse(rejected.passed)
        XCTAssertEqual(rejected.unallowed.count, 1)
    }

    /// QA on #68: the CATransition and QuartzCore-zone rules match the summary line, so without a
    /// frame check they would also hide a leak whose stack runs through Reader's own code.
    func testAllowlistNeverCoversLeaksWithReaderFrames() throws {
        let allowlist = LeaksAllowlist.parse("""
        re:CATransition(\\._attr \\(malloc\\))?\\s+(ObjC|C)\\s+QuartzCore # test
        re:zone: QuartzCore_0x[0-9a-fA-F]+\\s+non-object in zone QuartzCore_ # test
        """)
        XCTAssertEqual(allowlist.rules.count, 2)
        let entry = "0x188ae9d54 (dyld) start | 0x10519434c (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x1050bd364 (Reader.debug.dylib) autoreleasepool<A, B>(invoking:)  /<compiler-generated>:0 | 0x105194404 (Reader.debug.dylib) closure #1 in   main.swift:13 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run]"
        let appleTail = "0x18d3b3a64 (com.apple.AppKit) -[NSVisualEffectView dealloc] | 0x192e9d4ec (com.apple.QuartzCore) -[CALayer addAnimation:forKey:] | 0x192ede568 (com.apple.QuartzCore) -[CAAnimation copyWithZone:]"

        func evaluate(_ summary: String, _ stack: String?) -> LeaksEvaluation {
            var out = "Process 1: 1 leak for 48 total leaked bytes.\n\(summary)\n"
            if let stack { out += "\tCall stack: \(stack)\n" }
            return LeaksChecker.evaluate(output: out, allowlist: allowlist)
        }
        let transition = "Leak: 0x71fbf48d0  size=48  zone: MallocStackLoggingLiteZone_0x1030d0000   CATransition  ObjC  QuartzCore"
        let zoneBlock = "Leak: 0x7214a0e40  size=32  zone: QuartzCore_0x103238000   non-object in zone QuartzCore_0x103238000    <unknown>"

        // Pure Apple stack (plus the process entry frames every main-thread stack has): allowed.
        XCTAssertTrue(evaluate(transition, "\(entry) | \(appleTail)").passed)
        XCTAssertTrue(evaluate(zoneBlock, nil).passed)

        // Any Reader module frame outside the entry trampoline: never allowed.
        let readerCore = "0x102944100 (ReaderCore) ReaderCore.SidecarMerge.merge(_:) SidecarMerge.swift:120"
        let readerApp = "0x104d41000 (Reader.debug.dylib) Reader.SelectionBarController.dismiss() SelectionBar.swift:22"
        let readerPackage = "0x102944200 (ReaderSync_2071B172207472FA_PackageProduct) ReaderSync.SyncEngine.sync() SyncEngine.swift:400"
        for frame in [readerCore, readerApp, readerPackage] {
            XCTAssertFalse(evaluate(transition, "\(entry) | \(frame) | \(appleTail)").passed, frame)
            XCTAssertFalse(evaluate(zoneBlock, "\(entry) | \(frame)").passed, frame)
        }
        // A leak inside an Apple API that Reader called is still allowed by a rule naming that API
        // (the existing DCSCopyTextDefinition entry, CI run 47590541090 word-lookup flow)...
        let dcs = LeaksAllowlist.parse("DCSCopyTextDefinition # test")
        let dcsLeak = "Leak: 0xc2386d3b0  size=48  zone: MallocStackLoggingLiteZone_0x102db8000   DCSDictionary  CFType  DictionaryServices"
        let readerCaller = "0x1053c643c (Reader.debug.dylib) closure #1 in E2EDriverRouter.handle(_:completion:)  E2EDriverRouter.swift:33 | 0x105528e78 (Reader.debug.dylib) ReaderSession.performLookUp(term:selection:recordOccurrence:)  ReaderSession+Lookup.swift:25 | 0x10531e100 (Reader.debug.dylib) ReaderDictionaryDefinition  DictionaryBridge.m:8"
        let dcsInternals = "0x199e4bd98 (com.apple.DictionaryServices) DCSCopyTextDefinition | 0x199e416f4 (com.apple.DictionaryServices) DCSEnvironment::cachedDictionariesInfo() | 0x199e3cd04 (com.apple.DictionaryServices) DCSDictionary::createDictionaryRef()"
        func dcsEval(_ stack: String) -> LeaksEvaluation {
            LeaksChecker.evaluate(output: "Process 1: 1 leak for 48 total leaked bytes.\n\(dcsLeak)\n\tCall stack: \(stack)\n", allowlist: dcs)
        }
        XCTAssertTrue(dcsEval("\(entry) | \(readerCaller) | \(dcsInternals)").passed)
        // ...but not when Reader code runs below that API, closer to the allocation.
        XCTAssertFalse(dcsEval("\(entry) | \(dcsInternals) | \(readerCore)").passed)

        // STACK OF and bare-module frame formats.
        XCTAssertTrue(ReaderFrame.isReaderCode("3   ReaderCore   0x0000000102944100 ReaderCore.Sidecar.save() + 40"))
        XCTAssertTrue(ReaderFrame.isReaderCode("0x100004200 Reader ReaderSession.loadHighlights()"))
        XCTAssertFalse(ReaderFrame.isReaderCode("2   com.apple.AppKit   0x18d3b3a64 -[NSVisualEffectView dealloc] + 40"))
        XCTAssertFalse(ReaderFrame.isReaderCode("0x18e000000 (com.apple.ScreenReader) SCRCApplication"))
        XCTAssertFalse(ReaderFrame.isReaderCode("0x10519434c (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9"))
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

    func testProductionAllowlistHandlesRealCapturedCIStacksAndStillRejectsReaderOwnedLeaks() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let allowlistPath = repoRoot.appendingPathComponent("Tests/E2E/leaks-allowlist.txt").path
        let allowlist = try LeaksAllowlist.load(from: allowlistPath)

        // Real captured CI leaks --list output from run 46373937232 (quit-unsaved):
        // Root-to-leaf call stack starts at dyld start -> Reader.debug.dylib main.swift:9 -> AppKit,
        // and ends with a Binary Images section listing com.reader.Reader and Reader.debug.dylib.
        let realSavePanelWarmUp = """
        Process:         Reader [47377]
        leaks Report Version: 3.0
        Process 47377: 223449 nodes malloced for 37585 KB
        Process 47377: 3 leaks for 176 total leaked bytes.

        Leak: 0xa5ad813e0  size=48  zone: MallocStackLoggingLiteZone_0x105190000   __NSMallocBlock__  ObjC  libsystem_blocks.dylib   AppKit  __22+[NSSavePanel _warmUp]_block_invoke.216  0x18e25c01c
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x10723ddd0 (Reader.debug.dylib) autoreleasepool<A, B>(invoking:)  /<compiler-generated>:0 | 0x107314e70 (Reader.debug.dylib) closure #1 in   main.swift:13 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run] | 0x18da3ead4 (com.apple.AppKit) __102-[NSDocumentController _openDocumentWithContentsOfURL:requestedBySourceApp:display:completionHandler:]_block_invoke.368 | 0x18da381c4 (com.apple.AppKit) -[NSDocumentController addDocument:] | 0x188cf7a60 (libdispatch.dylib) _dispatch_once_callout | 0x188d0ead4 (libdispatch.dylib) _dispatch_client_callout | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x18d8d0558 (com.apple.AppKit) -[NSApplication addIdleMonitorUsingHandler:] | 0x18e432290 (com.apple.AppKit) -[_NSIdleTimer setHandler:] | 0x188b80d94 (libsystem_blocks.dylib) _Block_copy | 0x188cc57d8 (libsystem_malloc.dylib) _malloc | 0x188cddf44 (libsystem_malloc.dylib) _malloc_zone_malloc_instrumented_or_legacy

        Leak: 0xa5b1b03c0  size=64  zone: MallocStackLoggingLiteZone_0x105190000   _NSIdleTimer  ObjC  AppKit
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x107314e70 (Reader.debug.dylib) closure #1 in   main.swift:13 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run] | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x18d8d054c (com.apple.AppKit) -[NSApplication addIdleMonitorUsingHandler:] | 0x188a69f80 (libobjc.A.dylib) +[NSObject new] | 0x188cc584c (libsystem_malloc.dylib) _calloc | 0x188cde134 (libsystem_malloc.dylib) _malloc_zone_calloc_instrumented_or_legacy

        Leak: 0xa5b529f00  size=64  zone: MallocStackLoggingLiteZone_0x105190000   __NSExactBlockVariable__  ObjC  libsystem_blocks.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x107314e70 (Reader.debug.dylib) closure #1 in   main.swift:13 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run] | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x18d8d0558 (com.apple.AppKit) -[NSApplication addIdleMonitorUsingHandler:] | 0x18e432290 (com.apple.AppKit) -[_NSIdleTimer setHandler:] | 0x188b80ee4 (libsystem_blocks.dylib) _Block_copy | 0x188cc57d8 (libsystem_malloc.dylib) _malloc | 0x188cddf44 (libsystem_malloc.dylib) _malloc_zone_malloc_instrumented_or_legacy

        Binary Images:
               0x1041e4000 -        0x1041e76fb +com.reader.Reader.e2e.20261129-233218-46291 (1.0 - 1) /tmp/*/Reader.app/Contents/MacOS/Reader
               0x106ec0000 -        0x10873de77 +Reader.debug.dylib (0) /tmp/*/Reader.app/Contents/MacOS/Reader.debug.dylib
        """
        let savePanelEval = LeaksChecker.evaluate(output: realSavePanelWarmUp, allowlist: allowlist)
        XCTAssertTrue(savePanelEval.passed, "Real captured NSSavePanel _warmUp leaks should pass: \(savePanelEval.failureSummary)")
        XCTAssertEqual(savePanelEval.allowed.count, 3)
        XCTAssertEqual(savePanelEval.unallowed.count, 0)

        // Real captured CI leaks --list output from run 46373937232 (word-lookup):
        // Reader calls DCSCopyTextDefinition, which internally leaks 48B DCSDictionary inside DictionaryServices.
        let realWordLookup = """
        Process:         Reader [47453]
        leaks Report Version: 3.0
        Process 47453: 298582 nodes malloced for 51211 KB
        Process 47453: 1 leak for 48 total leaked bytes.

        Leak: 0x9437e8480  size=48  zone: MallocStackLoggingLiteZone_0x1027e4000   DCSDictionary  CFType  DictionaryServices
        \tCall stack: 0x188ae9d54 (dyld) start | 0x1053acdb8 (Reader.debug.dylib) __debug_main_executable_dylib_entry_point  main.swift:9 | 0x18d35b780 (com.apple.AppKit) -[NSApplication run] | 0x105165764 (Reader.debug.dylib) ReaderSession.performLookUp(term:selection:recordOccurrence:)  ReaderSession+Lookup.swift:25 | 0x104f5a100 (Reader.debug.dylib) ReaderDictionaryDefinition  DictionaryBridge.m:8 | 0x199e4bd98 (com.apple.DictionaryServices) DCSCopyTextDefinition | 0x199e41470 (com.apple.DictionaryServices) DCSEnvironment::getActiveDictionaries() | 0x199e416f4 (com.apple.DictionaryServices) DCSEnvironment::cachedDictionariesInfo() | 0x199e3cd04 (com.apple.DictionaryServices) DCSDictionary::createDictionaryRef() | 0x188ef4910 (com.apple.CoreFoundation) _CFRuntimeCreateInstance | 0x188cc59d0 (libsystem_malloc.dylib) _malloc_zone_malloc | 0x188cddf44 (libsystem_malloc.dylib) _malloc_zone_malloc_instrumented_or_legacy

        Binary Images:
               0x1022d8000 -        0x1022db6fb +com.reader.Reader.e2e.20261129-233218-46291 (1.0 - 1) /tmp/*/Reader.app/Contents/MacOS/Reader
               0x104f58000 -        0x1067d5e77 +Reader.debug.dylib (0) /tmp/*/Reader.app/Contents/MacOS/Reader.debug.dylib
        """
        let lookupEval = LeaksChecker.evaluate(output: realWordLookup, allowlist: allowlist)
        XCTAssertTrue(lookupEval.passed, "Real captured DCSCopyTextDefinition leak should pass: \(lookupEval.failureSummary)")
        XCTAssertEqual(lookupEval.allowed.count, 1)
        XCTAssertEqual(lookupEval.unallowed.count, 0)
        // Binary Images lines must never be absorbed into the last LeakRecord's frames.
        XCTAssertFalse(lookupEval.allowed.first?.frames.contains { $0.contains("com.reader.Reader.e2e") } ?? true)

        // Reader callback invoked BELOW an allowlisted Apple frame (even at allowlisted size=48) MUST fail.
        let readerBelowApple = """
        Process 47377: 1 leak for 48 total leaked bytes.
        Leak: 0x1000  size=48  zone: MallocStackLoggingLiteZone   __NSMallocBlock__  ObjC  libsystem_blocks.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) main.swift:9 | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x107320000 (Reader.debug.dylib) ReaderSession.save() | 0x188cc57d8 (libsystem_malloc.dylib) _malloc
        """
        let readerBelowEval = LeaksChecker.evaluate(output: readerBelowApple, allowlist: allowlist)
        XCTAssertFalse(readerBelowEval.passed, "Reader frame deeper than allowlisted Apple frame must fail")

        // Reader-owned object type in summary MUST fail even if an allowlisted Apple frame appears in the stack.
        let readerObjectLeak = """
        Process 47453: 1 leak for 48 total leaked bytes.
        Leak: 0x1000  size=48  zone: MallocStackLoggingLiteZone   ReaderSession  Swift  Reader.debug.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x199e4bd98 (com.apple.DictionaryServices) DCSCopyTextDefinition | 0x188cc59d0 (libsystem_malloc.dylib) _malloc_zone_malloc
        """
        XCTAssertFalse(LeaksChecker.evaluate(output: readerObjectLeak, allowlist: allowlist).passed)

        // Count/size bounds on NSSavePanel _warmUp (max_count=3, 48-64B) and DCSCopyTextDefinition (max_count=1, 48-64B) MUST fail when exceeded.
        let oversizedDCS = realWordLookup.replacingOccurrences(of: "size=48", with: "size=512").replacingOccurrences(of: "48 total leaked bytes", with: "512 total leaked bytes")
        XCTAssertFalse(LeaksChecker.evaluate(output: oversizedDCS, allowlist: allowlist).passed, "Oversized DCS leak must fail")

        let fourSavePanel = """
        Process 47377: 4 leaks for 224 total leaked bytes.
        Leak: 0x1  size=48  zone: MallocStackLoggingLiteZone   __NSMallocBlock__  ObjC  libsystem_blocks.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) main.swift:9 | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x188cc57d8 (libsystem_malloc.dylib) _malloc
        Leak: 0x2  size=64  zone: MallocStackLoggingLiteZone   _NSIdleTimer  ObjC  AppKit
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) main.swift:9 | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x188cc584c (libsystem_malloc.dylib) _calloc
        Leak: 0x3  size=64  zone: MallocStackLoggingLiteZone   __NSExactBlockVariable__  ObjC  libsystem_blocks.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) main.swift:9 | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x188cc57d8 (libsystem_malloc.dylib) _malloc
        Leak: 0x4  size=48  zone: MallocStackLoggingLiteZone   __NSMallocBlock__  ObjC  libsystem_blocks.dylib
        \tCall stack: 0x188ae9d54 (dyld) start | 0x107314db8 (Reader.debug.dylib) main.swift:9 | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x188cc57d8 (libsystem_malloc.dylib) _malloc
        """
        let fourEval = LeaksChecker.evaluate(output: fourSavePanel, allowlist: allowlist)
        XCTAssertFalse(fourEval.passed, "4th NSSavePanel leak must exceed max_count=3")
        XCTAssertEqual(fourEval.allowed.count, 3)
        XCTAssertEqual(fourEval.unallowed.count, 1)

        // Captured DCS fixture with its summary type changed from DCSDictionary to CFString MUST fail.
        let dcsAsCFString = realWordLookup.replacingOccurrences(
            of: "DCSDictionary  CFType  DictionaryServices",
            with: "CFString  CFType  CoreFoundation"
        )
        let dcsCFStringEval = LeaksChecker.evaluate(output: dcsAsCFString, allowlist: allowlist)
        XCTAssertFalse(dcsCFStringEval.passed, "DCSCopyTextDefinition rule must require DCSDictionary allocation type, not CFString")
        XCTAssertEqual(dcsCFStringEval.allowed.count, 0)
        XCTAssertEqual(dcsCFStringEval.unallowed.count, 1)

        // Cross-rule bypass check: dyld -> NSSavePanel warmup -> Reader callback -> DCSCopyTextDefinition -> allocator
        // with a 48B CFString leak MUST fail (rejected by NSSavePanel due to Reader frame below it, and NOT accepted by DCS).
        let crossRuleCFString = """
        Process 47453: 1 leak for 48 total leaked bytes.
        Leak: 0x9437e8480  size=48  zone: MallocStackLoggingLiteZone_0x1027e4000   CFString  CFType  CoreFoundation
        \tCall stack: 0x188ae9d54 (dyld) start | 0x18d46c350 (com.apple.AppKit) __22+[NSSavePanel _warmUp]_block_invoke | 0x105165764 (Reader.debug.dylib) ReaderSession.performLookUp(term:selection:recordOccurrence:) | 0x199e4bd98 (com.apple.DictionaryServices) DCSCopyTextDefinition | 0x188ef4910 (com.apple.CoreFoundation) _CFRuntimeCreateInstance | 0x188cc59d0 (libsystem_malloc.dylib) _malloc_zone_malloc
        """
        let crossRuleEval = LeaksChecker.evaluate(output: crossRuleCFString, allowlist: allowlist)
        XCTAssertFalse(crossRuleEval.passed, "Reader callback below NSSavePanel calling DCSCopyTextDefinition leaking CFString must fail")
        XCTAssertEqual(crossRuleEval.allowed.count, 0)
        XCTAssertEqual(crossRuleEval.unallowed.count, 1)

        // Even with a custom allowlist where a second rule omits an explicit allocation type,
        // a stack rejected by an earlier rule due to a Reader frame below an Apple frame MUST NOT be accepted.
        let untypedCrossList = LeaksAllowlist.parse("""
        __22+[NSSavePanel _warmUp]_block_invoke [min_size=48,max_size=64,max_count=3] # warmup
        DCSCopyTextDefinition [min_size=48,max_size=64,max_count=1] # untyped rule
        """)
        let untypedCrossEval = LeaksChecker.evaluate(output: crossRuleCFString, allowlist: untypedCrossList)
        XCTAssertFalse(untypedCrossEval.passed, "An untyped rule must never accept a stack tainted by a Reader frame below another allowlisted Apple frame")
    }
}
