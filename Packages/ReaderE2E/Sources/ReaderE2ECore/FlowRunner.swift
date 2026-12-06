import Foundation
import ReaderCore

public protocol RunnerClock: Sendable {
    func now() -> Date
    func sleep(seconds: Double)
}

public struct SystemRunnerClock: RunnerClock {
    private static let strictTimerQueue = DispatchQueue(
        label: "com.reader.e2e.strict-sleep",
        qos: .userInteractive,
        attributes: .concurrent
    )

    public init() {}

    public func now() -> Date { Date() }

    public func sleep(seconds: Double) {
        Self.strictSleep(seconds: seconds)
    }

    /// Uses a `.strict` zero-leeway DispatchSourceTimer so macOS background/headless timer
    /// coalescing (which stretches `Thread.sleep(0.01)` to 60-90ms on unattended runners)
    /// does not inflate E2E polling loops.
    public static func strictSleep(seconds: Double) {
        guard seconds > 0 else { return }
        let clamped = min(seconds, 3600.0)
        let nanos = Int(clamped * 1_000_000_000.0)
        guard nanos > 0 else { return }
        let sem = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: strictTimerQueue)
        timer.schedule(deadline: .now() + .nanoseconds(nanos), leeway: .nanoseconds(0))
        timer.setEventHandler {
            sem.signal()
            timer.cancel()
        }
        timer.resume()
        sem.wait()
    }
}

public struct FlowRunnerConfiguration: Sendable {
    public var defaultTimeoutSeconds: Double
    public var pollIntervalSeconds: Double
    public var runLeaksBeforeStop: Bool
    public var leaksAllowlist: LeaksAllowlist
    public var memoryThresholds: MemoryGrowthThresholds
    public var logDirectory: String?
    public var keepScratchOnFailure: Bool

    public init(
        defaultTimeoutSeconds: Double = 10.0,
        pollIntervalSeconds: Double = 0.010,
        runLeaksBeforeStop: Bool = true,
        leaksAllowlist: LeaksAllowlist = LeaksAllowlist(),
        memoryThresholds: MemoryGrowthThresholds = .default,
        logDirectory: String? = ProcessInfo.processInfo.environment["READER_CHECK_LOG_DIR"],
        keepScratchOnFailure: Bool = true
    ) {
        self.defaultTimeoutSeconds = defaultTimeoutSeconds
        self.pollIntervalSeconds = pollIntervalSeconds
        self.runLeaksBeforeStop = runLeaksBeforeStop
        self.leaksAllowlist = leaksAllowlist
        self.memoryThresholds = memoryThresholds
        self.logDirectory = logDirectory
        self.keepScratchOnFailure = keepScratchOnFailure
    }
}

public enum StepFailureError: Error, CustomStringConvertible, Sendable {
    case failed(expected: String, actual: String, selector: String? = nil)

    public var description: String {
        switch self {
        case .failed(let expected, let actual, let selector):
            let sel = selector.map { " [\($0)]" } ?? ""
            return "Expected \(expected)\(sel), got: \(actual)"
        }
    }

    var expected: String {
        switch self { case .failed(let e, _, _): return e }
    }

    var actual: String {
        switch self { case .failed(_, let a, _): return a }
    }

    var selector: String? {
        switch self { case .failed(_, _, let s): return s }
    }
}

public struct SyncServerRecordSummary: Codable, Equatable, Sendable {
    public var bookId: String
    public var kind: String
    public var id: String
    public var deleted: Bool
    public var quote: String?

    public init(bookId: String, kind: String, id: String, deleted: Bool = false, quote: String? = nil) {
        self.bookId = bookId
        self.kind = kind
        self.id = id
        self.deleted = deleted
        self.quote = quote
    }
}

public struct SyncServerState: Codable, Equatable, Sendable {
    public var serverId: String?
    public var seq: Int
    public var books: Int
    public var devices: Int
    public var records: Int
    public var blobs: Int
    public var validationFailures: Int?
    public var recordCountsByKind: [String: Int]?
    public var recordSummaries: [SyncServerRecordSummary]?

    public init(
        serverId: String? = nil,
        seq: Int = 0,
        books: Int = 0,
        devices: Int = 0,
        records: Int = 0,
        blobs: Int = 0,
        validationFailures: Int? = 0,
        recordCountsByKind: [String: Int]? = nil,
        recordSummaries: [SyncServerRecordSummary]? = nil
    ) {
        self.serverId = serverId
        self.seq = seq
        self.books = books
        self.devices = devices
        self.records = records
        self.blobs = blobs
        self.validationFailures = validationFailures
        self.recordCountsByKind = recordCountsByKind
        self.recordSummaries = recordSummaries
    }

    public var liveHighlightCount: Int {
        if let summaries = recordSummaries {
            return summaries.filter { $0.kind == "highlight" && !$0.deleted }.count
        }
        return recordCountsByKind?["highlight"] ?? 0
    }

    public func hasLiveHighlight(containingQuote needle: String) -> Bool {
        guard let summaries = recordSummaries else { return false }
        return summaries.contains { summary in
            summary.kind == "highlight" && !summary.deleted &&
            (summary.quote?.localizedCaseInsensitiveContains(needle) == true)
        }
    }
}

public protocol SyncServerStateFetching: Sendable {
    func fetchAdminState(syncBaseURL: URL) throws -> SyncServerState
}

public struct LoopbackSyncServerStateFetcher: SyncServerStateFetching {
    public init() {}

    public func fetchAdminState(syncBaseURL: URL) throws -> SyncServerState {
        guard var components = URLComponents(url: syncBaseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let host = components.host?.lowercased(), (host == "127.0.0.1" || host == "localhost") else {
            throw StepFailureError.failed(
                expected: "loopback http(s) sync server URL",
                actual: "'\(syncBaseURL.absoluteString)'"
            )
        }
        components.path = "/_admin/state"
        components.query = nil
        components.fragment = nil
        guard let adminURL = components.url else {
            throw StepFailureError.failed(
                expected: "valid /_admin/state URL",
                actual: "'\(syncBaseURL.absoluteString)'"
            )
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var error: Error?
        }
        let box = Box()
        let task = session.dataTask(with: adminURL) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 5.0)

        if let error = box.error {
            throw error
        }
        guard let http = box.response as? HTTPURLResponse else {
            throw StepFailureError.failed(expected: "HTTP response from \(adminURL)", actual: "no response")
        }
        guard http.statusCode == 200, let data = box.data else {
            throw StepFailureError.failed(expected: "HTTP 200 from \(adminURL)", actual: "HTTP \(http.statusCode)")
        }
        return try JSONDecoder().decode(SyncServerState.self, from: data)
    }
}

/// Executes expanded Maestro-style Reader E2E flows against an `E2EDriver` + `AppLauncher`.
public final class FlowRunner: @unchecked Sendable {
    public let launcher: AppLauncher
    public let leaksRunner: LeaksRunning
    public let syncServerFetcher: SyncServerStateFetching
    public let clock: RunnerClock
    public let config: FlowRunnerConfiguration
    public let fileSystem: FileSystem
    public var onStepResult: ((StepRunResult) -> Void)?

