import Foundation

public struct BaselineEntry: Codable, Equatable, Sendable {
    public var family: String
    public var tier: String
    public var input: String
    public var wallP50Ms: Double
    public var wallP90Ms: Double
    public var cpuP50Ms: Double
    public var peakMemoryBytes: UInt64
    public var peakMemoryDeltaBytes: UInt64
    public var allocationCount: UInt64
    public var allocatedBytes: UInt64
    public var iterations: Int
    public var budgetMs: Double?

    public init(
        family: String,
        tier: String,
        input: String,
        wallP50Ms: Double,
        wallP90Ms: Double,
        cpuP50Ms: Double,
        peakMemoryBytes: UInt64,
        peakMemoryDeltaBytes: UInt64,
        allocationCount: UInt64,
        allocatedBytes: UInt64,
        iterations: Int,
        budgetMs: Double? = nil
    ) {
        self.family = family
        self.tier = tier
        self.input = input
        self.wallP50Ms = wallP50Ms
        self.wallP90Ms = wallP90Ms
        self.cpuP50Ms = cpuP50Ms
        self.peakMemoryBytes = peakMemoryBytes
        self.peakMemoryDeltaBytes = peakMemoryDeltaBytes
        self.allocationCount = allocationCount
        self.allocatedBytes = allocatedBytes
        self.iterations = iterations
        self.budgetMs = budgetMs
    }

    public init(from result: BenchResult, budgetMs: Double? = nil) {
        self.family = result.family
        self.tier = result.tier
        self.input = result.input
        self.wallP50Ms = result.metrics.wallP50Ms
        self.wallP90Ms = result.metrics.wallP90Ms
        self.cpuP50Ms = result.metrics.cpuP50Ms
        self.peakMemoryBytes = result.metrics.peakMemoryBytes
        self.peakMemoryDeltaBytes = result.metrics.peakMemoryDeltaBytes
        self.allocationCount = result.metrics.allocationCount
        self.allocatedBytes = result.metrics.allocatedBytes
        self.iterations = result.metrics.iterations
        self.budgetMs = budgetMs ?? AbsoluteBudgets.defaultsMs[result.id]
    }
}

public struct BaselineFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var machineKey: String
    public var machine: MachineProfile
    public var recordedAt: String
    public var gitCommit: String
    public var thresholds: ThresholdPolicy
    public var benchmarks: [String: BaselineEntry]
    public var appTimings: [String: BaselineEntry]?

    public init(
        schemaVersion: Int = 1,
        machineKey: String,
        machine: MachineProfile,
        recordedAt: String,
        gitCommit: String,
        thresholds: ThresholdPolicy = .specDefault,
        benchmarks: [String: BaselineEntry],
        appTimings: [String: BaselineEntry]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.machineKey = machineKey
        self.machine = machine
        self.recordedAt = recordedAt
        self.gitCommit = gitCommit
        self.thresholds = thresholds
        self.benchmarks = benchmarks
        self.appTimings = appTimings
    }

    public static func load(from url: URL) throws -> BaselineFile {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(BaselineFile.self, from: data)
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self) + Data("\n".utf8)
        try data.write(to: url, options: .atomic)
    }
}

public struct HistoryRecord: Codable, Equatable, Sendable {
    public var timestamp: String
    public var gitCommit: String
    public var machineKey: String
    public var tier: String
    public var passed: Bool
    public var results: [BenchResult]

    public init(
        timestamp: String,
        gitCommit: String,
        machineKey: String,
        tier: String,
        passed: Bool,
        results: [BenchResult]
    ) {
        self.timestamp = timestamp
        self.gitCommit = gitCommit
        self.machineKey = machineKey
        self.tier = tier
        self.passed = passed
        self.results = results
    }
}

public struct TrendSummary: Equatable, Sendable {
    public var id: String
    public var runCount: Int
    public var firstWallP50Ms: Double
    public var latestWallP50Ms: Double
    public var minWallP50Ms: Double
    public var maxWallP50Ms: Double
    public var latestPeakMemoryDeltaBytes: UInt64
    public var latestAllocationCount: UInt64

    public var wallDriftPercent: Double {
        guard firstWallP50Ms > 0 else { return 0 }
        return ((latestWallP50Ms - firstWallP50Ms) / firstWallP50Ms) * 100.0
    }
}

