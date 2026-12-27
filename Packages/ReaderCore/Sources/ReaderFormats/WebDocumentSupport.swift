import Foundation
import ReaderModels

/// Pure styling configuration for EPUB and Markdown web documents, derived from `BookState`.
public struct WebAppearance: Equatable, Sendable {
    private static let lineHeights = ["1.4", "1.6", "1.9"]
    private static let marginSteps = [24, 48, 80]

    public let theme: String
    public let fontName: String
    public let fontCSS: String
    public let lineHeight: String
    public let marginPx: Int
    public let background: String
    public let foreground: String
    public let justify: Bool
    public let align: String

    public init(state: ViewState) {
        self.init(
            theme: state.epubTheme,
            fontName: state.epubFont,
            lineIndex: state.epubLine,
            marginIndex: state.epubMargin,
            justify: state.epubJustify
        )
    }

    public init(theme: String, fontName: String, lineIndex: Int, marginIndex: Int, justify: Bool) {
        self.theme = theme
        self.fontName = fontName
        switch fontName {
        case "New York": self.fontCSS = "\"New York\", serif"
        case "San Francisco": self.fontCSS = "-apple-system, sans-serif"
        case "Georgia": self.fontCSS = "Georgia, serif"
        case "Charter": self.fontCSS = "Charter, serif"
        case "Iowan": self.fontCSS = "\"Iowan Old Style\", serif"
        default: self.fontCSS = ""
        }
        self.lineHeight = Self.lineHeights[min(max(lineIndex, 0), 2)]
        self.marginPx = Self.marginSteps[min(max(marginIndex, 0), 2)]
        self.justify = justify
        self.align = justify ? "justify" : "start"
        switch theme {
        case "paper":
            self.background = "#f4ecd8"
            self.foreground = "#2b2118"
        case "quiet":
            self.background = "#ececec"
            self.foreground = "#1c1c1e"
        case "night":
            self.background = "#1c1c1e"
            self.foreground = "#f2f2f7"
        default:
            // Follows the window, like every page but a PDF.
            self.background = "light-dark(#ffffff, #191918)"
            self.foreground = "light-dark(#23221f, #e9e7e2)"
        }
    }

    /// sRGB hex background color for `WKWebView.underPageBackgroundColor`, or nil for system default.
    public var backgroundHex: Int? {
        switch theme {
        case "paper": return 0xF4ECD8
        case "quiet": return 0xECECEC
        case "night": return 0x1C1C1E
        default: return nil
        }
    }

    public var highlightCSS: String {
        switch theme {
        case "night":
            return HighlightAppearance.css(dark: true)
        case "paper", "quiet":
            return HighlightAppearance.css(dark: false)
        default:
            return HighlightAppearance.css(dark: false)
                + "\n@media (prefers-color-scheme: dark) {\n"
                + HighlightAppearance.css(dark: true)
                + "\n}"
        }
    }

    public func markdownOptions(
        documentDirectory: String,
        vaultRoot: String?,
        fontScale: Double,
        twoPages: Bool
    ) -> MarkdownRenderOptions {
        MarkdownRenderOptions(
            documentDirectory: documentDirectory,
            vaultRoot: vaultRoot,
            theme: theme,
            fontFamily: fontName,
            fontScale: fontScale,
            lineHeight: lineHeight,
            marginPx: marginPx,
            justify: justify,
            twoPages: twoPages
        )
    }

    /// The same custom properties `MarkdownHTMLRenderer.renderDocumentHTML` puts on the body.
    public func markdownVariables(fontScale: Double) -> [String: String] {
        [
            "--font-family": fontCSS.isEmpty ? "-apple-system, sans-serif" : fontCSS,
            "--font-scale": String(fontScale),
            "--line-height": lineHeight,
            "--page-margin": "\(marginPx)px",
            "--text-align": align,
        ]
    }
}

