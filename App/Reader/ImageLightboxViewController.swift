import AppKit
import ReaderCore
import WebKit

/// Full-window overlay that enlarges a clicked image or diagram and supports native trackpad
/// pinch-to-zoom, panning, double-click zoom, keyboard shortcuts, and backdrop dismissal.
final class ImageLightboxViewController: NSViewController {
    private let content: LightboxImageContent
    private let onDismiss: () -> Void

    private var rasterScrollView: LightboxRasterScrollView?
    private var rasterCanvasView: LightboxRasterCanvasView?
    private var svgWebView: LightboxSVGWebView?

    private let closeButton = NSButton()
    private let zoomOutButton = NSButton()
    private let zoomResetButton = NSButton()
    private let zoomInButton = NSButton()
    private let captionLabel = NSTextField(labelWithString: "")
    private let captionContainer = NSView()
    private var closeTopConstraint: NSLayoutConstraint?

    private(set) var currentMagnification: Double = ImageLightboxMath.minMagnification
    private var lastLayoutSize: CGSize = .zero
    private var tornDown = false

    init(content: LightboxImageContent, onDismiss: @escaping () -> Void) {
        self.content = content
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        tearDown()
    }

    override func loadView() {
        let backdrop = LightboxBackdropView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.84).cgColor
        backdrop.setAccessibilityRole(.group)
        backdrop.setAccessibilityIdentifier(AccessibilityID.imageLightbox)
        backdrop.setAccessibilityLabel(content.caption.isEmpty ? "Enlarged image" : "Enlarged image: \(content.caption)")
        backdrop.onBackdropClick = { [weak self] in self?.dismiss() }
        view = backdrop

