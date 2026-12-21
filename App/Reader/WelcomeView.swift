import AppKit
import PDFKit
import ReaderCore
import SwiftUI

struct WelcomeView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var selection: String?
    @State private var recentURLs: [URL] = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
    @State private var shelf: [String: LibraryShelfSummary] = [:]
    /// Bumped when a window becomes key, so recents, progress, and covers are read again.
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if updater.shouldShowBanner, let release = updater.state.availableRelease {
                WelcomeUpdateBanner(updater: updater, release: release)
            }
            Label("Reader", systemImage: "book")
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(AITheme.ruleAccent)
            Text("Open a PDF, EPUB, Markdown, or HTML file. Drop one here, or press Return on a recent one.")
                .foregroundStyle(.secondary)
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }
                .help(AppShortcuts.tooltip("Open a PDF, EPUB, Markdown, or HTML book", for: .openDocument))
            if recentURLs.isEmpty {
                ContentUnavailableView("No recent books", systemImage: "books.vertical", description: Text("Open a PDF, EPUB, Markdown, or HTML file to start reading."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                    ForEach(recentURLs, id: \.path) { url in
                        WelcomeTile(
                            url: url,
                            summary: shelf[url.path],
                            refresh: refresh,
                            selected: selection == url.path
                        )
                        .onTapGesture { selection = url.path }
                        .focusable()
                        .onKeyPress(keys: [.return], phases: .down) { _ in
                            openRecent(url)
                            return .handled
                        }
                    }
                }
            }
        }
        .task(id: refresh) { await loadShelf() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh &+= 1
        }
        .onKeyPress(keys: [.return], phases: .down) { _ in
            guard let selection else { return .ignored }
            openRecent(URL(fileURLWithPath: selection))
            return .handled
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: ReaderCardPalette.paper))
        .tint(AITheme.ruleAccent)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
                }
            }
            return true
        }
    }

    private func openRecent(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
    }

    private func loadShelf() async {
        let urls = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
        recentURLs = urls
        let paths = urls.map(\.path)
        let fs = AppEnvironment.current.fs
        let loaded = await Task.detached(priority: .userInitiated) {
            return LibraryShelfSummary.summaries(for: paths, index: LibraryIndexRepository.shared.load(), fs: fs)
        }.value
        if !Task.isCancelled { shelf = loaded }
    }
}

private struct WelcomeUpdateBanner: View {
    @ObservedObject var updater: AppUpdater
    var release: UpdateRelease

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: updater.state.stagedAppURL != nil ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(AITheme.ruleAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        .background(AITheme.ruleAccent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AITheme.ruleAccent.opacity(0.25)))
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

private struct WelcomeTile: View {
    var url: URL
    var summary: LibraryShelfSummary?
    var refresh: Int
    var selected: Bool
    @State private var cover: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                tileImage
                    .frame(maxWidth: .infinity, minHeight: 88, maxHeight: 112)
                    .background(Color(nsColor: .textBackgroundColor))
                if summary?.vaultBacked == true {
                    Image(systemName: "link")
                        .font(.caption)
                        .padding(4)
                }
            }
            Text(url.deletingPathExtension().lastPathComponent).font(.callout).lineLimit(2)
            if let page = summary?.page {
                Text("Page \(page)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? AITheme.ruleAccent.opacity(0.18) : Color(nsColor: .quaternaryLabelColor).opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? AITheme.ruleAccent : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
    }

    @ViewBuilder private var tileImage: some View {
        Group {
            if let cover {
                Image(nsImage: cover).resizable().scaledToFit()
            } else {
                Image(systemName: BookKind.from(path: url.path)?.isArticle == true ? "doc.richtext" : "book.closed")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 88)
            }
        }
        .task(id: "\(refresh)|\(url.path)") { loadCover() }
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