/// Pure HTML and JavaScript-literal builders for EPUB and Markdown web views.
public enum WebHTMLBuilder {
    public static func javaScriptString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    /// What goes inside a spine item's `<section>`: a heading when the chapter has none, then its body.
    /// When `epubRootPath` is given, relative `<img src>` and `<image href/xlink:href>` attributes are
    /// rewritten to `reader-local://` URLs under the extracted archive so WebKit can render them.
    public static func spineSectionHTML(_ item: EPUBSpineItem, in epub: EPUBBook, epubRootPath: String? = nil) -> String {
        let rawHTML = epub.xhtml(for: item.href) ?? "<p>Missing \(MarkdownHTMLRenderer.escape(item.href))</p>"
        let html = epubRootPath.map { rewriteEPUBImageSources(in: rawHTML, itemHref: item.href, epubPrefix: epub.root, epubRootPath: $0) } ?? rawHTML
        guard !EPUBHeading.hasHeading(xhtml: html) else { return html }
        // A cover or illustration page, or a file the contents never name, gets a heading to
        // look at that Read Aloud skips.
        let content = html.range(of: "<body", options: .caseInsensitive).map { String(html[$0.lowerBound...]) } ?? html
        let visualOnly = item.title.isEmpty || item.title == item.href || XHTMLText.plain(content).isEmpty
        let exclusion = visualOnly ? " data-tts-exclude=\"true\"" : ""
        return "<h2\(exclusion)>\(MarkdownHTMLRenderer.escape(item.title))</h2>" + html
    }