    public init(
        launcher: AppLauncher,
        leaksRunner: LeaksRunning = ProcessLeaksRunner(),
        syncServerFetcher: SyncServerStateFetching = LoopbackSyncServerStateFetcher(),
        clock: RunnerClock = SystemRunnerClock(),
        config: FlowRunnerConfiguration = FlowRunnerConfiguration(),
        fileSystem: FileSystem = LocalFileSystem(),
        onStepResult: ((StepRunResult) -> Void)? = nil
    ) {
        self.launcher = launcher
        self.leaksRunner = leaksRunner
        self.syncServerFetcher = syncServerFetcher
        self.clock = clock
        self.config = config
        self.fileSystem = fileSystem
        self.onStepResult = onStepResult
    }

    private final class CaseState {
        var session: IsolatedSession
        var driver: E2EDriver?
        var variables: [String: String]
        var signalCursorByName: [String: Int] = [:]
        var lastRecordedTimingCount: Int = 0
        var stepResults: [StepRunResult] = []
        var memorySamples: [MemorySample] = []
        var recordedMetrics: [String: MetricsSnapshot] = [:]
        var collectedTimingSamples: [RecordedTimingSample] = []
        var screenshots: [(name: String, snapshot: WindowSnapshot)] = []
        var lastLeaksOutput: String?

        init(session: IsolatedSession, variables: [String: String]) {
            self.session = session
            self.variables = variables
        }
    }

    public func runSuite(_ cases: [ExpandedFlowCase], coveredCells: [String] = []) -> SuiteRunResult {
        let suiteStart = clock.now()
        var results: [FlowCaseResult] = []
        for flowCase in cases {
            results.append(runCase(flowCase))
        }
        let elapsed = max(0, clock.now().timeIntervalSince(suiteStart))
        return SuiteRunResult(results: results, totalDurationSeconds: elapsed, coveredCells: coveredCells)
    }

    public func runCase(_ flowCase: ExpandedFlowCase) -> FlowCaseResult {
        let startTime = clock.now()
        let slug = flowCase.slug
        let session: IsolatedSession
        do {
            session = try launcher.prepareSession(
                label: "\(slug.flow)-\(slug.book)-\(slug.storage)",
                book: flowCase.book,
                corpusRoot: flowCase.corpusRoot,
                storage: flowCase.storage
            )
        } catch {
            let elapsed = max(0, clock.now().timeIntervalSince(startTime))
            return FlowCaseResult(
                flowCase: flowCase,
                passed: false,
                durationSeconds: elapsed,
                steps: [],
                errorMessage: "Failed to prepare isolated scratch: \(error)"
            )
        }

        var initialVars = flowCase.baseVariables(bookPathOverride: session.primaryBookPath)
        initialVars["scratch.dir"] = session.scratchDir
        let state = CaseState(session: session, variables: initialVars)
        var failedStep: (index: Int, name: String, error: StepFailureError)?

        do {
            let flowDir = URL(fileURLWithPath: flowCase.flow.sourcePath).deletingLastPathComponent().path
            try executeSteps(flowCase.flow.steps, flowDir: flowDir, flowCase: flowCase, state: state)

            // Post-flow invariant 1: evaluate memory growth series if samples were collected (C9.3).
            var memoryReport: MemoryGrowthReport?
            if !state.memorySamples.isEmpty {
                let report = MemoryGrowthEvaluator.evaluate(
                    samples: state.memorySamples,
                    thresholds: config.memoryThresholds
                )
                memoryReport = report
                if !report.passed {
                    throw StepFailureError.failed(
                        expected: "memory growth within \(config.memoryThresholds.maxSlopeMBPerCycle) MB/cycle and \(config.memoryThresholds.maxTotalGrowthMB) MB total",
                        actual: report.failureSummary
                    )
                }
            }

            // Post-flow invariant 2: every book's SHA-256 hash must remain unchanged (spec §4 & §7.5.3).
            let hashCheck = try launcher.verifyBookHashes(session: state.session)
            if !hashCheck.passed {
                throw StepFailureError.failed(
                    expected: "all test book bytes unchanged",
                    actual: LauncherError.bookHashMismatch(hashCheck.violations).description
                )
            }

            // Cleanly stop app if still running.
            if state.driver != nil {
                try launcher.stop(session: &state.session, driver: state.driver)
                state.driver = nil
            }
            launcher.cleanup(session: state.session, keepEvidence: false)

            let elapsed = max(0, clock.now().timeIntervalSince(startTime))
            return FlowCaseResult(
                flowCase: flowCase,
                passed: true,
                durationSeconds: elapsed,
                steps: state.stepResults,
                memorySamples: state.memorySamples,
                memoryReport: memoryReport,
                recordedMetrics: state.recordedMetrics,
                collectedTimingSamples: state.collectedTimingSamples,
                screenshots: state.screenshots
            )
        } catch let stepErr as StepFailureError {
            let lastStep = state.stepResults.last
            failedStep = (lastStep?.stepIndex ?? 0, lastStep?.stepName ?? "post-flow", stepErr)
        } catch {
            let lastStep = state.stepResults.last
            failedStep = (
                lastStep?.stepIndex ?? 0,
                lastStep?.stepName ?? "post-flow",
                .failed(expected: "step to succeed", actual: String(describing: error))
            )
        }

        let failure = failedStep ?? (0, "flow", .failed(expected: "pass", actual: "unknown error"))
        let memoryReport = state.memorySamples.isEmpty
            ? nil
            : MemoryGrowthEvaluator.evaluate(samples: state.memorySamples, thresholds: config.memoryThresholds)
        let evidence = captureEvidence(
            flowCase: flowCase,
            state: state,
            failedIndex: failure.index,
            failedName: failure.name,
            error: failure.error,
            memoryReport: memoryReport
        )

        var evidencePath: String?
        if let logDir = config.logDirectory, !logDir.isEmpty {
            evidencePath = try? FailureBundleWriter.write(
                baseLogDir: logDir,
                flowCase: flowCase,
                evidence: evidence
            )
        }

        if state.driver != nil {
            try? launcher.stop(session: &state.session, driver: state.driver)
            state.driver = nil
        }
        launcher.cleanup(session: state.session, keepEvidence: config.keepScratchOnFailure)

        let elapsed = max(0, clock.now().timeIntervalSince(startTime))
        return FlowCaseResult(
            flowCase: flowCase,
            passed: false,
            durationSeconds: elapsed,
            steps: state.stepResults,
            errorMessage: failure.error.description,
            evidencePath: evidencePath,
            failureEvidence: evidence,
            memorySamples: state.memorySamples,
            memoryReport: memoryReport,
            recordedMetrics: state.recordedMetrics,
            collectedTimingSamples: state.collectedTimingSamples,
            screenshots: state.screenshots
        )
    }

    // MARK: - Step Execution

