#if READER_E2E
import AppKit
import Darwin
import Foundation
import ReaderCore

/// Implements `signals`, `state`, `snapshot`, and `appearance` commands for the Debug E2E socket driver.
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

        let webLoading = isAnyWebViewLoading()
        return E2EAppState(
            pid: getpid(),
            appearance: appearanceName,
            idle: E2EIdleState(settled: !webLoading, webLoading: webLoading),
            windows: windowInfos,
            documents: docs,
            lastError: E2EWebAndSelection.lastOpenError,
            panes: paneCount,
            activePane: activePaneIdx,
            ttsStatus: ttsStatus,
            syncState: syncState
        )
    }

    private static func isAnyWebViewLoading() -> Bool {
        for window in NSApp.windows {
            guard let controller = window.windowController as? ReaderWindowController else { continue }
            for pane in controller.readingPanes {
                guard let webController = pane.web else { continue }
                if webController.webView?.isLoading == true { return true }
                switch webController.session.loadedDocument {
                case .epub, .markdown, .html:
                    if !webController.spineLoaded { return true }
                case .pdf, .failed:
                    break
                }
            }
        }
        return false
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
            drawPDFPages(of: win, in: view, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            snapshots.append(E2EWindowSnapshot(
                window: E2ETreeWalker.shared.resolvedWindowTitle(win),
                pngBase64: png.base64EncodedString()
            ))
        }
        return E2ESnapshotResult(snapshots: snapshots)
    }

    /// PDFKit paints its tiles outside `cacheDisplay`, so pages come out as blank paper.
    /// This prints the text and selection onto that paper, around any card lying on it.
    private static func drawPDFPages(of window: NSWindow, in root: NSView, to rep: NSBitmapImageRep) {
        guard let controller = window.windowController as? ReaderWindowController,
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        for pane in controller.readingPanes.compactMap(\.pdf) where !pane.pdfView.isHidden {
            let pdfView = pane.pdfView
            context.saveGState()
            context.clip(to: root.convert(pdfView.bounds, from: pdfView).intersection(root.convert(window.contentLayoutRect, from: nil)))
            if let card = controller.helpCard.cardFrame {
                context.addRect(root.bounds)
                context.addRect(root.convert(card, from: nil))
                context.clip(using: .evenOdd)
            }
            for page in pdfView.visiblePages {
                let box = page.bounds(for: pdfView.displayBox)
                let shown = root.convert(pdfView.convert(box, from: page), from: pdfView)
                context.saveGState()
                context.setBlendMode(.multiply)
                context.translateBy(x: shown.minX, y: shown.minY)
                context.scaleBy(x: shown.width / box.width, y: shown.height / box.height)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                pdfView.currentSelection?.draw(for: page, with: pdfView.displayBox, active: true)
                page.draw(with: pdfView.displayBox, to: context)
                context.endTransparencyLayer()
                context.restoreGState()
            }
            context.restoreGState()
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
}
#endif
