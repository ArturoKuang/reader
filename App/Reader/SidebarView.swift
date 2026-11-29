import AppKit
import PDFKit
import ReaderCore
import SwiftUI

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
                    .accessibilityIdentifier(AccessibilityID.sidebarTabPages)
                Text("Contents").tag(Optional(SidebarMode.tableOfContents))
                    .accessibilityIdentifier(AccessibilityID.sidebarTabContents)
                Text("Marks").tag(Optional(SidebarMode.marks))
                    .accessibilityIdentifier(AccessibilityID.sidebarTabMarks)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.sidebarPicker)
            .accessibilityLabel("Sidebar mode")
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
                                .accessibilityIdentifier(AccessibilityID.sidebarReanchorButton)
                                .help("Match existing notes and highlights to the updated book text")
                        }
                        if session.offerMoveTo != nil {
                            Button("Move notes") { session.acceptMove() }
                                .accessibilityIdentifier(AccessibilityID.sidebarMoveNotesButton)
                                .help("Move sidecar notes next to the book file")
                        }
                        Button("Dismiss") { session.dismissNotice() }
                            .accessibilityIdentifier(AccessibilityID.sidebarDismissNoticeButton)
                            .help("Dismiss this notice")
                    }
                }
                .padding(8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.sidebarNotice)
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
            if clear, control.selectedSegment != -1 {
                control.selectedSegment = -1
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
