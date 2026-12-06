#if READER_E2E
import AppKit
import Darwin
import Foundation
import QuartzCore
import ReaderCore

@_silgen_name("proc_listchildpids")
private func e2eProcListChildPids(_ ppid: pid_t, _ buffer: UnsafeMutableRawPointer?, _ buffersize: Int32) -> Int32

@_silgen_name("proc_pid_rusage")
private func e2eProcPidRusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutableRawPointer?) -> Int32

@_silgen_name("proc_name")
private func e2eProcName(_ pid: Int32, _ buffer: UnsafeMutableRawPointer?, _ buffersize: UInt32) -> Int32

/// Tracks main run loop idle time, WebKit loading, and active Core Animation state
/// so `reader-flow` can settle without fixed sleeps (spec §7.5.4).
final class E2EIdleTracker {
    static let shared = E2EIdleTracker()

    private let lock = NSLock()
    private var observer: CFRunLoopObserver?
    private var lastActivityNs: UInt64 = ReaderSignalClock.continuousNanoseconds()
    private var lastWakeNs: UInt64 = ReaderSignalClock.continuousNanoseconds()
    private var lastEventTimestamp: TimeInterval = -1
    private var lastSignalSeq: UInt64 = 0
    private var activeDriverPolls = 0

    private init() {}

    func start() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue
            | CFRunLoopActivity.afterWaiting.rawValue
        let obs = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, 0) { [weak self] _, activity in
            guard let self else { return }
            self.handleRunLoopActivity(activity)
        }
        if let obs {
            CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
            observer = obs
        }
        noteActivity()
    }

    func stop() {
        if let obs = observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes)
            observer = nil
        }
    }

    func noteActivity() {
        lock.lock()
        lastActivityNs = ReaderSignalClock.continuousNanoseconds()
        lock.unlock()
    }

    func beginDriverPoll() {
        lock.lock()
        activeDriverPolls += 1
        lock.unlock()
    }

    func endDriverPoll() {
        lock.lock()
        activeDriverPolls = max(0, activeDriverPolls - 1)
        lock.unlock()
    }

    private func handleRunLoopActivity(_ activity: CFRunLoopActivity) {
        let now = ReaderSignalClock.continuousNanoseconds()
        let eventTs = NSApp.currentEvent?.timestamp ?? -1
        let signalSeq = AppEnvironment.current.signals.latestSeq

        lock.lock()
        let isPolling = activeDriverPolls > 0
        if activity.contains(.afterWaiting) {
            lastWakeNs = now
        }
        if eventTs > 0 && eventTs != lastEventTimestamp {
            lastEventTimestamp = eventTs
            lastActivityNs = now
        }
        if signalSeq != lastSignalSeq {
            lastSignalSeq = signalSeq
            lastActivityNs = now
        }
        if activity.contains(.beforeWaiting), !isPolling {
            let busyNs = now >= lastWakeNs ? (now - lastWakeNs) : 0
            // Ignore sub-4ms housekeeping wakeups (timers, socket poll dispatch).
            if busyNs >= 4_000_000 {
                lastActivityNs = now
            }
        }
        lock.unlock()
    }

    func currentIdleState() -> E2EIdleState {
        let now = ReaderSignalClock.continuousNanoseconds()
        lock.lock()
        let last = lastActivityNs
        lock.unlock()

        let idleMs = now >= last ? Double(now - last) / 1_000_000.0 : 0.0
        let webLoading = isAnyWebViewLoading()
        let animating = isAnyWindowAnimating()
        let settled = !webLoading && !animating && idleMs >= 100.0
        return E2EIdleState(
            settled: settled,
            mainRunLoopIdleMs: idleMs,
            webLoading: webLoading,
            animating: animating
        )
    }

    private func isAnyWebViewLoading() -> Bool {
        for window in NSApp.windows {
            guard let controller = window.windowController as? ReaderWindowController else { continue }
            for pane in controller.readingPanes {
                guard let webController = pane.web else { continue }
                if webController.webView?.isLoading == true {
                    return true
                }
                if !webController.spineLoaded, webController.session.loadedDocument.isLoadedWeb {
                    return true
                }
            }
        }
        return false
    }

    private func isAnyWindowAnimating() -> Bool {
        for window in E2ETreeWalker.shared.collectVisibleWindows() {
            guard let rootLayer = window.contentView?.layer else { continue }
            if hasFiniteAnimation(in: rootLayer, depth: 0) {
                return true
            }
        }
        return false
    }

    private func hasFiniteAnimation(in layer: CALayer, depth: Int) -> Bool {
        guard depth < 12 else { return false }
        if let keys = layer.animationKeys() {
            for key in keys {
                if let anim = layer.animation(forKey: key), !anim.repeatCount.isInfinite {
                    return true
                }
            }
        }
        for sub in layer.sublayers ?? [] {
            if hasFiniteAnimation(in: sub, depth: depth + 1) {
                return true
            }
        }
        return false
    }
}

