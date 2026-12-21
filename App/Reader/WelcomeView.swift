import AppKit
import PDFKit
import ReaderCore
import SwiftUI

/// A local, annotatable copy. Looking at the Library alone creates no files.
enum ReaderSample {
    static let title = "A Field Guide to Gravity"
    private static let resource = Bundle.main.url(forResource: "gravity", withExtension: "md")

    /// An imported copy may have the same artwork. Only the managed path changes sync behavior.
    static let fingerprint: String? = {
        guard let resource, let bytes = try? Data(contentsOf: resource) else { return nil }
        return "sha256:" + SHA256.hex(bytes)
    }()

    static var url: URL {
        URL(fileURLWithPath: AppEnvironment.current.paths.support, isDirectory: true)
            .appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent(title + ".md")
    }

    static func matches(_ book: URL) -> Bool {
        guard book.lastPathComponent == title + ".md" else { return false }
        let expected = url
        return book.standardizedFileURL.path == expected.standardizedFileURL.path
            || book.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path
    }

    static func prepare() throws -> URL {
        let destination = url
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { return destination }
        guard let source = resource else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: destination)
        return destination
    }
}

struct WelcomeView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var recentURLs: [URL] = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
    @State private var shelf: [String: LibraryShelfSummary] = [:]
    @State private var seeds: [String: Int] = [:]
    @State private var sampleCopies: Set<String>?
    @State private var dropping = false
    @State private var refresh = 0

    private var sampleOnShelf: URL? {
        recentURLs.first(where: ReaderSample.matches)
            ?? recentURLs.first { sampleCopies?.contains($0.path) == true }
    }

    private var showDropArea: Bool {
        recentURLs.isEmpty || (recentURLs.count == 1 && sampleOnShelf != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "book")
                    .font(.system(size: 27, weight: .light))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "bookmark.fill").font(.system(size: 12)).foregroundStyle(Paper.rust)
                            .offset(x: -4, y: -3)
                    }
                    .offset(y: 3)
                    .accessibilityHidden(true)
                Text("Library").font(Paper.serif(36)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    (NSApp.delegate as? AppDelegate)?.showSettings(nil)
                } label: {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly).font(.title3)
                }
                .buttonStyle(.borderless)
                .help("Settings")
                Button {
                    NSDocumentController.shared.openDocument(nil)
                } label: {
                    Label("Open…", systemImage: "folder")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(AccessibilityID.libraryOpenButton)
                .help(AppShortcuts.tooltip("Open a PDF, EPUB, Markdown, or HTML book", for: .openDocument))
            }
            .padding(.top, 21)
            .padding(.bottom, 16)
            rule
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if updater.shouldShowBanner, let release = updater.state.availableRelease {
                        WelcomeUpdateBanner(updater: updater, release: release)
                            .padding(.top, 16)
                    }
                    if let first = recentURLs.first {
                        Paper.kicker("Continue reading").padding(.top, 20)
                        row(first, featured: true)
                        rule
                        if recentURLs.count > 1 {
                            Paper.kicker("Recently opened").padding(.top, 17)
                            ForEach(recentURLs.dropFirst(), id: \.path) { url in
                                row(url)
                                rule
                            }
                        }
                    }
                    if showDropArea {
                        Button {
                            NSDocumentController.shared.openDocument(nil)
                        } label: {
                            VStack(spacing: 7) {
                                Image(systemName: "tray.and.arrow.down")
                                    .font(.system(size: 26, weight: .light)).foregroundStyle(Paper.accent)
                                Text("Drop a book here").font(Paper.serif(23))
                                Text("PDF, EPUB, Markdown or HTML").foregroundStyle(Paper.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if recentURLs.isEmpty { rule }
                    }
                    if sampleOnShelf == nil && (recentURLs.isEmpty || sampleCopies != nil) {
                        Paper.kicker("Sample book").padding(.top, 20)
                        row(ReaderSample.url, featured: recentURLs.isEmpty, sample: true)
                    }
                }
                .padding(.bottom, 16)
                .padding(.horizontal, 8)
            }
            .padding(.horizontal, -8)
            if !showDropArea {
                rule
                Label("Drop a PDF, EPUB, Markdown or HTML file here", systemImage: "tray.and.arrow.down")
                    .font(.callout).foregroundStyle(Paper.secondary).padding(.vertical, 13)
            }
        }
        .frame(minWidth: 340, maxWidth: 700, minHeight: 280)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Paper.ink)
        .background(Paper.sheet)
        .tint(Paper.accent)
        .task(id: refresh) { await loadShelf() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh &+= 1
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Paper.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { open(url) }
            }
            return true
        }
    }

    private var rule: some View { Rectangle().fill(Paper.line).frame(height: 1) }

    @ViewBuilder
    private func row(_ url: URL, featured: Bool = false, sample: Bool = false) -> some View {
        let gravity = sample || ReaderSample.matches(url) || sampleCopies?.contains(url.path) == true
        let row = WelcomeRow(url: url, summary: shelf[url.path], seed: seeds[url.path] ?? 0, refresh: refresh,
                             featured: featured, sample: sample, gravity: gravity) { open(url) }
            .id(url.path)
        if sample || sampleOnShelf?.path == url.path {
            row.accessibilityIdentifier(AccessibilityID.librarySampleButton)
        } else {
            row
        }
    }

    private func open(_ url: URL) {
        do {
            let target = ReaderSample.matches(url) ? try ReaderSample.prepare() : url
            NSDocumentController.shared.openDocument(withContentsOf: target, display: true) { _, _, _ in }
        } catch {
            NSApp.presentError(error)
        }
    }

    private func loadShelf() async {
        let urls = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
        let paths = urls.map(\.path)
        let fs = AppEnvironment.current.fs
        let loaded = await Task.detached(priority: .userInitiated) {
            let index = LibraryIndexRepository.shared.load()
            let summaries = LibraryShelfSummary.summaries(for: paths, index: index, fs: fs)
            var seeds: [String: Int] = [:]
            var copies: Set<String> = []
            for entry in index.documents where summaries[entry.bookPath] != nil {
                seeds[entry.bookPath] = Int(entry.fingerprint.dropFirst("sha256:".count).prefix(4), radix: 16)
                if entry.fingerprint == ReaderSample.fingerprint { copies.insert(entry.bookPath) }
            }
            return (summaries: summaries, seeds: seeds, copies: copies)
        }.value
        guard !Task.isCancelled else { return }
        recentURLs = urls
        shelf = loaded.summaries
        seeds = loaded.seeds
        sampleCopies = loaded.copies
    }
}

