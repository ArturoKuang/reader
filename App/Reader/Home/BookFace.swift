import AppKit
import PDFKit
import ReaderCore
import SwiftUI

/// A book as it looks on the shelf: its own cover, and its author when the book says so.
struct BookFace {
    var image: NSImage?
    var author: String?
    /// How the text begins, for a file that has no cover.
    var opening: String?
}

/// Reads covers one at a time and keeps small copies, so the shelf does not open every book.
actor BookFaces {
    static let shared = BookFaces()
    private struct Card: Codable {
        var author: String?
        var hasCover: Bool
    }
    private static let width = 360
    private var known: [String: BookFace] = [:]

    func face(of entry: LibraryEntry) -> BookFace {
        if let face = known[entry.fingerprint] { return face }
        let face = stored(entry) ?? made(entry)
        known[entry.fingerprint] = face
        return face
    }

    private func file(_ entry: LibraryEntry, _ ending: String) -> URL {
        let env = AppEnvironment.current
        let folder = Paths.join(Paths.join(env.paths.caches, "Reader"), "Covers")
        return URL(fileURLWithPath: Paths.join(env.ensureDirectory(folder), entry.fingerprint.replacingOccurrences(of: ":", with: "-") + ending))
    }

    private func stored(_ entry: LibraryEntry) -> BookFace? {
        guard let data = try? Data(contentsOf: file(entry, ".json")), let card = try? JSONDecoder().decode(Card.self, from: data) else { return nil }
        guard card.hasCover else { return BookFace(author: card.author) }
        guard let image = NSImage(contentsOf: file(entry, ".jpg")) else { return nil }
        return BookFace(image: image, author: card.author)
    }

    private func made(_ entry: LibraryEntry) -> BookFace {
        let url = URL(fileURLWithPath: entry.bookPath)
        var picture: CGImage?
        var author: String?
        switch BookKind.from(path: entry.bookPath) {
        case .pdf:
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return BookFace() }
            let shape = page.bounds(for: .cropBox)
            let height = CGFloat(Self.width) * max(shape.height, 1) / max(shape.width, 1)
            picture = page.thumbnail(of: NSSize(width: CGFloat(Self.width), height: height), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .epub:
            guard let data = try? Data(contentsOf: url), let book = try? EPUBBook(data: data) else { return BookFace() }
            author = book.creator
            picture = book.cover.flatMap(Self.small)
        case .markdown, .html, nil:
            return BookFace(opening: opening(entry))
        }
        if let picture, let jpeg = NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            try? jpeg.write(to: file(entry, ".jpg"))
        }
        try? JSONEncoder().encode(Card(author: author, hasCover: picture != nil)).write(to: file(entry, ".json"))
        return BookFace(image: picture.map { NSImage(cgImage: $0, size: .zero) }, author: author)
    }

    private func opening(_ entry: LibraryEntry) -> String? {
        let env = AppEnvironment.current
        var text = BookTextCache.load(caches: env.paths.caches, fingerprint: entry.fingerprint, fs: env.fs)
        if BookKind.from(path: entry.bookPath) == .markdown, let data = try? env.fs.read(entry.bookPath) {
            text = MarkdownDocumentModel.parse(source: String(decoding: data, as: UTF8.self), fileName: Paths.name(entry.bookPath)).bookText()
        }
        let start = (text?.pages.prefix(4).map(\.text).joined(separator: "\n") ?? "").prefix(900)
        return start.isEmpty ? nil : String(start)
    }

    private static func small(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width * 3 / 2,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }
}

struct CoverView: View {
    var entry: LibraryEntry
    var face: BookFace?
    /// Too small for words.
    var tiny = false
    @Environment(\.colorScheme) private var scheme

    private var kind: BookKind? { BookKind.from(path: entry.bookPath) }
    private var paper: Bool { face?.image == nil && (kind == .markdown || kind == .html) && !isSample }
    private var isSample: Bool { entry.fingerprint == ReaderSample.fingerprint }

    var body: some View {
        // A clear box sets the shape, so a picture of any size fills it and is cut evenly.
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { art }
            .overlay {
                if !paper, !tiny {
                    LinearGradient(stops: [.init(color: .black.opacity(0.16), location: 0), .init(color: .white.opacity(0.14), location: 0.025), .init(color: .clear, location: 0.06)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            // White paper glares on a dark page.
            .overlay { if scheme == .dark { Color.black.opacity(0.12) } }
            .clipShape(RoundedRectangle(cornerRadius: tiny ? 2 : 4))
            .overlay { RoundedRectangle(cornerRadius: tiny ? 2 : 4).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5) }
            .shadow(color: .black.opacity(tiny ? 0 : 0.12), radius: 1, y: 1)
            .shadow(color: .black.opacity(tiny ? 0 : 0.2), radius: 8, y: 6)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var art: some View {
        if let image = face?.image {
            Image(nsImage: image).resizable().scaledToFill()
        } else if paper {
            GeometryReader { box in
                Color.white.overlay(alignment: .topLeading) {
                    if !tiny {
                        VStack(alignment: .leading, spacing: box.size.width * 0.06) {
                            Text((kind == .markdown ? "# " : "") + entry.title)
                                .font(.system(size: box.size.width * 0.096, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color(red: 0.14, green: 0.13, blue: 0.12))
                            if let opening = face?.opening {
                                Text(opening).font(.system(size: box.size.width * 0.05, design: .monospaced)).lineSpacing(box.size.width * 0.018)
                                    .foregroundStyle(Color(red: 0.42, green: 0.41, blue: 0.39))
                            }
                        }
                        .padding(box.size.width * 0.09)
                    }
                }
            }
        } else {
            BookCover(seed: Int(entry.fingerprint.dropFirst("sha256:".count).prefix(4), radix: 16) ?? 0, gravity: isSample)
        }
    }
}

/// Loads the face for whatever is drawn with it.
struct WithFace<Content: View>: View {
    var entry: LibraryEntry
    @ViewBuilder var content: (BookFace?) -> Content
    @State private var face: BookFace?

    var body: some View {
        content(face).task(id: entry.fingerprint) { face = await BookFaces.shared.face(of: entry) }
    }
}
