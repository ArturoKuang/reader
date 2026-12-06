import Foundation

// MARK: - C9.2: Leaks Allowlist & Output Parsing

public struct LeaksAllowlistRule: Equatable, Sendable {
    public var pattern: String
    public var isRegex: Bool
    public var reason: String
    public var minSizeBytes: Int?
    public var maxSizeBytes: Int?
    public var maxCount: Int?
    public var requiredTypes: [String]

    public init(
        pattern: String,
        isRegex: Bool = false,
        reason: String = "",
        minSizeBytes: Int? = nil,
        maxSizeBytes: Int? = nil,
        maxCount: Int? = nil,
        requiredTypes: [String] = []
    ) {
        self.pattern = pattern
        self.isRegex = isRegex
        self.reason = reason
        self.minSizeBytes = minSizeBytes
        self.maxSizeBytes = maxSizeBytes
        self.maxCount = maxCount
        self.requiredTypes = requiredTypes
    }

    public func matches(_ text: String) -> Bool {
        if isRegex {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                return false
            }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, options: [], range: range) != nil
        }
        return text.contains(pattern)
    }

    public func matchesRequiredType(_ summary: String) -> Bool {
        guard !requiredTypes.isEmpty else { return true }
        return requiredTypes.contains { typeName in
            let escaped = NSRegularExpression.escapedPattern(for: typeName)
            guard let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])", options: []) else {
                return false
            }
            let range = NSRange(summary.startIndex..<summary.endIndex, in: summary)
            return regex.firstMatch(in: summary, options: [], range: range) != nil
        }
    }

    func hasReaderFrameBelowMatch(in normalizedFrames: [String]) -> Bool {
        guard let matchIndex = normalizedFrames.lastIndex(where: { matches($0) && !ReaderFrame.isReaderCode($0) }) else {
            return false
        }
        return normalizedFrames[matchIndex...].contains(where: ReaderFrame.isReaderCode)
    }

    public func matches(_ record: LeakRecord) -> Bool {
        if LeaksChecker.isReaderFrame(record.summary) {
            return false
        }
        if minSizeBytes != nil || maxSizeBytes != nil {
            guard let size = record.sizeBytes else { return false }
            if let minSizeBytes, size < minSizeBytes { return false }
            if let maxSizeBytes, size > maxSizeBytes { return false }
        }
        if !matchesRequiredType(record.summary) {
            return false
        }

        let normalizedFrames = LeaksChecker.normalizedRootToLeafFrames(record.frames)
        if let matchIndex = normalizedFrames.lastIndex(where: { matches($0) && !ReaderFrame.isReaderCode($0) }) {
            // Allow Apple framework allocations triggered from Reader (e.g. main.swift:9 -> AppKit,
            // or Reader -> DCSCopyTextDefinition), but reject any leak where Reader code appears
            // at or deeper (closer to the allocation) than the allowlisted framework frame.
            return !normalizedFrames[matchIndex...].contains(where: ReaderFrame.isReaderCode)
        }
        if matches(record.summary) {
            // Summary-only match fails closed if any non-entry stack frame belongs to Reader.
            return !normalizedFrames.contains(where: ReaderFrame.isReaderCode)
        }
        return false
    }
}

public struct LeaksAllowlist: Equatable, Sendable {
    public var rules: [LeaksAllowlistRule]

    public init(rules: [LeaksAllowlistRule] = []) {
        self.rules = rules
    }

    public static func load(from path: String) throws -> LeaksAllowlist {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        return parse(content)
    }

