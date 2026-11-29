import AppKit
import PDFKit
import ReaderCore
import ReaderSync
import SwiftUI

struct WelcomeView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var selection: String?
    @State private var shelf: [String: LibraryShelfSummary] = [:]
    /// Bumped when a window becomes key, so progress and covers are read again.
    @State private var refresh = 0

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
            let urls = NSDocumentController.shared.recentDocumentURLs
            if urls.isEmpty {
                ContentUnavailableView("No recent books", systemImage: "books.vertical", description: Text("Open a PDF, EPUB, or Markdown file to start reading."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                    ForEach(urls.prefix(12), id: \.path) { url in
                        WelcomeTile(url: url, summary: shelf[url.path], refresh: refresh, selected: selection == url.path)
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
        .onKeyPress(keys: [.return], phases: .down) { _ in
            guard let selection else { return .ignored }
            openRecent(URL(fileURLWithPath: selection))
            return .handled
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: refresh) { await loadShelf() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh &+= 1
        }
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
        let paths = NSDocumentController.shared.recentDocumentURLs.prefix(12).map(\.path)
        let indexFile = AppPaths.indexFile
        let loaded = await Task.detached(priority: .userInitiated) {
            let fs = LocalFileSystem()
            return LibraryShelfSummary.summaries(for: paths, index: LibraryIndex.load(from: indexFile, fs: fs), fs: fs)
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
    var summary: LibraryShelfSummary?
    var refresh: Int
    var selected: Bool
    @State private var cover: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                tileImage
                    .frame(maxWidth: .infinity, minHeight: 88)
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
        .background(selected ? Color.accentColor.opacity(0.18) : Color(nsColor: .quaternaryLabelColor).opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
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
                Image(systemName: BookKind.from(path: url.path) == .markdown ? "doc.richtext" : "book.closed").font(.largeTitle).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 88)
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

struct MarkJumpOverlay: View {
    @ObservedObject var session: ReaderSession
    var jump: (MarkEntry) -> Void
    var close: () -> Void

    var body: some View {
        let sections = MarkList.sections(local: session.marks, global: session.globalMarks)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Marks").font(.headline)
                Spacer()
                Button("Close", action: close).buttonStyle(.borderless)
                    .help("Close marks overlay (Esc)")
            }
            if sections.isEmpty {
                Text("Press m and a letter to set a mark.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sections) { section in
                    Text(section.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, section.id == sections.first?.id ? 0 : 6)
                    ForEach(section.lines) { line in
                        Button {
                            let mark = session.marks.first { $0.id == line.id } ?? session.globalMarks.first { $0.id == line.id }
                            if let mark { jump(mark) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(line.symbol).font(.body.monospaced().weight(.semibold)).frame(width: 22, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(line.location).font(.callout)
                                    if !line.snippet.isEmpty {
                                        Text(line.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }
}

struct SidebarView: View {
    @ObservedObject var session: ReaderSession
    @State private var outlineSelection: String?
    @State private var hoveredMarkID: String?

    private var sidebarPick: Binding<SidebarMode?> {
        Binding(
            get: {
                switch session.sidebar {
                case .thumbnails, .tableOfContents, .marks:
                    return session.sidebar
                default:
                    return nil
                }
            },
            set: { mode in
                guard let mode else { return }
                session.setSidebar(mode)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Sidebar", selection: sidebarPick) {
                Text("Pages").tag(Optional(SidebarMode.thumbnails))
                Text("Contents").tag(Optional(SidebarMode.tableOfContents))
                Text("Marks").tag(Optional(SidebarMode.marks))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .help("Switch sidebar view between Pages, Contents, and Marks")
            .background(ClearSegmentSelection(clear: session.sidebar == .highlightsAndNotes))
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 4)
            if let notice = session.notice {
                VStack(alignment: .leading, spacing: 6) {
                    Text(notice).font(.caption)
                    HStack {
                        if session.needsReanchor {
                            Button("Re-anchor") { session.reanchor() }
                                .help("Match existing notes and highlights to the updated book text")
                        }
                        if session.offerMoveTo != nil {
                            Button("Move notes") { session.acceptMove() }
                                .help("Move sidecar notes next to the book file")
                        }
                        Button("Dismiss") { session.dismissNotice() }
                            .help("Dismiss this notice")
                    }
                }
                .padding(8)
            }
            switch session.sidebar {
            case .hidden, .contactSheet:
                Text(session.sidebar == .contactSheet ? "Contact sheet" : "Sidebar hidden")
                    .font(.caption).foregroundStyle(.secondary).padding()
            case .thumbnails:
                thumbnailList
            case .tableOfContents:
                outlineList
            case .highlightsAndNotes:
                annotationList
            case .bookmarks:
                bookmarkList
            case .marks:
                marksList
            case .searchResults:
                searchList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var thumbnailList: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let document = session.pdfDocument {
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        VStack(spacing: 6) {
                            PageThumb(document: document, documentID: session.fingerprint, index: index)
                                .frame(maxWidth: .infinity)
                                .aspectRatio(pageAspect(document, index), contentMode: .fit)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .stroke(session.page == index + 1 ? Color.accentColor : Color.black.opacity(0.12), lineWidth: session.page == index + 1 ? 2 : 1)
                                )
                                .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                            Text("\(index + 1)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 18)
                        .onTapGesture { jump(page: index + 1) }
                    }
                } else {
                    ForEach(Array(session.webSectionTitles.enumerated()), id: \.offset) { index, title in
                        Text(title).font(.callout).padding(.vertical, 6)
                            .onTapGesture { jump(page: index + 1) }
                    }
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder private var outlineList: some View {
        if session.outline.isEmpty {
            ContentUnavailableView("No table of contents", systemImage: "list.bullet", description: Text("This book has no contents to open."))
        } else {
        List(session.outline, selection: $outlineSelection) { row in
            Text(row.title)
                .font(.callout)
                .padding(.leading, CGFloat(row.depth) * 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .listStyle(.sidebar)
        .onChange(of: outlineSelection) { _, id in
            guard let id, let row = session.outline.first(where: { $0.id == id }) else { return }
            if let page = row.page {
                jump(page: page)
            } else if let cfi = row.cfi {
                if let anchor = MarkdownAnchor(value: cfi) { jumpMarkdown(anchor) } else { jumpEPUB(cfi) }
            }
        }
        }
    }

    private var searchList: some View {
        List {
            Section("\(session.searchHits.count) results") {
                ForEach(session.searchHits) { hit in
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.snippet).font(.callout).lineLimit(3)
                Text("\(hit.section) · p. \(hit.page)").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { jump(page: hit.page) }
                }
            }
        }
    }

    private var annotationList: some View {
        AnnotationBrowser(session: session) { item in jumpAnnotation(item) }
            .padding(8)
    }

    private func jumpAnnotation(_ item: Annotation) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(ReadingPosition(page: item.page, cfi: item.cfi, section: item.section, quote: item.quote))
    }

    private var marksList: some View {
        let sections = MarkList.sections(local: session.marks, global: session.globalMarks)
        let allIDs = sections.flatMap { $0.lines.map(\.id) }
        return VStack(alignment: .leading, spacing: 6) {
            if sections.isEmpty {
                ContentUnavailableView("No marks", systemImage: "bookmark", description: Text("Press m and a letter to set a mark."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    if session.markSelection.count > 1 {
                        Text("\(session.markSelection.count) selected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Delete") { session.deleteSelectedMarks() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .help("Delete all selected marks")
                        Spacer()
                        Button("Clear") { session.markSelection.removeAll() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .help("Clear mark selection (Esc)")
                    } else {
                        Text("\(allIDs.count) \(allIDs.count == 1 ? "mark" : "marks")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button("Select All") { session.markSelection = Set(allIDs) }
                            if !session.marks.isEmpty {
                                Button("Delete All in This Book", role: .destructive) {
                                    session.removeMarks(ids: Set(session.marks.map(\.id)))
                                }
                            }
                            if !allIDs.isEmpty {
                                Button("Delete All Marks", role: .destructive) {
                                    session.removeMarks(ids: Set(allIDs))
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Batch select or delete marks")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)

                List(selection: $session.markSelection) {
                    ForEach(sections) { section in
                        Section(section.title) {
                            ForEach(section.lines) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(line.symbol).font(.body.monospaced().weight(.semibold)).frame(width: 22, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(line.location).font(.callout)
                                        if !line.snippet.isEmpty {
                                            Text(line.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    if hoveredMarkID == line.id || session.markSelection.contains(line.id) {
                                        Button {
                                            session.removeMark(id: line.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Delete mark \(line.symbol)")
                                    }
                                }
                                .contentShape(Rectangle())
                                .onHover { hovering in
                                    hoveredMarkID = hovering ? line.id : (hoveredMarkID == line.id ? nil : hoveredMarkID)
                                }
                                .tag(line.id)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: session.markSelection) { _, ids in
                    guard ids.count == 1, let id = ids.first else { return }
                    jumpToMark(id: id)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count > 1 {
                        Button("Delete \(ids.count) Marks", role: .destructive) {
                            session.removeMarks(ids: ids)
                        }
                    } else if let id = ids.first {
                        Button("Jump to Mark") { jumpToMark(id: id) }
                        Button("Delete Mark", role: .destructive) { session.removeMark(id: id) }
                    }
                } primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { jumpToMark(id: id) }
                }
                .onDeleteCommand { session.deleteSelectedMarks() }
                .onExitCommand { session.markSelection.removeAll() }
                .onKeyPress(phases: .down) { press in
                    if press.key == KeyEquivalent("a"), press.modifiers.contains(.command), !press.modifiers.contains(.shift) {
                        session.markSelection = Set(allIDs)
                        return .handled
                    }
                    if press.key == .return, session.markSelection.count == 1, let id = session.markSelection.first {
                        jumpToMark(id: id)
                        return .handled
                    }
                    if press.key == .delete || press.characters == "\u{8}" || press.characters == "\u{7F}" || press.key == KeyEquivalent("x") {
                        guard !session.markSelection.isEmpty else { return .ignored }
                        session.deleteSelectedMarks()
                        return .handled
                    }
                    return .ignored
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func jumpToMark(id: String) {
        let mark = session.marks.first { $0.id == id } ?? session.globalMarks.first { $0.id == id }
        guard let mark else { return }
        if mark.scope == .global, mark.bookFingerprint != session.fingerprint, let path = mark.bookPath {
            ReaderWindowController.controller(for: session)?.openBookInOtherPane(url: URL(fileURLWithPath: path), position: mark.position)
            return
        }
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(mark.position)
    }

    private var bookmarkList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bookmarks").font(.headline)
                if session.bookmarks.isEmpty {
                    ContentUnavailableView("No bookmarks", systemImage: "bookmark", description: Text("Press ⌘D to bookmark this page."))
                }
                ForEach(session.bookmarks) { bookmark in
                    VStack(alignment: .leading) {
                        Text(bookmark.title).font(.callout)
                        Text(bookmark.page.map { "p. \($0)" } ?? bookmark.section ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    .onTapGesture {
                        guard let controller = ReaderWindowController.controller(for: session) else { return }
                        controller.reveal(ReadingPosition(page: bookmark.page, cfi: bookmark.cfi, section: bookmark.section))
                    }
                    .contextMenu {
                        Button("Rename") {
                            let alert = NSAlert()
                            alert.messageText = "Rename bookmark"
                            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
                            field.stringValue = bookmark.title
                            alert.accessoryView = field
                            alert.addButton(withTitle: "Rename")
                            alert.addButton(withTitle: "Cancel")
                            if alert.runModal() == .alertFirstButtonReturn {
                                session.renameBookmark(id: bookmark.id, title: field.stringValue)
                            }
                        }
                        Button("Remove") { session.removeBookmark(id: bookmark.id) }
                    }
                }
                Text("Marks").font(.headline).padding(.top, 8)
                Text("Lowercase marks stay in this book. Uppercase marks open whichever book they were set in. Press m, then a key. Press `, then the key to jump.").font(.caption).foregroundStyle(.secondary)
                ForEach(session.marks) { mark in
                    markRow(mark, global: false)
                }
                ForEach(session.globalMarks) { mark in
                    markRow(mark, global: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func markRow(_ mark: MarkEntry, global: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(mark.symbol)  \(mark.position.section ?? mark.position.page.map { "p. \($0)" } ?? "")")
                    .font(.callout.monospaced())
                Text(global ? (mark.documentTitle ?? "Another book") : "This book")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                session.removeMark(id: mark.id)
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Delete mark \(mark.symbol)")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if global, mark.bookFingerprint != session.fingerprint, let path = mark.bookPath {
                ReaderWindowController.controller(for: session)?.openBookInOtherPane(url: URL(fileURLWithPath: path), position: mark.position)
            } else if let controller = ReaderWindowController.controller(for: session) {
                controller.reveal(mark.position)
            }
        }
        .contextMenu {
            Button("Jump to Mark") { jumpToMark(id: mark.id) }
            Button("Delete Mark", role: .destructive) { session.removeMark(id: mark.id) }
        }
    }

    private func pageAspect(_ document: PDFDocument, _ index: Int) -> CGFloat {
        guard let page = document.page(at: index) else { return 0.72 }
        let box = page.bounds(for: .mediaBox)
        guard box.height > 0 else { return 0.72 }
        return box.width / box.height
    }

    private func jump(page: Int) {
        session.recordJump(from: ReadingPosition(page: session.page, zoom: session.zoom, section: session.sectionTitle), to: ReadingPosition(page: page))
        session.page = page
        session.onPageChange?()
        if let controller = ReaderWindowController.controller(for: session) {
            controller.reveal(ReadingPosition(page: page))
        }
    }

    private func jumpMarkdown(_ anchor: MarkdownAnchor) {
        let target = ReadingPosition(page: anchor.sectionIndex + 1, cfi: anchor.rawValue)
        session.recordJump(from: ReadingPosition(page: session.page, zoom: session.zoom, cfi: session.currentLocation(), section: session.sectionTitle), to: target)
        (NSApp.keyWindow?.windowController as? ReaderWindowController)?.reveal(target)
    }

    private func jumpEPUB(_ href: String) {
        if let index = session.epub?.spine.firstIndex(where: { href.hasPrefix($0.href) || $0.href == href }) {
            jump(page: index + 1)
        }
    }
}

struct PageThumb: NSViewRepresentable {
    var document: PDFDocument
    /// Stable across reloads of the same book, such as its fingerprint.
    var documentID: String
    var index: Int

    func makeNSView(context: Context) -> ThumbView { ThumbView() }
    func updateNSView(_ view: ThumbView, context: Context) {
        view.show(document.page(at: index), documentID: documentID, index: index)
    }
}

final class ThumbView: NSView {
    private var page: PDFPage?
    private var documentID = ""
    private var index = 0
    /// The image on screen, kept only while the view is in a window.
    private var cached: NSImage?
    private var cachedKey: String?
    private var ticket: ThumbnailRenderer.Ticket?
    private var requestedKey: String?

    func show(_ page: PDFPage?, documentID: String, index: Int) {
        if documentID != self.documentID || index != self.index {
            releaseImage()
        }
        self.page = page
        self.documentID = documentID
        self.index = index
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            releaseImage()
        } else {
            needsDisplay = true
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private func releaseImage() {
        cancelRequest()
        cached = nil
        cachedKey = nil
    }

    private func cancelRequest() {
        if let ticket { ThumbnailRenderer.shared.cancel(ticket) }
        ticket = nil
        requestedKey = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        guard let page else { return }
        let pageBox = page.bounds(for: .mediaBox)
        guard pageBox.width > 0, pageBox.height > 0 else { return }
        let quarterTurned = abs(page.rotation) % 180 == 90
        let aspect = quarterTurned ? pageBox.height / pageBox.width : pageBox.width / pageBox.height
        var target = bounds.insetBy(dx: 4, dy: 4)
        guard target.width > 0, target.height > 0 else { return }
        if target.width / target.height > aspect {
            let width = target.height * aspect
            target.origin.x += (target.width - width) / 2
            target.size.width = width
        } else {
            let height = target.width / aspect
            target.origin.y += (target.height - height) / 2
            target.size.height = height
        }
        let spec = ThumbnailSpec(
            documentID: documentID, pageIndex: index, rotation: page.rotation,
            pointWidth: Double(target.width), pointHeight: Double(target.height),
            scale: Double(window?.backingScaleFactor ?? 2)
        )
        let key = spec.cacheKey
        if cachedKey != key {
            if let stored = ThumbnailRenderer.shared.cachedImage(for: key) {
                cancelRequest()
                cached = stored
                cachedKey = key
            } else if window != nil {
                requestRender(page, spec: spec)
            }
        }
        // While a new size renders, the previous one is scaled into place.
        cached?.draw(in: target)
    }

    private func requestRender(_ page: PDFPage, spec: ThumbnailSpec) {
        let key = spec.cacheKey
        guard requestedKey != key else { return }
        cancelRequest()
        requestedKey = key
        // A page only holds its document weakly, and cannot draw without it.
        let document = page.document
        ticket = ThumbnailRenderer.shared.request(key: key, cost: spec.byteCost, render: {
            withExtendedLifetime(document) {
                page.thumbnail(of: NSSize(width: spec.pixelWidth, height: spec.pixelHeight), for: .mediaBox)
            }
        }, completion: { [weak self] image in
            guard let self, self.requestedKey == key else { return }
            self.ticket = nil
            // A failed render keeps `requestedKey`, so drawing does not retry it in a loop.
            guard let image else { return }
            self.requestedKey = nil
            self.cached = image
            self.cachedKey = key
            self.needsDisplay = true
        })
    }
}

struct ContactSheetView: View {
    var document: PDFDocument
    @ObservedObject var session: ReaderSession
    var select: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                ForEach(0..<document.pageCount, id: \.self) { index in
                    VStack {
                        PageThumb(document: document, documentID: session.fingerprint, index: index)
                            .aspectRatio(pageAspect(index), contentMode: .fit)
                            .frame(height: 180)
                        Text("\(index + 1)").font(.caption)
                    }
                    .onTapGesture { select(index + 1) }
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func pageAspect(_ index: Int) -> CGFloat {
        let box = document.page(at: index)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        return box.width / max(box.height, 1)
    }
}

struct WebContactSheet: View {
    @ObservedObject var session: ReaderSession
    var select: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180))], spacing: 12) {
                ForEach(Array(session.webSectionTitles.enumerated()), id: \.offset) { index, title in
                    Text(title).frame(maxWidth: .infinity, minHeight: 80).padding().background(Color(nsColor: .controlBackgroundColor)).onTapGesture { select(index) }
                }
            }
            .padding(20)
        }
    }
}

struct RightPanelView: View {
    @ObservedObject var session: ReaderSession
    @FocusState private var questionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Panel", selection: $session.panelTab) {
                Text("Notes \(session.annotations.count)").tag(PanelTab.notes)
                Text("Words \(session.words.count)").tag(PanelTab.words)
                Text("Ask AI").tag(PanelTab.askAI)
            }
            .pickerStyle(.segmented)
            .padding(8)
            .labelsHidden()
            .help("Switch inspector tab between Notes, Words, and Ask AI")
            Divider()
            switch session.panelTab {
            case .notes, .highlights:
                AnnotationBrowser(session: session) { item in jumpAnnotation(item) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .words:
                WordList(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .askAI:
                ask
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func jumpAnnotation(_ item: Annotation) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        controller.reveal(ReadingPosition(page: item.page, cfi: item.cfi, section: item.section, quote: item.quote))
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selection = session.selection, !selection.text.isEmpty {
                HStack {
                    Text("“\(selection.text)”").font(.callout).italic().lineLimit(3)
                    Spacer()
                    Button { session.selection = nil; session.chat = [] } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Clear selected passage and chat")
                }
            }
            ControlGroup {
                Button("Explain") { session.withSelection { session.ask(purpose: .explainSimply) } }
                    .help("Explain the selected passage in plain language")
                Button("Summarize") { session.withSelection { session.ask(purpose: .summarizeSection) } }
                    .help("Summarize the current section")
                Button("Define Terms") { session.withSelection { session.ask(purpose: .ask("Define the difficult terms in this passage.")) } }
                    .help("Define unfamiliar terms in this passage")
            }
            if session.tutorAvailable {
                Text("Tutor").font(.caption).foregroundStyle(.secondary)
                ControlGroup {
                    Button("Learn") { session.withSelection { session.askTutor(command: .learn, question: session.question) } }
                        .help("Start an interactive tutor exchange on this passage")
                    Button("Review") { session.withSelection { session.askTutor(command: .review, question: session.question) } }
                        .help("Review concepts from this chapter with the tutor")
                    Button("Wrap") { session.withSelection { session.askTutor(command: .wrap, question: session.question) } }
                        .help("Wrap up and log this chapter with the tutor")
                }
            }
            if let setup = session.aiSetup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Set up AI").font(.headline)
                    Text(setup).font(.callout)
                    Button("Open Settings…") { NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil) }
                        .help("Open Reader Settings to configure AI providers")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if session.chat.isEmpty {
                ContentUnavailableView("Ask about this passage", systemImage: "text.bubble", description: Text("Passages are sent to the chosen provider when you ask."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.chat) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.text).textSelection(.enabled).padding(8).background(line.mine ? Color.accentColor.opacity(0.15) : Color(nsColor: .quaternaryLabelColor).opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 8))
                            if !line.mine, !line.text.isEmpty {
                                HStack {
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(line.text, forType: .string)
                                    }
                                    .help("Copy answer to clipboard")
                                    Button("Save as Note") {
                                        session.answer = line.text
                                        session.saveAnswerAsNote()
                                    }
                                    .help("Save this answer as a note on the passage")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .id(line.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: session.chat.count) { _, _ in
                if let last = session.chat.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
            }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $session.question)
                    .font(.body)
                    .focused($questionFocused)
                    .frame(minHeight: 44, maxHeight: 80)
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        session.withSelection { session.askCurrentQuestion() }
                        return .handled
                    }
                if session.question.isEmpty {
                    Text("Ask about this passage — Return to send")
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: session.focusQuestion) { _, _ in questionFocused = true }
            HStack {
                Picker("Provider", selection: $session.askChoice) {
                    if session.tutorAvailable {
                        Text("Tutor (Claude Code · this book)").tag("tutor")
                    }
                    ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .help("Choose the AI provider for questions")
                .onAppear {
                    if session.askChoice.isEmpty {
                        session.askChoice = session.tutorAvailable ? "tutor" : session.provider.rawValue
                    }
                }
            if session.askChoice == "tutor" {
                Text(session.claudeSessionID == nil ? "New session" : "Resumed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
                Spacer()
                if session.asking {
                    Button("Stop") { session.stopAsk() }
                        .help("Cancel the current AI request")
                }
            }
        }
    }
}

struct WordList: View {
    @ObservedObject var session: ReaderSession
    @State private var query = ""
    @State private var sort = "recent"
    @State private var filter = "all"
    @State private var hoveredWordID: String?
    @State private var expandedWords: Set<String> = []

    var body: some View {
        let rows = ordered
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Search words or definitions", text: $query)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Menu {
                        Section("Sort") {
                            Button("Recent") { sort = "recent" }
                            Button("A–Z") { sort = "alpha" }
                            Button("Page") { sort = "page" }
                        }
                        Section("Filter") {
                            Button("All") { filter = "all" }
                            Button("Learning") { filter = "learning" }
                            Button("Learned") { filter = "learned" }
                        }
                    } label: {
                        Label(wordMenuTitle, systemImage: "line.3.horizontal.decrease")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Sort and filter saved words")
                    Spacer()
                    if !rows.isEmpty {
                        Button {
                            if expandedWords.count == rows.count {
                                expandedWords.removeAll()
                            } else {
                                expandedWords = Set(rows.map(\.id))
                            }
                        } label: {
                            Image(systemName: expandedWords.count == rows.count ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help(expandedWords.count == rows.count ? "Collapse all word details" : "Expand all word details")

                        Menu {
                            Button("Select All (\(rows.count))") {
                                session.wordSelection = Set(rows.map(\.id))
                            }
                            if !session.wordSelection.isEmpty {
                                Button("Remove Selected (\(session.wordSelection.count))", role: .destructive) {
                                    session.deleteSelectedWords()
                                }
                            }
                            Button("Remove All Shown (\(rows.count))", role: .destructive) {
                                session.deleteWords(ids: Set(rows.map(\.id)))
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Batch select or remove words")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if session.wordSelection.count > 1 {
                wordSelectionStrip
            }

            if rows.isEmpty {
                if query.isEmpty && filter == "all" {
                    ContentUnavailableView("No words yet", systemImage: "character.book.closed", description: Text("Select a word and click Look Up or press ⌃⌘D. Its definition and context appear here."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List(selection: $session.wordSelection) {
                    ForEach(rows) { word in
                        wordRowView(word)
                            .tag(word.id)
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { rows[$0].id })
                        session.deleteWords(ids: ids)
                    }
                }
                .onChange(of: session.wordSelection) { _, ids in
                    guard ids.count == 1, let id = ids.first, let word = rows.first(where: { $0.id == id }) else { return }
                    jumpToWord(word)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count > 1 {
                        Button("Mark \(ids.count) Learned") { session.setLearned(ids: ids, learned: true) }
                        Button("Mark \(ids.count) Learning") { session.setLearned(ids: ids, learned: false) }
                        Divider()
                        Button("Remove \(ids.count) Words", role: .destructive) { session.deleteWords(ids: ids) }
                    } else if let id = ids.first, let word = session.words.first(where: { $0.id == id }) {
                        Button("Go to Page") { jumpToWord(word) }
                        Button(expandedWords.contains(word.id) ? "Collapse Details" : "Expand Details") {
                            toggleExpanded(word.id)
                        }
                        Divider()
                        Button("Copy Word & Definition") {
                            let def = ReaderSession.effectiveDefinition(for: word)
                            copy(def.isEmpty ? word.word : "\(word.word): \(def)")
                        }
                        Button("Copy with Sentence") { copy("\(word.word) — \(word.lookups.first?.sentence ?? "")") }
                        Button(word.learned ? "Mark Learning" : "Mark Learned") { session.setLearned(id: word.id, learned: !word.learned) }
                        Divider()
                        Button("Remove", role: .destructive) { session.deleteWord(id: word.id) }
                    }
                } primaryAction: { ids in
                    guard ids.count == 1, let id = ids.first, let word = rows.first(where: { $0.id == id }) else { return }
                    jumpToWord(word)
                }
                .onDeleteCommand { session.deleteSelectedWords() }
                .onExitCommand { session.wordSelection.removeAll() }
                .onKeyPress(phases: .down) { press in
                    if press.key == KeyEquivalent("a"), press.modifiers.contains(.command), !press.modifiers.contains(.shift) {
                        session.wordSelection = Set(rows.map(\.id))
                        return .handled
                    }
                    if press.key == .delete || press.characters == "\u{8}" || press.characters == "\u{7F}" {
                        guard !session.wordSelection.isEmpty else { return .ignored }
                        session.deleteSelectedWords()
                        return .handled
                    }
                    return .ignored
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func wordRowView(_ word: WordEntry) -> some View {
        let isExpanded = expandedWords.contains(word.id)
        let definition = ReaderSession.effectiveDefinition(for: word)
        let explanation = word.explanation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasDistinctExplanation = !explanation.isEmpty && explanation.caseInsensitiveCompare(definition) != .orderedSame
        let sentence = word.lookups.first?.sentence.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let location = word.lookups.first?.page.map { "p. \($0)" } ?? word.lookups.first?.section ?? ""

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(word.word)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                if let pos = word.partOfSpeech, !pos.isEmpty {
                    Text(pos)
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if word.learned {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .help("Marked as learned")
                }
                Spacer(minLength: 4)
                if !location.isEmpty {
                    Text(location)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                        .clipShape(Capsule())
                }
                if hoveredWordID == word.id || session.wordSelection.contains(word.id) {
                    Button {
                        session.deleteWord(id: word.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove “\(word.word)”")
                }
                Button {
                    toggleExpanded(word.id)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide details" : "Show full definition and context")
            }

            if !definition.isEmpty {
                Text(definition)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(isExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No definition saved yet.")
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
            }

            if isExpanded {
                if hasDistinctExplanation {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("IN THIS PASSAGE")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(explanation)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if !sentence.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.4))
                            .frame(width: 2)
                        Text("“\(sentence)”")
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 1)
                }
                HStack(spacing: 10) {
                    Button {
                        jumpToWord(word)
                    } label: {
                        Label("Go to Page", systemImage: "arrow.up.forward.square")
                    }
                    .help("Jump to where “\(word.word)” appears in the book")
                    Button(word.learned ? "Learning" : "Learned") {
                        session.setLearned(id: word.id, learned: !word.learned)
                    }
                    .help(word.learned ? "Mark as still learning" : "Mark as learned")
                    Button("Copy") {
                        copy(definition.isEmpty ? word.word : "\(word.word): \(definition)")
                    }
                    .help("Copy word and definition")
                    Spacer()
                    if let provider = word.explanationProvider, !provider.isEmpty {
                        Text(provider)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .padding(.top, 2)
            } else if !sentence.isEmpty {
                Text("“\(sentence)”")
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredWordID = hovering ? word.id : (hoveredWordID == word.id ? nil : hoveredWordID)
        }
    }

    private func toggleExpanded(_ id: String) {
        if expandedWords.contains(id) {
            expandedWords.remove(id)
        } else {
            expandedWords.insert(id)
        }
    }

    private var wordSelectionStrip: some View {
        HStack(spacing: 10) {
            Text("\(session.wordSelection.count) selected")
                .foregroundStyle(.secondary)
            Button("Remove") { session.deleteSelectedWords() }
                .foregroundStyle(.red)
                .help("Remove all selected words")
            Button("Learned") { session.setLearned(ids: session.wordSelection, learned: true) }
                .help("Mark all selected words as learned")
            Spacer()
            Button("Clear") { session.wordSelection.removeAll() }
                .help("Clear word selection (Esc)")
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
    }

    private func jumpToWord(_ word: WordEntry) {
        guard let controller = ReaderWindowController.controller(for: session) else { return }
        if let position = session.resolveWordPosition(word) {
            controller.reveal(position)
        } else {
            session.showToast("Couldn't find “\(word.word)” in this book")
        }
    }

    private var wordMenuTitle: String {
        let sortName = sort == "alpha" ? "A–Z" : (sort == "page" ? "Page" : "Recent")
        let filterName = filter == "learned" ? "Learned" : (filter == "learning" ? "Learning" : "All")
        return "\(sortName) · \(filterName)"
    }

    private var ordered: [WordEntry] {
        var rows = session.words.filter { word in
            let def = ReaderSession.effectiveDefinition(for: word)
            let explanation = word.explanation ?? ""
            let sentence = word.lookups.first?.sentence ?? ""
            let matchesQuery = query.isEmpty
                || word.word.localizedCaseInsensitiveContains(query)
                || def.localizedCaseInsensitiveContains(query)
                || explanation.localizedCaseInsensitiveContains(query)
                || sentence.localizedCaseInsensitiveContains(query)
            return matchesQuery && (filter == "all" || (filter == "learned" ? word.learned : !word.learned))
        }
        switch sort {
        case "alpha": rows.sort { $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }
        case "page": rows.sort { ($0.lookups.first?.page ?? Int.max) < ($1.lookups.first?.page ?? Int.max) }
        default: break
        }
        return rows
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct LookupCard: View {
    @ObservedObject var session: ReaderSession
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let lookup = session.lookup {
                // Header: Preview-style word title, part of speech, and dismiss button
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(lookup.word)
                        .font(.title2.weight(.bold))
                        .textSelection(.enabled)
                    if !lookup.partOfSpeech.isEmpty {
                        Text(lookup.partOfSpeech)
                            .font(.callout)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                    if let times = session.words.first(where: { $0.word.caseInsensitiveCompare(lookup.word) == .orderedSame })?.count, times > 1 {
                        Text("\(times)×")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.3))
                            .clipShape(Capsule())
                            .help("Looked up \(times) times in this book")
                    }
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close (Esc)")
                }

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if lookup.busy {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Looking up with \(lookup.providerLabel)…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if !lookup.definition.isEmpty {
                                Text(lookup.definition)
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            if !lookup.definition.isEmpty {
                                Text(lookup.definition)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            let cleanExplanation = lookup.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleanExplanation.isEmpty && cleanExplanation.caseInsensitiveCompare(lookup.definition) != .orderedSame {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("IN THIS PASSAGE")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(cleanExplanation)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            if let error = lookup.errorMessage, !error.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(error)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack(spacing: 10) {
                                        Button("Retry") { session.retryLookup() }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        if error.contains("Settings") || error.contains("CLI") || error.contains("not found") {
                                            Button("Open Settings…") {
                                                dismiss()
                                                NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
                                            }
                                            .buttonStyle(.borderless)
                                            .controlSize(.small)
                                        }
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }

                        if !lookup.sentence.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.35))
                                    .frame(width: 2)
                                Text("“\(lookup.sentence)”\(lookup.location.isEmpty ? "" : " · \(lookup.location)")")
                                    .font(.caption)
                                    .italic()
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)

                Divider()

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                        Text(lookup.providerLabel)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") {
                        session.undoLookup()
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Remove this word from saved vocabulary")
                    Button("Words") {
                        session.show(tab: .words)
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Open this word in the Words inspector")
                    Button {
                        if let url = URL(string: "dict://\(lookup.word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? lookup.word)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Image(systemName: "book.closed")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Open in Apple Dictionary")
                }
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { dismiss() }
    }
}

struct SettingsView: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var settings = SettingsStore.load()
    // Read when the AI tab appears, not when the view is built.
    @State private var openAIKey = ""
    @State private var anthropicKey = ""
    /// Stays false until the keys were read, so closing Settings never "saves" empty fields
    /// over keys that were never shown.
    @State private var keysLoaded = false
    @State private var keyStatus = ""
    @State private var detectingCLIs = false
    @State private var voiceGroups: [TTSVoiceCatalog.Group] = TTSVoiceCatalog.groups()
    @State private var kokoroStatus: KokoroModelStatus = KokoroEngineService.isModelCachedOnDisk() ? .cached : .notDownloaded
    @State private var openInspector = UserDefaults.standard.object(forKey: "reader.openInspector") as? Bool ?? true
    @FocusState private var keyField: String?

    var body: some View {
        TabView {
        Form {
            Section("General") {
                Toggle("Show the annotation bar when selecting text", isOn: $settings.showSelectionBar)
                Toggle("Open the inspector for notes and lookups", isOn: $openInspector)
                    .onChange(of: openInspector) { _, value in
                        UserDefaults.standard.set(value, forKey: "reader.openInspector")
                    }
            }
            Section("Updates") {
                Toggle("Automatically check for releases on main", isOn: $updater.autoCheckEnabled)
                Toggle("Download updates in background and install on quit", isOn: $updater.autoInstallOnQuit)
                LabeledContent("Current version") {
                    HStack(spacing: 8) {
                        Text(updater.currentBuild.version)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let release = updater.state.availableRelease {
                            Button(updater.state.stagedAppURL != nil ? "Restart to Update" : "Update & Restart") {
                                (NSApp.delegate as? AppDelegate)?.installUpdate(release)
                            }
                            .disabled(updater.state.isBusy)
                        } else {
                            Button("Check for Updates") {
                                updater.checkForUpdates(manual: true)
                            }
                            .disabled(updater.state.isBusy)
                        }
                    }
                }
                if let summary = updateStatusSummary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(isUpdateError ? .red : .secondary)
                }
            }
            readAloudSection
        }
        .formStyle(.grouped)
        .onAppear {
            voiceGroups = TTSVoiceCatalog.groups()
            Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kokoroStatusDidChange)) { _ in
            Task { kokoroStatus = await KokoroEngineService.shared.currentStatus() }
        }
        .tabItem { Text("General") }
        Form {
            Section("Default") {
                Picker("Provider", selection: $settings.defaultProvider) {
                    ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("Choose your default provider for Ask AI. Installed CLIs (Claude Code, Codex, Gemini CLI) are detected automatically.").font(.caption).foregroundStyle(.secondary)
            }
            Section("API keys") {
                SecureField("OpenAI API key", text: $openAIKey)
                    .focused($keyField, equals: "openai")
                    .onSubmit { storeKey(account: "openai", value: openAIKey) }
                TextField("OpenAI model", text: $settings.openAIModel)
                SecureField("Anthropic API key", text: $anthropicKey)
                    .focused($keyField, equals: "anthropic")
                    .onSubmit { storeKey(account: "anthropic", value: anthropicKey) }
                TextField("Anthropic model", text: $settings.anthropicModel)
                if !keyStatus.isEmpty {
                    Text(keyStatus).font(.caption).foregroundStyle(.secondary)
                }
                Text("Keys are stored in the login keychain under \(KeychainStore.service). They are not written into settings.json.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Terminal providers") {
                TextField("claude path", text: Binding(get: { settings.claudeCLIPath ?? "" }, set: { settings.claudeCLIPath = $0.isEmpty ? nil : $0 }))
                TextField("codex path", text: Binding(get: { settings.codexCLIPath ?? "" }, set: { settings.codexCLIPath = $0.isEmpty ? nil : $0 }))
                TextField("gemini path", text: Binding(get: { settings.geminiCLIPath ?? "" }, set: { settings.geminiCLIPath = $0.isEmpty ? nil : $0 }))
                HStack(spacing: 10) {
                    Button("Detect installed CLIs") { detectInstalledCLIs(manual: true) }
                        .disabled(detectingCLIs)
                    if detectingCLIs { ProgressView().controlSize(.small) }
                }
                HStack {
                    Circle().fill(aiReady ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(aiReady ? "Ready" : "Not configured").font(.caption)
                    Button("Test") { testAI() }
                }
                Text("A saved path overrides detection. Otherwise Reader checks ~/.local/bin, Homebrew, /usr/local/bin, Node/Bun bins, and `zsh -lc 'command -v …'`.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Look up") {
                Toggle("Use fastest available low-effort model (Sonnet, Sol 6.2, or Gemini 4 Neon)", isOn: $settings.fastLookupEnabled)
                Text("Automatically picks the fastest available low-effort model for Look Up definitions and falls back if a provider is unavailable.").font(.caption).foregroundStyle(.secondary)
                if !settings.fastLookupEnabled {
                    Toggle("Use the default provider for word explanations", isOn: $settings.lookupUsesDefault)
                    if !settings.lookupUsesDefault {
                        Picker("Look up provider", selection: $settings.lookupProvider) {
                            ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                }
                Toggle("Suggested notes", isOn: $settings.suggestedNotes)
                Text("Suggested notes stay off until you turn them on. Reader does not write a suggestion unless you ask.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadKeysIfNeeded()
            let fm = FileManager.default
            let needsDetect = (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
                || (settings.geminiCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true)
            if needsDetect {
                detectInstalledCLIs(manual: false)
            }
        }
        .tabItem { Text("AI") }
        VaultLibrarySettings()
            .tabItem { Text("Vault") }
        PhoneSettingsView()
            .tabItem { Text("Phone") }
        ShortcutList()
            .tabItem { Text("Shortcuts") }
        }
        .onChange(of: settings) { oldValue, newValue in
            SettingsStore.save(newValue)
            if abs(oldValue.ttsRateMultiplier - newValue.ttsRateMultiplier) > 0.0001
                || oldValue.ttsVoiceIdentifier != newValue.ttsVoiceIdentifier {
                NotificationCenter.default.post(
                    name: .ttsSettingsDidChange,
                    object: nil,
                    userInfo: ["fromSettingsView": true]
                )
            }
        }
        // Attached to the TabView so player speed/voice updates apply even while viewing another tab.
        .onReceive(NotificationCenter.default.publisher(for: .ttsSettingsDidChange)) { notification in
            if (notification.userInfo?["fromSettingsView"] as? Bool) == true { return }
            let saved = SettingsStore.load()
            settings.ttsRateMultiplier = saved.ttsRateMultiplier
            settings.ttsVoiceIdentifier = saved.ttsVoiceIdentifier
        }
        .onChange(of: keyField) { old, _ in
            guard let old else { return }
            storeKey(account: old, value: old == "openai" ? openAIKey : anthropicKey)
        }
        .onDisappear {
            storeKey(account: "openai", value: openAIKey)
            storeKey(account: "anthropic", value: anthropicKey)
        }
        .padding()
        .frame(width: 520, height: 600)
    }

    private var isUpdateError: Bool {
        if case .error = updater.state { return true }
        return false
    }

    private var updateStatusSummary: String? {
        switch updater.state {
        case .idle:
            return nil
        case .checking:
            return "Checking GitHub Releases…"
        case .upToDate:
            return "You are on the latest release (\(updater.currentBuild.shortSHA))."
        case .available(let release):
            return "New build available: \(release.version)"
        case .downloading(let release, let fraction):
            if let fraction {
                return "Downloading \(release.shortSHA) (\(Int(fraction * 100))%)…"
            }
            return "Downloading \(release.shortSHA)…"
        case .readyToInstall(let release, _):
            return updater.autoInstallOnQuit
                ? "Ready: \(release.version) — will install when you quit, or restart now."
                : "Ready: \(release.version) — click Restart to Update."
        case .installing(let release):
            return "Installing \(release.shortSHA) and restarting…"
        case .error(let message):
            return message
        }
    }

    private var aiReady: Bool {
        let fm = FileManager.default
        switch settings.defaultProvider {
        case .openai: return !openAIKey.isEmpty
        case .anthropic: return !anthropicKey.isEmpty
        case .claudeCLI: return settings.claudeCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .codexCLI: return settings.codexCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        case .geminiCLI: return settings.geminiCLIPath.map { fm.isExecutableFile(atPath: $0) } ?? false
        }
    }

    private func detectInstalledCLIs(manual: Bool) {
        detectingCLIs = true
        Task.detached(priority: .userInitiated) {
            let claude = CLILocator.locate("claude")
            let codex = CLILocator.locate("codex")
            let gemini = CLILocator.locate("gemini")
            await MainActor.run {
                let fm = FileManager.default
                if manual || (settings.claudeCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.claudeCLIPath = claude
                }
                if manual || (settings.codexCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.codexCLIPath = codex
                }
                if manual || (settings.geminiCLIPath.map { !fm.isExecutableFile(atPath: $0) } ?? true) {
                    settings.geminiCLIPath = gemini
                }
                if !aiReady {
                    if let p = settings.claudeCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .claudeCLI
                    } else if let p = settings.codexCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .codexCLI
                    } else if let p = settings.geminiCLIPath, fm.isExecutableFile(atPath: p) {
                        settings.defaultProvider = .geminiCLI
                    }
                }
                if manual {
                    let found = [claude != nil ? "claude" : nil, codex != nil ? "codex" : nil, gemini != nil ? "gemini" : nil].compactMap { $0 }
                    keyStatus = found.isEmpty ? "No CLI found on PATH." : "Detected: \(found.joined(separator: ", "))"
                }
                detectingCLIs = false
            }
        }
    }

    private func testAI() {
        let provider = settings.defaultProvider
        if provider == .openai, openAIKey.isEmpty {
            keyStatus = AIError.missingKey(provider: "ChatGPT").userMessage
            return
        }
        if provider == .anthropic, anthropicKey.isEmpty {
            keyStatus = AIError.missingKey(provider: "Claude").userMessage
            return
        }
        keyStatus = "Testing…"
        let current = settings
        let openAI = openAIKey
        let anthropic = anthropicKey
        Task.detached(priority: .userInitiated) {
            var resolved = current
            resolved.claudeCLIPath = CLILocator.resolvedPath(override: resolved.claudeCLIPath, name: "claude")
            resolved.codexCLIPath = CLILocator.resolvedPath(override: resolved.codexCLIPath, name: "codex")
            resolved.geminiCLIPath = CLILocator.resolvedPath(override: resolved.geminiCLIPath, name: "gemini")
            let finalResolved = resolved
            let router = AIRouter(settings: finalResolved, openAIKey: openAI, anthropicKey: anthropic, transport: URLSessionTransport(), runner: ProcessCommandRunner())
            do {
                let book = BookText(title: "Test", pages: [BookPage(marker: "p. 1", text: "Hello.", page: 1)])
                _ = try await router.answer(book: book, focus: nil, purpose: .ask("Reply with one word."), provider: provider, cliDirectory: Paths.join(NSTemporaryDirectory(), "reader-test-\(UUID().uuidString)"), fs: LocalFileSystem())
                await MainActor.run {
                    settings = finalResolved
                    keyStatus = "Ready (\(provider.label))"
                }
            } catch {
                let message = (error as? AIError)?.userMessage ?? (error as? ReaderFailure)?.message ?? error.localizedDescription
                await MainActor.run {
                    keyStatus = message
                }
            }
        }
    }


    private var selectedKokoroVoiceID: Binding<String> {
        Binding(
            get: { KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id },
            set: { settings.ttsVoiceIdentifier = $0 }
        )
    }

    private var readAloudSection: some View {
        Section("Read Aloud (Kokoro-82M)") {
            Picker("Speed", selection: $settings.ttsRateMultiplier) {
                ForEach(TTSSpeedPreset.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Voice", selection: selectedKokoroVoiceID) {
                ForEach(voiceGroups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.voices, id: \.identifier) { Text($0.label).tag($0.identifier) }
                    }
                }
            }
            HStack {
                Text("Voice Model")
                Spacer()
                Text(kokoroStatus.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                kokoroActionButton
            }
        }
    }

    @ViewBuilder
    private var kokoroActionButton: some View {
        switch kokoroStatus {
        case .notDownloaded:
            Button("Download") { triggerKokoroDownload() }
                .controlSize(.small)
        case .failed:
            Button("Retry") { triggerKokoroDownload() }
                .controlSize(.small)
        default:
            EmptyView()
        }
    }

    private func triggerKokoroDownload() {
        let voiceID = KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id
        Task { _ = try? await KokoroEngineService.shared.ensureReady(voiceID: voiceID) }
    }

    private func loadKeysIfNeeded() {
        guard !keysLoaded else { return }
        keysLoaded = true
        let openAI = KeychainStore.lookup(account: "openai")
        let anthropic = KeychainStore.lookup(account: "anthropic")
        openAIKey = openAI.value ?? ""
        anthropicKey = anthropic.value ?? ""
        if case .unavailable = openAI {
            keyStatus = "Reader couldn't read the Keychain, so saved keys aren't shown. They are unchanged."
        } else if case .unavailable = anthropic {
            keyStatus = "Reader couldn't read the Keychain, so saved keys aren't shown. They are unchanged."
        }
    }

    /// Writes only a key the user changed. An unreadable keychain is left alone.
    private func storeKey(account: String, value: String) {
        guard keysLoaded else { return }
        let message = value.isEmpty
            ? KeychainStore.delete(account: account)
            : KeychainStore.save(account: account, secret: value)
        if let message { keyStatus = message }
    }
}

struct VaultLibrarySettings: View {
    private var books: [LibraryEntry] {
        LibraryIndex.load(from: AppPaths.indexFile, fs: LocalFileSystem()).documents.filter { entry in
            entry.vaultBookFolder != nil || FileManager.default.fileExists(atPath: Paths.join(entry.sidecarPath, ".reader-state.json"))
        }
    }

    var body: some View {
        if books.isEmpty {
            ContentUnavailableView("No vault books", systemImage: "link", description: Text("Link a book from File, or open one that already lives in a vault."))
        } else {
            List(books, id: \.bookPath) { entry in
                VaultBookRow(entry: entry)
            }
        }
    }
}

private struct VaultBookRow: View {
    var entry: LibraryEntry
    @State private var enabled = true
    private var folder: String { entry.vaultBookFolder ?? entry.sidecarPath }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
            Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Toggle("Save notes here", isOn: $enabled)
                .onChange(of: enabled) { _, value in
                    let fs = LocalFileSystem()
                    var settings = VaultBookSettings.load(bookFolder: folder, fs: fs)
                    settings.enabled = value
                    try? settings.save(bookFolder: folder, fs: fs)
                }
            Button("Reveal") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) }
                .buttonStyle(.borderless)
        }
        .onAppear {
            enabled = VaultBookSettings.load(bookFolder: folder, fs: LocalFileSystem()).enabled
        }
    }
}

struct ShortcutList: View {
    var body: some View {
        List(ShortcutCatalog.current()) { row in
            HStack {
                Text(row.title)
                Spacer()
                Text(row.keys).foregroundStyle(.secondary)
            }
        }
    }
}

struct WordsBrowser: View {
    var books: [LibraryEntry]
    @State private var query = ""
    @State private var sort = "page"
    @State private var book = "All"
    @State private var selected: String?

    var body: some View {
        let rows = gathered.filter { row in
            (book == "All" || row.book == book) && (query.isEmpty || row.word.localizedCaseInsensitiveContains(query) || row.definition.localizedCaseInsensitiveContains(query))
        }
        VStack {
        Picker("Book", selection: $book) {
            Text("All books").tag("All")
            ForEach(Array(Set(books.map(\.title))).sorted(), id: \.self) { title in
                Text(title).tag(title)
            }
        }
        HSplitView {
            List(rows, id: \.word, selection: $selected) { row in
                VStack(alignment: .leading) {
                    Text(row.word).font(.body.weight(.semibold))
                    Text(row.definition).font(.caption).lineLimit(2)
                    Text("\(row.book) · \(row.location)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 280)
            if let row = rows.first(where: { $0.word == selected }) ?? rows.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.word).font(.largeTitle)
                    Text(row.definition)
                    Text("“\(row.sentence)”").italic()
                    Text("\(row.book) · \(row.location)").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(rows.count) words").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Export all books’ words…") { (NSApp.delegate as? AppDelegate)?.exportAllWords(nil) }
            }
            .padding(8)
        }
        }
    }

    private var gathered: [WordRow] {
        books.flatMap { entry -> [WordRow] in
            guard let package = try? SidecarPackage.read(from: entry.sidecarPath, fs: LocalFileSystem()) else { return [] }
            return package.words.words.map { word in
                let lookup = word.lookups.first
                return WordRow(word: word.word, definition: ReaderSession.effectiveDefinition(for: word), sentence: lookup?.sentence ?? "", book: entry.title, location: lookup?.page.map { "p. \($0)" } ?? "", page: lookup?.page ?? Int.max)
            }
        }.sorted { sort == "az" ? $0.word < $1.word : $0.page < $1.page }
    }
}

private struct WordRow {
    var word: String
    var definition: String
    var sentence: String
    var book: String
    var location: String
    var page: Int
}

struct ShortcutsView: View {
    @State private var query = ""

    var body: some View {
        let rows = ShortcutCatalog.current().filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.keys.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 8) {
            Text("Viewing shortcuts match Preview. Notes, words, and Ask AI use the Reader shortcuts. ⌘1–⌘3 stay with Continuous Scroll, Single Page, and Two Pages, so the side panel uses ⌃1–⌃4.").font(.callout).foregroundStyle(.secondary)
            TextField("Search shortcuts", text: $query).textFieldStyle(.roundedBorder)
            List(rows) { row in
                HStack {
                    Text(row.title)
                    Spacer()
                    Text(row.keys).foregroundStyle(.secondary).monospaced()
                }
            }
        }
        .padding()
        .frame(minWidth: 480, minHeight: 560)
    }
}

/// SwiftUI's segmented picker keeps the last selected segment filled when the
/// binding is nil. When Highlights/Notes is open, clear that fill so two sidebar
/// modes don't look selected at once.
private struct ClearSegmentSelection: NSViewRepresentable {
    var clear: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let control = Self.segmentedControl(from: view) else { return }
            if clear {
                if control.selectedSegment != -1 {
                    control.selectedSegment = -1
                }
            }
        }
    }

    private static func segmentedControl(from view: NSView) -> NSSegmentedControl? {
        var current: NSView? = view
        while let host = current {
            if let match = findSegmented(in: host) { return match }
            current = host.superview
        }
        return nil
    }

    private static func findSegmented(in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl, control.segmentCount == 3 {
            return control
        }
        for child in view.subviews {
            if let found = findSegmented(in: child) { return found }
        }
        return nil
    }
}

extension ReaderSession {
    /// One title per EPUB spine item or Markdown section.
    var webSectionTitles: [String] {
        markdown?.sections.map(\.title) ?? epub?.spine.map(\.title) ?? []
    }
}
