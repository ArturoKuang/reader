import Foundation

/// Writes spec §8 failure evidence under `$READER_CHECK_LOG_DIR/<subdirectory>/<benchmark-id>/`.
public enum FailureReportWriter {
    public static func write(
        evaluation: EvaluatedBenchmark,
        machine: MachineProfile,
        baseline: BaselineEntry?,
        logRoot: URL,
        subdirectory: String = "bench"
    ) throws -> URL {
        let safeID = evaluation.id.replacingOccurrences(of: "/", with: "_")
        let dir = logRoot
            .appendingPathComponent(subdirectory, isDirectory: true)
            .appendingPathComponent(safeID, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var lines: [String] = []
        lines.append("benchmark: \(evaluation.id)")
        lines.append("family: \(evaluation.initial.family)")
        lines.append("tier: \(evaluation.initial.tier)")
        lines.append("input: \(evaluation.initial.input)")
        lines.append("machine: \(machine.key)")
        lines.append("status: FAIL (confirmed after automatic rerun)")
        lines.append("")
        lines.append("initial_run:")
        lines.append("  wall_p50_ms: \(evaluation.initial.metrics.wallP50Ms)")
        lines.append("  wall_p90_ms: \(evaluation.initial.metrics.wallP90Ms)")
        lines.append("  cpu_p50_ms: \(evaluation.initial.metrics.cpuP50Ms)")
        lines.append("  peak_memory_delta_bytes: \(evaluation.initial.metrics.peakMemoryDeltaBytes)")
        lines.append("  peak_memory_bytes: \(evaluation.initial.metrics.peakMemoryBytes)")
        lines.append("  allocation_count: \(evaluation.initial.metrics.allocationCount)")
        for check in evaluation.initialOutcome.failures {
            lines.append("  failed_check: [\(check.dimension)] \(check.reason)")
        }

        if let rerun = evaluation.rerun, let rerunOutcome = evaluation.rerunOutcome {
            lines.append("")
            lines.append("rerun:")
            lines.append("  wall_p50_ms: \(rerun.metrics.wallP50Ms)")
            lines.append("  wall_p90_ms: \(rerun.metrics.wallP90Ms)")
            lines.append("  cpu_p50_ms: \(rerun.metrics.cpuP50Ms)")
            lines.append("  peak_memory_delta_bytes: \(rerun.metrics.peakMemoryDeltaBytes)")
            lines.append("  peak_memory_bytes: \(rerun.metrics.peakMemoryBytes)")
            lines.append("  allocation_count: \(rerun.metrics.allocationCount)")
            for check in rerunOutcome.failures {
                lines.append("  failed_check: [\(check.dimension)] \(check.reason)")
            }
        }

        if let baseline {
            lines.append("")
            lines.append("baseline:")
            lines.append("  wall_p50_ms: \(baseline.wallP50Ms)")
            lines.append("  peak_memory_delta_bytes: \(baseline.peakMemoryDeltaBytes)")
            lines.append("  peak_memory_bytes: \(baseline.peakMemoryBytes)")
            lines.append("  allocation_count: \(baseline.allocationCount)")
            if let budget = baseline.budgetMs {
                lines.append("  budget_ms: \(budget)")
            }
        }

        let summaryURL = dir.appendingPathComponent("summary.txt")
        try (lines.joined(separator: "\n") + "\n").write(to: summaryURL, atomically: true, encoding: .utf8)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let metricsData = try encoder.encode(evaluation) + Data("\n".utf8)
        try metricsData.write(to: dir.appendingPathComponent("metrics.json"), options: .atomic)

        return dir
    }
}