    /// Parses allowlist entries. Each non-empty, non-comment line has the form:
    ///   `<substring-or-re:regex> [min_size=<B>,max_size=<B>,max_count=<N>] # <reason>`
    public static func parse(_ text: String) -> LeaksAllowlist {
        var rules: [LeaksAllowlistRule] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            var patternPart: String
            let reasonPart: String
            if let hashRange = trimmed.range(of: " # ") {
                patternPart = String(trimmed[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                reasonPart = String(trimmed[hashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                patternPart = trimmed
                reasonPart = ""
            }
            guard !patternPart.isEmpty else { continue }

            var minSizeBytes: Int?
            var maxSizeBytes: Int?
            var maxCount: Int?
            var requiredTypes: [String] = []
            if patternPart.hasSuffix("]"),
               let bracketStart = patternPart.range(of: " [", options: .backwards) {
                let optionsBody = String(patternPart[bracketStart.upperBound..<patternPart.index(before: patternPart.endIndex)])
                let parsed = parseRuleOptions(optionsBody)
                if parsed.isValid {
                    minSizeBytes = parsed.minSizeBytes
                    maxSizeBytes = parsed.maxSizeBytes
                    maxCount = parsed.maxCount
                    requiredTypes = parsed.requiredTypes
                    patternPart = String(patternPart[..<bracketStart.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
            }
            guard !patternPart.isEmpty else { continue }

            if patternPart.hasPrefix("re:") {
                let expr = String(patternPart.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !expr.isEmpty {
                    rules.append(LeaksAllowlistRule(pattern: expr, isRegex: true, reason: reasonPart, minSizeBytes: minSizeBytes, maxSizeBytes: maxSizeBytes, maxCount: maxCount, requiredTypes: requiredTypes))
                }
            } else {
                rules.append(LeaksAllowlistRule(pattern: patternPart, isRegex: false, reason: reasonPart, minSizeBytes: minSizeBytes, maxSizeBytes: maxSizeBytes, maxCount: maxCount, requiredTypes: requiredTypes))
            }
        }
        return LeaksAllowlist(rules: rules)
    }

    private static func parseRuleOptions(_ body: String) -> (isValid: Bool, minSizeBytes: Int?, maxSizeBytes: Int?, maxCount: Int?, requiredTypes: [String]) {
        let pairs = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !pairs.isEmpty else { return (false, nil, nil, nil, []) }
        var minSize: Int?, maxSize: Int?, maxCount: Int?
        var requiredTypes: [String] = []
        for pair in pairs {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { return (false, nil, nil, nil, []) }
            switch parts[0] {
            case "min_size":
                guard let value = Int(parts[1]), value >= 0 else { return (false, nil, nil, nil, []) }
                minSize = value
            case "max_size":
                guard let value = Int(parts[1]), value >= 0 else { return (false, nil, nil, nil, []) }
                maxSize = value
            case "max_count":
                guard let value = Int(parts[1]), value >= 0 else { return (false, nil, nil, nil, []) }
                maxCount = value
            case "type":
                let types = parts[1].split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !types.isEmpty else { return (false, nil, nil, nil, []) }
                requiredTypes.append(contentsOf: types)
            default: return (false, nil, nil, nil, [])
            }
        }
        return (true, minSize, maxSize, maxCount, requiredTypes)
    }

    /// A rule never hides a leak that Reader's own code allocated.
    ///
    /// - No Reader frame in the stack (process entry frames aside): any rule may match.
    /// - Reader frames present: only a rule that names an Apple *frame* may match, and every Reader
    ///   frame must sit above it (a caller, e.g. Reader -> DCSCopyTextDefinition -> DictionaryServices
    ///   cache). A Reader frame between that Apple frame and the allocation, or a rule that only
    ///   matches the summary line (CATransition, QuartzCore zone), fails the run.
    public func matchingRule(for record: LeakRecord) -> LeaksAllowlistRule? {
        let normalizedFrames = LeaksChecker.normalizedRootToLeafFrames(record.frames)
        let taintedByReaderBelowApple = rules.contains { $0.hasReaderFrameBelowMatch(in: normalizedFrames) }
        return rules.first { rule in
            if taintedByReaderBelowApple && rule.requiredTypes.isEmpty {
                return false
            }
            return rule.matches(record)
        }
    }
}

/// Recognizes stack frames that belong to Reader's own modules in `leaks` output.
public enum ReaderFrame {
    /// Process entry frames every main-thread stack passes through (`main.swift`, the debug dylib
    /// entry point, the run loop's `autoreleasepool` wrapper). They are not where a leak is made.
    private static let entrySymbols = ["main.swift", "__debug_main_executable_dylib_entry_point", "autoreleasepool<"]

    /// `0x10519434c (Reader.debug.dylib) symbol` (leaks --list), `0x100004200 Reader symbol`, or
    /// `2   ReaderCore   0x... symbol` (STACK OF ... INSTANCES).
    private static let moduleRegex = try? NSRegularExpression(
        pattern: #"^(?:0x[0-9a-fA-F]+\s+\(([^)]+)\)|0x[0-9a-fA-F]+\s+(\S+)|\d+\s+(\S+)\s+0x)"#
    )

    public static func module(of frame: String) -> String? {
        let text = frame.trimmingCharacters(in: .whitespaces)
        guard let regex = moduleRegex,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) else {
            return nil
        }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: text) { return String(text[range]) }
        }
        return nil
    }

    public static func isReaderModule(_ module: String) -> Bool {
        // Reader, Reader.debug.dylib, ReaderCore, ReaderSync, ReaderKokoro, ReaderCore_<hash>_PackageProduct,
        // and the bundle-id form com.reader.Reader.*. Case-sensitive so Apple's "ScreenReader" never matches.
        module.hasPrefix("Reader") || module.hasPrefix("com.reader.")
    }

    /// `Call stack:` lines list `start` first; `STACK OF` blocks can list the allocation first.
    public static func outermostFirst(_ frames: [String]) -> [String] {
        guard let first = frames.first, let last = frames.last, frames.count > 1 else { return frames }
        let isStart: (String) -> Bool = { $0.contains(" start") && !$0.contains("_start") }
        return isStart(last) && !isStart(first) ? frames.reversed() : frames
    }

    public static func isReaderCode(_ frame: String) -> Bool {
        guard let module = module(of: frame), isReaderModule(module) else { return false }
        return !entrySymbols.contains { frame.contains($0) }
    }
}

public struct LeakRecord: Equatable, Sendable {
    public var address: String?
    public var sizeBytes: Int?
    public var instanceCount: Int
    public var summary: String
    public var frames: [String]

    public init(
        address: String? = nil,
        sizeBytes: Int? = nil,
        instanceCount: Int = 1,
        summary: String,
        frames: [String] = []
    ) {
        self.address = address
        self.sizeBytes = sizeBytes
        self.instanceCount = max(1, instanceCount)
        self.summary = summary
        self.frames = frames
    }
}

public struct LeaksEvaluation: Equatable, Sendable {
    public var reportedLeakCount: Int
    public var reportedLeakedBytes: Int
    public var summaryFound: Bool
    public var allowed: [LeakRecord]
    public var unallowed: [LeakRecord]
    public var rawOutput: String

    public init(
        reportedLeakCount: Int,
        reportedLeakedBytes: Int,
        summaryFound: Bool = true,
        allowed: [LeakRecord],
        unallowed: [LeakRecord],
        rawOutput: String
    ) {
        self.reportedLeakCount = reportedLeakCount
        self.reportedLeakedBytes = reportedLeakedBytes
        self.summaryFound = summaryFound
        self.allowed = allowed
        self.unallowed = unallowed
        self.rawOutput = rawOutput
    }

    public var passed: Bool {
        if !summaryFound { return false }
        if !unallowed.isEmpty { return false }
        let allowedInstances = allowed.reduce(0) { $0 + $1.instanceCount }
        if reportedLeakCount > allowedInstances { return false }
        return true
    }

    public var failureSummary: String {
        if passed { return "No unallowed leaks detected." }
        if !summaryFound {
            let preview = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)
            return "leaks did not produce a valid summary line (failed closed): \(preview)"
        }
        if unallowed.isEmpty && reportedLeakCount > 0 {
            return "leaks reported \(reportedLeakCount) leak(s) (\(reportedLeakedBytes) bytes) that could not be matched to allowlist."
        }
        let samples = unallowed.prefix(5).map { rec in
            let topFrame = rec.frames.first.map { " @ \($0)" } ?? ""
            return "  - \(rec.summary)\(topFrame)"
        }
        return "Found \(unallowed.count) unallowed leak(s) (\(reportedLeakedBytes) total bytes):\n" + samples.joined(separator: "\n")
    }
}

public enum LeaksChecker {
    private static let summaryRegex = try? NSRegularExpression(
        pattern: #"(\d+)\s+leaks?\s+for\s+(\d+)\s+total\s+leaked\s+bytes"#,
        options: [.caseInsensitive]
    )
    private static let leakLineRegex = try? NSRegularExpression(
        pattern: #"Leak:\s*(0x[0-9a-fA-F]+)\s+size=(\d+)\s*(.*)"#,
        options: []
    )
    private static let stackHeaderRegex = try? NSRegularExpression(
        pattern: #"STACK OF\s+(\d+)\s+INSTANCE.*:\s*(.*)"#,
        options: []
    )
    /// Matches Reader's own app/package module or binary frames (never Apple symbols like CGPDFReader).
    private static let readerFrameRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:com\.reader\.Reader|(?:Reader|ReaderCore|ReaderSync|ReaderKokoro)(?:\.debug\.dylib)?)(?=$|[\s.):])"#,
        options: []
    )
    private static let rootFrameRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:start|main|_pthread_start|thread_start|start_wqthread|_pthread_wqthread)(?=$|[\s+(])"#,
        options: []
    )
    private static let allocatorLeafRegex = try? NSRegularExpression(
        pattern: #"(?:_malloc\b|_calloc\b|_realloc\b|malloc_zone_|_Block_copy\b|operator new|_CFRuntimeCreateInstance\b|\+\[NSObject new\]|class_createInstance|swift_allocObject|swift_slowAlloc)"#,
        options: []
    )

    public static func isReaderFrame(_ text: String) -> Bool {
        guard let regex = readerFrameRegex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    public static func containsReaderFrame(_ record: LeakRecord) -> Bool {
        isReaderFrame(record.summary) || record.frames.contains(where: isReaderFrame)
    }

    /// Normalizes stack frames to root-to-leaf order (`leaks --list` emits root-to-leaf;
    /// grouped `STACK OF` output and some synthetic stacks are leaf-to-root).
    static func normalizedRootToLeafFrames(_ frames: [String]) -> [String] {
        guard frames.count > 1, let first = frames.first, let last = frames.last else {
            return frames
        }
        let firstIsRoot = matches(rootFrameRegex, in: first)
        let lastIsRoot = matches(rootFrameRegex, in: last)
        let firstIsLeaf = matches(allocatorLeafRegex, in: first)
        let lastIsLeaf = matches(allocatorLeafRegex, in: last)
        if (lastIsRoot && !firstIsRoot) || (firstIsLeaf && !lastIsLeaf) {
            return Array(frames.reversed())
        }
        return frames
    }

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    public static func evaluate(output: String, allowlist: LeaksAllowlist) -> LeaksEvaluation {
        let (summaryFound, reportedCount, reportedBytes) = parseTotals(output)
        let records = parseRecords(output)

        var allowed: [LeakRecord] = []
        var unallowed: [LeakRecord] = []
        var ruleUseCounts: [Int: Int] = [:]
        for record in records {
            let normalizedFrames = normalizedRootToLeafFrames(record.frames)
            let taintedByReaderBelowApple = allowlist.rules.contains { $0.hasReaderFrameBelowMatch(in: normalizedFrames) }
            var matchedIndex: Int?
            for (idx, rule) in allowlist.rules.enumerated() {
                if taintedByReaderBelowApple && rule.requiredTypes.isEmpty {
                    continue
                }
                guard rule.matches(record) else { continue }
                if let maxCount = rule.maxCount {
                    let used = ruleUseCounts[idx, default: 0]
                    if used + record.instanceCount > maxCount {
                        continue
                    }
                }
                matchedIndex = idx
                break
            }
            if let idx = matchedIndex {
                ruleUseCounts[idx, default: 0] += record.instanceCount
                allowed.append(record)
            } else {
                unallowed.append(record)
            }
        }
        return LeaksEvaluation(
            reportedLeakCount: reportedCount,
            reportedLeakedBytes: reportedBytes,
            summaryFound: summaryFound,
            allowed: allowed,
            unallowed: unallowed,
            rawOutput: output
        )
    }

    private static func parseTotals(_ output: String) -> (Bool, Int, Int) {
        guard let regex = summaryRegex else { return (false, 0, 0) }
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        guard let match = regex.firstMatch(in: output, options: [], range: range),
              let countRange = Range(match.range(at: 1), in: output),
              let bytesRange = Range(match.range(at: 2), in: output),
              let count = Int(output[countRange]),
              let bytes = Int(output[bytesRange]) else {
            return (false, 0, 0)
        }
        return (true, count, bytes)
    }

    private static func parseRecords(_ output: String) -> [LeakRecord] {
        var records: [LeakRecord] = []
        var current: LeakRecord?
        let lines = output.components(separatedBy: .newlines)

        func flush() {
            if let item = current {
                records.append(item)
                current = nil
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            if trimmed.hasPrefix("Binary Images:") {
                flush()
                break
            }

            if let regex = leakLineRegex,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) {
                flush()
                let addr = Range(match.range(at: 1), in: trimmed).map { String(trimmed[$0]) }
                let size = Range(match.range(at: 2), in: trimmed).flatMap { Int(trimmed[$0]) }
                current = LeakRecord(address: addr, sizeBytes: size, summary: trimmed, frames: [])
                continue
            }

            if let regex = stackHeaderRegex,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) {
                flush()
                let count = Range(match.range(at: 1), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 1
                current = LeakRecord(instanceCount: count, summary: trimmed, frames: [])
                continue
            }

            if trimmed.hasPrefix("Call stack:") {
                let inlineFrames = trimmed
                    .dropFirst("Call stack:".count)
                    .split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if current != nil {
                    current?.frames.append(contentsOf: inlineFrames)
                } else if !inlineFrames.isEmpty {
                    current = LeakRecord(summary: inlineFrames.first ?? trimmed, frames: inlineFrames)
                }
                continue
            }

            // Indented stack frames under STACK OF ... (e.g. "2   com.apple.AppKit  0x... -[NSView ...]")
            if current != nil, isStackFrameLine(trimmed) {
                current?.frames.append(trimmed)
            }
        }
        flush()
        return records
    }

    private static func isStackFrameLine(_ line: String) -> Bool {
        if line.hasPrefix("Process ") || line.hasPrefix("Report Version:") || line.hasPrefix("=====") {
            return false
        }
        if line.contains("leaks for") && line.contains("total leaked bytes") {
            return false
        }
        if let first = line.first, first.isNumber {
            return line.contains("0x") || line.contains(" ")
        }
        if line.hasPrefix("0x") {
            return !line.contains(" - ")
        }
        if line.contains(" + ") {
            return true
        }
        return false
    }
}

