import Darwin
import Foundation
import os
import ReaderCore

/// All nine app-level performance intervals defined in testing spec §7.8.
enum AppMetricInterval: String, CaseIterable, Sendable {
    case launch = "launch"
    case openCold = "open.cold"
    case openWarm = "open.warm"
    case bookText = "bookText"
    case annotationsPaint = "annotations.paint"
    case find = "find"
    case save = "save"
    case ttsFirstAudio = "tts.firstAudio"
    case pageTurn = "page.turn"

    var signpostName: StaticString {
        switch self {
        case .launch: return "launch"
        case .openCold: return "open.cold"
        case .openWarm: return "open.warm"
        case .bookText: return "bookText"
        case .annotationsPaint: return "annotations.paint"
        case .find: return "find"
        case .save: return "save"
        case .ttsFirstAudio: return "tts.firstAudio"
        case .pageTurn: return "page.turn"
        }
    }
}

/// One completed app timing interval written to `$READER_TEST_METRICS` (JSONL) and returned by the E2E driver.
struct AppMetricRecord: Codable, Equatable, Sendable {
    let name: String
    let durationMs: Double
    let timestamp: Double
    let document: String?
    let info: [String: String]?
}

/// Wraps `OSSignposter` (subsystem `com.reader.Reader`, category `performance`) for Instruments
/// and, in test mode (`AppEnvironment.current.isTestMode`), records every completed interval into
/// a thread-safe in-memory buffer and appends one JSON line to `$READER_TEST_METRICS` if set.
///
/// In live mode, this emits `OSSignposter` intervals only — zero disk writes and zero behavior change.
final class AppMetrics: @unchecked Sendable {
    static let shared = AppMetrics()

    private struct ActiveSpan {
        let interval: AppMetricInterval
        let signpostID: OSSignpostID
        let signpostState: OSSignpostIntervalState
        let startNs: UInt64
        let document: String?
        let info: [String: String]
    }

    private struct SpanKey: Hashable {
        let interval: AppMetricInterval
        let key: String
    }

    private let signposter: OSSignposter
    private let lock = NSLock()
    private let isTestModeProvider: () -> Bool
    private let metricsFilePathProvider: () -> String?
    private let nowNs: () -> UInt64
    private let nowEpoch: () -> Double

    private var activeSpans: [SpanKey: ActiveSpan] = [:]
    private var completedRecords: [AppMetricRecord] = []
    private var openedFingerprints: Set<String> = []
    private var processStartNs: UInt64?
    private var launchSignpostID: OSSignpostID?
    private var launchSignpostState: OSSignpostIntervalState?
    private var didCompleteLaunch = false