    private static let imgTagRegex = try? NSRegularExpression(pattern: #"<(?:img|image)\b[^>]*>"#, options: [.caseInsensitive])
    private static let imageSourceAttrRegex = try? NSRegularExpression(pattern: #"(\b(?:src|xlink:href|href)\s*=\s*)(["'])([^"']+)\2"#, options: [.caseInsensitive])

    /// Rewrites relative image references in an EPUB spine item to `reader-local://file/...` URLs
    /// verified to stay inside `epubRootPath`.
    public static func rewriteEPUBImageSources(
        in html: String,
        itemHref: String,
        epubPrefix: String,
        epubRootPath: String
    ) -> String {
        guard let tagRegex = imgTagRegex, let attrRegex = imageSourceAttrRegex, !epubRootPath.isEmpty else {
            return html
        }
        let itemFullPath = epubPrefix.isEmpty ? itemHref : epubPrefix + itemHref
        let itemDir = Paths.parent(itemFullPath)
        let baseDir = (itemDir == "." || itemDir == "/" || itemDir.isEmpty) ? epubRootPath : Paths.join(epubRootPath, itemDir)
        let nsHTML = html as NSString
        let matches = tagRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return html }

        var result = html
        for match in matches.reversed() {
            guard let tagRange = Range(match.range, in: result) else { continue }
            let tag = String(result[tagRange])
            let isSVGImage = tag.lowercased().hasPrefix("<image")
            let nsTag = tag as NSString
            let attrMatches = attrRegex.matches(in: tag, range: NSRange(location: 0, length: nsTag.length))
            var rewrittenTag = tag
            for attrMatch in attrMatches.reversed() {
                guard attrMatch.numberOfRanges == 4,
                      let fullRange = Range(attrMatch.range, in: rewrittenTag),
                      let prefixRange = Range(attrMatch.range(at: 1), in: rewrittenTag),
                      let quoteRange = Range(attrMatch.range(at: 2), in: rewrittenTag),
                      let valueRange = Range(attrMatch.range(at: 3), in: rewrittenTag) else { continue }
                let attrPrefix = String(rewrittenTag[prefixRange])
                let attrLower = attrPrefix.lowercased()
                if isSVGImage {
                    guard attrLower.contains("href") else { continue }
                } else {
                    guard attrLower.hasPrefix("src") else { continue }
                }
                let rawValue = XML.decode(String(rewrittenTag[valueRange]))
                guard let resolved = resolveEPUBLocalImageURL(rawValue, baseDir: baseDir, epubRootPath: epubRootPath) else { continue }
                let quote = String(rewrittenTag[quoteRange])
                rewrittenTag.replaceSubrange(fullRange, with: "\(attrPrefix)\(quote)\(MarkdownHTMLRenderer.escape(resolved))\(quote)")
            }
            if rewrittenTag != tag {
                result.replaceSubrange(tagRange, with: rewrittenTag)
            }
        }
        return result
    }

    private static func resolveEPUBLocalImageURL(_ raw: String, baseDir: String, epubRootPath: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("//") else { return nil }
        if let colon = trimmed.firstIndex(of: ":") {
            let slash = trimmed.firstIndex(of: "/")
            if slash == nil || colon < slash! { return nil }
        }
        let pathOnly = trimmed.split(whereSeparator: { $0 == "#" || $0 == "?" }).first.map(String.init) ?? trimmed
        let decoded = pathOnly.removingPercentEncoding ?? pathOnly
        let candidate = decoded.hasPrefix("/")
            ? Paths.normalize(Paths.join(epubRootPath, String(decoded.dropFirst())))
            : Paths.normalize(Paths.join(baseDir, decoded))
        guard MarkdownWikiLinkResolver.isInside(candidate, epubRootPath) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        guard let encoded = candidate.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "reader-local://file" + encoded
    }

    public static func epubDocumentHTML(
        items: [EPUBSpineItem],
        in epub: EPUBBook,
        placements: [SpinePlacement],
        appearance: WebAppearance,
        fontScale: Double,
        twoPages: Bool,
        continuous: Bool,
        annotationCSS: String,
        script: String,
        epubRootPath: String? = nil
    ) -> String {
        let columns = twoPages && !continuous ? "column-count: 2; column-gap: 32px; height: 100vh;" : ""
        let spineIndexByID = Dictionary(
            epub.spine.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        var body = ""
        for item in items {
            let index = spineIndexByID[item.id] ?? 0
            let chapter = placements.indices.contains(index) ? placements[index].chapter : nil
            body += "<section id=\"spine-\(MarkdownHTMLRenderer.escape(item.id))\" data-index=\"\(index)\" data-chapter=\"\(chapter.map(String.init) ?? "")\">\(spineSectionHTML(item, in: epub, epubRootPath: epubRootPath))</section>"
        }
        let family = appearance.fontCSS.isEmpty ? "inherit" : appearance.fontCSS
        let css = """
        :root { color-scheme: light dark; }
        body { font: \(16 * fontScale)px \(family); line-height: \(appearance.lineHeight); margin: \(appearance.marginPx)px auto; padding: 0 24px; max-width: \(twoPages ? 920 : 680)px; \(columns) background: \(appearance.background); color: \(appearance.foreground); text-align: \(appearance.align); }
        img { max-width: 100%; height: auto; cursor: zoom-in; }
        \(HighlightAppearance.css(dark: false))
        @media (prefers-color-scheme: dark) {
        \(HighlightAppearance.css(dark: true))
        a { color: #5b9ff0; }
        img { background: #fff; }
        }
        h2 { overflow-wrap: anywhere; }
        \(annotationCSS)
        .reader-flash { background: #ffe08a; transition: background 1s; }
        """
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>\(css)</style></head><body>
        \(body)
        <script>\(script)</script></body></html>
        """
    }
}

public struct WebCSSRect: Equatable, Sendable {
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

public struct WebSelectionPayload: Equatable, Sendable {
    public var text: String
    public var index: Int?
    public var cfi: String?
    public var prefix: String
    public var suffix: String
    public var sentence: String
    public var ttsStart: TTSTextPosition?
    public var rect: WebCSSRect?

    public init(
        text: String,
        index: Int? = nil,
        cfi: String? = nil,
        prefix: String = "",
        suffix: String = "",
        sentence: String = "",
        ttsStart: TTSTextPosition? = nil,
        rect: WebCSSRect? = nil
    ) {
        self.text = text
        self.index = index
        self.cfi = cfi
        self.prefix = prefix
        self.suffix = suffix
        self.sentence = sentence
        self.ttsStart = ttsStart
        self.rect = rect
    }
}

/// The text under a point, as `readerTTSOffsetAt` reports it: where Read Aloud should start.
public struct WebTTSHit: Equatable, Sendable {
    public var position: TTSTextPosition?
    public var sectionIndex: Int?
    public var text: String
    public var prefix: String
    public var suffix: String

    public init(position: TTSTextPosition? = nil, sectionIndex: Int? = nil, text: String, prefix: String = "", suffix: String = "") {
        self.position = position
        self.sectionIndex = sectionIndex
        self.text = text
        self.prefix = prefix
        self.suffix = suffix
    }
}

/// An image or diagram clicked inside an EPUB or Markdown web view.
public struct WebImagePayload: Equatable, Sendable {
    public var src: String?
    public var svgMarkup: String?
    public var alt: String
    public var naturalWidth: Double
    public var naturalHeight: Double
    public var backgroundColor: String?

    public init(
        src: String? = nil,
        svgMarkup: String? = nil,
        alt: String = "",
        naturalWidth: Double = 0,
        naturalHeight: Double = 0,
        backgroundColor: String? = nil
    ) {
        self.src = src
        self.svgMarkup = svgMarkup
        self.alt = alt
        self.naturalWidth = naturalWidth
        self.naturalHeight = naturalHeight
        self.backgroundColor = backgroundColor
    }
}

/// Typed representation of messages posted from the web view via `webkit.messageHandlers.reader`.
public enum WebBridgeMessage: Equatable, Sendable {
    case ttsManualScroll
    /// The page's text no longer matches what Read Aloud planned, so its offsets are wrong.
    case ttsContentStale
    /// A plain click on the page while it is being read aloud.
    case ttsClickSeek(WebTTSHit)
    /// A mouseup that left no selection.
    case selectionCleared
    /// Where the passage being helped with is, in viewport pixels. Nil when the page does not show it.
    case helpPlace(line: WebCSSRect?, passage: WebCSSRect?, edge: Double)
    case copy(code: String)
    case openAnnotation(id: String, option: Bool)
    /// A tracked note's current viewport rectangle, or nil when it has scrolled out of view.
    case noteAnchor(id: String, rect: WebCSSRect?, marginX: Double? = nil)
    case openImage(WebImagePayload)
    /// A kept word, or the mark beside a line that touches an earlier note, was clicked.
    case trace(id: String, rect: WebCSSRect)
    case scroll(scrollY: Double?, index: Int?)
    /// The text around the top of the page, and where in it the visible part starts.
    case line(text: String, offset: Int)
    case contextHighlight(id: String?)
    case spine(index: Int)
    case selection(WebSelectionPayload)

    public static func parse(_ body: [String: Any]) -> WebBridgeMessage? {
        if let kind = body["kind"] as? String {
            switch kind {
            case "tts-manual-scroll":
                return .ttsManualScroll
            case "tts-stale":
                return .ttsContentStale
            case "tts-click-seek":
                return .ttsClickSeek(parseTTSHit(body))
            case "selection-cleared":
                return .selectionCleared
            case "help-place":
                guard let edge = parseDouble(body["edge"]), edge.isFinite else { return nil }
                return .helpPlace(line: parseRect(body["line"]), passage: parseRect(body["passage"]), edge: edge)
            case "copy":
                guard let code = bridgeString(body["code"]) else { return nil }
                return .copy(code: code)
            case "note", "open-highlight":
                guard let id = bridgeString(body["id"]) else { return nil }
                return .openAnnotation(id: id, option: body["option"] as? Bool == true)
            case "note-anchor":
                guard let id = bridgeString(body["id"]), !id.isEmpty else { return nil }
                if body["rect"] is NSNull { return .noteAnchor(id: id, rect: nil) }
                guard let rect = parseRect(body["rect"]),
                      rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
                let marginX = parseDouble(body["marginX"]).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                return .noteAnchor(id: id, rect: rect, marginX: marginX)
            case "trace":
                guard let id = bridgeString(body["id"]), !id.isEmpty, let rect = parseRect(body["rect"]) else { return nil }
                return .trace(id: id, rect: rect)
            case "open-image":
                guard let payload = parseImage(body) else { return nil }
                return .openImage(payload)
            case "scroll":
                return .scroll(scrollY: body["scrollY"] as? Double, index: parseInt(body["index"]))
            case "line":
                guard let text = body["text"] as? String, let offset = parseInt(body["at"]) else { return nil }
                return .line(text: text, offset: offset)
            case "context-highlight":
                return .contextHighlight(id: bridgeString(body["id"]))
            case "spine":
                guard let index = parseInt(body["index"]) else { return nil }
                return .spine(index: index)
            default:
                return nil
            }
        }
        guard let payload = parseSelection(body) else { return nil }
        return .selection(payload)
    }

    public static func parseImage(_ object: [String: Any]) -> WebImagePayload? {
        let src = (object["src"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let svg = (object["svg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSrc = (src?.isEmpty == false) ? src : nil
        let cleanSVG = (svg?.isEmpty == false) ? svg : nil
        guard cleanSrc != nil || cleanSVG != nil else { return nil }
        let width = parseDouble(object["width"]) ?? 0
        let height = parseDouble(object["height"]) ?? 0
        let alt = (object["alt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let bg = (object["background"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebImagePayload(
            src: cleanSrc,
            svgMarkup: cleanSVG,
            alt: alt,
            naturalWidth: width.isFinite ? max(width, 0) : 0,
            naturalHeight: height.isFinite ? max(height, 0) : 0,
            backgroundColor: (bg?.isEmpty == false) ? bg : nil
        )
    }

    public static func parseDouble(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    public static func parseSelection(_ object: [String: Any]) -> WebSelectionPayload? {
        guard let text = bridgeString(object["text"]) else { return nil }
        return WebSelectionPayload(
            text: text,
            index: parseInt(object["index"]),
            cfi: bridgeString(object["cfi"]),
            prefix: bridgeString(object["prefix"]) ?? "",
            suffix: bridgeString(object["suffix"]) ?? "",
            sentence: bridgeString(object["sentence"]) ?? text,
            ttsStart: parseTTSPosition(object["tts"]),
            rect: parseRect(object["rect"])
        )
    }

    public static func parseTTSHit(_ object: [String: Any]) -> WebTTSHit {
        WebTTSHit(
            position: parseTTSPosition(object["position"]),
            sectionIndex: parseInt(object["sectionIndex"]),
            text: bridgeString(object["text"]) ?? "",
            prefix: bridgeString(object["prefix"]) ?? "",
            suffix: bridgeString(object["suffix"]) ?? ""
        )
    }

    private static func bridgeString(_ value: Any?) -> String? {
        (value as? String)?.nativeUTF8Copy
    }

    public static func parseInt(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    public static func parseTTSPosition(_ value: Any?) -> TTSTextPosition? {
        guard let object = value as? [String: Any],
              let section = parseInt(object["sectionIndex"]),
              let offset = parseInt(object["offset"]) else { return nil }
        return TTSTextPosition(pageOrSection: section, utf16Offset: offset)
    }

    public static func parseRect(_ value: Any?) -> WebCSSRect? {
        guard let rect = value as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? {
            if let value = rect[key] as? NSNumber { return value.doubleValue }
            if let value = rect[key] as? Double { return value }
            return nil
        }
        guard let x = number("x"), let y = number("y"),
              let width = number("width"), let height = number("height"),
              width > 1, height > 1 else { return nil }
        return WebCSSRect(x: x, y: y, width: width, height: height)
    }
}

/// Pure reflow-zoom math for EPUB and Markdown web documents.
public enum WebZoom {
    public static let minScale: Double = 0.6
    public static let maxScale: Double = 2.4
    public static let defaultScale: Double = 1.0
    public static let smartZoomScale: Double = 1.25

    public static func clamp(_ scale: Double) -> Double {
        guard scale.isFinite else { return defaultScale }
        return min(max(scale, minScale), maxScale)
    }

    /// Applies a multiplicative zoom step (e.g. ⌘+ / ⌘−).
    public static func stepped(from scale: Double, factor: Double) -> Double {
        guard factor.isFinite, factor > 0 else { return clamp(scale) }
        return clamp(scale * factor)
    }

    /// Applies a macOS trackpad `NSEvent.magnification` delta smoothly and symmetrically.
    public static func magnified(from scale: Double, delta: Double) -> Double {
        guard delta.isFinite else { return clamp(scale) }
        let bounded = min(max(delta, -4), 4)
        return clamp(clamp(scale) * exp(bounded))
    }

    /// Target scale for a two-finger double-tap smart magnify gesture.
    public static func smartToggled(from scale: Double) -> Double {
        abs(clamp(scale) - defaultScale) > 0.05 ? defaultScale : smartZoomScale
    }

    /// User-facing percentage label, e.g. `"115%"`.
    public static func percentageLabel(for scale: Double) -> String {
        "\(Int((clamp(scale) * 100).rounded()))%"
    }
}
