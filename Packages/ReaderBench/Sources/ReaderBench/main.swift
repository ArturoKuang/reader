import Darwin
import Foundation
import ReaderBenchCore
import ReaderCore
import ReaderTestSupport

private let usageText = """
usage: reader-bench [command] [options]

Commands:
  run              Run core benchmarks and compare against baseline (default)
  update-baseline  Run benchmarks and write perf/baselines/<machine-key>.json
  evaluate-app     Aggregate & compare app timing JSONL samples against baseline
  report           Print performance trends from history JSONL
  machine-key      Print the detected machine key
  list             List benchmark IDs for the chosen tier
  select-changed   Print benchmark families selected by changed files

Options:
  --repo <dir>           Repository root (default: auto-detected from cwd)
  --corpus-dir <dir>     Override $READER_CORPUS_DIR
  --tier <L|S>           Corpus tier to run (default: L)
  --all                  Run all PR-eligible benchmarks for the tier
  --full                 Include full-run-only multi-minute stress cases (e.g. 2,000-entry reanchor on 5 MB EPUB / 50k Markdown)
  --only <filter>        Run benchmarks whose id or family matches <filter> (repeatable, comma-separated)
  --changed-files <csv>  Select benchmarks via source-file map for comma-separated repo-relative paths
  --changed-file <path>  Add one changed file for source-file map selection (repeatable)
  --include-300mb        Include the 300 MB PDF fingerprint benchmark
  --samples <path>       App-timing JSONL file for `evaluate-app` (repeatable)
  --rerun-samples <path> Rerun app-timing JSONL file for `evaluate-app` (repeatable)
  --is-vm                Treat host as a macOS VM (never fail or save VM baselines)
  --write-reports        Write spec §8 failure reports under `<log-dir>/perf/<case>/` in `evaluate-app`
  --no-history           Do not append to history JSONL in `evaluate-app` (useful for pass 1 before rerun)
  --baseline <path>      Override baseline JSON path
  --history <path>       Append run history to this JSONL path
  --log-dir <path>       Directory for spec §8 failure reports (default: $READER_CHECK_LOG_DIR or $TMPDIR/reader-check)
  --no-compare           Measure and print results without failing on baseline regressions
  --require-idle         Fail if the machine load average exceeds the idle threshold
  --limit <N>            Maximum recent runs to include in `report`
  --machine-key <key>    Filter `report` by machine key
  --json                 Print machine-readable JSON summary to stdout
  -h, --help             Show this help
"""

private struct CLIOptions {
    var command = "run"
    var repoPath: String?
    var corpusDir: String?
    var tier = "L"
    var runAll = false
    var includeFullOnly = false
    var onlyFilters: [String] = []
    var changedFiles: [String] = []
    var include300MB = false
    var baselinePath: String?
    var historyPath: String?
    var logDirPath: String?
    var noCompare = false
    var requireIdle = false
    var reportLimit: Int?
    var reportMachineKey: String?
    var outputJSON = false
    var samplePaths: [String] = []
    var rerunSamplePaths: [String] = []
    var updateAppBaseline = false
    var forceVM = false
    var writeReports = false
    var skipHistory = false
}