    private func executeSteps(
        _ steps: [FlowStep],
        flowDir: String,
        flowCase: ExpandedFlowCase,
        state: CaseState
    ) throws {
        for step in steps {
            let stepStart = clock.now()
            if let cond = step.when, !evaluateCondition(cond, flowCase: flowCase, state: state) {
                let skipped = StepRunResult(
                    stepIndex: step.index,
                    stepName: step.rawName,
                    detail: "(skipped: when condition false)",
                    status: .skipped,
                    durationSeconds: 0
                )
                state.stepResults.append(skipped)
                onStepResult?(skipped)
                continue
            }

            do {
                let detail = try executeSingleStep(step, flowDir: flowDir, flowCase: flowCase, state: state)
                let duration = max(0, clock.now().timeIntervalSince(stepStart))
                let res = StepRunResult(
                    stepIndex: step.index,
                    stepName: step.rawName,
                    detail: detail,
                    status: .passed,
                    durationSeconds: duration
                )
                state.stepResults.append(res)
                onStepResult?(res)
            } catch let err as StepFailureError {
                let duration = max(0, clock.now().timeIntervalSince(stepStart))
                let res = StepRunResult(
                    stepIndex: step.index,
                    stepName: step.rawName,
                    detail: "",
                    status: .failed,
                    durationSeconds: duration,
                    errorMessage: err.description
                )
                state.stepResults.append(res)
                onStepResult?(res)
                throw err
            } catch {
                let duration = max(0, clock.now().timeIntervalSince(stepStart))
                let wrapped = StepFailureError.failed(
                    expected: "\(step.rawName) to succeed",
                    actual: String(describing: error)
                )
                let res = StepRunResult(
                    stepIndex: step.index,
                    stepName: step.rawName,
                    detail: "",
                    status: .failed,
                    durationSeconds: duration,
                    errorMessage: wrapped.description
                )
                state.stepResults.append(res)
                onStepResult?(res)
                throw wrapped
            }
        }
    }

