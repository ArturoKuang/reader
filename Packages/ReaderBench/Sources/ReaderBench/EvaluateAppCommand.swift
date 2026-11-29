import Foundation
import ReaderBenchCore

func runEvaluateAppCommand(
    samplePaths: [String],
    rerunSamplePaths: [String],
    baselinePath: String?,
    historyPath: String?,
    logDirPath: String?,
    updateBaseline: Bool,
    noCompare: Bool,
    forceVM: Bool,
    writeReports: Bool,
    skipHistory: Bool,
    outputJSON: Bool,
    tier: String,
    repoRoot: URL,
    machine: MachineProfile,
    env: [String: String],
    gitCommit: String,
    isoTimestamp: String,
    appendHistory: (HistoryRecord, URL, MachineProfile, String?, [String: String]) -> Void,
    defaultLogDir: ([String: String]) -> URL
) throws -> Int32 {
    guard !samplePaths.isEmpty else {
        throw BenchFailure("evaluate-app requires at least one --samples <jsonl> path")
    }

    var initialSamples: [AppTimingSample] = []
    for path in samplePaths {
        let url = URL(fileURLWithPath: path)
        initialSamples.append(contentsOf: try AppTimingEvaluator.loadJSONL(from: url))
    }
    guard !initialSamples.isEmpty else {
        throw BenchFailure("No app timing samples found in: \(samplePaths.joined(separator: ", "))")
    }

    var rerunSamples: [AppTimingSample] = []
    for path in rerunSamplePaths {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            rerunSamples.append(contentsOf: try AppTimingEvaluator.loadJSONL(from: url))
        }
    }

    let isVM = forceVM || MachineProfile.isVirtualMachine(environment: env)
    let baselineURL = baselinePath.map { URL(fileURLWithPath: $0) }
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
    let appBaselines = existingBaseline?.appTimings ?? [:]
    let compareEnabled = !updateBaseline && !noCompare

    let report = AppTimingEvaluator.evaluate(
        initialSamples: initialSamples,
        rerunSamples: rerunSamples.isEmpty ? nil : rerunSamples,
        baselines: appBaselines,
        policy: policy,
        isVirtualMachine: isVM,
        compareEnabled: compareEnabled
    )

    let logRoot = logDirPath.map { URL(fileURLWithPath: $0) } ?? defaultLogDir(env)
    var failureDirs: [(String, URL)] = []

    if writeReports && !isVM {
        for item in report.evaluations where !item.effectivePassed {
            let dir = try FailureReportWriter.write(
                evaluation: item.evaluation,
                machine: machine,
                baseline: appBaselines[item.id],
                logRoot: logRoot,
                subdirectory: "perf"
            )
            failureDirs.append((item.id, dir))
        }
    }

    if updateBaseline {
        let aggs = AppTimingEvaluator.aggregate(samples: initialSamples)
        let (mergedApp, skippedVM) = AppTimingEvaluator.mergeBaselines(
            aggregates: aggs,
            existing: appBaselines,
            isVirtualMachine: isVM
        )
        if isVM {
            FileHandle.standardError.write(Data(
                "warning: running in a macOS VM (kern.hv_vmm_present == 1); refusing to write \(skippedVM.count) VM app-timing baseline(s) (spec §7.8)\n".utf8
            ))
        } else {
            let file = BaselineFile(
                machineKey: machine.key,
                machine: machine,
                recordedAt: isoTimestamp,
                gitCommit: gitCommit,
                thresholds: policy,
                benchmarks: existingBaseline?.benchmarks ?? [:],
                appTimings: mergedApp
            )
            try file.write(to: baselineURL)
            if !outputJSON {
                print("Updated baseline with \(aggs.count) app timing(s) -> \(baselineURL.path)")
            }
        }
    }

    if !skipHistory {
        let historyRecord = HistoryRecord(
            timestamp: isoTimestamp,
            gitCommit: gitCommit,
            machineKey: machine.key,
            tier: tier,
            passed: report.passed,
            results: report.evaluations.map(\.evaluation.finalResult)
        )
        appendHistory(historyRecord, repoRoot, machine, historyPath, env)
    }

    if outputJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(report)
        if let text = String(data: payload, encoding: .utf8) {
            print(text)
        }
    } else {
        printAppTimingTable(
            report: report,
            baselines: appBaselines,
            baselineURL: baselineURL,
            existingBaseline: existingBaseline,
            machine: machine,
            tier: tier,
            updateMode: updateBaseline,
            compareEnabled: compareEnabled,
            failureDirs: failureDirs
        )
    }

    return report.passed ? 0 : 1
}