private extension LoadedDocument {
    var isLoadedWeb: Bool {
        switch self {
        case .epub, .markdown: return true
        case .pdf, .failed: return false
        }
    }
}

/// Implements `signals`, `state`, `snapshot`, `metrics`, and `appearance` commands (spec §7.5.2).
enum E2EMetricsAndSnapshot {
    static func signals(since: Int) -> E2ESignalsResult {
        let log = AppEnvironment.current.signals
        let cursor = UInt64(max(0, since))
        let rawEvents = log.events(since: cursor)
        let mapped = rawEvents.map { event -> E2ESignalEvent in
            var info = event.info.mapValues { E2EWireJSON(.string($0)) }
            if let doc = event.document {
                info["document"] = E2EWireJSON(.string(doc))
            }
            return E2ESignalEvent(
                seq: Int(event.seq),
                name: event.name,
                timestamp: Double(event.timestampNs) / 1_000_000_000.0,
                info: info
            )
        }
        return E2ESignalsResult(latestSeq: Int(log.latestSeq), signals: mapped)
    }

    static func state() -> E2EAppState {
        let visibleWindows = E2ETreeWalker.shared.collectVisibleWindows()
        let keyWin = NSApp.keyWindow ?? NSApp.mainWindow ?? visibleWindows.first
        let windowInfos = visibleWindows.map { win in
            E2EWindowInfo(
                title: E2ETreeWalker.shared.resolvedWindowTitle(win),
                isKey: win.isKeyWindow || win === keyWin,
                isVisible: win.isVisible,
                frame: E2EElementRect(rect: win.frame)
            )
        }

        let docs = collectDocumentStates()
        let effective = NSApp.appearance ?? NSApp.effectiveAppearance
        let appearanceName = effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        let activeController = E2EWebAndSelection.activeReaderController(windowName: nil)
        let paneCount = activeController?.readingPanes.count
        let activePaneIdx = activeController?.paneHost.activeIndex
        let ttsStatus: String? = activeController.map { ctrl in
            MainActor.assumeIsolated {
                switch ctrl.tts.state.status {
                case .idle: return "idle"
                case .playing: return "playing"
                case .paused: return "paused"
                }
            }
        }
        let syncState: String? = AppEnvironment.current.sync == .disabled
            ? nil
            : MainActor.assumeIsolated { SyncController.shared.status.state.rawValue }

        return E2EAppState(
            pid: getpid(),
            appearance: appearanceName,
            idle: E2EIdleTracker.shared.currentIdleState(),
            windows: windowInfos,
            documents: docs,
            lastError: E2EWebAndSelection.lastOpenError,
            panes: paneCount,
            activePane: activePaneIdx,
            ttsStatus: ttsStatus,
            syncState: syncState
        )
    }

    static func snapshot(windowName: String?) throws -> E2ESnapshotResult {
        let targets: [NSWindow]
        if let windowName, !windowName.isEmpty {
            if let matched = E2EInputActions.resolveWindow(named: windowName) {
                targets = [matched]
            } else {
                targets = []
            }
        } else {
            let visible = E2ETreeWalker.shared.collectVisibleWindows()
            if let key = NSApp.keyWindow, key.isVisible {
                targets = [key]
            } else if let main = NSApp.mainWindow, main.isVisible {
                targets = [main]
            } else {
                targets = visible
            }
        }

        var snapshots: [E2EWindowSnapshot] = []
        for win in targets {
            guard let view = win.contentView?.superview ?? win.contentView else { continue }
            let bounds = view.bounds
            guard bounds.width > 0, bounds.height > 0,
                  let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
            view.cacheDisplay(in: bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            snapshots.append(E2EWindowSnapshot(
                window: E2ETreeWalker.shared.resolvedWindowTitle(win),
                pngBase64: png.base64EncodedString()
            ))
        }
        return E2ESnapshotResult(snapshots: snapshots)
    }

    static func metrics(timingsOnly: Bool = false, completion: @escaping (E2EMetricsSnapshot) -> Void) {
        if timingsOnly {
            completion(E2EMetricsSnapshot(
                timings: readRecordedTimings(),
                processes: [],
                domNodeCount: nil,
                highlightElementCount: nil
            ))
            return
        }
        // Flush pending CoreAnimation layer/window removals to WindowServer and yield briefly on
        // the main run loop so deferred NSWindow/PDFTilePool surface teardowns finish before
        // sampling task_vm_info.phys_footprint.
        CATransaction.flush()
        let noOpenWindows = NSDocumentController.shared.documents.isEmpty
            && E2ETreeWalker.shared.collectVisibleWindows().isEmpty
        if !noOpenWindows {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                finishMetrics(processes: nil, completion: completion)
            }
            return
        }
        // When all document windows have just closed, WindowServer, CoreAnimation, and WebKit
        // reclaim backing IOSurfaces asynchronously (~300-550ms for PDF, ~500-950ms for WebKit
        // on headless runners). Wait past the reclamation onset and require two consecutive
        // stable polls (<= 1 MiB drop each) so a closed-window sample never splits bi-modally
        // across pre- and post-reclamation IOSurfaces.
        quiesceClosedFootprint(
            previousBytes: nil,
            stablePolls: 0,
            remainingPolls: 7,
            delay: 0.85,
            completion: completion
        )
    }

