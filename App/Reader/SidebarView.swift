import AppKit
import PDFKit
import ReaderCore
import SwiftUI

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
                                        .stroke(session.page == index + 1 ? AITheme.ruleAccent : Color.black.opacity(0.12), lineWidth: session.page == index + 1 ? 2 : 1)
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
                        Text(hit.snippet).font(AITheme.quoteFont).lineLimit(3)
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
        controller.reveal(item.readingPosition)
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
                            .help(AppShortcuts.tooltip("Clear mark selection", for: .dismissOverlay))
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
                Text("Bookmarks").font(.system(size: 16, weight: .semibold, design: .serif))
                if session.bookmarks.isEmpty {
                    ContentUnavailableView("No bookmarks", systemImage: "bookmark", description: Text("Press \(AppShortcuts.display(.bookmarkPage)) to bookmark this page."))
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
                Text("Marks").font(.system(size: 16, weight: .semibold, design: .serif)).padding(.top, 8)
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
    /// One title per EPUB spine item or article section.
    var webSectionTitles: [String] {
        if let epub { return epub.spine.map(\.title) }
        guard let bookText else { return [] }
        return bookText.pages.map { $0.section ?? bookText.title }
    }
}