    private func executeSingleStep(
        _ step: FlowStep,
        flowDir: String,
        flowCase: ExpandedFlowCase,
        state: CaseState
    ) throws -> String {
        let sub: (String) -> String = { raw in
            FlowParser.substitute(raw, variables: state.variables)
        }

        switch step.kind {
        case .launchApp(let clearState, let arguments, let env):
            let resolvedArgs = arguments.map(sub)
            var resolvedEnv = env.mapValues(sub)
            try validateLaunchEnvironment(resolvedEnv)
            if !config.runLeaksBeforeStop && resolvedEnv["MallocStackLogging"] == nil {
                resolvedEnv["MallocStackLogging"] = "0"
            }
            if state.driver != nil {
                try launcher.stop(session: &state.session, driver: state.driver)
                state.driver = nil
            }
            state.driver = try launcher.launch(
                session: &state.session,
                clearState: clearState,
                arguments: resolvedArgs,
                env: resolvedEnv
            )
            state.signalCursorByName.removeAll()
            state.lastRecordedTimingCount = 0
            if let appearance = flowCase.appearance, let driver = state.driver {
                _ = try driver.appearance(mode: appearance)
            }
            return clearState ? "(clearState)" : ""

        case .stopApp(let explicitLeaks):
            let shouldCheckLeaks = explicitLeaks ?? config.runLeaksBeforeStop
            if shouldCheckLeaks, let driver = state.driver {
                try? waitForSettle(driver: driver, timeout: 2.0)
                try performLeaksCheck(allowlistPath: nil, state: state)
            }
            try launcher.stop(session: &state.session, driver: state.driver)
            state.driver = nil
            return ""

        case .tapOn(let rawSelector, let timeout):
            let selector = rawSelector.resolving(sub)
            let driver = try requireDriver(state)
            if let menuPath = selector.menu {
                try retryStep(timeout: timeout, driver: driver, settle: true, description: "menu \(menuPath.joined(separator: " > "))") {
                    let result = try driver.menu(path: menuPath)
                    guard result.invoked else {
                        throw StepFailureError.failed(
                            expected: "menu item '\(menuPath.joined(separator: " > "))' invoked",
                            actual: "invoked=false",
                            selector: selector.description
                        )
                    }
                }
                return menuPath.joined(separator: " > ")
            }
            try performPointerAction(selector: selector, timeout: timeout, driver: driver) { matched in
                _ = try driver.press(ref: matched.node.ref)
            }
            return selector.description

        case .doubleTapOn(let rawSelector, let timeout):
            let selector = rawSelector.resolving(sub)
            let driver = try requireDriver(state)
            try performPointerAction(selector: selector, timeout: timeout, driver: driver) { matched in
                _ = try driver.click(ref: matched.node.ref, point: nil, window: matched.window.title, count: 2, button: .left)
            }
            return selector.description

        case .longPressOn(let rawSelector, let timeout):
            let selector = rawSelector.resolving(sub)
            let driver = try requireDriver(state)
            try performPointerAction(selector: selector, timeout: timeout, driver: driver) { matched in
                _ = try driver.click(ref: matched.node.ref, point: nil, window: matched.window.title, count: 1, button: .right)
            }
            return selector.description

        case .inputText(let rawText):
            let resolved = sub(rawText)
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            let res = try driver.text(string: resolved)
            guard res.inserted else {
                throw StepFailureError.failed(expected: "text inserted", actual: "inserted=false")
            }
            return "\"\(resolved)\""

        case .eraseText(let count):
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            if let count {
                for _ in 0..<max(0, count) {
                    _ = try driver.key(key: "backspace", modifiers: [])
                }
                return "\(count) chars"
            } else {
                _ = try driver.key(key: "a", modifiers: [.cmd])
                _ = try driver.key(key: "backspace", modifiers: [])
                return "all"
            }

        case .pressKey(let rawKey, let modifiers, let count):
            let key = sub(rawKey)
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            for _ in 0..<count {
                let res = try driver.key(key: key, modifiers: modifiers)
                guard res.sent else {
                    throw StepFailureError.failed(expected: "key '\(key)' sent", actual: "sent=false")
                }
            }
            let mods = modifiers.isEmpty ? "" : modifiers.map(\.rawValue).joined(separator: "+") + "+"
            return "\(mods)\(key)"

        case .assertVisible(let rawSelector, let timeout):
            let selector = rawSelector.resolving(sub)
            let driver = try requireDriver(state)
            try assertVisibility(selector: selector, expectVisible: true, timeout: timeout, driver: driver)
            return selector.description

        case .assertNotVisible(let rawSelector, let timeout):
            let selector = rawSelector.resolving(sub)
            let driver = try requireDriver(state)
            try assertVisibility(selector: selector, expectVisible: false, timeout: timeout, driver: driver)
            return selector.description

        case .extendedWaitUntil(let visible, let notVisible, let timeout):
            let driver = try requireDriver(state)
            if let sel = visible?.resolving(sub) {
                try assertVisibility(selector: sel, expectVisible: true, timeout: timeout, driver: driver)
                return "visible(\(sel.description))"
            }
            if let sel = notVisible?.resolving(sub) {
                try assertVisibility(selector: sel, expectVisible: false, timeout: timeout, driver: driver)
                return "notVisible(\(sel.description))"
            }
            return ""

        case .scroll(let direction, let times, let target):
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            if let targetSel = target?.resolving(sub) {
                let tree = try driver.tree(window: targetSel.window)
                let matched = try SelectorMatcher.resolve(targetSel, in: tree, requireVisible: true)
                _ = try driver.click(ref: matched.node.ref, point: nil, window: matched.window.title, count: 1, button: .left)
            }
            for _ in 0..<times {
                _ = try driver.key(key: direction.keyName, modifiers: [])
            }
            return "\(direction.rawValue) x\(times)"

        case .scrollUntilVisible(let rawElement, let direction, let timeout, let maxAttempts):
            let selector = rawElement.resolving(sub)
            let driver = try requireDriver(state)
            let deadline = clock.now().addingTimeInterval(timeout)
            for _ in 0..<maxAttempts {
                try waitForSettle(driver: driver, timeout: max(0.1, deadline.timeIntervalSince(clock.now())))
                if checkSelectorVisible(selector, driver: driver) {
                    return selector.description
                }
                if clock.now() >= deadline { break }
                _ = try driver.key(key: direction.keyName, modifiers: [])
            }
            throw StepFailureError.failed(
                expected: "element visible after scrolling \(direction.rawValue)",
                actual: "not visible after \(maxAttempts) scroll attempt(s)",
                selector: selector.description
            )

        case .runFlow(let file, let inlineSteps, let env):
            let savedVars = state.variables
            for (k, v) in env {
                state.variables[k] = sub(v)
            }
            defer { state.variables = savedVars }

            if let file {
                let resolvedFile = sub(file)
                let fullPath = FlowParser.resolveIncludePath(resolvedFile, relativeToDirectory: flowDir)
                let subFlow = try FlowParser.parseFile(at: fullPath)
                let subDir = URL(fileURLWithPath: fullPath).deletingLastPathComponent().path
                for (k, v) in subFlow.header.env where env[k] == nil {
                    state.variables[k] = FlowParser.substitute(v, variables: state.variables)
                }
                try executeSteps(subFlow.steps, flowDir: subDir, flowCase: flowCase, state: state)
                return resolvedFile
            }
            if let inlineSteps {
                try executeSteps(inlineSteps, flowDir: flowDir, flowCase: flowCase, state: state)
                return "inline (\(inlineSteps.count) steps)"
            }
            return ""

        case .repeatSteps(let times, let timesExpr, let whileCond, let maxIterations, let commands):
            let resolvedTimes: Int? = {
                if let times { return times }
                if let timesExpr {
                    let evaluated = sub(timesExpr).trimmingCharacters(in: .whitespacesAndNewlines)
                    return Int(evaluated)
                }
                return nil
            }()
            let limit = resolvedTimes ?? maxIterations
            var iterations = 0
            while iterations < limit {
                if let whileCond, !evaluateRepeatWhile(whileCond, state: state) {
                    break
                }
                try executeSteps(commands, flowDir: flowDir, flowCase: flowCase, state: state)
                iterations += 1
            }
            return "\(iterations) iteration(s)"

        case .takeScreenshot(let rawName, let rawWindow):
            let name = sub(rawName)
            let window = rawWindow.map(sub)
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            let snapResult = try driver.snapshot(window: window)
            for snap in snapResult.snapshots {
                state.screenshots.append((name: name, snapshot: snap))
            }
            return name

        case .openBook(let rawPath, let rawBookId, let expectError, let timeout):
            let targetPath: String
            if let rawBookId {
                let resolvedId = sub(rawBookId)
                guard let matchedBook = flowCase.manifestBooks.first(where: { $0.id == resolvedId }) else {
                    throw StepFailureError.failed(
                        expected: "corpus book with id '\(resolvedId)'",
                        actual: "not found in manifest"
                    )
                }
                let src = matchedBook.resolvedPath(corpusRoot: flowCase.corpusRoot)
                targetPath = try launcher.stageAdditionalBook(session: &state.session, sourcePath: src)
            } else {
                targetPath = rawPath.map(sub) ?? state.session.primaryBookPath ?? ""
            }
            guard !targetPath.isEmpty else {
                throw StepFailureError.failed(expected: "a book path to open", actual: "no book path in step or flow case")
            }
            let driver = try requireDriver(state)
            try retryStep(timeout: timeout, driver: driver, settle: false, description: "openBook \(targetPath)") {
                let res = try driver.openBook(path: targetPath)
                if expectError {
                    guard !res.opened else {
                        throw StepFailureError.failed(
                            expected: "openBook(\(targetPath)) to fail with error",
                            actual: "opened=true"
                        )
                    }
                } else {
                    guard res.opened else {
                        throw StepFailureError.failed(
                            expected: "openBook(\(targetPath)) to succeed",
                            actual: "opened=false error=\(res.error ?? "none")"
                        )
                    }
                }
            }
            let name = URL(fileURLWithPath: targetPath).lastPathComponent
            return expectError ? "\(name) (expected error)" : name

        case .openURL(let rawURL, let timeout):
            let driver = try requireDriver(state)
            if let currentState = try? driver.state(), let doc = currentState.documents.first {
                if let firstID = doc.firstHighlightID { state.variables["state.firstHighlightID"] = firstID }
                if let lastID = doc.lastHighlightID { state.variables["state.lastHighlightID"] = lastID }
            }
            let resolvedURL = FlowParser.substitute(rawURL, variables: state.variables)
            try retryStep(timeout: timeout, driver: driver, settle: true, description: "openURL \(resolvedURL)") {
                let res = try driver.openURL(url: resolvedURL)
                guard res.opened else {
                    throw StepFailureError.failed(expected: "openURL to succeed", actual: "opened=false")
                }
            }
            return resolvedURL

        case .linkVault(let rawPath):
            let driver = try requireDriver(state)
            let vaultBookDir: String
            if let rawPath {
                vaultBookDir = sub(rawPath)
            } else {
                let stem = state.variables["book.stem"] ?? "book"
                let vaultRoot = state.session.scratchDir + "/linked-vault"
                let bookDir = vaultRoot + "/" + stem
                try FileManager.default.createDirectory(atPath: vaultRoot + "/.obsidian", withIntermediateDirectories: true)
                try FileManager.default.createDirectory(atPath: bookDir + "/notes", withIntermediateDirectories: true)
                vaultBookDir = bookDir
            }
            try waitForSettle(driver: driver, timeout: config.defaultTimeoutSeconds)
            let res = try driver.linkVault(path: vaultBookDir)
            guard res.linked else {
                throw StepFailureError.failed(
                    expected: "linkVault(\(vaultBookDir)) to succeed",
                    actual: "linked=false notice=\(res.notice ?? "none")"
                )
            }
            state.variables["vault.bookFolder"] = res.path
            return URL(fileURLWithPath: res.path).lastPathComponent

        case .selectQuote(let rawQuote, let rawPrefix, let rawSuffix, let occurrence, let timeout):
            let quote = sub(rawQuote)
            let prefix = rawPrefix.map(sub)
            let suffix = rawSuffix.map(sub)
            let driver = try requireDriver(state)
            try retryStep(timeout: timeout, driver: driver, settle: true, description: "selectQuote '\(quote)'") {
                let res = try driver.selectQuote(
                    quote: quote,
                    prefix: prefix,
                    suffix: suffix,
                    occurrence: occurrence
                )
                guard res.selected else {
                    throw StepFailureError.failed(
                        expected: "quote '\(quote)' selected",
                        actual: "selected=false"
                    )
                }
            }
            return "\"\(quote)\""

        case .waitForSignal(let rawName, let timeout):
            let signalName = sub(rawName)
            let driver = try requireDriver(state)
            let effectiveTimeout = timeout ?? config.defaultTimeoutSeconds
            let deadline = clock.now().addingTimeInterval(effectiveTimeout)
            let cursor = state.signalCursorByName[signalName] ?? 0
            while true {
                let res = try driver.signals(since: cursor)
                if let match = res.signals.first(where: { $0.name == signalName }) {
                    state.signalCursorByName[signalName] = max(cursor, match.seq)
                    return signalName
                }
                if clock.now() >= deadline {
                    let seen = res.signals.map(\.name).joined(separator: ", ")
                    throw StepFailureError.failed(
                        expected: "signal '\(signalName)' within \(String(format: "%.1fs", effectiveTimeout))",
                        actual: seen.isEmpty ? "no new signals since seq \(cursor)" : "saw [\(seen)]"
                    )
                }
                clock.sleep(seconds: config.pollIntervalSeconds)
            }

        case .assertSidecar(let rawAssertion):
            let resolved = SidecarAssertion(
                highlights: rawAssertion.highlights,
                notes: rawAssertion.notes,
                words: rawAssertion.words,
                marks: rawAssertion.marks,
                bookmarks: rawAssertion.bookmarks,
                highlightColor: rawAssertion.highlightColor,
                quote: rawAssertion.quote.map(sub),
                noteBody: rawAssertion.noteBody.map(sub),
                word: rawAssertion.word.map(sub),
                bookmarkTitle: rawAssertion.bookmarkTitle.map(sub),
                path: rawAssertion.path.map(sub),
                exists: rawAssertion.exists
            )
            let driverState = try? state.driver?.state()
            let verification = try SidecarVerifier.verify(
                assertion: resolved,
                session: state.session,
                storage: flowCase.storage,
                driverState: driverState,
                fs: fileSystem
            )
            guard verification.passed else {
                throw StepFailureError.failed(
                    expected: "sidecar assertions to match",
                    actual: verification.failures.joined(separator: "; ")
                )
            }
            return verification.actualSummary

        case .assertState(let rawAssertion, let timeout):
            let driver = try requireDriver(state)
            let expectedError = rawAssertion.error.map(sub)
            let expectedKind = rawAssertion.kind.map(sub)
            let expectedStorage = rawAssertion.storageMode.map(sub)
            let expectedTTS = rawAssertion.ttsStatus.map(sub)
            let expectedSync = rawAssertion.syncState.map(sub)
            let expectedNotice = rawAssertion.notice.map(sub)
            let assertion = StateAssertion(
                windows: rawAssertion.windows,
                documents: rawAssertion.documents,
                kind: expectedKind,
                page: rawAssertion.page,
                pageCount: rawAssertion.pageCount,
                highlights: rawAssertion.highlights,
                notes: rawAssertion.notes,
                words: rawAssertion.words,
                marks: rawAssertion.marks,
                bookmarks: rawAssertion.bookmarks,
                storageMode: expectedStorage,
                isDirty: rawAssertion.isDirty,
                error: expectedError,
                appearance: rawAssertion.appearance,
                panes: rawAssertion.panes,
                activePane: rawAssertion.activePane,
                ttsStatus: expectedTTS,
                syncState: expectedSync,
                needsReanchor: rawAssertion.needsReanchor,
                notice: expectedNotice
            )
            try retryStep(timeout: timeout, driver: driver, settle: true, description: "assertState") {
                let current = try driver.state()
                if let doc = current.documents.first {
                    if let firstID = doc.firstHighlightID { state.variables["state.firstHighlightID"] = firstID }
                    if let lastID = doc.lastHighlightID { state.variables["state.lastHighlightID"] = lastID }
                }
                let mismatches = evaluateStateAssertion(assertion, against: current)
                if !mismatches.isEmpty {
                    throw StepFailureError.failed(
                        expected: "app state to match assertion",
                        actual: mismatches.joined(separator: "; ")
                    )
                }
            }
            return ""

        case .assertSyncServer(let rawAssertion, let timeout):
            let rawURL = rawAssertion.url ?? "${env.READER_TEST_SYNC_URL}"
            let resolvedURLString = sub(rawURL).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolvedURLString.isEmpty,
                  !resolvedURLString.contains("${env."),
                  let parsedURL = URL(string: resolvedURLString),
                  let scheme = parsedURL.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
                  let host = parsedURL.host?.lowercased(), (host == "127.0.0.1" || host == "localhost") else {
                throw StepFailureError.failed(
                    expected: "READER_TEST_SYNC_URL to be a valid loopback http(s) URL",
                    actual: "'\(resolvedURLString)'"
                )
            }
            let effectiveTimeout = timeout ?? config.defaultTimeoutSeconds
            let deadline = clock.now().addingTimeInterval(effectiveTimeout)
            var lastDetail = "no response"
            while true {
                do {
                    let serverState = try syncServerFetcher.fetchAdminState(syncBaseURL: parsedURL)
                    var mismatches: [String] = []
                    if let minRecords = rawAssertion.minRecords, serverState.records < minRecords {
                        mismatches.append("records: expected >= \(minRecords), actual \(serverState.records)")
                    }
                    if let minBooks = rawAssertion.minBooks, serverState.books < minBooks {
                        mismatches.append("books: expected >= \(minBooks), actual \(serverState.books)")
                    }
                    if let minDevices = rawAssertion.minDevices, serverState.devices < minDevices {
                        mismatches.append("devices: expected >= \(minDevices), actual \(serverState.devices)")
                    }
                    if let minSeq = rawAssertion.minSeq, serverState.seq < minSeq {
                        mismatches.append("seq: expected >= \(minSeq), actual \(serverState.seq)")
                    }
                    if let minBlobs = rawAssertion.minBlobs, serverState.blobs < minBlobs {
                        mismatches.append("blobs: expected >= \(minBlobs), actual \(serverState.blobs)")
                    }
                    if let minHighlights = rawAssertion.minHighlights {
                        let actualHighlights = serverState.liveHighlightCount
                        if actualHighlights < minHighlights {
                            mismatches.append("highlights: expected >= \(minHighlights), actual \(actualHighlights)")
                        }
                    }
                    if let rawQuote = rawAssertion.highlightQuoteContains {
                        let expectedQuote = sub(rawQuote)
                        if !serverState.hasLiveHighlight(containingQuote: expectedQuote) {
                            let quotes = (serverState.recordSummaries ?? [])
                                .filter { $0.kind == "highlight" && !$0.deleted }
                                .compactMap(\.quote)
                            mismatches.append("highlightQuoteContains: expected '\(expectedQuote)', actual live highlights \(quotes)")
                        }
                    }
                    let valFailures = serverState.validationFailures ?? 0
                    if valFailures > rawAssertion.maxValidationFailures {
                        mismatches.append("validationFailures: expected <= \(rawAssertion.maxValidationFailures), actual \(valFailures)")
                    }
                    if mismatches.isEmpty {
                        return "records=\(serverState.records) highlights=\(serverState.liveHighlightCount) books=\(serverState.books) seq=\(serverState.seq)"
                    }
                    lastDetail = mismatches.joined(separator: "; ")
                } catch {
                    lastDetail = String(describing: error)
                }
                if clock.now() >= deadline {
                    throw StepFailureError.failed(
                        expected: "fake sync server state at \(parsedURL.absoluteString) within \(String(format: "%.1fs", effectiveTimeout))",
                        actual: lastDetail
                    )
                }
                clock.sleep(seconds: config.pollIntervalSeconds)
            }

        case .assertBookUnchanged:
            let check = try launcher.verifyBookHashes(session: state.session)
            guard check.passed else {
                throw StepFailureError.failed(
                    expected: "all test book bytes unchanged",
                    actual: LauncherError.bookHashMismatch(check.violations).description
                )
            }
            return "\(check.checkedCount) file(s) verified"

        case .editBookFile(let operation, let rawPath):
            let targetPath = rawPath.map(sub) ?? state.session.primaryBookPath ?? ""
            guard !targetPath.isEmpty else {
                throw StepFailureError.failed(expected: "a scratch book file to edit", actual: "no book path")
            }
            // Safety guard: never edit a file outside the run's scratch directory!
            guard targetPath.hasPrefix(state.session.scratchDir) else {
                throw StepFailureError.failed(
                    expected: "editBookFile target inside scratch dir \(state.session.scratchDir)",
                    actual: "refusing to modify file outside scratch: \(targetPath)"
                )
            }
            try applyBookEdit(operation: operation, targetPath: targetPath, flowCase: flowCase, substitute: sub)
            try launcher.refreshBookHash(session: &state.session, bookPath: targetPath)
            return URL(fileURLWithPath: targetPath).lastPathComponent

        case .setAppearance(let mode):
            let driver = try requireDriver(state)
            let res = try driver.appearance(mode: mode)
            guard res.mode == mode else {
                throw StepFailureError.failed(expected: "appearance \(mode.rawValue)", actual: res.mode.rawValue)
            }
            return mode.rawValue

        case .recordMetrics(let rawName):
            let name = sub(rawName)
            let driver = try requireDriver(state)
            let snap = try driver.metrics(timingsOnly: true)
            state.recordedMetrics[name] = snap
            let startIndex = min(state.lastRecordedTimingCount, snap.timings.count)
            let freshTimings = snap.timings.dropFirst(startIndex)
            state.lastRecordedTimingCount = snap.timings.count
            let flowSlug = flowCase.slug.flow
            for metric in freshTimings {
                state.collectedTimingSamples.append(RecordedTimingSample(
                    name: metric.name,
                    durationMs: metric.durationMs,
                    timestamp: metric.timestamp,
                    document: metric.document,
                    info: metric.info,
                    flow: flowSlug,
                    label: name,
                    bookId: flowCase.book?.id,
                    bookFormat: flowCase.book?.format.rawValue,
                    bookTier: flowCase.book?.tier,
                    storage: flowCase.storage.rawValue
                ))
            }
            return "\(name) (+\(freshTimings.count) timings)"

        case .sampleMemory(let rawLabel):
            let label = rawLabel.map(sub)
            let driver = try requireDriver(state)
            try waitForSettle(driver: driver, timeout: 5)
            let snap = try driver.metrics()
            let sample = MemorySample(
                cycle: state.memorySamples.count,
                label: label,
                timestamp: clock.now().timeIntervalSince1970,
                processes: snap.processes,
                domNodeCount: snap.domNodeCount,
                highlightElementCount: snap.highlightElementCount
            )
            state.memorySamples.append(sample)
            return "cycle \(sample.cycle)"

        case .checkLeaks(let rawAllowlist):
            try performLeaksCheck(allowlistPath: rawAllowlist.map(sub), state: state)
            return "clean"
        }
    }