private struct WelcomeUpdateBanner: View {
    @ObservedObject var updater: AppUpdater
    var release: UpdateRelease

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: updater.state.stagedAppURL != nil ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(Paper.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
            }
            Spacer()
            if case .downloading(_, let fraction) = updater.state {
                if let fraction {
                    ProgressView(value: fraction)
                        .frame(width: 72)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            } else {
                Button("Details") {
                    (NSApp.delegate as? AppDelegate)?.showUpdateWindow(activateApp: true)
                }
                .controlSize(.small)
                Button(updater.state.stagedAppURL != nil ? "Restart to Update" : "Update & Restart") {
                    (NSApp.delegate as? AppDelegate)?.installUpdate(release)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button {
                    updater.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
            }
        }
        .padding(10)
        .background(Paper.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Paper.accent.opacity(0.25)))
    }

    private var title: String {
        switch updater.state {
        case .readyToInstall:
            return "Reader \(release.version) is ready"
        case .downloading:
            return "Downloading Reader \(release.shortSHA)…"
        default:
            return "Update available: \(release.version)"
        }
    }

    private var subtitle: String {
        switch updater.state {
        case .readyToInstall:
            return updater.autoInstallOnQuit
                ? "Will install automatically when you quit, or restart now."
                : "Verified and ready to install."
        case .downloading(_, let fraction):
            return fraction.map { "\(Int($0 * 100))% downloaded" } ?? "Downloading in background…"
        default:
            return "Signed release from main."
        }
    }
}