private func parseCLI(_ args: [String]) throws -> CLIOptions {
    var opts = CLIOptions()
    var i = 0
    if let first = args.first, !first.hasPrefix("-") {
        let known = ["run", "update-baseline", "evaluate-app", "report", "machine-key", "list", "select-changed"]
        if known.contains(first) {
            opts.command = first
            i = 1
        }
    }

    func nextValue(_ flag: String) throws -> String {
        i += 1
        guard i < args.count else {
            throw BenchFailure("\(flag) requires a value")
        }
        return args[i]
    }

    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            print(usageText)
            exit(0)
        case "--repo":
            opts.repoPath = try nextValue(arg)
        case "--corpus-dir":
            opts.corpusDir = try nextValue(arg)
        case "--tier":
            opts.tier = try nextValue(arg).uppercased()
            guard opts.tier == "L" || opts.tier == "S" else {
                throw BenchFailure("--tier must be L or S (got '\(opts.tier)')")
            }
        case "--all":
            opts.runAll = true
        case "--full":
            opts.includeFullOnly = true
            opts.runAll = true
        case "--only":
            let raw = try nextValue(arg)
            opts.onlyFilters.append(contentsOf: raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
        case "--changed-files":
            let raw = try nextValue(arg)
            opts.changedFiles.append(contentsOf: raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
        case "--changed-file":
            opts.changedFiles.append(try nextValue(arg))
        case "--include-300mb":
            opts.include300MB = true
        case "--baseline":
            opts.baselinePath = try nextValue(arg)
        case "--history":
            opts.historyPath = try nextValue(arg)
        case "--log-dir":
            opts.logDirPath = try nextValue(arg)
        case "--no-compare":
            opts.noCompare = true
        case "--require-idle":
            opts.requireIdle = true
        case "--limit":
            let raw = try nextValue(arg)
            guard let n = Int(raw), n > 0 else { throw BenchFailure("--limit must be a positive integer") }
            opts.reportLimit = n
        case "--machine-key":
            opts.reportMachineKey = try nextValue(arg)
        case "--samples":
            opts.samplePaths.append(try nextValue(arg))
        case "--rerun-samples":
            opts.rerunSamplePaths.append(try nextValue(arg))
        case "--is-vm":
            opts.forceVM = true
        case "--write-reports":
            opts.writeReports = true
        case "--no-history":
            opts.skipHistory = true
        case "--json":
            opts.outputJSON = true
        case "--update-baseline":
            if opts.command == "evaluate-app" {
                opts.updateAppBaseline = true
            } else {
                opts.command = "update-baseline"
            }
        case "--report":
            opts.command = "report"
        default:
            throw BenchFailure("Unknown option: \(arg)")
        }
        i += 1
    }
    return opts
}

private func resolveRepoRoot(_ explicit: String?) throws -> URL {
    if let explicit {
        return URL(fileURLWithPath: explicit).standardizedFileURL
    }
    if let found = CorpusManifest.findRepoRoot() {
        return found
    }
    throw BenchFailure("Could not locate repository root (testdata/corpus/manifest.json). Pass --repo <dir>.")
}

private func currentGitCommit(repoRoot: URL) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repoRoot.path, "rev-parse", "--short", "HEAD"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do {
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
    } catch {}
    return "unknown"
}

private func isoTimestampNow() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: Date())
}

private func selectCases(allCases: [BenchmarkCase], options: CLIOptions) -> [BenchmarkCase] {
    var selected = allCases
    if !options.onlyFilters.isEmpty {
        let filters = options.onlyFilters.filter { !$0.isEmpty }
        selected = selected.filter { item in
            filters.contains { filter in
                item.id == filter
                    || item.family.rawValue == filter
                    || item.id.hasPrefix(filter + ".")
                    || item.id.contains(filter)
            }
        }
        // When filtering by broad family (e.g. --only reanchor.apply), exclude fullOnly unless --full
        // or the filter explicitly matches the fullOnly case's exact id or suffix (e.g. epub-400ch-5mb.2000).
        if !options.includeFullOnly {
            selected = selected.filter { item in
                !item.fullOnly || filters.contains { item.id == $0 || ($0.contains(".") && item.id.contains($0) && $0 != item.family.rawValue) }
            }
        }
    } else {
        if !options.includeFullOnly {
            selected = selected.filter { !$0.fullOnly }
        }
        if !options.runAll && !options.changedFiles.isEmpty {
            let families = Set(BenchmarkSourceMap.families(for: options.changedFiles))
            if !families.isEmpty {
                selected = selected.filter { families.contains($0.family) }
            }
        }
    }
    return selected
}

private func defaultLogDir(env: [String: String]) -> URL {
    if let explicit = env["READER_CHECK_LOG_DIR"], !explicit.isEmpty {
        return URL(fileURLWithPath: explicit).standardizedFileURL
    }
    let tmp = (env["TMPDIR"] ?? "/tmp").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let prefix = tmp.isEmpty ? "/tmp" : "/\(tmp)"
    return URL(fileURLWithPath: prefix).appendingPathComponent("reader-check", isDirectory: true)
}

