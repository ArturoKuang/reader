import AppKit
import QuartzCore
import WebKit

/// Watches a `WKWebView` for hung loads, crashed WebContent processes, or hidden
/// remote layer trees and requests a clean rebuild when the view is visible.
final class WebViewHealthMonitor {
    private(set) var loadGeneration = 0
    private var probeGeneration = 0
    private var loadTimeoutGeneration = 0
    private var recoveryAttempts = 0
    private var pendingHiddenRecoveryReason: String?
    private var renderHealthWorkItem: DispatchWorkItem?
    private var frameWatchdogWorkItem: DispatchWorkItem?
    private var loadTimeoutWorkItem: DispatchWorkItem?
    private var occlusionObserver: NSObjectProtocol?

    var hasWindow: () -> Bool = { false }
    var isContainerVisible: () -> Bool = { false }
    var isViewVisible: () -> Bool = { false }
    var isSpineLoaded: () -> Bool = { false }
    var hasLoadedDocument: () -> Bool = { false }
    var expectsContent: () -> Bool = { false }
    var currentWebView: () -> WKWebView? = { nil }
    /// Called to replace the stuck `WKWebView` and reload its content.
    var onRebuildWebView: () -> Void = {}
    var onReloadDocument: () -> Void = {}

    deinit {
        tearDown()
    }

    func tearDown() {
        invalidateInFlightProbes()
        cancelLoadTimeout()
        removeOcclusionObserver()
    }

    func resetRecoveryAttempts() {
        recoveryAttempts = 0
    }

    /// Bumps `loadGeneration` and cancels pending probes and timeouts when detaching a `WKWebView`.
    func didDetachWebView() {
        loadGeneration += 1
        pendingHiddenRecoveryReason = nil
        invalidateInFlightProbes()
        cancelLoadTimeout()
    }

    /// Bumps `loadGeneration` for a new document load and returns it.
    @discardableResult
    func beginDocumentLoad() -> Int {
        loadGeneration += 1
        invalidateInFlightProbes()
        cancelLoadTimeout()
        return loadGeneration
    }

    func didFinishNavigation() {
        cancelLoadTimeout()
        pendingHiddenRecoveryReason = nil
        if isViewVisible() {
            scheduleRenderHealthCheck(delay: 0.55)
        }
    }