public protocol LeaksRunning: Sendable {
    func runLeaks(pid: Int32) throws -> String
}

public struct ProcessLeaksRunner: LeaksRunning {
    public init() {}

    public func runLeaks(pid: Int32) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/leaks")
        process.arguments = ["--list", String(pid)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - C9.3: Memory Growth Evaluator

public struct MemorySample: Codable, Equatable, Sendable {
    public var cycle: Int
    public var label: String?
    public var timestamp: Double
    public var processes: [ProcessFootprint]
    public var domNodeCount: Int?
    public var highlightElementCount: Int?

    public init(
        cycle: Int,
        label: String? = nil,
        timestamp: Double = 0,
        processes: [ProcessFootprint],
        domNodeCount: Int? = nil,
        highlightElementCount: Int? = nil
    ) {
        self.cycle = cycle
        self.label = label
        self.timestamp = timestamp
        self.processes = processes
        self.domNodeCount = domNodeCount
        self.highlightElementCount = highlightElementCount
    }
}

public struct MemoryGrowthThresholds: Codable, Equatable, Sendable {
    public var warmupCycles: Int
    public var maxSlopeMBPerCycle: Double
    public var maxTotalGrowthMB: Double

    public static let `default` = MemoryGrowthThresholds(
        warmupCycles: 3,
        maxSlopeMBPerCycle: 0.5,
        maxTotalGrowthMB: 25.0
    )

    public init(
        warmupCycles: Int = 3,
        maxSlopeMBPerCycle: Double = 0.5,
        maxTotalGrowthMB: Double = 25.0
    ) {
        self.warmupCycles = warmupCycles
        self.maxSlopeMBPerCycle = maxSlopeMBPerCycle
        self.maxTotalGrowthMB = maxTotalGrowthMB
    }
}

public struct ProcessGrowthResult: Codable, Equatable, Sendable {
    public var processKey: String
    public var pid: Int32
    public var name: String
    public var totalSamples: Int
    public var evaluatedSamples: Int
    public var slopeMBPerCycle: Double
    public var totalGrowthMB: Double
    public var initialMB: Double
    public var finalMB: Double
    public var passed: Bool
    public var failureReasons: [String]

    public init(
        processKey: String,
        pid: Int32,
        name: String,
        totalSamples: Int,
        evaluatedSamples: Int,
        slopeMBPerCycle: Double,
        totalGrowthMB: Double,
        initialMB: Double,
        finalMB: Double,
        passed: Bool,
        failureReasons: [String]
    ) {
        self.processKey = processKey
        self.pid = pid
        self.name = name
        self.totalSamples = totalSamples
        self.evaluatedSamples = evaluatedSamples
        self.slopeMBPerCycle = slopeMBPerCycle
        self.totalGrowthMB = totalGrowthMB
        self.initialMB = initialMB
        self.finalMB = finalMB
        self.passed = passed
        self.failureReasons = failureReasons
    }
}

public struct MemoryGrowthReport: Codable, Equatable, Sendable {
    public var thresholds: MemoryGrowthThresholds
    public var results: [ProcessGrowthResult]

    public init(thresholds: MemoryGrowthThresholds, results: [ProcessGrowthResult]) {
        self.thresholds = thresholds
        self.results = results
    }

    public var passed: Bool {
        results.allSatisfy(\.passed)
    }

    public var failureSummary: String {
        let failed = results.filter { !$0.passed }
        if failed.isEmpty { return "Memory growth within thresholds." }
        return failed.map { item in
            "\(item.name) (pid \(item.pid)): " + item.failureReasons.joined(separator: "; ")
        }.joined(separator: "\n")
    }
}

public enum MemoryGrowthEvaluator {
    private static let bytesPerMiB: Double = 1024.0 * 1024.0

    public static func evaluate(
        samples: [MemorySample],
        thresholds: MemoryGrowthThresholds = .default
    ) -> MemoryGrowthReport {
        struct SeriesEntry {
            var pid: Int32
            var name: String
            var points: [(cycle: Double, mb: Double)]
        }

        var seriesOrder: [String] = []
        var byProcess: [String: SeriesEntry] = [:]

        for sample in samples {
            for proc in sample.processes {
                let key = "\(proc.name)#\(proc.pid)"
                let mb = Double(proc.footprintBytes) / bytesPerMiB
                if byProcess[key] == nil {
                    seriesOrder.append(key)
                    byProcess[key] = SeriesEntry(pid: proc.pid, name: proc.name, points: [])
                }
                byProcess[key]?.points.append((cycle: Double(sample.cycle), mb: mb))
            }
        }

        var results: [ProcessGrowthResult] = []
        for key in seriesOrder {
            guard let entry = byProcess[key] else { continue }
            let totalCount = entry.points.count
            let evaluated = entry.points.dropFirst(min(thresholds.warmupCycles, totalCount))
            let points = Array(evaluated)

            guard let first = points.first, let last = points.last, points.count >= 2 else {
                let initial = points.first?.mb ?? entry.points.first?.mb ?? 0
                let final = points.last?.mb ?? entry.points.last?.mb ?? 0
                results.append(ProcessGrowthResult(
                    processKey: key,
                    pid: entry.pid,
                    name: entry.name,
                    totalSamples: totalCount,
                    evaluatedSamples: points.count,
                    slopeMBPerCycle: 0,
                    totalGrowthMB: 0,
                    initialMB: initial,
                    finalMB: final,
                    passed: true,
                    failureReasons: []
                ))
                continue
            }

            let slope = linearRegressionSlope(points)
            let totalGrowth = last.mb - first.mb
            var reasons: [String] = []
            if slope > thresholds.maxSlopeMBPerCycle {
                reasons.append(String(
                    format: "growth trend %.3f MB/cycle exceeds limit %.2f MB/cycle",
                    slope,
                    thresholds.maxSlopeMBPerCycle
                ))
            }
            if totalGrowth > thresholds.maxTotalGrowthMB {
                reasons.append(String(
                    format: "total growth %.2f MB exceeds limit %.2f MB",
                    totalGrowth,
                    thresholds.maxTotalGrowthMB
                ))
            }
            results.append(ProcessGrowthResult(
                processKey: key,
                pid: entry.pid,
                name: entry.name,
                totalSamples: totalCount,
                evaluatedSamples: points.count,
                slopeMBPerCycle: slope,
                totalGrowthMB: totalGrowth,
                initialMB: first.mb,
                finalMB: last.mb,
                passed: reasons.isEmpty,
                failureReasons: reasons
            ))
        }
        return MemoryGrowthReport(thresholds: thresholds, results: results)
    }

    public static func linearRegressionSlope(_ points: [(cycle: Double, mb: Double)]) -> Double {
        let n = Double(points.count)
        guard n >= 2 else { return 0 }
        let meanX = points.reduce(0.0) { $0 + $1.cycle } / n
        let meanY = points.reduce(0.0) { $0 + $1.mb } / n
        var numerator = 0.0
        var denominator = 0.0
        for pt in points {
            let dx = pt.cycle - meanX
            numerator += dx * (pt.mb - meanY)
            denominator += dx * dx
        }
        guard denominator > 0 else { return 0 }
        return numerator / denominator
    }
}
