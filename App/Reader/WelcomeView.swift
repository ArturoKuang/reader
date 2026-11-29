import AppKit
import PDFKit
import ReaderCore
import SwiftUI

private enum WelcomeThumbnailCache {
    static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        return cache
    }()
}

private struct WelcomeBookMeta: Equatable {
    var vaultBacked: Bool
    var progress: String?
}

struct WelcomeView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var selection: String?
    @State private var recentURLs: [URL] = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
    @State private var metadataByPath: [String: WelcomeBookMeta] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if updater.shouldShowBanner, let release = updater.state.availableRelease {
                WelcomeUpdateBanner(updater: updater, release: release)
            }
            Text("Reader").font(.largeTitle.weight(.semibold))
            Text("Open a PDF, EPUB, or Markdown file. Drop one here, or press Return on a recent one.")
                .foregroundStyle(.secondary)
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }
                .help("Open a PDF or EPUB book (⌘O)")
            if recentURLs.isEmpty {
                ContentUnavailableView("No recent books", systemImage: "books.vertical", description: Text("Open a PDF, EPUB, or Markdown file to start reading."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                    ForEach(recentURLs, id: \.path) { url in
                        WelcomeTile(
                            url: url,
                            selected: selection == url.path,
                            meta: metadataByPath[url.path]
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
        .task {
            await loadMetadata()
        }
        .onKeyPress(keys: [.return], phases: .down) { _ in
            guard let selection else { return .ignored }
            openRecent(URL(fileURLWithPath: selection))
            return .handled
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    private func loadMetadata() async {
        let urls = Array(NSDocumentController.shared.recentDocumentURLs.prefix(12))
        recentURLs = urls
        let indexPath = AppPaths.indexFile
        let computed: [String: WelcomeBookMeta] = await Task.detached(priority: .utility) {
            let fs = LocalFileSystem()
            let index = LibraryIndex.load(from: indexPath, fs: fs)
            let byPath = Dictionary(index.documents.map { ($0.bookPath, $0) }, uniquingKeysWith: { first, _ in first })
            var map: [String: WelcomeBookMeta] = [:]
            for url in urls {
                guard let entry = byPath[url.path] else { continue }
                let vaultBacked = entry.vaultBookFolder != nil
                    || fs.exists(Paths.join(entry.sidecarPath, ".reader-state.json"))
                var progress: String?
                let statePath = Paths.join(entry.sidecarPath, "state.json")
                if let data = try? fs.read(statePath),
                   let state = try? JSONDecoder().decode(ViewState.self, from: data),
                   state.page > 1 {
                    progress = "Page \(state.page)"
                } else if vaultBacked {
                    let vaultView = VaultBookSettings.load(bookFolder: entry.vaultBookFolder ?? entry.sidecarPath, fs: fs).view
                    if vaultView.page > 1 {
                        progress = "Page \(vaultView.page)"
                    }
                }
                map[url.path] = WelcomeBookMeta(vaultBacked: vaultBacked, progress: progress)
            }
            return map
        }.value
        metadataByPath = computed
    }
}

private struct WelcomeUpdateBanner: View {
    @ObservedObject var updater: AppUpdater
    var release: UpdateRelease

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: updater.state.stagedAppURL != nil ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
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
        .background(Color.accentColor.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.25)))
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
    var selected: Bool
    var meta: WelcomeBookMeta?
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                tileImage
                    .frame(maxWidth: .infinity, minHeight: 88, maxHeight: 112)
                    .background(Color(nsColor: .textBackgroundColor))
                if meta?.vaultBacked == true {
                    Image(systemName: "link")
                        .font(.caption)
                        .padding(4)
                }
            }
            Text(url.deletingPathExtension().lastPathComponent).font(.callout).lineLimit(2)
            if let progress = meta?.progress {
                Text(progress).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor.opacity(0.18) : Color(nsColor: .quaternaryLabelColor).opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
        .task(id: url) {
            guard url.pathExtension.lowercased() == "pdf" else { return }
            let key = url.path as NSString
            if let cached = WelcomeThumbnailCache.cache.object(forKey: key) {
                thumbnail = cached
                return
            }
            let rendered: NSImage? = await Task.detached(priority: .utility) {
                guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
                return page.thumbnail(of: NSSize(width: 160, height: 200), for: .mediaBox)
            }.value
            if let rendered {
                WelcomeThumbnailCache.cache.setObject(rendered, forKey: key)
                thumbnail = rendered
            }
        }
    }

    @ViewBuilder private var tileImage: some View {
        if let thumbnail {
            Image(nsImage: thumbnail).resizable().scaledToFit()
        } else {
            Image(systemName: BookKind.from(path: url.path) == .markdown ? "doc.richtext" : "book.closed")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 88)
        }
    }
}
