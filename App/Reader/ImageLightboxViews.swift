import AppKit
import ReaderCore
import WebKit

/// Darkened backdrop that absorbs stray mouse/scroll/pinch events so they never reach the
/// document beneath, and dismisses the lightbox when clicked directly.
final class LightboxBackdropView: NSView {
    var onBackdropClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onBackdropClick?()
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
}

/// Centers its document view whenever the visible clip rect is larger than the document frame.
final class LightboxCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        let docFrame = documentView.frame
        if rect.width > docFrame.width {
            rect.origin.x = docFrame.origin.x - (rect.width - docFrame.width) / 2
        }
        if rect.height > docFrame.height {
            rect.origin.y = docFrame.origin.y - (rect.height - docFrame.height) / 2
        }
        return rect
    }
}

/// Hosts a raster `NSImage` with subtle shadow and rounded corners inside the scroll view.
final class LightboxRasterCanvasView: NSView {
    private let imageView = NSImageView()

    init(image: NSImage) {
        super.init(frame: NSRect(origin: .zero, size: image.size))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = false
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow?.shadowBlurRadius = 24
        shadow?.shadowOffset = NSSize(width: 0, height: -6)

        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.autoresizingMask = [.width, .height]
        imageView.frame = bounds
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

/// Magnifying scroll view for raster images: native trackpad pinch-to-zoom, smart-magnify,
/// double-click zoom, click-drag panning when zoomed in, and backdrop click-to-dismiss.
final class LightboxRasterScrollView: NSScrollView {
    var onMagnificationChanged: ((Double) -> Void)?
    var onBackdropClick: (() -> Void)?
    var onToggleZoom: ((NSPoint) -> Void)?

    private var dragStartWindowPoint: NSPoint?
    private var dragStartClipOrigin: NSPoint?

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        onMagnificationChanged?(Double(magnification))
    }

    override func smartMagnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onToggleZoom?(point)
    }

    override func mouseDown(with event: NSEvent) {
        let scrollPoint = convert(event.locationInWindow, from: nil)
        guard let docView = documentView else {
            onBackdropClick?()
            return
        }
        let docPoint = docView.convert(event.locationInWindow, from: nil)
        guard docView.bounds.contains(docPoint) else {
            onBackdropClick?()
            return
        }
        if event.clickCount == 2 {
            onToggleZoom?(scrollPoint)
            return
        }
        if magnification > CGFloat(ImageLightboxMath.minMagnification + 0.01) {
            dragStartWindowPoint = event.locationInWindow
            dragStartClipOrigin = contentView.bounds.origin
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startWindow = dragStartWindowPoint, let startOrigin = dragStartClipOrigin else { return }
        let scale = max(magnification, 0.1)
        let dx = (event.locationInWindow.x - startWindow.x) / scale
        let dy = (event.locationInWindow.y - startWindow.y) / scale
        var proposed = contentView.bounds
        proposed.origin = NSPoint(x: startOrigin.x - dx, y: startOrigin.y - dy)
        let constrained = contentView.constrainBoundsRect(proposed)
        contentView.setBoundsOrigin(constrained.origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStartWindowPoint != nil {
            dragStartWindowPoint = nil
            dragStartClipOrigin = nil
            NSCursor.pop()
        }
    }
}

/// Vector SVG canvas that forwards trackpad pinch-to-zoom and smart-magnify gestures to the
/// lightbox controller so vector zooming stays cursor-centered and sharp up to 800%.
final class LightboxSVGWebView: WKWebView {
    var onPinchDelta: ((Double, NSPoint) -> Void)?
    var onToggleZoom: ((NSPoint) -> Void)?

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPinchDelta?(Double(event.magnification), point)
    }

    override func smartMagnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onToggleZoom?(point)
    }

