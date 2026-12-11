import AppKit
import ReaderCore

/// Zoom controls, trackpad pinch-to-zoom, and two-finger smart magnify for EPUB and Markdown web documents.
extension WebDocumentContainerViewController {
    func actualSize() { fontScale = WebZoom.defaultScale; storeZoom(fontScale, fit: .actual); applyLiveStyle() }
    func zoomToFit() { fontScale = 1.15; storeZoom(fontScale, fit: .fitPage); applyLiveStyle() }
    func fitWidth() { fontScale = 1.15; storeZoom(fontScale, fit: .fitWidth); applyLiveStyle() }
    func zoom(by factor: Double) {
        fontScale = WebZoom.stepped(from: fontScale, factor: factor)
        storeZoom(fontScale, fit: .custom)
        applyLiveStyle()
    }

    func storeZoom(_ scale: Double, fit: FitMode) {
        guard publishesPosition else { return }
        session.rememberZoom(scale, fit: fit)
    }

    func handleMagnify(_ event: NSEvent) {
        let phase = event.phase
        let isBeginning = phase.contains(.began) || (!isPinching && !phase.isEmpty)
        let isEnding = phase.contains(.ended) || phase.contains(.cancelled) || phase.isEmpty

        if isBeginning || phase.isEmpty {
            isPinching = !isEnding
            lastPinchToastPercent = nil
            (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
            guardTTSProgrammaticScroll()
        }

        let delta = Double(event.magnification)
        if delta != 0 {
            let next = WebZoom.magnified(from: fontScale, delta: delta)
            if abs(next - fontScale) > 0.0005 {
                fontScale = next
                if spineLoaded, !isEnding {
                    webView?.evaluateJavaScript(livePinchZoomScript())
                }
            }
            if publishesPosition, !isEnding {
                let percent = Int((fontScale * 100).rounded())
                if percent != lastPinchToastPercent {
                    lastPinchToastPercent = percent
                    session.showToast("\(percent)%")
                }
            }
        }

        if isEnding {
            isPinching = false
            lastPinchToastPercent = nil
            storeZoom(fontScale, fit: .custom)
            if spineLoaded {
                webView?.evaluateJavaScript(livePinchZoomScript())
            }
            applyLiveStyle()
            if spineLoaded { followTTSAfterRestyle() }
            if publishesPosition {
                session.showToast(WebZoom.percentageLabel(for: fontScale))
            }
        }
    }

    func handleSmartMagnify() {
        (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
        guardTTSProgrammaticScroll()
        let target = WebZoom.smartToggled(from: fontScale)
        fontScale = target
        storeZoom(fontScale, fit: target == WebZoom.defaultScale ? .actual : .custom)
        if spineLoaded {
            webView?.evaluateJavaScript(livePinchZoomScript())
        }
        applyLiveStyle()
        if spineLoaded { followTTSAfterRestyle() }
        if publishesPosition {
            session.showToast(WebZoom.percentageLabel(for: fontScale))
        }
    }

    /// Lightweight live-pinch update that scales typography without re-rendering Mermaid on every frame
    /// and preserves the reader's vertical scroll position while text reflows.
    private func livePinchZoomScript() -> String {
        let apply = session.isMarkdown
            ? "document.body.style.setProperty('--font-scale', '\(fontScale)');"
            : "document.body.style.fontSize = '\(16 * fontScale)px';"
        return """
        (() => {
          const root = document.documentElement;
          const maxBefore = Math.max(root.scrollHeight - window.innerHeight, 0);
          const ratio = maxBefore > 0 ? window.scrollY / maxBefore : 0;
          \(apply)
          if (maxBefore > 0) {
            const maxAfter = Math.max(root.scrollHeight - window.innerHeight, 0);
            window.scrollTo(window.scrollX, ratio * maxAfter);
          }
        })();
        """
    }
}