public enum HistoryStore {
    public static func append(_ record: HistoryRecord, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = try encoder.encode(record) + Data("\n".utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url, options: .atomic)
        }
    }

    public static func load(from url: URL) throws -> [HistoryRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let text = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        var records: [HistoryRecord] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let record = try? decoder.decode(HistoryRecord.self, from: Data(trimmed.utf8)) {
                records.append(record)
            }
        }
        return records
    }

    public static func summarize(
        records: [HistoryRecord],
        machineKey: String? = nil,
        limit: Int? = nil
    ) -> [TrendSummary] {
        var filtered = records
        if let machineKey {
            filtered = filtered.filter { $0.machineKey == machineKey }
        }
        if let limit, limit > 0, filtered.count > limit {
            filtered = Array(filtered.suffix(limit))
        }

        var series: [String: [BenchMetrics]] = [:]
        for record in filtered {
            for result in record.results {
                series[result.id, default: []].append(result.metrics)
            }
        }

        return series.keys.sorted().compactMap { id -> TrendSummary? in
            guard let samples = series[id], let first = samples.first, let last = samples.last else {
                return nil
            }
            let walls = samples.map(\.wallP50Ms)
            return TrendSummary(
                id: id,
                runCount: samples.count,
                firstWallP50Ms: first.wallP50Ms,
                latestWallP50Ms: last.wallP50Ms,
                minWallP50Ms: walls.min() ?? last.wallP50Ms,
                maxWallP50Ms: walls.max() ?? last.wallP50Ms,
                latestPeakMemoryDeltaBytes: last.peakMemoryDeltaBytes,
                latestAllocationCount: last.allocationCount
            )
        }
    }

    public static func formatReport(
        summaries: [TrendSummary],
        machineKey: String,
        sourcePath: String
    ) -> String {
        guard !summaries.isEmpty else {
            return "No performance history found for \(machineKey) in \(sourcePath)."
        }
        let core = summaries.filter { !$0.id.hasPrefix("app.") }
        let app = summaries.filter { $0.id.hasPrefix("app.") }
        var sections: [String] = []
        sections.append("Performance trends for \(machineKey) (\(sourcePath)):")
        if !core.isEmpty {
            sections.append(formatTable(title: app.isEmpty ? nil : "Core benchmarks:", items: core, showMemoryAndAllocs: true))
        }
        if !app.isEmpty {
            sections.append(formatTable(title: "App timings:", items: app, showMemoryAndAllocs: false))
        }
        return sections.joined(separator: "\n")
    }

    private static func formatTable(title: String?, items: [TrendSummary], showMemoryAndAllocs: Bool) -> String {
        var lines: [String] = []
        if let title {
            lines.append("")
            lines.append(title)
        }
        if showMemoryAndAllocs {
            lines.append(
                "\(padRight("Benchmark", 38)) \(padLeft("Runs", 4)) \(padLeft("First(ms)", 10)) " +
                "\(padLeft("Last(ms)", 10)) \(padLeft("Min..Max", 14)) \(padLeft("Drift", 8)) " +
                "\(padLeft("MemΔ(MB)", 10)) \(padLeft("Allocs", 10))"
            )
            lines.append(String(repeating: "-", count: 112))
            for item in items {
                let rangeText = String(format: "%.1f..%.1f", item.minWallP50Ms, item.maxWallP50Ms)
                let driftText = String(format: "%+.1f%%", item.wallDriftPercent)
                let memMB = Double(item.latestPeakMemoryDeltaBytes) / (1024.0 * 1024.0)
                lines.append(
                    "\(padRight(item.id, 38)) \(padLeft(String(item.runCount), 4)) " +
                    "\(padLeft(String(format: "%.2f", item.firstWallP50Ms), 10)) " +
                    "\(padLeft(String(format: "%.2f", item.latestWallP50Ms), 10)) " +
                    "\(padLeft(rangeText, 14)) \(padLeft(driftText, 8)) " +
                    "\(padLeft(String(format: "%.2f", memMB), 10)) " +
                    "\(padLeft(String(item.latestAllocationCount), 10))"
                )
            }
        } else {
            lines.append(
                "\(padRight("Interval", 42)) \(padLeft("Runs", 4)) \(padLeft("First(ms)", 10)) " +
                "\(padLeft("Last(ms)", 10)) \(padLeft("Min..Max", 16)) \(padLeft("Drift", 8))"
            )
            lines.append(String(repeating: "-", count: 96))
            for item in items {
                let rangeText = String(format: "%.1f..%.1f", item.minWallP50Ms, item.maxWallP50Ms)
                let driftText = String(format: "%+.1f%%", item.wallDriftPercent)
                lines.append(
                    "\(padRight(item.id, 42)) \(padLeft(String(item.runCount), 4)) " +
                    "\(padLeft(String(format: "%.2f", item.firstWallP50Ms), 10)) " +
                    "\(padLeft(String(format: "%.2f", item.latestWallP50Ms), 10)) " +
                    "\(padLeft(rangeText, 16)) \(padLeft(driftText, 8))"
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func padRight(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    private static func padLeft(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}
