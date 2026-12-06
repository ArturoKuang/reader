import Foundation

public enum CLICommand: Equatable, Sendable {
    case test(TestOptions)
    case hierarchy(HierarchyOptions)
    case help
}

public enum LeaksMode: String, Equatable, Sendable {
    /// Run `leaks` before every `stopApp` on every expanded case.
    case all
    /// Run `leaks` on the first expanded case of each distinct `(flow, format)` pair.
    case perFlow = "per-flow"
    /// Skip automatic `leaks` before `stopApp` (explicit `checkLeaks` steps still run).
    case off
}

public struct TestOptions: Equatable, Sendable {
    public var path: String
    public var includeTags: Set<String>
    public var excludeTags: Set<String>
    public var booksFilter: BooksFilter?
    public var storageModes: [StorageMode]?
    public var format: String?
    public var outputPath: String?
    public var appPath: String?
    public var manifestPath: String
    public var leaksAllowlistPath: String?
    public var runLeaks: Bool
    public var leaksMode: LeaksMode
    public var logDir: String?
    public var matrixPath: String?
    public var metricsOutputPath: String?
    public var jobs: Int

    public init(
        path: String,
        includeTags: Set<String> = [],
        excludeTags: Set<String> = [],
        booksFilter: BooksFilter? = nil,
        storageModes: [StorageMode]? = nil,
        format: String? = nil,
        outputPath: String? = nil,
        appPath: String? = nil,
        manifestPath: String = "testdata/corpus/manifest.json",
        leaksAllowlistPath: String? = "Tests/E2E/leaks-allowlist.txt",
        runLeaks: Bool = true,
        leaksMode: LeaksMode? = nil,
        logDir: String? = nil,
        matrixPath: String? = nil,
        metricsOutputPath: String? = nil,
        jobs: Int = 1
    ) {
        self.path = path
        self.includeTags = includeTags
        self.excludeTags = excludeTags
        self.booksFilter = booksFilter
        self.storageModes = storageModes
        self.format = format
        self.outputPath = outputPath
        self.appPath = appPath
        self.manifestPath = manifestPath
        self.leaksAllowlistPath = leaksAllowlistPath
        let resolvedMode = leaksMode ?? (runLeaks ? .all : .off)
        self.leaksMode = resolvedMode
        self.runLeaks = resolvedMode != .off
        self.logDir = logDir
        self.matrixPath = matrixPath
        self.metricsOutputPath = metricsOutputPath
        self.jobs = max(1, jobs)
    }
}

public struct HierarchyOptions: Equatable, Sendable {
    public var socketPath: String
    public var window: String?
    public var json: Bool

    public init(socketPath: String, window: String? = nil, json: Bool = false) {
        self.socketPath = socketPath
        self.window = window
        self.json = json
    }
}

public enum CLIError: Error, CustomStringConvertible, Equatable, Sendable {
    case invalidArguments(String)
    case fileNotFound(String)

    public var description: String {
        switch self {
        case .invalidArguments(let msg): return "Argument error: \(msg)"
        case .fileNotFound(let path): return "Path not found: \(path)"
        }
    }
}

public enum ReaderFlowCLI {
    public static let usageText = """
    Usage:
      reader-flow test <path> [options]
      reader-flow hierarchy --socket <path> [--window <title>] [--json]

    Test options:
      --include-tags <t1,t2>     Run only flows carrying at least one listed tag
      --exclude-tags <t1,t2>     Skip flows carrying any listed tag
      --books <filter>           Manifest filter (e.g. pdf,epub | tier:S | tag:text-layer | id:pdf-text-10p)
      --storage <m1,m2>          Storage modes (sidecar, fallback, vault)
      --format junit             Output format (junit)
      --output <path>            Write JUnit XML report to path
      --app <path>               Path to Debug Reader.app bundle
      --manifest <path>          Path to corpus manifest.json (default: testdata/corpus/manifest.json)
      --leaks-allowlist <path>   Path to leaks allowlist file (default: Tests/E2E/leaks-allowlist.txt)
      --leaks-mode <mode>        Leaks policy: all (default), per-flow, or off
      --no-leaks                 Skip automatic `leaks` check before stopApp (alias for --leaks-mode off)
      --log-dir <path>           Failure evidence directory (default: $READER_CHECK_LOG_DIR)
      --matrix <path>            Optional matrix.json path (spec §10)
      --metrics-output <path>    Write collected timing samples as JSONL (spec §7.8)
      --jobs <N>                 Max parallel isolated workers for non-growth/perf/soak flows (default: 1)
    """

