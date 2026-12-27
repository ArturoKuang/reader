import AppKit
import PDFKit
import ReaderCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var session: ReaderSession
    @State private var outlineSelection: String?
    @State private var hoveredMarkID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                NotebookTabButton(title: "Pages", selected: session.sidebar == .thumbnails, size: 12) {
                    session.setSidebar(.thumbnails)
                }
                .accessibilityIdentifier(AccessibilityID.sidebarTabPages)
                Spacer(minLength: 0)
                NotebookTabButton(title: "Contents", selected: session.sidebar == .tableOfContents, size: 12) {
                    session.setSidebar(.tableOfContents)
                }
                .accessibilityIdentifier(AccessibilityID.sidebarTabContents)
                Spacer(minLength: 0)
                NotebookTabButton(title: "Marks", selected: session.sidebar == .marks, size: 12) {
                    session.setSidebar(.marks)
                }
                .accessibilityIdentifier(AccessibilityID.sidebarTabMarks)
            }
            .padding(.horizontal, 11)
            .padding(.top, 5)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.sidebarPicker)
            .accessibilityLabel("Sidebar mode")
            .help("Switch sidebar view between Pages, Contents, and Marks")
            Paper.line.frame(height: 0.5)
            if let notice = session.notice {
                VStack(alignment: .leading, spacing: 6) {
                    Text(notice).font(.caption)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { noticeActions }
                        VStack(alignment: .leading, spacing: 6) { noticeActions }
                    }
                }
                .padding(8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.sidebarNotice)
            }
            switch session.sidebar {
            case .hidden:
                Color.clear
            case .contactSheet:
                Text("Contact sheet")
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
        .background(Paper.canvas)
    }

    @ViewBuilder private var noticeActions: some View {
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

    private var thumbnailList: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let document = session.pdfDocument {
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        Button { jump(page: index + 1) } label: {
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
                                    .font(.system(size: 11, weight: session.page == index + 1 ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(session.page == index + 1 ? Paper.ink : Paper.secondary)
                            }
                            .padding(.horizontal, 18)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Page \(index + 1)")
                        .accessibilityAddTraits(session.page == index + 1 ? .isSelected : [])
                    }
                } else {
                    ForEach(Array(session.webThumbnailTitles.enumerated()), id: \.offset) { index, title in
                        Button { jump(page: index + 1) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("\(index + 1)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Paper.secondary)
                                Text(title).font(.system(size: 13, weight: session.page == index + 1 ? .semibold : .regular)).lineLimit(3)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(Paper.ink)
                            .padding(7)
                            .background(session.page == index + 1 ? Paper.subtle : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(session.page == index + 1 ? .isSelected : [])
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
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(row.title)
                        .font(.system(size: row.depth == 0 ? 13 : 12.5))
                        .padding(.leading, CGFloat(min(row.depth, 4)) * 9)
                    Spacer(minLength: 0)
                    if let page = row.page {
                        Text("\(page)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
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
            Section(header: Paper.kicker("\(session.searchHits.count) results")) {
                ForEach(session.searchHits) { hit in
                    Button { jump(page: hit.page) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.snippet).font(Paper.serif(15)).lineLimit(3)
                            Text("\(hit.section) · p. \(hit.page)").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var annotationList: some View {
        AnnotationBrowser(session: session) { item in jumpAnnotation(item) }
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
                        Section(header: Paper.kicker(section.title)) {
                            ForEach(section.lines) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(line.symbol).font(.body.monospaced().weight(.semibold)).frame(width: 22, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(line.location).font(.system(size: 13))
                                        if !line.snippet.isEmpty {
                                            Text(line.snippet).font(Paper.serif(13)).foregroundStyle(.secondary).lineLimit(2)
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
                .scrollContentBackground(.hidden)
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
                Paper.kicker("Bookmarks")
                if session.bookmarks.isEmpty {
                    ContentUnavailableView("No bookmarks", systemImage: "bookmark", description: Text("Press \(AppShortcuts.display(.bookmarkPage)) to bookmark this page."))
                }
                ForEach(session.bookmarks) { bookmark in
                    VStack(alignment: .leading) {
                        Text(bookmark.title).font(.system(size: 13))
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
                Paper.kicker("Marks").padding(.top, 8)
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

extension ReaderSession {
    /// An untitled article preamble inherits the book title. Distinguish it
    /// from the real heading in navigation while keeping speech labels intact.
    var webThumbnailTitles: [String] {
        var titles = webSectionTitles
        guard isArticle, let first = titles.first, titles.dropFirst().contains(first) else { return titles }
        let preamble = markdown?.sections.first?.level == 0
            || (bookKind == .html && outline.first?.id == articleAnchor(at: 1)?.anchorID)
        if preamble { titles[0] = "Opening" }
        return titles
    }

    /// One title per EPUB spine item or article section.
    var webSectionTitles: [String] {
        if let epub { return epub.spine.map(\.title) }
        guard let bookText else { return [] }
        return bookText.pages.map { $0.section ?? bookText.title }
    }
}