    // MARK: - Settle, Retry, Visibility, Conditions

    private func validateLaunchEnvironment(_ resolvedEnv: [String: String]) throws {
        for (key, value) in resolvedEnv.sorted(by: { $0.key < $1.key }) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("${env.") {
                throw StepFailureError.failed(
                    expected: "environment variable '\(key)' to be resolved before launch",
                    actual: "unresolved placeholder '\(value)'"
                )
            }
            if key == "READER_TEST_SYNC_URL" {
                guard let parsed = URL(string: trimmed),
                      let scheme = parsed.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
                      let host = parsed.host?.lowercased(), (host == "127.0.0.1" || host == "localhost") else {
                    throw StepFailureError.failed(
                        expected: "READER_TEST_SYNC_URL to be a valid loopback http(s) URL before launch",
                        actual: "'\(value)'"
                    )
                }
            }
        }
    }

    private func requireDriver(_ state: CaseState) throws -> E2EDriver {
        guard let driver = state.driver else {
            throw StepFailureError.failed(
                expected: "running app (call launchApp first)",
                actual: "no active driver session"
            )
        }
        return driver
    }

    private func waitForSettle(driver: E2EDriver, timeout: Double) throws {
        let deadline = clock.now().addingTimeInterval(timeout)
        while true {
            var nextSleep = config.pollIntervalSeconds
            do {
                let appState = try driver.state()
                if appState.idle.isSettled {
                    return
                }
                if clock.now() >= deadline {
                    throw StepFailureError.failed(
                        expected: "app to settle within \(String(format: "%.1fs", timeout))",
                        actual: "settled=\(appState.idle.settled) idleMs=\(Int(appState.idle.mainRunLoopIdleMs)) webLoading=\(appState.idle.webLoading) animating=\(appState.idle.animating)"
                    )
                }
                if config.pollIntervalSeconds < 0.05 {
                    if appState.idle.webLoading || appState.idle.animating {
                        nextSleep = max(config.pollIntervalSeconds, 0.025)
                    } else {
                        let remainingIdle = max(0.002, (20.5 - appState.idle.mainRunLoopIdleMs) / 1000.0)
                        nextSleep = min(0.021, remainingIdle)
                    }
                }
            } catch let err as StepFailureError {
                throw err
            } catch {
                if clock.now() >= deadline {
                    throw StepFailureError.failed(
                        expected: "app state while settling",
                        actual: String(describing: error)
                    )
                }
            }
            clock.sleep(seconds: nextSleep)
        }
    }

    private func retryStep(
        timeout: Double?,
        driver: E2EDriver,
        settle: Bool,
        description: String,
        body: () throws -> Void
    ) throws {
        let effectiveTimeout = timeout ?? config.defaultTimeoutSeconds
        let deadline = clock.now().addingTimeInterval(effectiveTimeout)
        var lastError: Error?
        var attempt = 0
        while true {
            attempt += 1
            if settle {
                let remaining = max(0.05, deadline.timeIntervalSince(clock.now()))
                try waitForSettle(driver: driver, timeout: remaining)
            }
            do {
                try body()
                return
            } catch let err as SelectorError {
                if case .invalidRegex = err {
                    throw StepFailureError.failed(expected: description, actual: err.description)
                }
                lastError = err
            } catch {
                lastError = error
            }
            if clock.now() >= deadline {
                if let stepErr = lastError as? StepFailureError {
                    throw stepErr
                }
                throw StepFailureError.failed(
                    expected: "\(description) within \(String(format: "%.1fs", effectiveTimeout))",
                    actual: lastError.map(String.init(describing:)) ?? "timed out"
                )
            }
            let retrySleep = (config.pollIntervalSeconds < 0.05 && attempt >= 3)
                ? max(config.pollIntervalSeconds, 0.030)
                : config.pollIntervalSeconds
            clock.sleep(seconds: retrySleep)
        }
    }

    private func performPointerAction(
        selector: Selector,
        timeout: Double?,
        driver: E2EDriver,
        action: (MatchedElement) throws -> Void
    ) throws {
        do {
            try retryStep(timeout: timeout, driver: driver, settle: true, description: "tap (\(selector))") {
                let tree = try driver.tree(window: selector.window)
                let matched = try SelectorMatcher.resolve(selector, in: tree, requireVisible: true)
                try action(matched)
            }
        } catch {
            if selector.optional { return }
            throw error
        }
    }

    private func assertVisibility(
        selector: Selector,
        expectVisible: Bool,
        timeout: Double?,
        driver: E2EDriver
    ) throws {
        let label = expectVisible ? "visible(\(selector))" : "notVisible(\(selector))"
        try retryStep(timeout: timeout, driver: driver, settle: true, description: label) {
            let isVis = try evaluateSelectorVisible(selector, driver: driver)
            if isVis != expectVisible {
                throw StepFailureError.failed(
                    expected: expectVisible ? "element to be visible" : "element to be not visible",
                    actual: isVis ? "element is visible" : "element is not visible",
                    selector: selector.description
                )
            }
        }
    }

    private func checkSelectorVisible(_ selector: Selector, driver: E2EDriver) -> Bool {
        (try? evaluateSelectorVisible(selector, driver: driver)) ?? false
    }

    private func evaluateSelectorVisible(_ selector: Selector, driver: E2EDriver) throws -> Bool {
        if let web = selector.web {
            return try evaluateWebSelector(web, window: selector.window, driver: driver)
        }
        let tree = try driver.tree(window: selector.window)
        let matches = try SelectorMatcher.matchAll(selector, in: tree, requireVisible: true)
        if let idx = selector.index {
            return idx >= 0 && idx < matches.count
        }
        return !matches.isEmpty
    }

    private func evaluateWebSelector(_ web: WebSelector, window: String?, driver: E2EDriver) throws -> Bool {
        if let expectedHighlights = web.highlights {
            let script = "document.querySelectorAll('[data-reader-highlight], .reader-highlight, mark.reader-highlight').length"
            let res = try driver.web(script: script, window: window)
            return res.value.value.int == expectedHighlights
        }
        if let css = web.selector {
            let escaped = css.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            let script = "document.querySelectorAll('\(escaped)').length"
            let res = try driver.web(script: script, window: window)
            let actualCount = res.value.value.int ?? 0
            if let expectedCount = web.count {
                return actualCount == expectedCount
            }
            return actualCount > 0
        }
        if let pattern = web.text {
            let script = "document.body ? document.body.innerText : ''"
            let res = try driver.web(script: script, window: window)
            let body = res.value.value.string ?? ""
            let regex = try NSRegularExpression(pattern: pattern, options: [])
            let range = NSRange(body.startIndex..<body.endIndex, in: body)
            return regex.firstMatch(in: body, options: [], range: range) != nil
        }
        if let script = web.script {
            let res = try driver.web(script: script, window: window)
            if let expected = web.equals {
                return res.value == expected
            }
            switch res.value.value {
            case .bool(let flag): return flag
            case .number(let num): return num != 0
            case .string(let str): return !str.isEmpty
            case .array(let arr): return !arr.isEmpty
            case .object(let obj): return !obj.isEmpty
            case .null: return false
            }
        }
        return false
    }

    private func evaluateCondition(_ cond: FlowCondition, flowCase: ExpandedFlowCase, state: CaseState) -> Bool {
        if let formats = cond.formats {
            guard let book = flowCase.book, formats.contains(book.format) else { return false }
        }
        if let storages = cond.storages, !storages.contains(flowCase.storage) {
            return false
        }
        if let platform = cond.platform, platform.lowercased() != "mac" {
            return false
        }
        if let expr = cond.isTrue {
            let resolved = FlowParser.substitute(expr, variables: state.variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if resolved.isEmpty || resolved == "false" || resolved == "0" {
                return false
            }
        }
        if let vis = cond.visible {
            guard let driver = state.driver else { return false }
            let resolved = vis.resolving { FlowParser.substitute($0, variables: state.variables) }
            if !checkSelectorVisible(resolved, driver: driver) { return false }
        }
        if let notVis = cond.notVisible {
            guard let driver = state.driver else { return true }
            let resolved = notVis.resolving { FlowParser.substitute($0, variables: state.variables) }
            if checkSelectorVisible(resolved, driver: driver) { return false }
        }
        return true
    }

    private func evaluateRepeatWhile(_ cond: RepeatWhileCondition, state: CaseState) -> Bool {
        if let expr = cond.isTrue {
            let resolved = FlowParser.substitute(expr, variables: state.variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if resolved.isEmpty || resolved == "false" || resolved == "0" {
                return false
            }
        }
        if let vis = cond.visible {
            guard let driver = state.driver else { return false }
            let resolved = vis.resolving { FlowParser.substitute($0, variables: state.variables) }
            if !checkSelectorVisible(resolved, driver: driver) { return false }
        }
        if let notVis = cond.notVisible {
            guard let driver = state.driver else { return false }
            let resolved = notVis.resolving { FlowParser.substitute($0, variables: state.variables) }
            if checkSelectorVisible(resolved, driver: driver) { return false }
        }
        return true
    }

    private func evaluateStateAssertion(_ assertion: StateAssertion, against state: AppState) -> [String] {
        var failures: [String] = []
        if let expected = assertion.windows, state.windows.count != expected {
            failures.append("windows: expected \(expected), actual \(state.windows.count)")
        }
        if let expected = assertion.documents, state.documents.count != expected {
            failures.append("documents: expected \(expected), actual \(state.documents.count)")
        }
        if let expected = assertion.appearance, state.appearance != expected {
            failures.append("appearance: expected \(expected.rawValue), actual \(state.appearance?.rawValue ?? "nil")")
        }
        if let expected = assertion.panes, state.panes != expected {
            failures.append("panes: expected \(expected), actual \(state.panes.map(String.init) ?? "nil")")
        }
        if let expected = assertion.activePane, state.activePane != expected {
            failures.append("activePane: expected \(expected), actual \(state.activePane.map(String.init) ?? "nil")")
        }
        if let expected = assertion.ttsStatus, state.ttsStatus != expected {
            failures.append("ttsStatus: expected \(expected), actual \(state.ttsStatus ?? "nil")")
        }
        if let expected = assertion.syncState, state.syncState != expected {
            failures.append("syncState: expected \(expected), actual \(state.syncState ?? "nil")")
        }
        if let expected = assertion.error {
            let actualErr = state.documents.first?.error ?? state.lastError ?? ""
            if expected == "*" {
                if actualErr.isEmpty {
                    failures.append("error: expected non-empty error, actual empty")
                }
            } else if !actualErr.localizedCaseInsensitiveContains(expected) {
                failures.append("error: expected containing '\(expected)', actual '\(actualErr)'")
            }
        }
        let doc = state.documents.first
        let needsDoc = assertion.kind != nil || assertion.page != nil || assertion.pageCount != nil
            || assertion.highlights != nil || assertion.notes != nil || assertion.words != nil
            || assertion.marks != nil || assertion.bookmarks != nil || assertion.storageMode != nil
            || assertion.isDirty != nil || assertion.needsReanchor != nil || assertion.notice != nil
        if needsDoc {
            guard let doc else {
                failures.append("expected an open document, but documents is empty")
                return failures
            }
            if let expected = assertion.kind, doc.kind != expected {
                failures.append("kind: expected \(expected), actual \(doc.kind)")
            }
            if let expected = assertion.page, doc.page != expected {
                failures.append("page: expected \(expected), actual \(doc.page)")
            }
            if let expected = assertion.pageCount, doc.pageCount != expected {
                failures.append("pageCount: expected \(expected), actual \(doc.pageCount)")
            }
            if let expected = assertion.highlights, doc.highlights != expected {
                failures.append("highlights: expected \(expected), actual \(doc.highlights)")
            }
            if let expected = assertion.notes, doc.notes != expected {
                failures.append("notes: expected \(expected), actual \(doc.notes)")
            }
            if let expected = assertion.words, doc.words != expected {
                failures.append("words: expected \(expected), actual \(doc.words)")
            }
            if let expected = assertion.marks, doc.marks != expected {
                failures.append("marks: expected \(expected), actual \(doc.marks)")
            }
            if let expected = assertion.bookmarks, doc.bookmarks != expected {
                failures.append("bookmarks: expected \(expected), actual \(doc.bookmarks)")
            }
            if let expected = assertion.storageMode, doc.storageMode != expected {
                failures.append("storageMode: expected \(expected), actual \(doc.storageMode ?? "nil")")
            }
            if let expected = assertion.isDirty, doc.isDirty != expected {
                failures.append("isDirty: expected \(expected), actual \(doc.isDirty)")
            }
            if let expected = assertion.needsReanchor, doc.needsReanchor != expected {
                failures.append("needsReanchor: expected \(expected), actual \(doc.needsReanchor.map(String.init) ?? "nil")")
            }
            if let expected = assertion.notice {
                let actualNotice = doc.notice ?? ""
                if !actualNotice.localizedCaseInsensitiveContains(expected) {
                    failures.append("notice: expected containing '\(expected)', actual '\(actualNotice)'")
                }
            }
        }
        return failures
    }

    private func applyBookEdit(
        operation: EditBookOperation,
        targetPath: String,
        flowCase: ExpandedFlowCase,
        substitute: (String) -> String
    ) throws {
        switch operation {
        case .variant(let variantName):
            let resolvedName = substitute(variantName)
            guard let book = flowCase.book else {
                throw StepFailureError.failed(
                    expected: "manifest variant '\(resolvedName)'",
                    actual: "no book in flow case"
                )
            }
            let sourceVariant: String? = {
                if let rawVariant = book.variants?[resolvedName],
                   let targetBook = flowCase.manifestBooks.first(where: { $0.id == rawVariant }) {
                    return targetBook.resolvedPath(corpusRoot: flowCase.corpusRoot)
                }
                return book.resolvedVariantPath(name: resolvedName, corpusRoot: flowCase.corpusRoot)
            }()
            guard let sourceVariant else {
                throw StepFailureError.failed(
                    expected: "manifest variant '\(resolvedName)'",
                    actual: "variant not defined for book '\(book.id)'"
                )
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: sourceVariant))
            try data.write(to: URL(fileURLWithPath: targetPath), options: .atomic)

        case .replaceWith(let rawSource):
            let source = substitute(rawSource)
            let data = try Data(contentsOf: URL(fileURLWithPath: source))
            try data.write(to: URL(fileURLWithPath: targetPath), options: .atomic)

        case .append(let rawText):
            let extra = substitute(rawText)
            let existing = try String(contentsOfFile: targetPath, encoding: .utf8)
            try (existing + extra).write(toFile: targetPath, atomically: true, encoding: .utf8)

        case .replaceText(let rawTarget, let rawReplacement):
            let target = substitute(rawTarget)
            let replacement = substitute(rawReplacement)
            let existing = try String(contentsOfFile: targetPath, encoding: .utf8)
            guard existing.contains(target) else {
                throw StepFailureError.failed(
                    expected: "book file to contain '\(target)'",
                    actual: "substring not found in \(targetPath)"
                )
            }
            let updated = existing.replacingOccurrences(of: target, with: replacement)
            try updated.write(toFile: targetPath, atomically: true, encoding: .utf8)
        }
    }

    private func performLeaksCheck(allowlistPath: String?, state: CaseState) throws {
        let driverState = try? state.driver?.state()
        guard let pid = state.session.pid ?? driverState?.pid else {
            return
        }
        let allowlist: LeaksAllowlist
        if let path = allowlistPath {
            allowlist = try LeaksAllowlist.load(from: path)
        } else {
            allowlist = config.leaksAllowlist
        }
        let output = try leaksRunner.runLeaks(pid: pid)
        state.lastLeaksOutput = output
        let eval = LeaksChecker.evaluate(output: output, allowlist: allowlist)
        if !eval.passed {
            throw StepFailureError.failed(
                expected: "zero unallowed memory leaks",
                actual: eval.failureSummary
            )
        }
    }

    private func captureEvidence(
        flowCase: ExpandedFlowCase,
        state: CaseState,
        failedIndex: Int,
        failedName: String,
        error: StepFailureError,
        memoryReport: MemoryGrowthReport?
    ) -> FailureEvidence {
        let tree = try? state.driver?.tree(window: nil)
        let appState = try? state.driver?.state()
        let snapshots = (try? state.driver?.snapshot(window: nil).snapshots) ?? []
        let appLog = try? String(contentsOfFile: state.session.logPath, encoding: .utf8)
        let sidecarDir = SidecarVerifier.resolveSidecarDirectory(
            explicitPath: nil,
            session: state.session,
            storage: flowCase.storage,
            driverState: appState,
            fs: fileSystem
        )
        let sidecarSummary = SidecarVerifier.dumpDirectorySummary(directory: sidecarDir, fs: fileSystem)
        return FailureEvidence(
            failedStepName: failedName,
            failedStepIndex: failedIndex,
            selector: error.selector,
            expected: error.expected,
            actual: error.actual,
            elementTree: tree,
            lastState: appState,
            snapshots: snapshots,
            appLog: appLog,
            sidecarSummary: sidecarSummary,
            leaksOutput: state.lastLeaksOutput,
            memorySamples: state.memorySamples,
            memoryReport: memoryReport,
            metrics: state.recordedMetrics
        )
    }
}
