import AppKit
import CoreGraphics
import PDFKit
import ReaderCore

/// Detects discrete embedded images on a `PDFPage` via `CGPDFScanner` and renders crisp high-DPI
/// crops for `ImageLightboxViewController`, while ignoring tiny icons and full-page scans.
enum PDFImageHitDetector {
    private final class ScanContext {
        var resourcesStack: [CGPDFDictionaryRef] = []
        var ctmStack: [CGAffineTransform] = [.identity]
        var imageRects: [CGRect] = []
        var depth = 0
        static let maxDepth = 8

        var currentCTM: CGAffineTransform {
            get { ctmStack.last ?? .identity }
            set {
                if ctmStack.isEmpty {
                    ctmStack.append(newValue)
                } else {
                    ctmStack[ctmStack.count - 1] = newValue
                }
            }
        }
    }

    private static let operatorTable: CGPDFOperatorTableRef? = {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let ctx = Unmanaged<ScanContext>.fromOpaque(info).takeUnretainedValue()
            ctx.ctmStack.append(ctx.currentCTM)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let ctx = Unmanaged<ScanContext>.fromOpaque(info).takeUnretainedValue()
            if ctx.ctmStack.count > 1 { ctx.ctmStack.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0, c: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &f),
                  CGPDFScannerPopNumber(scanner, &e),
                  CGPDFScannerPopNumber(scanner, &d),
                  CGPDFScannerPopNumber(scanner, &c),
                  CGPDFScannerPopNumber(scanner, &b),
                  CGPDFScannerPopNumber(scanner, &a) else { return }
            let matrix = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
            let ctx = Unmanaged<ScanContext>.fromOpaque(info).takeUnretainedValue()
            ctx.currentCTM = matrix.concatenating(ctx.currentCTM)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            var rawName: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &rawName), let rawName else { return }
            let ctx = Unmanaged<ScanContext>.fromOpaque(info).takeUnretainedValue()
            guard let resources = ctx.resourcesStack.last else { return }
            var xobjects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
            var stream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(xobjects, rawName, &stream), let stream,
                  let streamDict = CGPDFStreamGetDictionary(stream) else { return }
            var subtypePtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(streamDict, "Subtype", &subtypePtr), let subtypePtr else { return }
            let subtype = String(cString: subtypePtr)
            if subtype == "Image" {
                let rect = CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctx.currentCTM).standardized
                if rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 {
                    ctx.imageRects.append(rect)
                }
            } else if subtype == "Form", ctx.depth < ScanContext.maxDepth {
                let savedStackCount = ctx.ctmStack.count
                ctx.ctmStack.append(ctx.currentCTM)
                if let formMatrix = matrixArray(from: streamDict, key: "Matrix") {
                    ctx.currentCTM = formMatrix.concatenating(ctx.currentCTM)
                }
                var formResources: CGPDFDictionaryRef?
                let pushedResources = CGPDFDictionaryGetDictionary(streamDict, "Resources", &formResources) && formResources != nil
                if let formResources { ctx.resourcesStack.append(formResources) }
                ctx.depth += 1
                let parentStream = CGPDFScannerGetContentStream(scanner)
                let formStream = CGPDFContentStreamCreateWithStream(stream, streamDict, parentStream)
                if let opTable = PDFImageHitDetector.operatorTable {
                    let subScanner = CGPDFScannerCreate(formStream, opTable, info)
                    CGPDFScannerScan(subScanner)
                    CGPDFScannerRelease(subScanner)
                }
                CGPDFContentStreamRelease(formStream)
                ctx.depth -= 1
                if pushedResources { _ = ctx.resourcesStack.popLast() }
                while ctx.ctmStack.count > savedStackCount { ctx.ctmStack.removeLast() }
            }
        }
        return table
    }()

    private static func matrixArray(from dict: CGPDFDictionaryRef, key: UnsafePointer<CChar>) -> CGAffineTransform? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, key, &array), let array, CGPDFArrayGetCount(array) == 6 else { return nil }
        var values: [CGFloat] = []
        values.reserveCapacity(6)
        for index in 0..<6 {
            var num: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &num) else { return nil }
            values.append(num)
        }
        return CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
    }

    /// Returns all candidate embedded image rects in PDF page coordinates, excluding tiny icons
    /// and full-page scans.
    static func candidateImageRects(on page: PDFPage) -> [CGRect] {
        guard let pageRef = page.pageRef, let pageDict = pageRef.dictionary, let opTable = operatorTable else {
            return []
        }
        let pageBounds = page.bounds(for: .mediaBox)
        let pageRect = ImageLightboxRect(x: pageBounds.minX, y: pageBounds.minY, width: pageBounds.width, height: pageBounds.height)

        let context = ScanContext()
        var resources: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(pageDict, "Resources", &resources), let resources {
            context.resourcesStack.append(resources)
        } else {
            return []
        }

        let contentStream = CGPDFContentStreamCreateWithPage(pageRef)
        let opaque = Unmanaged.passUnretained(context).toOpaque()
        let scanner = CGPDFScannerCreate(contentStream, opTable, opaque)
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(contentStream)

        return context.imageRects.filter { rect in
            let clipped = rect.intersection(pageBounds)
            guard !clipped.isNull, !clipped.isEmpty else { return false }
            let box = ImageLightboxRect(x: clipped.minX, y: clipped.minY, width: clipped.width, height: clipped.height)
            return ImageLightboxMath.isPDFImageCandidate(imageRect: box, pageRect: pageRect)
        }
    }

    /// Returns the smallest candidate image rect on `page` containing `pagePoint`, if any.
    static func imageRect(at pagePoint: CGPoint, on page: PDFPage) -> CGRect? {
        let hits = candidateImageRects(on: page).filter { $0.contains(pagePoint) }
        return hits.min { ($0.width * $0.height) < ($1.width * $1.height) }
    }

    /// Renders the cropped region of `page` at high resolution so labels, masks, and colors match
    /// the PDF faithfully when enlarged and zoomed.
    static func renderCrop(rect: CGRect, on page: PDFPage) -> NSImage? {
        guard let pageRef = page.pageRef else { return nil }
        let clipped = rect.intersection(page.bounds(for: .mediaBox)).standardized
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { return nil }

        let maxPixelEdge: CGFloat = 3072
        let desiredScale: CGFloat = 4.0
        let scale = min(desiredScale, maxPixelEdge / max(clipped.width, clipped.height))
        let pixelWidth = max(1, Int((clipped.width * scale).rounded()))
        let pixelHeight = max(1, Int((clipped.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -clipped.minX, y: -clipped.minY)
        ctx.drawPDFPage(pageRef)

        guard let cgImage = ctx.makeImage() else { return nil }
        let rotated = rotateIfNeeded(cgImage, degrees: page.rotation)
        return NSImage(cgImage: rotated, size: NSSize(width: rotated.width, height: rotated.height))
    }

    private static func rotateIfNeeded(_ image: CGImage, degrees: Int) -> CGImage {
        let normalized = ((degrees % 360) + 360) % 360
        guard normalized == 90 || normalized == 180 || normalized == 270 else { return image }
        let swapAxes = normalized == 90 || normalized == 270
        let outW = swapAxes ? image.height : image.width
        let outH = swapAxes ? image.width : image.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.translateBy(x: CGFloat(outW) / 2, y: CGFloat(outH) / 2)
        // PDF page rotation is clockwise; CGContext rotation is counter-clockwise.
        ctx.rotate(by: -CGFloat(normalized) * .pi / 180)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
        return ctx.makeImage() ?? image
    }
}

extension PDFContainerViewController {
    /// Opens the lightbox if the click landed on a discrete embedded PDF image (not text, links,
    /// form controls, or full-page scans).
    @discardableResult
    func openImageIfPresent(atViewPoint point: NSPoint) -> Bool {
        let area = pdfView.areaOfInterest(for: point)
        guard !area.contains(.textArea),
              !area.contains(.linkArea),
              !area.contains(.controlArea),
              !area.contains(.textFieldArea),
              let page = pdfView.page(for: point, nearest: false) else {
            return false
        }
        let pagePoint = pdfView.convert(point, to: page)
        if page.characterIndex(at: pagePoint) != NSNotFound {
            return false
        }
        guard let imageRect = PDFImageHitDetector.imageRect(at: pagePoint, on: page),
              let rendered = PDFImageHitDetector.renderCrop(rect: imageRect, on: page) else {
            return false
        }
        let naturalSize = ImageLightboxLoader.rasterNaturalSize(image: rendered, reported: imageRect.size)
        let content = LightboxImageContent(
            source: .raster(image: rendered, naturalSize: naturalSize),
            caption: ""
        )
        (view.window?.windowController as? ReaderWindowController)?.presentImageLightbox(content)
        return true
    }
}
