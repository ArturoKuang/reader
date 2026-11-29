import Foundation
import ReaderCore

public enum StepOutcomeStatus: String, Codable, Equatable, Sendable {
    case passed
    case failed
    case skipped
}

public struct StepRunResult: Codable, Equatable, Sendable {
    public var stepIndex: Int
    public var stepName: String
    public var detail: String
    public var status: StepOutcomeStatus
    public var durationSeconds: Double
    public var errorMessage: String?

    public init(
        stepIndex: Int,
        stepName: String,
        detail: String,
        status: StepOutcomeStatus,
        durationSeconds: Double,
        errorMessage: String? = nil
    ) {
        self.stepIndex = stepIndex
        self.stepName = stepName
        self.detail = detail
        self.status = status
        self.durationSeconds = durationSeconds
        self.errorMessage = errorMessage
    }
}

public struct FailureEvidence: Sendable {
    public var failedStepName: String
    public var failedStepIndex: Int
    public var selector: String?
    public var expected: String
    public var actual: String
    public var elementTree: ElementTreeResult?
    public var lastState: AppState?
    public var snapshots: [WindowSnapshot]
    public var appLog: String?
    public var sidecarSummary: String?
    public var leaksOutput: String?
    public var memorySamples: [MemorySample]
    public var memoryReport: MemoryGrowthReport?
    public var metrics: [String: MetricsSnapshot]

    public init(
        failedStepName: String,
        failedStepIndex: Int,
        selector: String? = nil,
        expected: String,
        actual: String,
        elementTree: ElementTreeResult? = nil,
        lastState: AppState? = nil,
        snapshots: [WindowSnapshot] = [],
        appLog: String? = nil,
        sidecarSummary: String? = nil,
        leaksOutput: String? = nil,
        memorySamples: [MemorySample] = [],
        memoryReport: MemoryGrowthReport? = nil,
        metrics: [String: MetricsSnapshot] = [:]
    ) {
        self.failedStepName = failedStepName
        self.failedStepIndex = failedStepIndex
        self.selector = selector
        self.expected = expected
        self.actual = actual
        self.elementTree = elementTree
        self.lastState = lastState
        self.snapshots = snapshots
        self.appLog = appLog
        self.sidecarSummary = sidecarSummary
        self.leaksOutput = leaksOutput
        self.memorySamples = memorySamples
        self.memoryReport = memoryReport
        self.metrics = metrics
    }
}

public struct RecordedTimingSample: Codable, Equatable, Sendable {
    public var name: String
    public var durationMs: Double
    public var timestamp: Double
    public var document: String?
    public var info: [String: String]?
    public var flow: String
    public var label: String
    public var bookId: String?
    public var bookFormat: String?
    public var bookTier: String?
    public var storage: String

    public init(
        name: String,
        durationMs: Double,
        timestamp: Double,
        document: String? = nil,
        info: [String: String]? = nil,
        flow: String,
        label: String,
        bookId: String? = nil,
        bookFormat: String? = nil,
        bookTier: String? = nil,
        storage: String
    ) {
        self.name = name
        self.durationMs = durationMs
        self.timestamp = timestamp
        self.document = document
        self.info = info
        self.flow = flow
        self.label = label
        self.bookId = bookId
        self.bookFormat = bookFormat
        self.bookTier = bookTier
        self.storage = storage
    }
}

public struct FlowCaseResult: Sendable {
    public var flowCase: ExpandedFlowCase
    public var passed: Bool
    public var durationSeconds: Double
    public var steps: [StepRunResult]
    public var errorMessage: String?
    public var evidencePath: String?
    public var failureEvidence: FailureEvidence?
    public var memorySamples: [MemorySample]
    public var memoryReport: MemoryGrowthReport?
    public var recordedMetrics: [String: MetricsSnapshot]
    public var collectedTimingSamples: [RecordedTimingSample]
    public var screenshots: [(name: String, snapshot: WindowSnapshot)]