private func printAppTimingTable(
    report: AppTimingEvaluationReport,
    baselines: [String: BaselineEntry],
    baselineURL: URL,
    existingBaseline: BaselineFile?,
    machine: MachineProfile,
    tier: String,
    updateMode: Bool,
    compareEnabled: Bool,
    failureDirs: [(String, URL)]
) {
    let vmNote = report.isVirtualMachine ? " [VM: trends only, never fails]" : ""
    print("ReaderAppPerf [\(machine.key)] tier=\(tier) metrics=\(report.evaluations.count)\(vmNote)")
    if let existingBaseline, compareEnabled, !(existingBaseline.appTimings ?? [:]).isEmpty {
        print("Baseline: \(baselineURL.path) (commit \(existingBaseline.gitCommit), recorded \(existingBaseline.recordedAt))")
    } else if updateMode {
        print("Mode: update-baseline (app) -> \(baselineURL.path)")
    } else if compareEnabled {
        print("Baseline: no appTimings for \(machine.key) (measuring against absolute budgets only)")
    }

    print(
        "\(appPadRight("State", 6)) \(appPadRight("Metric", 42)) " +
        "\(appPadLeft("p50(ms)", 9)) \(appPadLeft("p90(ms)", 9)) " +
        "\(appPadLeft("min(ms)", 9)) \(appPadLeft("max(ms)", 9)) " +
        "\(appPadLeft("vsBase", 9)) \(appPadLeft("N", 4))"
    )
    print(String(repeating: "-", count: 104))

    for item in report.evaluations {
        let eval = item.evaluation
        let m = eval.finalResult.metrics
        let status: String
        if item.vmExempt {
            status = "VM"
        } else if !eval.passed {
            status = "FAIL"
        } else if eval.recoveredOnRerun {
            status = "PASS*"
        } else if !eval.finalOutcome.hasBaseline {
            status = "NEW"
        } else {
            status = "PASS"
        }

        let deltaText: String
        if let base = baselines[item.id], base.wallP50Ms > 0 {
            let pct = ((m.wallP50Ms - base.wallP50Ms) / base.wallP50Ms) * 100.0
            deltaText = String(format: "%+.1f%%", pct)
        } else {
            deltaText = "n/a"
        }

        print(
            "\(appPadRight(status, 6)) \(appPadRight(item.id, 42)) " +
            "\(appPadLeft(String(format: "%.2f", m.wallP50Ms), 9)) " +
            "\(appPadLeft(String(format: "%.2f", m.wallP90Ms), 9)) " +
            "\(appPadLeft(String(format: "%.2f", m.wallMinMs), 9)) " +
            "\(appPadLeft(String(format: "%.2f", m.wallMaxMs), 9)) " +
            "\(appPadLeft(deltaText, 9)) " +
            "(\(appPadLeft(String(m.iterations), 2)))"
        )
    }

    let failedItems = report.evaluations.filter { !$0.effectivePassed }
    if !failedItems.isEmpty {
        print("")
        print("FAILED app timings (\(failedItems.count)):")
        for item in failedItems {
            for check in item.evaluation.finalOutcome.failures {
                print("  FAIL \(item.id) [\(check.dimension)]: \(check.reason)")
            }
            if let dir = failureDirs.first(where: { $0.0 == item.id })?.1 {
                print("  evidence: \(dir.path)")
            }
        }
    }
}

private func appPadRight(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

private func appPadLeft(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}
