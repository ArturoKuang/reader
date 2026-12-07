import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Monotonic continuous-time clock for readiness signals and timing intervals.
public enum ReaderSignalClock {
    public static func continuousNanoseconds() -> UInt64 {
        #if canImport(Darwin)
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks = mach_continuous_time()
        guard info.denom != 0 else { return ticks }
        let product = ticks.multipliedFullWidth(by: UInt64(info.numer))
        return UInt64(info.denom).dividingFullWidth(product).quotient
        #else
        return UInt64(max(0, Date().timeIntervalSince1970 * 1_000_000_000))
        #endif
    }
}

/// One recorded readiness signal event (in-memory log and `$READER_TEST_SIGNALS` JSONL schema).
public struct ReaderSignalEvent: Codable, Equatable, Sendable {
    public let seq: UInt64
    public let name: String
    public let timestampNs: UInt64
    public let document: String?
    public let info: [String: String]

    public init(
        seq: UInt64,
        name: String,
        timestampNs: UInt64,
        document: String? = nil,
        info: [String: String] = [:]
    ) {
        self.seq = seq
        self.name = name
        self.timestampNs = timestampNs
        self.document = document
        self.info = info
    }
}

/// Readiness signal notification names and posting helper (testing spec §7.3).
public enum ReaderSignals {
    /// Posted when `ReaderDocument` has constructed its `ReaderSession`.
    public static let documentOpened = Notification.Name("reader.document.opened")
    /// Posted when the first PDF page is drawn or the first EPUB/Markdown spine section is painted.
    public static let pageFirstDrawn = Notification.Name("reader.page.firstDrawn")
    /// Posted when highlights and margin notes have been painted for the visible pages.
    public static let annotationsPainted = Notification.Name("reader.annotations.painted")
    /// Posted when `prepareBookText()` finishes (cached, parsed, or extracted).
    public static let bookTextReady = Notification.Name("reader.bookText.ready")
    /// Posted when `saveNow()` finishes writing the sidecar or vault.
    public static let sidecarSaved = Notification.Name("reader.sidecar.saved")
    /// Posted when Read Aloud plays its first audio buffer (or begins first utterance).
    public static let ttsFirstAudio = Notification.Name("reader.tts.firstAudio")

    public static let allNames: [Notification.Name] = [
        documentOpened,
        pageFirstDrawn,
        annotationsPainted,
        bookTextReady,
        sidecarSaved,
        ttsFirstAudio,
    ]

    /// UserInfo key carrying the recorded `ReaderSignalEvent` on posted `Notification`s.
    public static let eventUserInfoKey = "event"
    public static let documentUserInfoKey = "document"
    public static let infoUserInfoKey = "info"
    public static let seqUserInfoKey = "seq"
    public static let timestampNsUserInfoKey = "timestampNs"

    /// Records the signal into `log` (if provided) and posts a `Notification` on `center`.
    @discardableResult
    public static func post(
        _ name: Notification.Name,
        object: Any? = nil,
        document: String? = nil,
        info: [String: String] = [:],
        log: ReaderSignalLog? = nil,
        center: NotificationCenter = .default
    ) -> ReaderSignalEvent {
        let event: ReaderSignalEvent
        if let log {
            event = log.record(name, document: document, info: info)
        } else {
            event = ReaderSignalEvent(
                seq: 0,
                name: name.rawValue,
                timestampNs: ReaderSignalClock.continuousNanoseconds(),
                document: document,
                info: info
            )
        }

        var userInfo: [AnyHashable: Any] = [
            eventUserInfoKey: event,
            seqUserInfoKey: event.seq,
            timestampNsUserInfoKey: event.timestampNs,
            infoUserInfoKey: info,
        ]
        if let document {
            userInfo[documentUserInfoKey] = document
        }
        center.post(name: name, object: object, userInfo: userInfo)
        return event
    }
}

/// Thread-safe in-memory readiness signal log with optional JSONL persistence to `$READER_TEST_SIGNALS`.
public final class ReaderSignalLog: @unchecked Sendable {
    private let lock = NSLock()
    private var nextSeq: UInt64 = 1
    private var stored: [ReaderSignalEvent] = []
    private let maxEntries: Int?
    private let filePath: String?
    private let nowNs: () -> UInt64

    /// - Parameters:
    ///   - filePath: Optional path where each event is appended as one JSON line.
    ///   - maxEntries: Optional ring cap for live-mode memory safety (`nil` = unbounded in test mode).
    ///   - nowNs: Monotonic clock in nanoseconds.
    public init(
        filePath: String? = nil,
        maxEntries: Int? = nil,
        nowNs: @escaping () -> UInt64 = ReaderSignalClock.continuousNanoseconds
    ) {
        self.filePath = filePath
        self.maxEntries = maxEntries
        self.nowNs = nowNs
    }

    @discardableResult
    public func record(
        _ name: Notification.Name,
        document: String? = nil,
        info: [String: String] = [:]
    ) -> ReaderSignalEvent {
        record(name: name.rawValue, document: document, info: info)
    }

    @discardableResult
    public func record(
        name: String,
        document: String? = nil,
        info: [String: String] = [:]
    ) -> ReaderSignalEvent {
        lock.lock()
        let seq = nextSeq
        nextSeq &+= 1
        let event = ReaderSignalEvent(
            seq: seq,
            name: name,
            timestampNs: nowNs(),
            document: document,
            info: info
        )
        stored.append(event)
        if let maxEntries, stored.count > maxEntries {
            stored.removeFirst(stored.count - maxEntries)
        }
        let targetPath = filePath
        lock.unlock()

        if let targetPath {
            Self.appendJSONLine(event, to: targetPath)
        }
        return event
    }

    /// Returns all recorded events with `event.seq > seq`, in ascending sequence order.
    public func events(since seq: UInt64 = 0) -> [ReaderSignalEvent] {
        lock.lock()
        defer { lock.unlock() }
        if seq == 0 { return stored }
        return stored.filter { $0.seq > seq }
    }

    /// Sequence number of the most recently recorded event, or 0 if none recorded yet.
    public var latestSeq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return nextSeq &- 1
    }

    /// Clears recorded events in memory (sequence counter keeps increasing monotonically).
    public func clear() {
        lock.lock()
        stored.removeAll()
        lock.unlock()
    }

    /// Clears recorded events and resets sequence numbering to 1. Intended for unit tests.
    public func reset() {
        lock.lock()
        stored.removeAll()
        nextSeq = 1
        lock.unlock()
    }

    private static func appendJSONLine(_ event: ReaderSignalEvent, to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A)
        let parent = Paths.parent(path)
        if !parent.isEmpty && parent != "." {
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        }
        #if canImport(Darwin)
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
        #else
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        if let handle = FileHandle(forWritingAtPath: path) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
        #endif
    }
}