    public init(
        flowCase: ExpandedFlowCase,
        passed: Bool,
        durationSeconds: Double,
        steps: [StepRunResult],
        errorMessage: String? = nil,
        evidencePath: String? = nil,
        failureEvidence: FailureEvidence? = nil,
        memorySamples: [MemorySample] = [],
        memoryReport: MemoryGrowthReport? = nil,
        recordedMetrics: [String: MetricsSnapshot] = [:],
        collectedTimingSamples: [RecordedTimingSample] = [],
        screenshots: [(name: String, snapshot: WindowSnapshot)] = []
    ) {
        self.flowCase = flowCase
        self.passed = passed
        self.durationSeconds = durationSeconds
        self.steps = steps
        self.errorMessage = errorMessage
        self.evidencePath = evidencePath
        self.failureEvidence = failureEvidence
        self.memorySamples = memorySamples
        self.memoryReport = memoryReport
        self.recordedMetrics = recordedMetrics
        self.collectedTimingSamples = collectedTimingSamples
        self.screenshots = screenshots
    }
}

public struct SuiteRunResult: Sendable {
    public var results: [FlowCaseResult]
    public var totalDurationSeconds: Double
    public var coveredCells: [String]

    public init(results: [FlowCaseResult], totalDurationSeconds: Double, coveredCells: [String] = []) {
        self.results = results
        self.totalDurationSeconds = totalDurationSeconds
        self.coveredCells = coveredCells
    }

    public var passedCount: Int { results.filter(\.passed).count }
    public var failedCount: Int { results.filter { !$0.passed }.count }
    public var allPassed: Bool { results.allSatisfy(\.passed) }
}

// MARK: - Maestro-style Console Formatter

public enum ConsoleReporter {
    public static func formatCaseHeader(_ flowCase: ExpandedFlowCase) -> String {
        "▶ \(flowCase.displayName)"
    }

    public static func formatStep(_ result: StepRunResult) -> String {
        let mark: String
        switch result.status {
        case .passed: mark = "✓"
        case .failed: mark = "✗"
        case .skipped: mark = "○"
        }
        let timing = formatDuration(result.durationSeconds)
        let suffix = result.detail.isEmpty ? "" : " \(result.detail)"
        var line = "  \(mark) \(result.stepName)\(suffix) (\(timing))"
        if let err = result.errorMessage {
            line += "\n      \(err)"
        }
        return line
    }