    func observeOcclusion(of window: NSWindow?) {
        removeOcclusionObserver()
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.isContainerVisible() {
                self.ensureHealthAfterReveal(delay: 0.45)
            } else {
                self.handleVisibilityHidden()
            }
        }
    }

    func handleVisibilityHidden() {
        invalidateInFlightProbes()
        cancelLoadTimeout()
    }

    /// Re-checks a loaded page, flushes deferred recovery, or arms a fresh load timeout on reveal.
    func ensureHealthAfterReveal(delay: TimeInterval) {
        guard hasLoadedDocument() || pendingHiddenRecoveryReason != nil, isContainerVisible() else { return }
        invalidateInFlightProbes()
        if let reason = pendingHiddenRecoveryReason {
            pendingHiddenRecoveryReason = nil
            recoverBlankWebView(reason: reason)
            return
        }
        guard isViewVisible() else { return }
        if isSpineLoaded() {
            scheduleRenderHealthCheck(delay: delay)
        } else {
            scheduleLoadTimeout(generation: loadGeneration, delay: 6.0, allowProgressGrace: true)
        }
    }

    func scheduleLoadTimeout(generation: Int, delay: TimeInterval, allowProgressGrace: Bool) {
        cancelLoadTimeout()
        let timeoutID = loadTimeoutGeneration
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, timeoutID == self.loadTimeoutGeneration else { return }
            self.loadTimeoutWorkItem = nil
            guard generation == self.loadGeneration, !self.isSpineLoaded(), self.isViewVisible() else { return }
            if allowProgressGrace, let webView = self.currentWebView(), webView.isLoading, webView.estimatedProgress > 0.15 {
                self.scheduleLoadTimeout(generation: generation, delay: 4.0, allowProgressGrace: false)
                return
            }
            self.recoverBlankWebView(reason: "load-timeout")
        }
        loadTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: timeout)
    }

    /// Rebuilds the `WKWebView` so WebKit spawns a fresh WebContent process if the previous one
    /// crashed, stalled, or got wedged with a hidden remote layer tree.
    func recoverBlankWebView(reason: String) {
        guard hasWindow() else { return }
        if !isContainerVisible() || (currentWebView() != nil && !isViewVisible()) {
            pendingHiddenRecoveryReason = reason
            handleVisibilityHidden()
            return
        }
        guard recoveryAttempts < 2 else { return }
        pendingHiddenRecoveryReason = nil
        recoveryAttempts += 1
        NSLog("Reader: recovering WKWebView (%@, attempt %d)", reason, recoveryAttempts)
        onRebuildWebView()
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, generation == self.loadGeneration, self.currentWebView() != nil, self.hasWindow() else { return }
            self.onReloadDocument()
        }
    }

    private func removeOcclusionObserver() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
    }

    private func invalidateInFlightProbes() {
        probeGeneration += 1
        renderHealthWorkItem?.cancel()
        renderHealthWorkItem = nil
        frameWatchdogWorkItem?.cancel()
        frameWatchdogWorkItem = nil
    }

    private func cancelLoadTimeout() {
        loadTimeoutGeneration += 1
        loadTimeoutWorkItem?.cancel()
        loadTimeoutWorkItem = nil
    }

    private func scheduleRenderHealthCheck(delay: TimeInterval) {
        invalidateInFlightProbes()
        let generation = loadGeneration
        let probeID = probeGeneration
        let item = DispatchWorkItem { [weak self] in
            self?.performRenderHealthCheck(generation: generation, probeID: probeID)
        }
        renderHealthWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func isWebLayerTreeHealthy(_ webView: WKWebView) -> Bool {
        guard let root = webView.layer, !root.isHidden, root.opacity > 0.01 else { return false }
        var stack: [(layer: CALayer, depth: Int, ancestorHidden: Bool)] = (root.sublayers ?? []).map { ($0, 1, false) }
        var sawDrawingRoot = false
        var drawingRootVisible = false
        var hasVisibleDeepLeaf = false
        while let item = stack.popLast() {
            let hidden = item.ancestorHidden || item.layer.isHidden || item.layer.opacity <= 0.01
            if let name = item.layer.name, name.hasPrefix("drawing area root") {
                sawDrawingRoot = true
                if !hidden { drawingRootVisible = true }
            }
            if let subs = item.layer.sublayers, !subs.isEmpty {
                for sub in subs { stack.append((sub, item.depth + 1, hidden)) }
            } else if item.depth >= 2, !hidden,
                      item.layer.bounds.width > 0, item.layer.bounds.height > 0 {
                hasVisibleDeepLeaf = true
            }
        }
        return sawDrawingRoot ? drawingRootVisible : hasVisibleDeepLeaf
    }

    private func performRenderHealthCheck(generation: Int, probeID: Int) {
        renderHealthWorkItem = nil
        guard generation == loadGeneration, probeID == probeGeneration,
              isSpineLoaded(), let webView = currentWebView(), isViewVisible() else { return }
        if !isWebLayerTreeHealthy(webView) {
            recoverBlankWebView(reason: "layer-tree-hidden")
            return
        }
        let expects = expectsContent()
        var settled = false
        let watchdog = DispatchWorkItem { [weak self, weak webView] in
            guard let self else { return }
            if probeID == self.probeGeneration { self.frameWatchdogWorkItem = nil }
            guard !settled, let webView, webView === self.currentWebView(),
                  generation == self.loadGeneration, probeID == self.probeGeneration,
                  self.isViewVisible() else { return }
            settled = true
            self.recoverBlankWebView(reason: "frame-watchdog-timeout")
        }
        frameWatchdogWorkItem?.cancel()
        frameWatchdogWorkItem = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: watchdog)
        let probe = """
        return await new Promise(resolve => {
          const height = document.documentElement ? document.documentElement.scrollHeight : 0;
          let done = false;
          const finish = ticked => {
            if (done) return;
            done = true;
            resolve({ ticked, height });
          };
          requestAnimationFrame(() => finish(true));
          setTimeout(() => finish(false), 900);
        });
        """
        webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { [weak self, weak webView] result in
            DispatchQueue.main.async {
                guard let self, !settled else { return }
                settled = true
                watchdog.cancel()
                if probeID == self.probeGeneration { self.frameWatchdogWorkItem = nil }
                guard let webView, webView === self.currentWebView(),
                      generation == self.loadGeneration, probeID == self.probeGeneration,
                      self.isViewVisible() else { return }
                guard case .success(let value) = result, let info = value as? [String: Any] else {
                    self.recoverBlankWebView(reason: "frame-probe-failed")
                    return
                }
                let ticked = info["ticked"] as? Bool ?? false
                let height = (info["height"] as? NSNumber)?.doubleValue ?? 0
                if !ticked {
                    self.recoverBlankWebView(reason: "frame-frozen")
                } else if expects, height < 20 {
                    self.recoverBlankWebView(reason: "empty-layout")
                } else if !self.isWebLayerTreeHealthy(webView) {
                    self.recoverBlankWebView(reason: "layer-tree-hidden-post-raf")
                } else {
                    self.recoveryAttempts = 0
                }
            }
        }
    }
}
