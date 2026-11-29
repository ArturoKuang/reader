import Foundation

/// The identity and pixel size of one rendered page thumbnail.
///
/// Sizes are rounded up to buckets so that resizing a view reuses renders, and the
/// identity is the document's, not a page object's, whose address can be reused.
public struct ThumbnailSpec: Hashable, Sendable {
    public static let bucketPixels = 32
    public static let maximumPixels = 1024

    public let documentID: String
    public let pageIndex: Int
    public let rotation: Int
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(documentID: String, pageIndex: Int, rotation: Int, pointWidth: Double, pointHeight: Double, scale: Double) {
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.rotation = rotation
        pixelWidth = Self.bucket(pointWidth * scale)
        pixelHeight = Self.bucket(pointHeight * scale)
    }

    public static func bucket(_ pixels: Double) -> Int {
        guard pixels.isFinite, pixels > 0 else { return bucketPixels }
        let capped = min(pixels, Double(maximumPixels))
        return max(Int((capped / Double(bucketPixels)).rounded(.up)), 1) * bucketPixels
    }

    public var cacheKey: String {
        "\(documentID)#\(pageIndex)@\(rotation):\(pixelWidth)x\(pixelHeight)"
    }

    /// Bytes of an RGBA bitmap at this size.
    public var byteCost: Int { pixelWidth * pixelHeight * 4 }
}