    public static func parseArguments(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else { return .help }
        if sub == "-h" || sub == "--help" || sub == "help" { return .help }

        let rest = Array(args.dropFirst())
        switch sub {
        case "test":
            return .test(try parseTestOptions(rest))
        case "hierarchy":
            return .hierarchy(try parseHierarchyOptions(rest))
        default:
            throw CLIError.invalidArguments("Unknown subcommand '\(sub)' (expected 'test' or 'hierarchy')")
        }
    }

    public static func run(arguments: [String]) -> Int32 {
        do {
            let command = try parseArguments(arguments)
            switch command {
            case .help:
                print(usageText)
                return 0
            case .hierarchy(let opts):
                return try runHierarchy(opts)
            case .test(let opts):
                return try runTest(opts)
            }
        } catch {
            fputs("error: \(error)\n", stderr)
            return 2
        }
    }

    // MARK: - Subcommands

    private static func runHierarchy(_ opts: HierarchyOptions) throws -> Int32 {
        let driver = SocketE2EDriver(socketPath: opts.socketPath)
        let tree = try driver.tree(window: opts.window)
        if opts.json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(tree)
            if let str = String(data: data, encoding: .utf8) {
                print(str)
            }
        } else {
            print(SelectorMatcher.formatHierarchy(tree))
        }
        return 0
    }

    private static func runTest(_ opts: TestOptions) throws -> Int32 {
        let flowPaths = try discoverFlows(at: opts.path)
        guard !flowPaths.isEmpty else {
            fputs("error: no .yaml flow files found at \(opts.path)\n", stderr)
            return 2
        }

        // Parse every flow up front so syntax errors, unknown steps, and missing runFlow targets fail immediately.
        let flows = try flowPaths.map { try FlowParser.parseFile(at: $0) }
        for flow in flows {
            try FlowParser.validateIncludes(for: flow)
        }

        let manifest: CorpusManifest?
        if FileManager.default.fileExists(atPath: opts.manifestPath) {
            manifest = try CorpusManifest.load(from: opts.manifestPath)
        } else {
            manifest = nil
        }

        var cases = FlowExpander.expand(
            flows: flows,
            manifest: manifest,
            cliBooksFilter: opts.booksFilter,
            cliStorageModes: opts.storageModes,
            includeTags: opts.includeTags,
            excludeTags: opts.excludeTags
        )

        var coveredCells: [String] = []
        if let matrixPath = opts.matrixPath, FileManager.default.fileExists(atPath: matrixPath) {
            let matrix = try MatrixConfig.load(from: matrixPath)
            (cases, coveredCells) = applyMatrix(matrix, to: cases)
        }

        guard !cases.isEmpty else {
            fputs("error: no flow cases matched the filters\n", stderr)
            return 1
        }

        guard let appPath = opts.appPath ?? ProcessInfo.processInfo.environment["READER_E2E_APP"] else {
            throw CLIError.invalidArguments("Missing --app <path> (or READER_E2E_APP environment variable)")
        }

        let allowlist: LeaksAllowlist
        if let path = opts.leaksAllowlistPath, FileManager.default.fileExists(atPath: path) {
            allowlist = try LeaksAllowlist.load(from: path)
        } else {
            allowlist = LeaksAllowlist()
        }

        let launcher = IsolatedAppLauncher(
            appBundlePath: appPath,
            enableMallocStackLogging: opts.runLeaks
        )
        let runnerConfig = FlowRunnerConfiguration(
            runLeaksBeforeStop: opts.runLeaks,
            leaksAllowlist: allowlist,
            logDirectory: opts.logDir ?? ProcessInfo.processInfo.environment["READER_CHECK_LOG_DIR"]
        )

        let suiteStart = Date()
        let results = Self.executeCases(
            cases,
            jobs: opts.jobs,
            leaksMode: opts.leaksMode,
            launcher: launcher,
            config: runnerConfig
        )
        launcher.waitForPendingCleanups()
        let suite = SuiteRunResult(
            results: results,
            totalDurationSeconds: Date().timeIntervalSince(suiteStart),
            coveredCells: coveredCells
        )

        print(ConsoleReporter.formatSuiteSummary(suite))

        if opts.format?.lowercased() == "junit" || opts.outputPath != nil {
            let xml = JUnitReporter.render(suite)
            if let out = opts.outputPath {
                let outURL = URL(fileURLWithPath: out)
                try FileManager.default.createDirectory(
                    at: outURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try xml.write(to: outURL, atomically: true, encoding: .utf8)
            } else {
                print(xml)
            }
        }

        if let metricsPath = opts.metricsOutputPath, !metricsPath.isEmpty {
            try writeTimingSamples(suite: suite, to: metricsPath)
        }

        return suite.allPassed ? 0 : 1
    }

    public static func writeTimingSamples(suite: SuiteRunResult, to path: String) throws {
        let outURL = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: outURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for result in suite.results {
            for sample in result.collectedTimingSamples {
                data.append(try encoder.encode(sample))
                data.append(0x0A)
            }
        }
        try data.write(to: outURL, options: .atomic)
    }

    // MARK: - Helpers

    /// Tags that require exclusive CPU/memory measurement and therefore never overlap with parallel workers.
    private static let exclusiveTags: Set<String> = ["growth", "soak", "perf"]
    /// Tags that require strict 1-at-a-time host exclusivity (wall-clock timings or long soak loops).
    private static let strictlySerialTags: Set<String> = ["soak", "perf"]

    public static func isExclusiveCase(_ flowCase: ExpandedFlowCase) -> Bool {
        let tags = Set(flowCase.flow.header.tags.map { $0.lowercased() })
        return !tags.isDisjoint(with: exclusiveTags)
    }

    private static func isStrictlySerialCase(_ flowCase: ExpandedFlowCase) -> Bool {
        let tags = Set(flowCase.flow.header.tags.map { $0.lowercased() })
        return !tags.isDisjoint(with: strictlySerialTags)
    }

    private static func estimatedWorkWeight(_ flowCase: ExpandedFlowCase, runLeaks: Bool) -> Int {
        func stepWeight(_ steps: [FlowStep]) -> Int {
            var total = 0
            for step in steps {
                switch step.kind {
                case .repeatSteps(let times, _, _, _, let commands):
                    total += (times ?? 3) * max(1, stepWeight(commands))
                case .runFlow(_, let inlineSteps, _):
                    total += inlineSteps.map(stepWeight) ?? 4
                case .launchApp:
                    total += 4
                case .stopApp:
                    total += 2
                default:
                    total += 1
                }
            }
            return total
        }
        return stepWeight(flowCase.flow.steps) + (runLeaks ? 12 : 0)
    }

    /// Returns a per-case boolean array indicating whether automatic `leaks` checks run for each case.
    public static func leaksFlags(for cases: [ExpandedFlowCase], mode: LeaksMode) -> [Bool] {
        switch mode {
        case .all:
            return Array(repeating: true, count: cases.count)
        case .off:
            return Array(repeating: false, count: cases.count)
        case .perFlow:
            var seen: Set<String> = []
            return cases.map { item in
                let key = "\(item.flow.sourcePath)|\(item.book?.format.rawValue ?? "none")"
                return seen.insert(key).inserted
            }
        }
    }

    public static func executeCases(
        _ cases: [ExpandedFlowCase],
        jobs: Int,
        leaksMode: LeaksMode = .all,
        launcher: AppLauncher,
        config: FlowRunnerConfiguration,
        emit: @escaping @Sendable (String) -> Void = { print($0) }
    ) -> [FlowCaseResult] {
        let leaksPerCase = leaksFlags(for: cases, mode: leaksMode)
        let workerCount = max(1, jobs)
        if workerCount == 1 || cases.count <= 1 {
            return cases.enumerated().map { idx, flowCase in
                var caseConfig = config
                caseConfig.runLeaksBeforeStop = config.runLeaksBeforeStop && leaksPerCase[idx]
                let runner = FlowRunner(
                    launcher: launcher,
                    config: caseConfig,
                    onStepResult: { stepResult in
                        emit(ConsoleReporter.formatStep(stepResult))
                    }
                )
                emit(ConsoleReporter.formatCaseHeader(flowCase))
                return runner.runCase(flowCase)
            }
        }

        let indexed = Array(cases.enumerated())
        let parallelItems = indexed.filter { !isExclusiveCase($0.element) }
        let exclusiveItems = indexed.filter { isExclusiveCase($0.element) }
        let serialExclusiveItems = exclusiveItems.filter { isStrictlySerialCase($0.element) }
        let growthExclusiveItems = exclusiveItems.filter { !isStrictlySerialCase($0.element) }

        let storageLock = NSLock()
        let printLock = NSLock()
        var ordered = Array<FlowCaseResult?>(repeating: nil, count: cases.count)

        // Run strictly serial (soak/perf) cases 1-at-a-time on a quiet host.
        if !serialExclusiveItems.isEmpty {
            emit("Running \(serialExclusiveItems.count) exclusive (soak/perf) cases sequentially...")
            for item in serialExclusiveItems {
                var caseConfig = config
                caseConfig.runLeaksBeforeStop = config.runLeaksBeforeStop && leaksPerCase[item.offset]
                let runner = FlowRunner(
                    launcher: launcher,
                    config: caseConfig,
                    onStepResult: { stepResult in
                        emit(ConsoleReporter.formatStep(stepResult))
                    }
                )
                emit(ConsoleReporter.formatCaseHeader(item.element))
                let result = runner.runCase(item.element)
                ordered[item.offset] = result
            }
        }

        // Run isolated memory-growth cases in their own dedicated phase (never overlapping parallel workers).
        // Each growth process measures strictly its own per-process phys_footprint, so up to 3 isolated
        // format processes can execute concurrently without cross-process footprint contamination.
        if !growthExclusiveItems.isEmpty {
            let growthWorkers = min(workerCount, min(3, growthExclusiveItems.count))
            emit("Running \(growthExclusiveItems.count) isolated growth cases across \(growthWorkers) dedicated worker(s)...")
            let semaphore = DispatchSemaphore(value: growthWorkers)
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.reader.e2e.growth", attributes: .concurrent)
            for item in growthExclusiveItems {
                let runLeaks = config.runLeaksBeforeStop && leaksPerCase[item.offset]
                semaphore.wait()
                group.enter()
                queue.async {
                    defer {
                        semaphore.signal()
                        group.leave()
                    }
                    var caseConfig = config
                    caseConfig.runLeaksBeforeStop = runLeaks
                    var lines: [String] = [ConsoleReporter.formatCaseHeader(item.element)]
                    let runner = FlowRunner(
                        launcher: launcher,
                        config: caseConfig,
                        onStepResult: { stepResult in
                            lines.append(ConsoleReporter.formatStep(stepResult))
                        }
                    )
                    let result = runner.runCase(item.element)
                    storageLock.lock()
                    ordered[item.offset] = result
                    storageLock.unlock()

                    printLock.lock()
                    for line in lines {
                        emit(line)
                    }
                    printLock.unlock()
                }
            }
            group.wait()
        }

        if !parallelItems.isEmpty {
            let effectiveWorkers = min(workerCount, parallelItems.count)
            launcher.setAsyncCleanup(true)
            defer {
                launcher.setAsyncCleanup(false)
                launcher.waitForPendingCleanups()
            }
            // Longest-Processing-Time-First (LPT) ordering so heavy multi-step / leaks-checked flows
            // start immediately and short flows backfill the tail across parallel workers.
            let scheduledParallel = parallelItems.sorted { a, b in
                let wa = Self.estimatedWorkWeight(a.element, runLeaks: config.runLeaksBeforeStop && leaksPerCase[a.offset])
                let wb = Self.estimatedWorkWeight(b.element, runLeaks: config.runLeaksBeforeStop && leaksPerCase[b.offset])
                if wa != wb { return wa > wb }
                return a.offset < b.offset
            }
            emit("Running \(scheduledParallel.count) isolated E2E cases across \(effectiveWorkers) parallel workers (leaks=\(leaksMode.rawValue))...")
            let semaphore = DispatchSemaphore(value: effectiveWorkers)
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.reader.e2e.workers", attributes: .concurrent)

            for item in scheduledParallel {
                let runLeaks = config.runLeaksBeforeStop && leaksPerCase[item.offset]
                semaphore.wait()
                group.enter()
                queue.async {
                    defer {
                        semaphore.signal()
                        group.leave()
                    }
                    var caseConfig = config
                    caseConfig.runLeaksBeforeStop = runLeaks
                    var lines: [String] = [ConsoleReporter.formatCaseHeader(item.element)]
                    let runner = FlowRunner(
                        launcher: launcher,
                        config: caseConfig,
                        onStepResult: { stepResult in
                            lines.append(ConsoleReporter.formatStep(stepResult))
                        }
                    )
                    let result = runner.runCase(item.element)
                    storageLock.lock()
                    ordered[item.offset] = result
                    storageLock.unlock()

                    printLock.lock()
                    for line in lines {
                        emit(line)
                    }
                    printLock.unlock()
                }
            }
            group.wait()
        }

        return ordered.compactMap { $0 }
    }

    public static func discoverFlows(at path: String) throws -> [String] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            throw CLIError.fileNotFound(path)
        }
        if !isDir.boolValue {
            return [path]
        }
        var found: [String] = []
        func walk(_ dirPath: String) throws {
            let items = try fm.contentsOfDirectory(atPath: dirPath).sorted()
            for name in items {
                let full = URL(fileURLWithPath: dirPath).appendingPathComponent(name).path
                var childIsDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &childIsDir) else { continue }
                if childIsDir.boolValue {
                    // Shared subflows under `common/` are invoked via `runFlow`, not executed standalone.
                    if name == "common" { continue }
                    try walk(full)
                } else if name.hasSuffix(".yaml") || name.hasSuffix(".yml") {
                    found.append(full)
                }
            }
        }
        try walk(path)
        return found.sorted()
    }

    private static func applyMatrix(
        _ matrix: MatrixConfig,
        to cases: [ExpandedFlowCase]
    ) -> ([ExpandedFlowCase], [String]) {
        guard !matrix.cells.isEmpty else { return (cases, []) }
        var covered: Set<String> = []
        var updated: [ExpandedFlowCase] = []
        for item in cases {
            let matching = matrix.cells.filter { cell in
                let formatOK = cell.format == nil || cell.format == item.book?.format
                let storageOK = cell.storage == nil || cell.storage == item.storage
                return formatOK && storageOK
            }
            if matching.isEmpty {
                updated.append(item)
            } else {
                for cell in matching {
                    covered.insert(cell.id)
                    var copy = item
                    copy.appearance = cell.appearance ?? copy.appearance
                    copy.reduceMotion = cell.reduceMotion ?? copy.reduceMotion
                    updated.append(copy)
                }
            }
        }
        return (updated, covered.sorted())
    }

    private static func parseTestOptions(_ args: [String]) throws -> TestOptions {
        var path: String?
        var includeTags: Set<String> = []
        var excludeTags: Set<String> = []
        var booksFilter: BooksFilter?
        var storageModes: [StorageMode]?
        var format: String?
        var outputPath: String?
        var appPath: String?
        var manifestPath = "testdata/corpus/manifest.json"
        var leaksAllowlistPath: String? = "Tests/E2E/leaks-allowlist.txt"
        var leaksMode: LeaksMode = {
            if let raw = ProcessInfo.processInfo.environment["READER_E2E_LEAKS_MODE"],
               let parsed = LeaksMode(rawValue: raw.lowercased()) {
                return parsed
            }
            return .all
        }()
        var logDir: String?
        var matrixPath: String?
        var metricsOutputPath: String?
        var jobs: Int = {
            if let raw = ProcessInfo.processInfo.environment["READER_E2E_JOBS"],
               let parsed = Int(raw), parsed >= 1 {
                return parsed
            }
            return 1
        }()

        var i = 0
        func nextValue(_ flag: String) throws -> String {
            i += 1
            guard i < args.count else {
                throw CLIError.invalidArguments("Missing value after \(flag)")
            }
            return args[i]
        }

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--include-tags":
                let val = try nextValue(arg)
                for tag in val.split(separator: ",") {
                    let trimmed = tag.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { includeTags.insert(trimmed) }
                }
            case "--exclude-tags":
                let val = try nextValue(arg)
                for tag in val.split(separator: ",") {
                    let trimmed = tag.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { excludeTags.insert(trimmed) }
                }
            case "--books":
                let parsed = BooksFilter.parseCLIFilter(try nextValue(arg))
                booksFilter = booksFilter.map { $0.intersecting(parsed) } ?? parsed
            case "--storage":
                let raw = try nextValue(arg)
                let parsed = try raw.split(separator: ",").map { token -> StorageMode in
                    let trimmed = token.trimmingCharacters(in: .whitespaces)
                    guard let mode = StorageMode.parse(trimmed) else {
                        throw CLIError.invalidArguments("Unknown storage mode '\(trimmed)'")
                    }
                    return mode
                }
                storageModes = (storageModes ?? []) + parsed
            case "--format":
                format = try nextValue(arg)
            case "--output":
                outputPath = try nextValue(arg)
            case "--app":
                appPath = try nextValue(arg)
            case "--manifest":
                manifestPath = try nextValue(arg)
            case "--leaks-allowlist":
                leaksAllowlistPath = try nextValue(arg)
            case "--leaks-mode":
                let raw = try nextValue(arg).lowercased()
                guard let parsed = LeaksMode(rawValue: raw) else {
                    throw CLIError.invalidArguments("Invalid --leaks-mode '\(raw)' (expected all, per-flow, or off)")
                }
                leaksMode = parsed
            case "--no-leaks":
                leaksMode = .off
            case "--log-dir":
                logDir = try nextValue(arg)
            case "--matrix":
                matrixPath = try nextValue(arg)
            case "--metrics-output":
                metricsOutputPath = try nextValue(arg)
            case "--jobs":
                let raw = try nextValue(arg)
                guard let parsed = Int(raw), parsed >= 1 else {
                    throw CLIError.invalidArguments("Invalid --jobs value '\(raw)' (expected positive integer)")
                }
                jobs = parsed
            default:
                if arg.hasPrefix("-") {
                    throw CLIError.invalidArguments("Unknown option '\(arg)'")
                }
                if path == nil {
                    path = arg
                } else {
                    throw CLIError.invalidArguments("Unexpected extra positional argument '\(arg)'")
                }
            }
            i += 1
        }

        guard let flowPath = path else {
            throw CLIError.invalidArguments("Missing flow file or directory path for `reader-flow test <path>`")
        }

        return TestOptions(
            path: flowPath,
            includeTags: includeTags,
            excludeTags: excludeTags,
            booksFilter: booksFilter,
            storageModes: storageModes,
            format: format,
            outputPath: outputPath,
            appPath: appPath,
            manifestPath: manifestPath,
            leaksAllowlistPath: leaksAllowlistPath,
            runLeaks: leaksMode != .off,
            leaksMode: leaksMode,
            logDir: logDir,
            matrixPath: matrixPath,
            metricsOutputPath: metricsOutputPath,
            jobs: jobs
        )
    }

    private static func parseHierarchyOptions(_ args: [String]) throws -> HierarchyOptions {
        var socketPath: String? = ProcessInfo.processInfo.environment["READER_E2E_SOCKET"]
        var window: String?
        var json = false

        var i = 0
        func nextValue(_ flag: String) throws -> String {
            i += 1
            guard i < args.count else {
                throw CLIError.invalidArguments("Missing value after \(flag)")
            }
            return args[i]
        }

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--socket":
                socketPath = try nextValue(arg)
            case "--window":
                window = try nextValue(arg)
            case "--json":
                json = true
            default:
                throw CLIError.invalidArguments("Unknown option for hierarchy: '\(arg)'")
            }
            i += 1
        }

        guard let resolvedSocket = socketPath, !resolvedSocket.isEmpty else {
            throw CLIError.invalidArguments("Missing --socket <path> (or READER_E2E_SOCKET)")
        }
        return HierarchyOptions(socketPath: resolvedSocket, window: window, json: json)
    }
}
