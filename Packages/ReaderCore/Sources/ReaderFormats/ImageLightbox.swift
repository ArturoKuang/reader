import Foundation

public struct ImageLightboxSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct ImageLightboxRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Pure geometry, zoom clamping, and hit-filtering rules for the enlarged image lightbox.
public enum ImageLightboxMath {
    public static let minMagnification: Double = 1.0
    public static let maxMagnification: Double = 8.0
    public static let zoomStepFactor: Double = 1.25
    public static let doubleClickZoom: Double = 2.5
    public static let defaultPadding: Double = 48.0
    public static let rasterMaxUpscale: Double = 4.0
    public static let vectorMaxUpscale: Double = 16.0
    public static let minimumClickableImageDimension: Double = 24.0
    public static let minimumClickableSVGDimension: Double = 48.0
    public static let minimumPDFImageDimension: Double = 48.0
    public static let fullPagePDFScanThreshold: Double = 0.85

    /// Computes the fitted display size for an image inside the lightbox viewport while preserving
    /// its aspect ratio. Large images shrink to fit; small images enlarge up to `maxUpscale`.
    public static func fitSize(
        image: ImageLightboxSize,
        viewport: ImageLightboxSize,
        padding: Double = defaultPadding,
        maxUpscale: Double = rasterMaxUpscale
    ) -> ImageLightboxSize {
        guard image.width.isFinite, image.height.isFinite,
              viewport.width.isFinite, viewport.height.isFinite,
              image.width > 0, image.height > 0,
              viewport.width > 0, viewport.height > 0 else {
            return ImageLightboxSize(width: 0, height: 0)
        }
        let availableWidth = max(viewport.width - padding * 2, 1)
        let availableHeight = max(viewport.height - padding * 2, 1)
        let rawScale = min(availableWidth / image.width, availableHeight / image.height)
        let clampedScale = min(rawScale, max(maxUpscale, 1))
        return ImageLightboxSize(
            width: image.width * clampedScale,
            height: image.height * clampedScale
        )
    }

    public static func clampMagnification(
        _ value: Double,
        min minValue: Double = minMagnification,
        max maxValue: Double = maxMagnification
    ) -> Double {
        guard value.isFinite else { return minValue }
        return Swift.min(Swift.max(value, minValue), maxValue)
    }

    public static func applyPinchDelta(
        current: Double,
        delta: Double,
        min minValue: Double = minMagnification,
        max maxValue: Double = maxMagnification
    ) -> Double {
        guard current.isFinite, delta.isFinite else { return minValue }
        let factor = Swift.max(0.1, 1.0 + delta)
        return clampMagnification(current * factor, min: minValue, max: maxValue)
    }

    public static func stepMagnification(from current: Double, zoomIn: Bool) -> Double {
        let factor = zoomIn ? zoomStepFactor : (1.0 / zoomStepFactor)
        return clampMagnification(current * factor)
    }

    public static func toggleMagnification(from current: Double) -> Double {
        current <= minMagnification + 0.05 ? doubleClickZoom : minMagnification
    }

    public static func zoomLabel(for magnification: Double) -> String {
        let clamped = clampMagnification(magnification)
        return "\(Int((clamped * 100).rounded()))%"
    }

    public static func isClickableImage(width: Double, height: Double) -> Bool {
        width.isFinite && height.isFinite && width > 0 && height > 0
            && max(width, height) >= minimumClickableImageDimension
    }

    public static func isClickableSVG(width: Double, height: Double) -> Bool {
        width.isFinite && height.isFinite
            && width >= minimumClickableSVGDimension
            && height >= minimumClickableSVGDimension
    }

    public static func isFullPagePDFScan(imageRect: ImageLightboxRect, pageRect: ImageLightboxRect) -> Bool {
        guard pageRect.width > 0, pageRect.height > 0 else { return true }
        let widthRatio = imageRect.width / pageRect.width
        let heightRatio = imageRect.height / pageRect.height
        return widthRatio >= fullPagePDFScanThreshold && heightRatio >= fullPagePDFScanThreshold
    }

    public static func isPDFImageCandidate(imageRect: ImageLightboxRect, pageRect: ImageLightboxRect) -> Bool {
        guard imageRect.width.isFinite, imageRect.height.isFinite,
              imageRect.width >= minimumPDFImageDimension,
              imageRect.height >= minimumPDFImageDimension else { return false }
        return !isFullPagePDFScan(imageRect: imageRect, pageRect: pageRect)
    }
}