    static func documentHTML(
        markup: String,
        backgroundColor: String?,
        initialWidth: Double,
        initialHeight: Double
    ) -> String {
        let safeCardBG = sanitizedCSSColor(backgroundColor) ?? "#ffffff"
        let cardW = max(1, Int(initialWidth.rounded()))
        let cardH = max(1, Int(initialHeight.rounded()))
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; img-src reader-local: data:; font-src 'self' data:;">
        <style>
        html, body {
          margin: 0; padding: 0; width: 100%; height: 100%;
          background: #141416;
          overflow: hidden;
          -webkit-user-select: none; user-select: none;
        }
        #reader-lightbox-stage {
          position: fixed; inset: 0;
          overflow: auto;
          display: flex;
          box-sizing: border-box;
          padding: 96px 56px 104px;
        }
        #reader-lightbox-card {
          margin: auto;
          flex: none;
          width: \(cardW)px;
          height: \(cardH)px;
          background: \(safeCardBG);
          border-radius: 10px;
          padding: 16px;
          box-shadow: 0 18px 48px rgba(0, 0, 0, 0.55);
          display: flex; align-items: center; justify-content: center;
          box-sizing: border-box;
        }
        #reader-lightbox-card.is-zoomed { cursor: grab; }
        #reader-lightbox-card.is-dragging { cursor: grabbing; }
        #reader-lightbox-card svg {
          display: block;
          width: 100%;
          height: 100%;
          max-width: none;
          max-height: none;
        }
        </style>
        </head>
        <body>
        <div id="reader-lightbox-stage">
          <div id="reader-lightbox-card">\(markup)</div>
        </div>
        </body>
        </html>
        """
    }

    static let interactionScript = #"""
    (function() {
      const stage = document.getElementById("reader-lightbox-stage");
      const card = document.getElementById("reader-lightbox-card");
      const svg = card && card.querySelector("svg");
      let baseW = card ? card.offsetWidth : 600;
      let baseH = card ? card.offsetHeight : 400;
      let zoom = 1;
      if (svg) {
        if (!svg.getAttribute("viewBox")) {
          const w = parseFloat(svg.getAttribute("width")) || 0;
          const h = parseFloat(svg.getAttribute("height")) || 0;
          if (w > 0 && h > 0) svg.setAttribute("viewBox", "0 0 " + w + " " + h);
        }
        svg.removeAttribute("width");
        svg.removeAttribute("height");
        svg.style.width = "100%";
        svg.style.height = "100%";
        svg.style.maxWidth = "none";
      }
      function applySize(scale, anchorX, anchorY) {
        if (!stage || !card || !(baseW > 0) || !(baseH > 0)) return;
        const ax = typeof anchorX === "number" ? anchorX : stage.clientWidth / 2;
        const ay = typeof anchorY === "number" ? anchorY : stage.clientHeight / 2;
        const prev = card.getBoundingClientRect();
        const relX = prev.width > 0 ? (ax - prev.left) / prev.width : 0.5;
        const relY = prev.height > 0 ? (ay - prev.top) / prev.height : 0.5;
        zoom = scale;
        card.style.width = Math.round(baseW * scale) + "px";
        card.style.height = Math.round(baseH * scale) + "px";
        card.classList.toggle("is-zoomed", scale > 1.01);
        const next = card.getBoundingClientRect();
        if (scale <= 1.01) {
          stage.scrollLeft = 0;
          stage.scrollTop = 0;
        } else {
          stage.scrollLeft += (next.left + relX * next.width) - ax;
          stage.scrollTop += (next.top + relY * next.height) - ay;
        }
      }
      window.__readerLightboxResize = function(width, height, scale) {
        if (!(width > 0) || !(height > 0)) return;
        baseW = width;
        baseH = height;
        applySize(typeof scale === "number" ? scale : zoom);
      };
      window.__readerLightboxSetZoom = function(scale, anchorX, anchorY) {
        applySize(scale, anchorX, anchorY);
      };
      let dragging = null;
      if (card && stage) {
        card.addEventListener("mousedown", event => {
          if (event.button !== 0 || zoom <= 1.01) return;
          dragging = { x: event.clientX, y: event.clientY, left: stage.scrollLeft, top: stage.scrollTop };
          card.classList.add("is-dragging");
          event.preventDefault();
        });
        window.addEventListener("mousemove", event => {
          if (!dragging) return;
          stage.scrollLeft = dragging.left - (event.clientX - dragging.x);
          stage.scrollTop = dragging.top - (event.clientY - dragging.y);
        });
        window.addEventListener("mouseup", () => {
          if (!dragging) return;
          dragging = null;
          card.classList.remove("is-dragging");
        });
        card.addEventListener("dblclick", event => {
          event.preventDefault();
          if (window.webkit && window.webkit.messageHandlers.lightbox) {
            window.webkit.messageHandlers.lightbox.postMessage({ kind: "double-click", x: event.clientX, y: event.clientY });
          }
        });
      }
      document.addEventListener("click", event => {
        if (!card || card.contains(event.target)) return;
        if (window.webkit && window.webkit.messageHandlers.lightbox) {
          window.webkit.messageHandlers.lightbox.postMessage({ kind: "dismiss" });
        }
      });
    })();
    """#

    private static func sanitizedCSSColor(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF#(),.% rgbahsl-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }), trimmed.count <= 48 else { return nil }
        return trimmed
    }
}