        installSurface()
        installHUD()
        updateZoomHUD(magnification: ImageLightboxMath.minMagnification)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateCloseTopInset()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0,
              abs(size.width - lastLayoutSize.width) > 0.5 || abs(size.height - lastLayoutSize.height) > 0.5 else {
            return
        }
        lastLayoutSize = size
        layoutSurface(for: size)
    }

    func tearDown() {
        guard !tornDown else { return }
        tornDown = true
        NotificationCenter.default.removeObserver(self)
        (view as? LightboxBackdropView)?.onBackdropClick = nil
        for button in [closeButton, zoomOutButton, zoomResetButton, zoomInButton] {
            button.target = nil
            button.action = nil
        }
        if let scroll = rasterScrollView {
            scroll.onMagnificationChanged = nil
            scroll.onBackdropClick = nil
            scroll.onToggleZoom = nil
            scroll.removeFromSuperview()
        }
        rasterScrollView = nil
        rasterCanvasView = nil
        if let web = svgWebView {
            web.stopLoading()
            web.navigationDelegate = nil
            web.configuration.userContentController.removeScriptMessageHandler(forName: "lightbox")
            web.configuration.userContentController.removeAllUserScripts()
            web.onPinchDelta = nil
            web.onToggleZoom = nil
            web.removeFromSuperview()
        }
        svgWebView = nil
    }

    // MARK: - Public Zoom & Dismissal API

    func dismiss() {
        onDismiss()
    }

    func zoomIn() {
        let next = ImageLightboxMath.stepMagnification(from: currentMagnification, zoomIn: true)
        setMagnification(next, centeredAt: nil, animated: true)
    }

    func zoomOut() {
        let next = ImageLightboxMath.stepMagnification(from: currentMagnification, zoomIn: false)
        setMagnification(next, centeredAt: nil, animated: true)
    }

    func resetZoom() {
        setMagnification(ImageLightboxMath.minMagnification, centeredAt: nil, animated: true)
    }

    func applyPinchDelta(_ delta: Double, centeredAt viewPoint: NSPoint? = nil) {
        let next = ImageLightboxMath.applyPinchDelta(current: currentMagnification, delta: delta)
        setMagnification(next, centeredAt: viewPoint, animated: false)
    }

    func toggleZoom(centeredAt viewPoint: NSPoint? = nil) {
        let next = ImageLightboxMath.toggleMagnification(from: currentMagnification)
        setMagnification(next, centeredAt: viewPoint, animated: true)
    }

    func setMagnification(_ value: Double, centeredAt viewPoint: NSPoint?, animated: Bool) {
        let target = ImageLightboxMath.clampMagnification(value)
        if let scroll = rasterScrollView, let docView = scroll.documentView {
            let docPoint: NSPoint
            if let viewPoint {
                docPoint = docView.convert(viewPoint, from: scroll)
            } else {
                let visible = scroll.contentView.bounds
                docPoint = NSPoint(x: visible.midX, y: visible.midY)
            }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.allowsImplicitAnimation = true
                    scroll.animator().setMagnification(CGFloat(target), centeredAt: docPoint)
                }
            } else {
                scroll.setMagnification(CGFloat(target), centeredAt: docPoint)
            }
            updateZoomHUD(magnification: target)
            return
        }
        if let web = svgWebView {
            let anchor = viewPoint ?? NSPoint(x: web.bounds.midX, y: web.bounds.midY)
            let cssX = anchor.x
            let cssY = web.isFlipped ? anchor.y : (web.bounds.height - anchor.y)
            web.evaluateJavaScript("window.__readerLightboxSetZoom && window.__readerLightboxSetZoom(\(target), \(cssX), \(cssY));")
            updateZoomHUD(magnification: target)
        }
    }

    /// Handles Escape and zoom keys while the lightbox is presented. Returns true when consumed.
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let commandOrPlain = mods.isEmpty || mods == .command || mods == .shift || mods == [.command, .shift]
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        guard commandOrPlain else { return false }
        let chars = event.charactersIgnoringModifiers ?? ""
        if chars == "+" || chars == "=" {
            zoomIn()
            return true
        }
        if chars == "-" || chars == "_" {
            zoomOut()
            return true
        }
        if chars == "0" {
            resetZoom()
            return true
        }
        return false
    }

    // MARK: - Surface Setup

    private func installSurface() {
        switch content.source {
        case .raster(let image, _):
            installRasterSurface(image: image)
        case .svg(let markup, let allowedRoots, _, let backgroundColor):
            installSVGSurface(markup: markup, allowedRoots: allowedRoots, backgroundColor: backgroundColor)
        }
    }

    private func installRasterSurface(image: NSImage) {
        let scroll = LightboxRasterScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentView = LightboxCenteringClipView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.allowsMagnification = true
        scroll.minMagnification = CGFloat(ImageLightboxMath.minMagnification)
        scroll.maxMagnification = CGFloat(ImageLightboxMath.maxMagnification)
        scroll.magnification = CGFloat(ImageLightboxMath.minMagnification)

        let canvas = LightboxRasterCanvasView(image: image)
        scroll.documentView = canvas
        scroll.onMagnificationChanged = { [weak self] mag in
            self?.updateZoomHUD(magnification: mag)
        }
        scroll.onBackdropClick = { [weak self] in
            self?.dismiss()
        }
        scroll.onToggleZoom = { [weak self] point in
            self?.toggleZoom(centeredAt: point)
        }

        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollMagnificationDidChange),
            name: NSScrollView.didEndLiveMagnifyNotification,
            object: scroll
        )

        rasterScrollView = scroll
        rasterCanvasView = canvas
    }

    private func installSVGSurface(markup: String, allowedRoots: [String], backgroundColor: String?) {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptMessageHandler(self), name: "lightbox")
        config.userContentController.addUserScript(WKUserScript(
            source: LightboxSVGWebView.interactionScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        config.setURLSchemeHandler(LocalAssetSchemeHandler { allowedRoots }, forURLScheme: LocalAssetSchemeHandler.scheme)

        let web = LightboxSVGWebView(frame: view.bounds, configuration: config)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.allowsMagnification = false
        web.underPageBackgroundColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        web.onPinchDelta = { [weak self] delta, point in
            self?.applyPinchDelta(delta, centeredAt: point)
        }
        web.onToggleZoom = { [weak self] point in
            self?.toggleZoom(centeredAt: point)
        }

        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        svgWebView = web
        web.navigationDelegate = self
        let initialSize = view.bounds.width > 10 && view.bounds.height > 10 ? view.bounds.size : CGSize(width: 1000, height: 700)
        let initialFit: ImageLightboxSize
        if case .svg(_, _, let naturalSize, _) = content.source {
            initialFit = ImageLightboxMath.fitSize(
                image: ImageLightboxSize(width: naturalSize.width, height: naturalSize.height),
                viewport: ImageLightboxSize(width: initialSize.width, height: initialSize.height),
                padding: 96,
                maxUpscale: ImageLightboxMath.vectorMaxUpscale
            )
        } else {
            initialFit = ImageLightboxSize(width: 600, height: 400)
        }
        let html = LightboxSVGWebView.documentHTML(
            markup: markup,
            backgroundColor: backgroundColor,
            initialWidth: initialFit.width,
            initialHeight: initialFit.height
        )
        web.loadHTMLString(html, baseURL: nil)
    }

    private func layoutSurface(for viewportSize: CGSize) {
        switch content.source {
        case .raster(_, let naturalSize):
            guard let scroll = rasterScrollView, let canvas = rasterCanvasView else { return }
            let fitted = ImageLightboxMath.fitSize(
                image: ImageLightboxSize(width: naturalSize.width, height: naturalSize.height),
                viewport: ImageLightboxSize(width: viewportSize.width, height: viewportSize.height),
                padding: 96,
                maxUpscale: ImageLightboxMath.rasterMaxUpscale
            )
            let frame = NSRect(x: 0, y: 0, width: max(1, fitted.width), height: max(1, fitted.height))
            canvas.frame = frame
            let constrained = scroll.contentView.constrainBoundsRect(scroll.contentView.bounds)
            scroll.contentView.setBoundsOrigin(constrained.origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        case .svg(_, _, let naturalSize, _):
            guard let web = svgWebView else { return }
            let fitted = ImageLightboxMath.fitSize(
                image: ImageLightboxSize(width: naturalSize.width, height: naturalSize.height),
                viewport: ImageLightboxSize(width: viewportSize.width, height: viewportSize.height),
                padding: 96,
                maxUpscale: ImageLightboxMath.vectorMaxUpscale
            )
            web.evaluateJavaScript("window.__readerLightboxResize && window.__readerLightboxResize(\(fitted.width), \(fitted.height), \(currentMagnification));")
        }
    }

    @objc private func scrollMagnificationDidChange() {
        guard let scroll = rasterScrollView else { return }
        updateZoomHUD(magnification: Double(scroll.magnification))
    }

    // MARK: - HUD Controls

    private func installHUD() {
        configurePillButton(closeButton, symbol: "xmark", accessibilityID: AccessibilityID.imageLightboxClose, label: "Close enlarged image", toolTip: "Close (Esc)", action: #selector(closeTapped))
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.86).cgColor
        closeButton.layer?.cornerRadius = 18
        closeButton.layer?.borderWidth = 1
        closeButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        view.addSubview(closeButton)

        let topConstraint = closeButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 20)
        closeTopConstraint = topConstraint
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            topConstraint,
        ])

        let controlsPill = NSView()
        controlsPill.translatesAutoresizingMaskIntoConstraints = false
        controlsPill.wantsLayer = true
        controlsPill.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.88).cgColor
        controlsPill.layer?.cornerRadius = 18
        controlsPill.layer?.borderWidth = 1
        controlsPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        configurePillButton(zoomOutButton, symbol: "minus.magnifyingglass", accessibilityID: AccessibilityID.imageLightboxZoomOut, label: "Zoom out", toolTip: "Zoom Out (⌘-)", action: #selector(zoomOutTapped))
        configurePillButton(zoomInButton, symbol: "plus.magnifyingglass", accessibilityID: AccessibilityID.imageLightboxZoomIn, label: "Zoom in", toolTip: "Zoom In (⌘+)", action: #selector(zoomInTapped))

        zoomResetButton.translatesAutoresizingMaskIntoConstraints = false
        zoomResetButton.isBordered = false
        zoomResetButton.bezelStyle = .regularSquare
        zoomResetButton.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        zoomResetButton.contentTintColor = .white
        zoomResetButton.target = self
        zoomResetButton.action = #selector(resetZoomTapped)
        zoomResetButton.toolTip = "Reset Zoom (⌘0)"
        zoomResetButton.setAccessibilityIdentifier(AccessibilityID.imageLightboxZoomReset)
        zoomResetButton.setAccessibilityLabel("Reset zoom")

        let stack = NSStackView(views: [zoomOutButton, zoomResetButton, zoomInButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        controlsPill.addSubview(stack)
        view.addSubview(controlsPill)

        NSLayoutConstraint.activate([
            zoomOutButton.widthAnchor.constraint(equalToConstant: 30),
            zoomOutButton.heightAnchor.constraint(equalToConstant: 30),
            zoomResetButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            zoomResetButton.heightAnchor.constraint(equalToConstant: 30),
            zoomInButton.widthAnchor.constraint(equalToConstant: 30),
            zoomInButton.heightAnchor.constraint(equalToConstant: 30),
            stack.leadingAnchor.constraint(equalTo: controlsPill.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: controlsPill.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: controlsPill.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: controlsPill.bottomAnchor, constant: -3),
            controlsPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controlsPill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -22),
        ])

        if !content.caption.isEmpty {
            captionContainer.translatesAutoresizingMaskIntoConstraints = false
            captionContainer.wantsLayer = true
            captionContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
            captionContainer.layer?.cornerRadius = 10
            captionLabel.translatesAutoresizingMaskIntoConstraints = false
            captionLabel.stringValue = content.caption
            captionLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            captionLabel.textColor = NSColor.white.withAlphaComponent(0.92)
            captionLabel.lineBreakMode = .byTruncatingTail
            captionLabel.maximumNumberOfLines = 1
            captionLabel.alignment = .center
            captionContainer.addSubview(captionLabel)
            view.addSubview(captionContainer)
            NSLayoutConstraint.activate([
                captionLabel.leadingAnchor.constraint(equalTo: captionContainer.leadingAnchor, constant: 12),
                captionLabel.trailingAnchor.constraint(equalTo: captionContainer.trailingAnchor, constant: -12),
                captionLabel.topAnchor.constraint(equalTo: captionContainer.topAnchor, constant: 5),
                captionLabel.bottomAnchor.constraint(equalTo: captionContainer.bottomAnchor, constant: -5),
                captionContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                captionContainer.bottomAnchor.constraint(equalTo: controlsPill.topAnchor, constant: -10),
                captionContainer.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.72),
            ])
        }
    }

    private func configurePillButton(
        _ button: NSButton,
        symbol: String,
        accessibilityID: AccessibilityID,
        label: String,
        toolTip: String,
        action: Selector
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.toolTip = toolTip
        button.setAccessibilityIdentifier(accessibilityID)
        button.setAccessibilityLabel(label)
    }

    private func updateCloseTopInset() {
        guard let window = view.window, let closeTopConstraint else { return }
        let titlebarHeight = max(0, window.frame.height - window.contentLayoutRect.height)
        let target = max(titlebarHeight + 12, 20)
        if abs(closeTopConstraint.constant - target) > 0.5 {
            closeTopConstraint.constant = target
        }
    }

    private func updateZoomHUD(magnification: Double) {
        let clamped = ImageLightboxMath.clampMagnification(magnification)
        currentMagnification = clamped
        let label = ImageLightboxMath.zoomLabel(for: clamped)
        zoomResetButton.attributedTitle = NSAttributedString(
            string: label,
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            ]
        )
        zoomResetButton.setAccessibilityValue(label)
        zoomOutButton.isEnabled = clamped > ImageLightboxMath.minMagnification + 0.01
        zoomInButton.isEnabled = clamped < ImageLightboxMath.maxMagnification - 0.01
        zoomOutButton.alphaValue = zoomOutButton.isEnabled ? 1.0 : 0.4
        zoomInButton.alphaValue = zoomInButton.isEnabled ? 1.0 : 0.4
    }

    @objc private func closeTapped() { dismiss() }
    @objc private func zoomInTapped() { zoomIn() }
    @objc private func zoomOutTapped() { zoomOut() }
    @objc private func resetZoomTapped() { resetZoom() }
}

extension ImageLightboxViewController: WKScriptMessageHandler, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === svgWebView, view.bounds.width > 0, view.bounds.height > 0 else { return }
        layoutSurface(for: view.bounds.size)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        switch kind {
        case "dismiss":
            dismiss()
        case "double-click":
            if let web = svgWebView,
               let x = WebBridgeMessage.parseDouble(body["x"]),
               let y = WebBridgeMessage.parseDouble(body["y"]) {
                let point = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
                toggleZoom(centeredAt: point)
            } else {
                toggleZoom(centeredAt: nil)
            }
        default:
            break
        }
    }
}