private struct WelcomeRow: View {
    let url: URL
    let summary: LibraryShelfSummary?
    let seed: Int
    let refresh: Int
    let featured: Bool
    let sample: Bool
    let gravity: Bool
    let open: () -> Void
    @State private var cover: NSImage?
    @State private var pages: Int?
    @State private var countedDocument: String?
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: featured ? 20 : 16) {
                Group {
                    if let cover {
                        Image(nsImage: cover).resizable().scaledToFit().accessibilityHidden(true)
                    } else {
                        BookCover(seed: seed, gravity: gravity)
                    }
                }
                .frame(width: featured ? 76 : 42, height: featured ? 106 : 59)
                .shadow(color: Color.black.opacity(0.18), radius: 2, x: 1, y: 2)
                .task(id: "\(refresh)|\(url.path)") { loadCover() }
                VStack(alignment: .leading, spacing: featured ? 7 : 4) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(Paper.serif(featured ? 25 : 19))
                        .lineLimit(2).truncationMode(.middle)
                    if sample {
                        if featured {
                            Text("The Moon is falling too. It just keeps missing the Earth.")
                                .font(Paper.serif(16, italic: true)).foregroundStyle(Paper.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("Read sample").font(.callout.weight(.medium)).foregroundStyle(Paper.accent)
                    } else {
                        metadata
                        if let page = summary?.page, let pages, pages >= page, pages > 1 {
                            let tick = Int((Double(page - 1) * 8 / Double(pages - 1)).rounded())
                            HStack(spacing: 5) {
                                ForEach(0..<9, id: \.self) { index in
                                    Capsule()
                                        .fill(index == tick ? Paper.rust : index < tick ? Paper.accent : Paper.line)
                                        .frame(width: 3, height: index == tick ? 13 : 8)
                                }
                            }
                            .accessibilityHidden(true)
                        }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: featured ? "arrow.right" : "chevron.right")
                    .font(.system(size: featured ? 16 : 12, weight: .medium))
                    .foregroundStyle(featured || hovered ? Paper.accent : Paper.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, featured ? 16 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if hovered { RoundedRectangle(cornerRadius: 8).fill(Paper.subtle).padding(.horizontal, -7) }
            }
        }
        .buttonStyle(.plain)
        .task(id: "\(refresh)|\(summary?.page ?? 0)") {
            guard featured, summary?.page != nil, url.pathExtension.lowercased() == "pdf",
                  let stamp = BookFileStamp(url: url) else { return }
            let key = "\(stamp.size)|\(stamp.modified.timeIntervalSince1970)"
            guard key != countedDocument else { return }
            let source = url
            let count = await Task.detached(priority: .utility) { PDFDocument(url: source)?.pageCount }.value
            guard !Task.isCancelled else { return }
            pages = count
            countedDocument = key
        }
        .help(sample ? "Open the sample book" : url.path)
        .onHover { hovered = $0 }
        .onKeyPress(.return) { open(); return .handled }
    }

    private var metadata: some View {
        HStack(spacing: 8) {
            Text(BookKind.from(path: url.path) == .markdown ? "Markdown" : url.pathExtension.uppercased())
            if let page = summary?.page {
                Text("·")
                if let pages, pages >= page {
                    Text("Page \(page) of \(pages)")
                } else {
                    Text("Page \(page)")
                }
            }
            if summary?.vaultBacked == true { Label("Vault", systemImage: "link") }
        }
        .monospacedDigit().font(.callout).foregroundStyle(Paper.secondary)
    }

    /// Shows the PDF's first page, rendering it off the main thread if it is not cached.
    private func loadCover() {
        guard url.pathExtension.lowercased() == "pdf", let stamp = BookFileStamp(url: url) else { return }
        let spec = ThumbnailSpec(
            documentID: "welcome|\(url.path)|\(stamp.size)|\(stamp.modified.timeIntervalSince1970)",
            pageIndex: 0, rotation: 0, pointWidth: 160, pointHeight: 200,
            scale: Double(NSScreen.main?.backingScaleFactor ?? 2)
        )
        if let stored = ThumbnailRenderer.shared.cachedImage(for: spec.cacheKey) {
            cover = stored
            return
        }
        let bookURL = url
        // Not withdrawn when the tile goes away: the result is cached for the next showing.
        _ = ThumbnailRenderer.shared.request(key: spec.cacheKey, cost: spec.byteCost, render: {
            guard let document = PDFDocument(url: bookURL), let page = document.page(at: 0) else { return nil }
            return withExtendedLifetime(document) {
                page.thumbnail(of: NSSize(width: spec.pixelWidth, height: spec.pixelHeight), for: .mediaBox)
            }
        }, completion: { image in
            if let image { cover = image }
        })
    }
}
