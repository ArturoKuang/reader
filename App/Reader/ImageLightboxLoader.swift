import AppKit
import Foundation
import ReaderCore

/// Resolved image ready to display in `ImageLightboxViewController`.
struct LightboxImageContent {
    enum Source {
        case raster(image: NSImage, naturalSize: CGSize)
        case svg(markup: String, allowedRoots: [String], naturalSize: CGSize, backgroundColor: String?)
    }

    let source: Source
    let caption: String
}

/// Loads clicked web images (`reader-local://`, `file://`, `data:`, or inline/Mermaid SVG)
/// while enforcing the same directory containment rules as `LocalAssetSchemeHandler`.
enum ImageLightboxLoader {
    static func load(from payload: WebImagePayload, allowedRoots: [String]) -> LightboxImageContent? {
        let reportedSize = CGSize(width: payload.naturalWidth, height: payload.naturalHeight)
        if let svg = payload.svgMarkup, !svg.isEmpty {
            let size = effectiveVectorSize(reported: reportedSize, svgMarkup: svg)
            return LightboxImageContent(
                source: .svg(markup: svg, allowedRoots: allowedRoots, naturalSize: size, backgroundColor: payload.backgroundColor),
                caption: payload.alt
            )
        }
        guard let src = payload.src, !src.isEmpty else { return nil }
        if src.lowercased().hasPrefix("data:") {
            return loadDataURI(src, reportedSize: reportedSize, caption: payload.alt, allowedRoots: allowedRoots, backgroundColor: payload.backgroundColor)
        }
        guard let fileURL = resolveAllowedFileURL(from: src, allowedRoots: allowedRoots),
              let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return nil
        }
        if isSVGFile(url: fileURL, data: data), let markup = String(data: data, encoding: .utf8) {
            let size = effectiveVectorSize(reported: reportedSize, svgMarkup: markup)
            return LightboxImageContent(
                source: .svg(markup: markup, allowedRoots: allowedRoots, naturalSize: size, backgroundColor: payload.backgroundColor),
                caption: payload.alt
            )
        }
        return loadRaster(data: data, reportedSize: reportedSize, caption: payload.alt)
    }

    private static func loadDataURI(
        _ uri: String,
        reportedSize: CGSize,
        caption: String,
        allowedRoots: [String],
        backgroundColor: String?
    ) -> LightboxImageContent? {
        guard let comma = uri.firstIndex(of: ",") else { return nil }
        let header = String(uri[uri.index(uri.startIndex, offsetBy: 5)..<comma]).lowercased()
        let body = String(uri[uri.index(after: comma)...])
        let isBase64 = header.contains(";base64")
        let data: Data?
        if isBase64 {
            data = Data(base64Encoded: body, options: .ignoreUnknownCharacters)
        } else {
            let decoded = body.removingPercentEncoding ?? body
            data = Data(decoded.utf8)
        }
        guard let rawData = data, !rawData.isEmpty else { return nil }
        if header.contains("image/svg+xml"), let markup = String(data: rawData, encoding: .utf8) {
            let size = effectiveVectorSize(reported: reportedSize, svgMarkup: markup)
            return LightboxImageContent(
                source: .svg(markup: markup, allowedRoots: allowedRoots, naturalSize: size, backgroundColor: backgroundColor),
                caption: caption
            )
        }
        return loadRaster(data: rawData, reportedSize: reportedSize, caption: caption)
    }

    private static func loadRaster(data: Data, reportedSize: CGSize, caption: String) -> LightboxImageContent? {
        guard let image = NSImage(data: data) else { return nil }
        let size = rasterNaturalSize(image: image, reported: reportedSize)
        guard size.width > 0, size.height > 0 else { return nil }
        return LightboxImageContent(source: .raster(image: image, naturalSize: size), caption: caption)
    }

    static func rasterNaturalSize(image: NSImage, reported: CGSize) -> CGSize {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
        }
        if image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        return reported
    }

    private static func resolveAllowedFileURL(from src: String, allowedRoots: [String]) -> URL? {
        guard let url = URL(string: src) else { return nil }
        let candidatePath: String
        if url.scheme == LocalAssetSchemeHandler.scheme, url.host == "file", !url.path.isEmpty {
            candidatePath = url.path
        } else if url.isFileURL, !url.path.isEmpty {
            candidatePath = url.path
        } else {
            return nil
        }
        let resolvedFile = URL(fileURLWithPath: candidatePath).standardizedFileURL.resolvingSymlinksInPath()
        let allowed = allowedRoots.contains { root in
            guard !root.isEmpty else { return false }
            let base = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return resolvedFile.path.hasPrefix(prefix)
        }
        var isDir: ObjCBool = false
        guard allowed, FileManager.default.fileExists(atPath: resolvedFile.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return resolvedFile
    }

    private static func isSVGFile(url: URL, data: Data) -> Bool {
        if url.pathExtension.lowercased() == "svg" { return true }
        let prefixData = data.prefix(512)
        guard let head = String(data: prefixData, encoding: .utf8)?.lowercased() else { return false }
        return head.contains("<svg")
    }

    private static func effectiveVectorSize(reported: CGSize, svgMarkup: String) -> CGSize {
        if reported.width > 0, reported.height > 0 {
            return reported
        }
        if let parsed = parseSVGViewBoxSize(svgMarkup) {
            return parsed
        }
        return CGSize(width: 800, height: 600)
    }

    private static let viewBoxRegex = try? NSRegularExpression(
        pattern: #"viewBox\s*=\s*["']\s*[-+]?[0-9]*\.?[0-9]+[\s,]+[-+]?[0-9]*\.?[0-9]+[\s,]+([0-9]*\.?[0-9]+)[\s,]+([0-9]*\.?[0-9]+)\s*["']"#,
        options: [.caseInsensitive]
    )

    private static func parseSVGViewBoxSize(_ markup: String) -> CGSize? {
        guard let regex = viewBoxRegex else { return nil }
        let ns = markup as NSString
        guard let match = regex.firstMatch(in: markup, range: NSRange(location: 0, length: min(ns.length, 4096))),
              match.numberOfRanges == 3,
              let wRange = Range(match.range(at: 1), in: markup),
              let hRange = Range(match.range(at: 2), in: markup),
              let width = Double(markup[wRange]),
              let height = Double(markup[hRange]),
              width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }
}
