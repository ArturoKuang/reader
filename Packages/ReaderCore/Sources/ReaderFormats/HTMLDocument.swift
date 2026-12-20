import Foundation
import ReaderModels

/// The index WebKit returns for the same sections used by selection and Read Aloud.
public struct HTMLDocument: Decodable, Sendable {
    public struct Section: Decodable, Sendable {
        public let heading: String
        public let level: Int
        public let text: String
    }

    public let title: String
    public let sections: [Section]

    public func bookText(fallbackTitle: String) -> BookText {
        let name = title.isEmpty ? sections.first(where: { !$0.heading.isEmpty })?.heading ?? fallbackTitle : title
        return BookText(title: name, pages: sections.enumerated().map { index, section in
            BookPage(marker: "section \(index + 1)", section: section.heading.isEmpty ? name : section.heading, text: section.text)
        })
    }

    /// Only Reader's WKUserScript runs. Never interpolate file contents into this shell.
    public static let shell = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline' reader-local:; img-src reader-local: data:; font-src reader-local: data:">
    <style>
    \(MarkdownHTMLRenderer.stylesheet)
    a:any-link { color: var(--accent); }
    body:not([data-theme="original"]) { background: var(--bg); color: var(--fg); }
    #reader-html-article { overflow-wrap: anywhere; column-gap: var(--page-margin); }
    </style>
    </head><body data-theme="original"><article id="reader-html-article"></article></body></html>
    """
}