    init(
        subsystem: String = "com.reader.Reader",
        category: String = "performance",
        isTestModeProvider: @escaping () -> Bool = { AppEnvironment.current.isTestMode },
        metricsFilePathProvider: @escaping () -> String? = {
            let raw = ProcessInfo.processInfo.environment["READER_TEST_METRICS"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw : nil
        },
        nowNs: @escaping () -> UInt64 = ReaderSignalClock.continuousNanoseconds,
        nowEpoch: @escaping () -> Double = { Date().timeIntervalSince1970 }
    ) {
        self.signposter = OSSignposter(subsystem: subsystem, category: category)
        self.isTestModeProvider = isTestModeProvider
        self.metricsFilePathProvider = metricsFilePathProvider
        self.nowNs = nowNs
        self.nowEpoch = nowEpoch
    }

    // MARK: - Launch Interval

    /// Captures process start time at the very beginning of `main.swift` (before `AppEnvironment.bootstrapProcess()`).
    func markProcessStart() {
        let start = nowNs()
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval(AppMetricInterval.launch.signpostName, id: signpostID)
        lock.lock()
        if processStartNs == nil {
            processStartNs = start
            launchSignpostID = signpostID
            launchSignpostState = state
        }
        lock.unlock()
    }

    /// Completes the one-shot `launch` interval when the first window is shown.
    @discardableResult
    func completeLaunchIfNeeded(document: String? = nil, windowTitle: String? = nil) -> AppMetricRecord? {
        let end = nowNs()
        lock.lock()
        guard !didCompleteLaunch else {
            lock.unlock()
            return nil
        }
        didCompleteLaunch = true
        let start = processStartNs ?? end
        let state = launchSignpostState
        launchSignpostState = nil
        launchSignpostID = nil
        lock.unlock()

        if let state {
            signposter.endInterval(AppMetricInterval.launch.signpostName, state)
        }

        var info: [String: String] = [:]
        if let windowTitle, !windowTitle.isEmpty {
            info["window"] = windowTitle
        }
        return finishRecording(
            interval: .launch,
            startNs: start,
            endNs: end,
            document: document,
            info: info
        )
    }

    // MARK: - Open & BookText Intervals

    /// Starts `open.cold` or `open.warm` (depending on whether the book text cache already existed)
    /// and `bookText` from `startNs`.
    func beginOpen(
        document: String,
        fingerprint: String,
        kind: String,
        cacheExists: Bool,
        startNs: UInt64
    ) {
        lock.lock()
        let seenBefore = openedFingerprints.contains(fingerprint)
        openedFingerprints.insert(fingerprint)
        lock.unlock()

        let isWarm = cacheExists || (kind == "markdown" && seenBefore)
        let openInterval: AppMetricInterval = isWarm ? .openWarm : .openCold
        let baseInfo = ["kind": kind, "cacheHit": isWarm ? "true" : "false"]

        begin(openInterval, key: document, document: document, info: baseInfo, startNs: startNs)
        begin(.bookText, key: document, document: document, info: baseInfo, startNs: startNs)
    }

    /// Ends the active `open.warm` or `open.cold` interval when `reader.page.firstDrawn` fires.
    @discardableResult
    func endOpen(document: String, extraInfo: [String: String] = [:]) -> AppMetricRecord? {
        if let warm = end(.openWarm, key: document, extraInfo: extraInfo) {
            return warm
        }
        return end(.openCold, key: document, extraInfo: extraInfo)
    }

    /// Ends the active `bookText` interval when `reader.bookText.ready` fires.
    @discardableResult
    func endBookText(document: String, extraInfo: [String: String] = [:]) -> AppMetricRecord? {
        end(.bookText, key: document, extraInfo: extraInfo)
    }

    /// Cancels pending `open.*` and `bookText` intervals if opening failed before readiness.
    func cancelOpen(document: String) {
        cancel(.openCold, key: document)
        cancel(.openWarm, key: document)
        cancel(.bookText, key: document)
    }

    // MARK: - Generic Interval API

    func begin(
        _ interval: AppMetricInterval,
        key: String,
        document: String? = nil,
        info: [String: String] = [:],
        startNs: UInt64? = nil
    ) {
        let start = startNs ?? nowNs()
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval(interval.signpostName, id: signpostID)
        let span = ActiveSpan(
            interval: interval,
            signpostID: signpostID,
            signpostState: state,
            startNs: start,
            document: document,
            info: info
        )
        let spanKey = SpanKey(interval: interval, key: key)

        lock.lock()
        let previous = activeSpans.updateValue(span, forKey: spanKey)
        lock.unlock()

        if let previous {
            signposter.endInterval(previous.interval.signpostName, previous.signpostState)
        }
    }

    func hasActive(_ interval: AppMetricInterval, key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeSpans[SpanKey(interval: interval, key: key)] != nil
    }

    @discardableResult
    func end(
        _ interval: AppMetricInterval,
        key: String,
        extraInfo: [String: String] = [:]
    ) -> AppMetricRecord? {
        let end = nowNs()
        let spanKey = SpanKey(interval: interval, key: key)
        lock.lock()
        guard let span = activeSpans.removeValue(forKey: spanKey) else {
            lock.unlock()
            return nil
        }
        lock.unlock()

        signposter.endInterval(span.interval.signpostName, span.signpostState)

        var merged = span.info
        for (k, v) in extraInfo {
            merged[k] = v
        }
        return finishRecording(
            interval: span.interval,
            startNs: span.startNs,
            endNs: end,
            document: span.document,
            info: merged
        )
    }

    func cancel(_ interval: AppMetricInterval, key: String) {
        let spanKey = SpanKey(interval: interval, key: key)
        lock.lock()
        let span = activeSpans.removeValue(forKey: spanKey)
        lock.unlock()

        if let span {
            signposter.endInterval(span.interval.signpostName, span.signpostState)
        }
    }

    // MARK: - Reading & Resetting (Test Mode)

    func recordedMetrics() -> [AppMetricRecord] {
        lock.lock()
        defer { lock.unlock() }
        return completedRecords
    }

    func clearForTesting() {
        lock.lock()
        completedRecords.removeAll()
        activeSpans.removeAll()
        openedFingerprints.removeAll()
        didCompleteLaunch = false
        processStartNs = nil
        launchSignpostID = nil
        launchSignpostState = nil
        lock.unlock()
    }

    // MARK: - Internal Recording

    private func finishRecording(
        interval: AppMetricInterval,
        startNs: UInt64,
        endNs: UInt64,
        document: String?,
        info: [String: String]
    ) -> AppMetricRecord? {
        // Zero overhead and zero disk writes in live mode.
        guard isTestModeProvider() else { return nil }

        let elapsedNs = endNs >= startNs ? (endNs - startNs) : 0
        let rawMs = Double(elapsedNs) / 1_000_000.0
        let durationMs = (rawMs * 1_000.0).rounded() / 1_000.0
        let record = AppMetricRecord(
            name: interval.rawValue,
            durationMs: durationMs,
            timestamp: nowEpoch(),
            document: document,
            info: info.isEmpty ? nil : info
        )

        lock.lock()
        completedRecords.append(record)
        lock.unlock()

        if let path = metricsFilePathProvider() {
            Self.appendJSONLine(record, to: path)
        }
        return record
    }

    private static func appendJSONLine(_ record: AppMetricRecord, to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)

        let parent = Paths.parent(path)
        if !parent.isEmpty && parent != "." {
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        }

        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written <= 0 { break }
                offset += written
                remaining -= written
            }
        }
    }
}