    public static func formatSuiteSummary(_ suite: SuiteRunResult) -> String {
        var lines: [String] = []
        lines.append("")
        let status = suite.allPassed ? "PASSED" : "FAILED"
        lines.append(
            "Flow suite \(status): \(suite.passedCount)/\(suite.results.count) passed, \(suite.failedCount) failed (\(formatDuration(suite.totalDurationSeconds)))"
        )
        for result in suite.results where !result.passed {
            let evidence = result.evidencePath.map { " -> \($0)" } ?? ""
            lines.append("  ✗ \(result.flowCase.displayName): \(result.errorMessage ?? "failed")\(evidence)")
        }
        if !suite.coveredCells.isEmpty {
            lines.append("Matrix cells covered: \(suite.coveredCells.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatDuration(_ seconds: Double) -> String {
        if seconds < 1.0 {
            return String(format: "%.0fms", seconds * 1000.0)
        }
        return String(format: "%.2fs", seconds)
    }
}

// MARK: - Failure Evidence Bundle Writer (spec §8 & §7.5.6)

public enum FailureBundleWriter {
    public static func write(
        baseLogDir: String,
        flowCase: ExpandedFlowCase,
        evidence: FailureEvidence
    ) throws -> String {
        let fm = FileManager.default
        let slug = flowCase.slug
        let dirURL = URL(fileURLWithPath: baseLogDir)
            .appendingPathComponent("e2e")
            .appendingPathComponent(slug.flow)
            .appendingPathComponent(slug.book)
            .appendingPathComponent(slug.storage)
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // 1. summary.txt (spec §8)
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        var summaryLines: [String] = [
            "flow: \(flowCase.flow.header.name ?? slug.flow)",
            "flow_file: \(flowCase.flow.sourcePath)",
            "book_id: \(flowCase.book?.id ?? "none")",
            "book_format: \(flowCase.book?.format.rawValue ?? "none")",
            "storage_mode: \(flowCase.storage.rawValue)",
            "os: macOS \(osVersion)",
            "step_index: \(evidence.failedStepIndex + 1)",
            "step: \(evidence.failedStepName)",
        ]
        if let selector = evidence.selector {
            summaryLines.append("selector: \(selector)")
        }
        summaryLines.append("expected: \(evidence.expected)")
        summaryLines.append("actual: \(evidence.actual)")
        try (summaryLines.joined(separator: "\n") + "\n").write(
            to: dirURL.appendingPathComponent("summary.txt"),
            atomically: true,
            encoding: .utf8
        )

        // 2. element-tree.json & element-tree.txt
        if let tree = evidence.elementTree {
            try encoder.encode(tree).write(to: dirURL.appendingPathComponent("element-tree.json"))
            try SelectorMatcher.formatHierarchy(tree).write(
                to: dirURL.appendingPathComponent("element-tree.txt"),
                atomically: true,
                encoding: .utf8
            )
        }

        // 3. last-state.json
        if let state = evidence.lastState {
            try encoder.encode(state).write(to: dirURL.appendingPathComponent("last-state.json"))
        }

        // 4. window snapshots
        for (idx, snap) in evidence.snapshots.enumerated() {
            if let pngData = Data(base64Encoded: snap.pngBase64) {
                let fileName = "window-\(idx + 1).png"
                try pngData.write(to: dirURL.appendingPathComponent(fileName))
            }
        }

        // 5. app.log
        if let log = evidence.appLog {
            try log.write(to: dirURL.appendingPathComponent("app.log"), atomically: true, encoding: .utf8)
        }

        // 6. sidecar-diff.txt
        if let sidecar = evidence.sidecarSummary {
            try sidecar.write(to: dirURL.appendingPathComponent("sidecar-diff.txt"), atomically: true, encoding: .utf8)
        }

        // 7. leaks.txt
        if let leaks = evidence.leaksOutput {
            try leaks.write(to: dirURL.appendingPathComponent("leaks.txt"), atomically: true, encoding: .utf8)
        }

        // 8. memory-series.json
        if !evidence.memorySamples.isEmpty || evidence.memoryReport != nil {
            struct MemoryBundle: Encodable {
                var samples: [MemorySample]
                var report: MemoryGrowthReport?
            }
            let bundle = MemoryBundle(samples: evidence.memorySamples, report: evidence.memoryReport)
            try encoder.encode(bundle).write(to: dirURL.appendingPathComponent("memory-series.json"))
        }

        // 9. metrics.json
        if !evidence.metrics.isEmpty {
            try encoder.encode(evidence.metrics).write(to: dirURL.appendingPathComponent("metrics.json"))
        }

        return dirURL.path
    }
}

// MARK: - JUnit XML Writer (spec §7.5.6)

public enum JUnitReporter {
    public static func render(_ suite: SuiteRunResult, suiteName: String = "reader-flow") -> String {
        let totalTests = suite.results.count
        let failures = suite.failedCount
        let totalTime = String(format: "%.3f", suite.totalDurationSeconds)

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(
            #"<testsuites name="\#(escapeXML(suiteName))" tests="\#(totalTests)" failures="\#(failures)" time="\#(totalTime)">"#
        )
        lines.append(
            #"  <testsuite name="\#(escapeXML(suiteName))" tests="\#(totalTests)" failures="\#(failures)" time="\#(totalTime)">"#
        )

        for result in suite.results {
            let className = result.flowCase.slug.flow
            let caseName = result.flowCase.displayName
            let time = String(format: "%.3f", result.durationSeconds)
            if result.passed {
                lines.append(
                    #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(caseName))" time="\#(time)" />"#
                )
            } else {
                let message = result.errorMessage ?? "Flow failed"
                var body = message
                if let path = result.evidencePath {
                    body += "\nEvidence: \(path)"
                }
                lines.append(
                    #"    <testcase classname="\#(escapeXML(className))" name="\#(escapeXML(caseName))" time="\#(time)">"#
                )
                lines.append(
                    #"      <failure message="\#(escapeXML(message))">\#(escapeXML(body))</failure>"#
                )
                lines.append("    </testcase>")
            }
        }

        lines.append("  </testsuite>")
        lines.append("</testsuites>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
