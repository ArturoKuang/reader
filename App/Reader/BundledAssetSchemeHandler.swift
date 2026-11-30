import Foundation
import ReaderCore
import WebKit

/// Serves `reader-asset://bundle/<name>`: a fixed list of scripts shipped inside Reader.app.
/// Nothing on disk outside the app bundle, and nothing from the network, is reachable through it.
final class BundledAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = MarkdownHTMLRenderer.bundledAssetScheme

    struct Asset {
        let resource: String
        let fileExtension: String
        let subdirectory: String
        let mimeType: String
        /// Pinned so a stray edit or a bad re-vendor is caught by the app tests.
        let sha256: String
    }

    /// Mermaid 12.4.0 from npm (`Scripts/update-mermaid.sh`), MIT licensed.
    static let assets: [String: Asset] = [
        "mermaid.min.js": Asset(
            resource: "mermaid.min", fileExtension: "js", subdirectory: "Mermaid", mimeType: "text/javascript",
            sha256: "c0891e4c0413d0710ad193b431d8cbbe9d031636e51c467d11daa4721ba22094"
        ),
    ]

    /// Read once per launch and shared by every web view.
    private static let cache = NSCache<NSString, NSData>()

    static func fileURL(for name: String, in bundle: Bundle = .main) -> URL? {
        guard let asset = assets[name] else { return nil }
        return bundle.url(forResource: asset.resource, withExtension: asset.fileExtension, subdirectory: asset.subdirectory)
    }

    static func data(for name: String) -> Data? {
        if let cached = cache.object(forKey: name as NSString) { return cached as Data }
        guard let url = fileURL(for: name), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        cache.setObject(data as NSData, forKey: name as NSString)
        return data
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == "bundle",
              let name = url.pathComponents.last, url.pathComponents.count == 2,
              let asset = Self.assets[name], let data = Self.data(for: name) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = [
            "Content-Type": "\(asset.mimeType); charset=utf-8",
            "Content-Length": "\(data.count)",
            "Cache-Control": "max-age=31536000, immutable",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: asset.mimeType, expectedContentLength: data.count, textEncodingName: "utf-8")
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    /// Requests are answered synchronously, so there is nothing to cancel.
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