private func appendHistoryDestinations(
    record: HistoryRecord,
    repoRoot: URL,
    machine: MachineProfile,
    explicitHistoryPath: String?,
    env: [String: String]
) {
    var targets: [URL] = []
    if let explicitHistoryPath, !explicitHistoryPath.isEmpty {
        targets.append(URL(fileURLWithPath: explicitHistoryPath))
    } else if let ciLog = env["READER_CHECK_LOG_DIR"], !ciLog.isEmpty {
        targets.append(
            URL(fileURLWithPath: ciLog)
                .appendingPathComponent("perf", isDirectory: true)
                .appendingPathComponent(machine.historyFileName)
        )
    } else {
        targets.append(
            repoRoot
                .appendingPathComponent("perf/history", isDirectory: true)
                .appendingPathComponent(machine.historyFileName)
        )
    }

    let home = FileManager.default.homeDirectoryForCurrentUser
    let qaDir = home.appendingPathComponent("qa-artifacts", isDirectory: true)
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: qaDir.path, isDirectory: &isDir),
       isDir.boolValue,
       FileManager.default.isWritableFile(atPath: qaDir.path) {
        let qaFile = qaDir.appendingPathComponent("perf-history.jsonl")
        if !targets.contains(qaFile) {
            targets.append(qaFile)
        }
    }

    for target in targets {
        do {
            try HistoryStore.append(record, to: target)
        } catch {
            FileHandle.standardError.write(Data("warning: could not append history to \(target.path): \(error)\n".utf8))
        }
    }
}