    private static let activeDropThresholdBytes: UInt64 = 1_048_576
    private static let requiredStablePolls = 2

    private static func quiesceClosedFootprint(
        previousBytes: UInt64?,
        stablePolls: Int,
        remainingPolls: Int,
        delay: TimeInterval,
        completion: @escaping (E2EMetricsSnapshot) -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            CATransaction.flush()
            // Release empty malloc magazine pages back to the kernel without touching live/leaked
            // allocations so phys_footprint reflects retained memory rather than allocator caching.
            malloc_zone_pressure_relief(nil, 0)
            let processes = collectProcessFootprints()
            let currentBytes = processes.first?.footprintBytes ?? 0
            let nextStablePolls: Int
            if let prev = previousBytes {
                let drop = prev > currentBytes ? (prev - currentBytes) : 0
                nextStablePolls = drop <= activeDropThresholdBytes ? (stablePolls + 1) : 0
                if nextStablePolls >= requiredStablePolls || remainingPolls <= 0 {
                    finishMetrics(processes: processes, completion: completion)
                    return
                }
            } else {
                nextStablePolls = 0
            }
            guard remainingPolls > 0 else {
                finishMetrics(processes: processes, completion: completion)
                return
            }
            quiesceClosedFootprint(
                previousBytes: currentBytes,
                stablePolls: nextStablePolls,
                remainingPolls: remainingPolls - 1,
                delay: 0.15,
                completion: completion
            )
        }
    }

    private static func finishMetrics(
        processes precollected: [E2EProcessFootprint]?,
        completion: @escaping (E2EMetricsSnapshot) -> Void
    ) {
        let processes: [E2EProcessFootprint]
        if let precollected {
            processes = precollected
        } else {
            malloc_zone_pressure_relief(nil, 0)
            processes = collectProcessFootprints()
        }
        let timings = readRecordedTimings()

        guard let controller = E2EWebAndSelection.activeReaderController(windowName: nil),
              let webController = controller.webController,
              let webView = webController.webView,
              webController.spineLoaded else {
            completion(E2EMetricsSnapshot(
                timings: timings,
                processes: processes,
                domNodeCount: nil,
                highlightElementCount: nil
            ))
            return
        }

        let body = """
        return {
          domNodeCount: document.querySelectorAll('*').length,
          highlightElementCount: document.querySelectorAll("span[class^='reader-hl-']").length
        };
        """
        webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
            DispatchQueue.main.async {
                var domCount: Int?
                var hlCount: Int?
                if case .success(let raw) = result, let dict = raw as? [String: Any] {
                    domCount = (dict["domNodeCount"] as? NSNumber)?.intValue
                    hlCount = (dict["highlightElementCount"] as? NSNumber)?.intValue
                }
                completion(E2EMetricsSnapshot(
                    timings: timings,
                    processes: processes,
                    domNodeCount: domCount,
                    highlightElementCount: hlCount
                ))
            }
        }
    }

    static func appearance(mode: String) throws -> E2EAppearanceResult {
        let normalized = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target: NSAppearance.Name
        switch normalized {
        case "light": target = .aqua
        case "dark": target = .darkAqua
        default:
            throw E2EDriverCommandError(code: "invalid_params", message: "Unsupported appearance mode '\(mode)' (expected 'light' or 'dark')")
        }
        let appearance = NSAppearance(named: target)
        NSApp.appearance = appearance
        for window in NSApp.windows {
            window.appearance = appearance
            window.invalidateShadow()
        }
        return E2EAppearanceResult(mode: normalized)
    }

    // MARK: - Helpers

    private static func collectDocumentStates() -> [E2EDocumentState] {
        var result: [E2EDocumentState] = []
        var seenSessions = Set<ObjectIdentifier>()

        for case let doc as ReaderDocument in NSDocumentController.shared.documents {
            guard let session = doc.session else { continue }
            guard seenSessions.insert(ObjectIdentifier(session)).inserted else { continue }
            result.append(makeDocumentState(session: session, document: doc))
        }

        for window in NSApp.windows {
            guard let ctrl = window.windowController as? ReaderWindowController else { continue }
            for pane in ctrl.readingPanes {
                guard seenSessions.insert(ObjectIdentifier(pane.session)).inserted else { continue }
                result.append(makeDocumentState(session: pane.session, document: pane.document))
            }
        }
        return result
    }

    private static func makeDocumentState(session: ReaderSession, document: ReaderDocument?) -> E2EDocumentState {
        let storageMode: String
        let sidecarFolder: String
        if session.writesToVault {
            storageMode = "vault"
            sidecarFolder = session.bookFolder ?? session.directory
        } else if session.placement == .applicationSupport {
            storageMode = "fallback"
            sidecarFolder = session.directory
        } else {
            storageMode = "sidecar"
            sidecarFolder = session.directory
        }

        let loadError: String?
        if case .failed(_, let message) = session.loadedDocument {
            loadError = message.isEmpty ? "Failed to load document" : message
        } else {
            loadError = nil
        }

        return E2EDocumentState(
            bookPath: session.bookURL.path,
            kind: session.bookKind.rawValue,
            page: session.page,
            pageCount: session.pageCount,
            highlights: session.highlights.count,
            notes: session.notes.count,
            words: session.words.count,
            marks: session.marks.count,
            bookmarks: session.bookmarks.count,
            sidecarFolder: sidecarFolder,
            storageMode: storageMode,
            isDirty: (document?.isDocumentEdited ?? false) || session.sidecarNeedsWrite,
            error: loadError,
            firstHighlightID: session.highlights.first?.id,
            lastHighlightID: session.highlights.last?.id,
            needsReanchor: session.needsReanchor,
            notice: session.notice
        )
    }

    private static func readRecordedTimings() -> [E2ETimingMetric] {
        let inMemory = AppMetrics.shared.recordedMetrics()
        if !inMemory.isEmpty {
            return inMemory.map {
                E2ETimingMetric(
                    name: $0.name,
                    durationMs: $0.durationMs,
                    timestamp: $0.timestamp,
                    document: $0.document,
                    info: $0.info
                )
            }
        }
        guard let metricsPath = ProcessInfo.processInfo.environment["READER_TEST_METRICS"],
              !metricsPath.isEmpty,
              let content = try? String(contentsOfFile: metricsPath, encoding: .utf8) else {
            return []
        }
        var timings: [E2ETimingMetric] = []
        let decoder = JSONDecoder()
        for line in content.split(separator: "\n") where !line.isEmpty {
            if let data = line.data(using: .utf8),
               let parsed = try? decoder.decode(E2ETimingMetric.self, from: data) {
                timings.append(parsed)
            }
        }
        return timings
    }

    private static func collectProcessFootprints() -> [E2EProcessFootprint] {
        var footprints: [E2EProcessFootprint] = []
        let selfPid = getpid()

        // Main Reader app footprint via mach task_vm_info.
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            footprints.append(E2EProcessFootprint(
                pid: selfPid,
                name: "Reader",
                role: "app",
                footprintBytes: vmInfo.phys_footprint,
                residentBytes: vmInfo.resident_size
            ))
        }

        // Child processes (WebKit WebContent, GPU, Networking) via proc_listchildpids + proc_pid_rusage.
        let childCountEstimate = e2eProcListChildPids(selfPid, nil, 0)
        if childCountEstimate > 0 {
            let capacity = Int(childCountEstimate) + 16
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytes = Int32(capacity * MemoryLayout<pid_t>.size)
            let actualBytes = pids.withUnsafeMutableBytes { buf in
                e2eProcListChildPids(selfPid, buf.baseAddress, bytes)
            }
            let pidCount = max(0, Int(actualBytes) / MemoryLayout<pid_t>.size)
            for idx in 0..<min(pidCount, pids.count) {
                let childPid = pids[idx]
                guard childPid > 0 else { continue }
                var usage = rusage_info_v4()
                let rc = withUnsafeMutableBytes(of: &usage) { buf in
                    e2eProcPidRusage(childPid, Int32(RUSAGE_INFO_V4), buf.baseAddress)
                }
                guard rc == 0 else { continue }
                var nameBuf = [CChar](repeating: 0, count: 256)
                _ = nameBuf.withUnsafeMutableBytes { buf in
                    e2eProcName(childPid, buf.baseAddress, UInt32(buf.count))
                }
                let procName = String(cString: nameBuf)
                let role = procName.contains("WebContent") ? "webContent" : "child"
                footprints.append(E2EProcessFootprint(
                    pid: childPid,
                    name: procName.isEmpty ? "child-\(childPid)" : procName,
                    role: role,
                    footprintBytes: usage.ri_phys_footprint,
                    residentBytes: usage.ri_resident_size
                ))
            }
        }
        return footprints
    }
}
#endif