private func padRight(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

private func padLeft(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}

private func formatRow(_ eval: EvaluatedBenchmark, baseline: BaselineEntry?) -> String {
    let m = eval.finalResult.metrics
    let status: String
    if !eval.passed {
        status = "FAIL"
    } else if eval.recoveredOnRerun {
        status = "PASS*"
    } else if !eval.finalOutcome.hasBaseline {
        status = "NEW"
    } else {
        status = "PASS"
    }
    let deltaText: String
    if let baseline, baseline.wallP50Ms > 0 {
        let pct = ((m.wallP50Ms - baseline.wallP50Ms) / baseline.wallP50Ms) * 100.0
        deltaText = String(format: "%+.1f%%", pct)
    } else {
        deltaText = "n/a"
    }
    let memMB = Double(m.peakMemoryDeltaBytes) / (1024.0 * 1024.0)
    return "\(padRight(status, 5)) \(padRight(eval.id, 38)) " +
        "\(padLeft(String(format: "%.2f", m.wallP50Ms), 8)) " +
        "\(padLeft(String(format: "%.2f", m.wallP90Ms), 8)) " +
        "\(padLeft(String(format: "%.2f", m.cpuP50Ms), 8)) " +
        "\(padLeft(deltaText, 8)) " +
        "\(padLeft(String(format: "%.2f", memMB), 7)) " +
        "\(padLeft(String(m.allocationCount), 10)) " +
        "(\(padLeft(String(m.iterations), 2)))"
}

private func main() throws {
    let options = try parseCLI(Array(CommandLine.arguments.dropFirst()))
    let env = ProcessInfo.processInfo.environment
    let machine = MachineProfile.current(environment: env)

    if options.command == "machine-key" {
        print(machine.key)
        return
    }

    if options.command == "select-changed" {
        let families = BenchmarkSourceMap.families(for: options.changedFiles)
        for family in families {
            print(family.rawValue)
        }
        return
    }

    let repoRoot = try resolveRepoRoot(options.repoPath)

    if options.command == "evaluate-app" {
        let code = try runEvaluateAppCommand(
            samplePaths: options.samplePaths,
            rerunSamplePaths: options.rerunSamplePaths,
            baselinePath: options.baselinePath,
            historyPath: options.historyPath,
            logDirPath: options.logDirPath,
            updateBaseline: options.updateAppBaseline,
            noCompare: options.noCompare,
            forceVM: options.forceVM,
            writeReports: options.writeReports,
            skipHistory: options.skipHistory,
            outputJSON: options.outputJSON,
            tier: options.tier,
            repoRoot: repoRoot,
            machine: machine,
            env: env,
            gitCommit: currentGitCommit(repoRoot: repoRoot),
            isoTimestamp: isoTimestampNow(),
            appendHistory: appendHistoryDestinations,
            defaultLogDir: defaultLogDir
        )
        if code != 0 {
            exit(code)
        }
        return
    }

    if options.command == "report" {
        let targetKey = options.reportMachineKey ?? machine.key
        let historyURL: URL
        if let explicit = options.historyPath {
            historyURL = URL(fileURLWithPath: explicit)
        } else {
            let repoHistory = repoRoot.appendingPathComponent("perf/history/\(targetKey).jsonl")
            let qaHistory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("qa-artifacts/perf-history.jsonl")
            if FileManager.default.fileExists(atPath: repoHistory.path) {
                historyURL = repoHistory
            } else if FileManager.default.fileExists(atPath: qaHistory.path) {
                historyURL = qaHistory
            } else {
                historyURL = repoHistory
            }
        }
        let records = try HistoryStore.load(from: historyURL)
        let summaries = HistoryStore.summarize(records: records, machineKey: targetKey, limit: options.reportLimit)
        print(HistoryStore.formatReport(summaries: summaries, machineKey: targetKey, sourcePath: historyURL.path))
        return
    }

    let scratchRoot = FileManager.default.temporaryDirectory
        .resolvingSymlinksInPath()
        .appendingPathComponent("reader-bench-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratchRoot) }

    let generatedRoot = options.corpusDir.map { URL(fileURLWithPath: $0) }
    let fixtures = try CorpusBenchFixtures(repoRoot: repoRoot, generatedRoot: generatedRoot, scratchRoot: scratchRoot)
    let allCases = CoreBenchmarks.cases(tier: options.tier, fixtures: fixtures, include300MB: options.include300MB)

    if options.command == "list" {
        for item in allCases {
            print("\(item.id)\t\(item.family.rawValue)\t\(item.tier)\t\(item.input)")
        }
        return
    }

    let selected = selectCases(allCases: allCases, options: options)
    guard !selected.isEmpty else {
        throw BenchFailure("No benchmarks matched the requested filter.")
    }

    let lockPath = (env["TMPDIR"] ?? "/tmp") + "/reader-bench.lock"
    let _lock = try BenchLock.acquire(at: lockPath, wait: true)
    _ = _lock

    let idle = IdleChecker.check(logicalCPUs: machine.logicalCPUs)
    if !idle.isIdle {
        let msg = "warning: machine is not idle before benchmarking: \(idle.summary)"
        if options.requireIdle {
            throw BenchFailure(msg)
        }
        FileHandle.standardError.write(Data((msg + "\n").utf8))
    }

    let baselineURL = options.baselinePath.map { URL(fileURLWithPath: $0) }
        ?? repoRoot.appendingPathComponent(machine.baselineRelativePath)
    let existingBaseline: BaselineFile?
    if FileManager.default.fileExists(atPath: baselineURL.path) {
        let loaded = try BaselineFile.load(from: baselineURL)
        if loaded.machineKey != machine.key {
            FileHandle.standardError.write(Data(
                "warning: baseline machine key '\(loaded.machineKey)' does not match current host '\(machine.key)'; skipping baseline comparison\n".utf8
            ))
            existingBaseline = nil
        } else {
            existingBaseline = loaded
        }
    } else {
        existingBaseline = nil
    }

    let policy = existingBaseline?.thresholds ?? .specDefault
    let isUpdateMode = (options.command == "update-baseline")
    let compareEnabled = !isUpdateMode && !options.noCompare
    let logRoot = options.logDirPath.map { URL(fileURLWithPath: $0) } ?? defaultLogDir(env: env)

    if !options.outputJSON {
        print("ReaderBench [\(machine.key)] tier=\(options.tier) benchmarks=\(selected.count) (\(idle.summary))")
        if let existingBaseline, compareEnabled {
            print("Baseline: \(baselineURL.path) (commit \(existingBaseline.gitCommit), recorded \(existingBaseline.recordedAt))")
        } else if isUpdateMode {
            print("Mode: update-baseline -> \(baselineURL.path)")
        } else if compareEnabled {
            print("Baseline: none for \(machine.key) (measuring against absolute budgets only)")
        }
        print(
            "\(padRight("State", 5)) \(padRight("Benchmark", 38)) " +
            "\(padLeft("p50(ms)", 8)) \(padLeft("p90(ms)", 8)) \(padLeft("cpu(ms)", 8)) " +
            "\(padLeft("vsBase", 8)) \(padLeft("MemΔMB", 7)) \(padLeft("Allocs", 10)) \(padLeft("Iter", 4))"
        )
        print(String(repeating: "-", count: 108))
    }

    var evaluations: [EvaluatedBenchmark] = []
    evaluations.reserveCapacity(selected.count)
    var failureDirs: [(String, URL)] = []

    for item in selected {
        let runnerBody = try item.prepare(fixtures)
        let guardSnapshot: BookHashGuard? = fixtures.touchedBookURLs.isEmpty
            ? nil
            : try BookHashGuard.snapshot(books: fixtures.touchedBookURLs)

        let baselineEntry = compareEnabled ? existingBaseline?.benchmarks[item.id] : nil
        let evaluation: EvaluatedBenchmark
        if compareEnabled {
            evaluation = try BenchComparator.runWithRerunOnce(
                id: item.id,
                baseline: baselineEntry,
                kind: .coreBench,
                policy: policy,
                onRerun: { firstOutcome in
                    if !options.outputJSON {
                        let reasons = firstOutcome.failures.map(\.reason).joined(separator: "; ")
                        print("  [RERUN] \(item.id) crossed threshold on attempt 1 (\(reasons)) — rerunning once...")
                    }
                },
                execute: {
                    let metrics = try BenchRunner.measure(config: item.config, body: runnerBody)
                    return BenchResult(id: item.id, family: item.family.rawValue, tier: item.tier, input: item.input, metrics: metrics)
                }
            )
        } else {
            let metrics = try BenchRunner.measure(config: item.config, body: runnerBody)
            let result = BenchResult(id: item.id, family: item.family.rawValue, tier: item.tier, input: item.input, metrics: metrics)
            let outcome = ComparisonOutcome(id: item.id, passed: true, hasBaseline: baselineEntry != nil, checks: [])
            evaluation = EvaluatedBenchmark(
                id: item.id,
                initial: result,
                initialOutcome: outcome,
                passed: true,
                recoveredOnRerun: false
            )
        }

        if let guardSnapshot {
            try guardSnapshot.verify()
        }

        evaluations.append(evaluation)

        if !options.outputJSON {
            print(formatRow(evaluation, baseline: baselineEntry))
        }

        if !evaluation.passed {
            let dir = try FailureReportWriter.write(
                evaluation: evaluation,
                machine: machine,
                baseline: baselineEntry,
                logRoot: logRoot
            )
            failureDirs.append((evaluation.id, dir))
        }
    }

    let gitCommit = currentGitCommit(repoRoot: repoRoot)
    let now = isoTimestampNow()
    let allPassed = evaluations.allSatisfy(\.passed)

    if isUpdateMode {
        var merged = existingBaseline?.benchmarks ?? [:]
        for eval in evaluations {
            let existingBudget = merged[eval.id]?.budgetMs
            let measuredWall = eval.finalResult.metrics.wallP50Ms
            var budget = existingBudget ?? AbsoluteBudgets.defaultsMs[eval.id]
            // Spec §7.8: "The first full runs set their final values." If current main exceeds a
            // starting target ceiling, calibrate the baseline ceiling above the measured value
            // while reporting the gap clearly.
            if existingBudget == nil, let defaultCeiling = budget, measuredWall > defaultCeiling {
                let calibrated = (ceil((measuredWall * 1.35) / 500.0)) * 500.0
                budget = calibrated
                if !options.outputJSON {
                    print(String(
                        format: "  [BUDGET] %@: measured %.2f ms exceeds starting target %.1f ms; calibrated baseline budget to %.1f ms",
                        eval.id, measuredWall, defaultCeiling, calibrated
                    ))
                }
            }
            merged[eval.id] = BaselineEntry(from: eval.finalResult, budgetMs: budget)
        }
        let file = BaselineFile(
            machineKey: machine.key,
            machine: machine,
            recordedAt: now,
            gitCommit: gitCommit,
            thresholds: policy,
            benchmarks: merged,
            appTimings: existingBaseline?.appTimings
        )
        try file.write(to: baselineURL)
        if !options.outputJSON {
            print("Updated baseline with \(evaluations.count) benchmark(s) -> \(baselineURL.path)")
        }
    }

    let historyRecord = HistoryRecord(
        timestamp: now,
        gitCommit: gitCommit,
        machineKey: machine.key,
        tier: options.tier,
        passed: allPassed,
        results: evaluations.map(\.finalResult)
    )
    appendHistoryDestinations(
        record: historyRecord,
        repoRoot: repoRoot,
        machine: machine,
        explicitHistoryPath: options.historyPath,
        env: env
    )

    if options.outputJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(evaluations)
        if let text = String(data: payload, encoding: .utf8) {
            print(text)
        }
    } else if !failureDirs.isEmpty {
        print("")
        print("FAILED benchmarks (\(failureDirs.count)):")
        for (id, dir) in failureDirs {
            if let eval = evaluations.first(where: { $0.id == id }) {
                for check in eval.finalOutcome.failures {
                    print("  FAIL \(id) [\(check.dimension)]: \(check.reason)")
                }
            }
            print("  evidence: \(dir.path)")
        }
    }

    if !allPassed {
        exit(1)
    }
}

do {
    try main()
} catch {
    FileHandle.standardError.write(Data("reader-bench: \(error)\n".utf8))
    exit(1)
}
