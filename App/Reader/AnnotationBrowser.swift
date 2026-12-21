import ReaderCore
import SwiftUI

/// The notes list shared by the inspector and the Highlights and Notes sidebar.
struct AnnotationBrowser: View {
    @ObservedObject var session: ReaderSession
    var onJump: (Annotation) -> Void
    @State private var editing: InlineEdit?
    @State private var suppressJump = false
    @State private var conceptCache = ConceptLabelCache()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Search notes…", text: $session.annotationQuery)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.annotationSearchField)
                    .accessibilityLabel("Search notes")
                Menu {
                    Section("Show") {
                        Button("All") { session.annotationFilter = .all }
                        Button("Notes Only") { session.annotationFilter = .notes }
                        ForEach(HighlightColor.allCases) { swatch in
                            Button("\(swatch.name) (\(session.annotations.filter { $0.color == swatch.rawValue && $0.highlight != nil }.count))") {
                                session.annotationFilter = .color(swatch.rawValue)
                            }
                        }
                    }
                    Section("Sort") {
                        Button("Page Order") { session.annotationSortRecent = false }
                        Button("Recently Edited") { session.annotationSortRecent = true }
                    }
                } label: {
                    Label(filterTitle, systemImage: "line.3.horizontal.decrease")
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier(AccessibilityID.annotationFilterMenu)
                .accessibilityLabel("Filter and sort annotations")
                .help("Filter and sort highlights and notes")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            if session.annotationSelection.count > 1 {
                selectionStrip
            }
            if listed.isEmpty {
                Group {
                    if session.annotationQuery.isEmpty && session.annotationFilter == .all {
                        VStack(spacing: 8) {
                            Image(systemName: "highlighter")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                            Text("No highlights or notes yet")
                                .font(.system(size: 17, weight: .semibold))
                            Text("Select text, then press \(AppShortcuts.display(.highlight1))–6 to highlight or \(AppShortcuts.display(.addNote)) to add a note.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(24)
                    } else {
                        ContentUnavailableView.search(text: session.annotationQuery)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $session.annotationSelection) {
                    ForEach(AnnotationIndex.grouped(listed)) { group in
                        Section(group.title) {
                            ForEach(group.items) { item in
                                row(item)
                                    .tag(item.id)
                            }
                        }
                    }
                }
                .onChange(of: session.annotationSelection) { _, ids in
                    if let editing = activeEdit, !ids.contains(editing.itemID) { finishEditing(editing.token) }
                    guard !suppressJump, ids.count == 1, let id = ids.first, let item = session.visibleAnnotations.first(where: { $0.id == id }) else { return }
                    if NSEvent.modifierFlags.contains(.option) {
                        ReaderWindowController.controller(for: session)?.openInPane(item)
                        return
                    }
                    onJump(item)
                }
                .onCopyCommand {
                    let chosen = session.visibleAnnotations.filter { session.annotationSelection.contains($0.id) }
                    return [NSItemProvider(object: session.annotationMarkdown(chosen) as NSString)]
                }
                .onExitCommand {
                    if let editing = activeEdit {
                        finishEditing(editing.token)
                    } else {
                        session.annotationSelection = []
                    }
                }
                .contextMenu(forSelectionType: String.self, menu: { ids in
                    self.selectionMenu(ids)
                }, primaryAction: { ids in
                    guard let id = ids.first, let item = session.annotations.first(where: { $0.id == id }) else { return }
                    if NSEvent.modifierFlags.contains(.option) { return }
                    beginEditing(item)
                })
                .onDeleteCommand {
                    guard activeEdit == nil else { return }
                    session.deleteSelectedAnnotations()
                }
                .onKeyPress(phases: .down) { press in
                    // While a note is being typed, every key belongs to the text editor.
                    guard activeEdit == nil else { return .ignored }
                    if press.key == KeyEquivalent("a"), press.modifiers.contains(.command), !press.modifiers.contains(.shift) {
                        session.annotationSelection = Set(session.visibleAnnotations.map(\.id))
                        return .handled
                    }
                    if press.key == .delete || press.characters == "\u{8}" || press.characters == "\u{7F}" {
                        session.deleteSelectedAnnotations()
                        return .handled
                    }
                    return .ignored
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier(AccessibilityID.annotationList)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.annotationBrowser)
        .onAppear {
            suppressJump = true
            if session.annotationSelection.isEmpty, let nearest = AnnotationIndex.nearest(session.annotations, to: session.page) {
                session.annotationSelection = [nearest.id]
            }
            DispatchQueue.main.async { suppressJump = false }
        }
        .onDisappear {
            if let editing { finishEditing(editing.token) }
        }
    }

    /// The row being typed in, unless another editor or an outside change has taken its note.
    private var activeEdit: InlineEdit? {
        guard let editing, session.isNoteEditActive(editing.token) else { return nil }
        return editing
    }

    /// While a row is edited the list keeps its order and keeps that row, whatever the sort and filter say.
    private var listed: [Annotation] {
        var items = session.visibleAnnotations
        guard let editing = activeEdit else { return items }
        if !items.contains(where: { $0.id == editing.itemID }), let item = session.annotation(matching: editing.itemID) {
            items.append(item)
        }
        return AnnotationIndex.holding(items, order: editing.order)
    }

    private var filterTitle: String {
        let sort = session.annotationSortRecent ? "Recent" : "Page"
        switch session.annotationFilter {
        case .all: return "\(sort) · All"
        case .notes: return "\(sort) · Notes"
        case .color(let color): return "\(sort) · \(HighlightColor.clamping(color).name)"
        }
    }

    private func row(_ item: Annotation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(nsColor: ReaderColor.nsColor(item.color)))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.quote)
                    .font(.system(size: 14, design: .serif).italic())
                    .lineLimit(3)
                if let editing = activeEdit, editing.itemID == item.id {
                    NoteDraftEditor(initial: item.body) { text in
                        session.queueNoteBody(editing.token, body: text)
                    } finish: {
                        finishEditing(editing.token)
                    }
                    .id(editing.token)
                    .transition(.readerUnfold)
                } else if !item.body.isEmpty {
                    Text(item.body).font(.system(size: 14))
                }
                HStack {
                    Text(item.page.map { "p. \($0)" } ?? item.section ?? "")
                    if item.ai { Text("AI") }
                    if !item.body.isEmpty { Image(systemName: "pencil").accessibilityLabel("Note") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if session.usesVault {
                    let labels = conceptCache.labels(id: item.id, quote: item.quote, concepts: session.concepts, chapter: ChapterFiles.number(in: item.section ?? ""))
                    if !labels.isEmpty {
                        Text(labels.joined(separator: " ")).font(.caption)
                    }
                }
            }
        }
        .readerCard(.note, selected: session.annotationSelection.contains(item.id))
        .animation(ReaderMotion.unfold(opening: activeEdit?.itemID == item.id), value: activeEdit?.itemID == item.id)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func beginEditing(_ item: Annotation) {
        if activeEdit?.itemID == item.id { return }
        let order = listed.map(\.id)
        if let editing { finishEditing(editing.token) }
        guard let token = session.beginNoteEdit(id: item.id) else { return }
        editing = InlineEdit(itemID: item.id, token: token, order: order)
    }

    private func finishEditing(_ token: NoteEditToken) {
        if editing?.token == token { editing = nil }
        session.endNoteEdit(token)
    }

    @ViewBuilder private func selectionMenu(_ ids: Set<String>) -> some View {
        if ids.count > 1 {
            Button("Delete \(ids.count) Items") { session.deleteAnnotations(ids: ids) }
        } else if let id = ids.first, let item = session.annotations.first(where: { $0.id == id }) {
            Button("Edit Note") { beginEditing(item) }
            Button("Open in Pane") {
                ReaderWindowController.controller(for: session)?.openInPane(item)
            }
            Menu("Color") {
                ForEach(1...6, id: \.self) { color in
                    Button(HighlightCallout.name(for: color).capitalized) {
                        session.recolorAnnotation(id: item.highlight?.id ?? item.id, color: color)
                    }
                }
            }
            Button("Copy Quote") { paste(item.quote) }
            Button("Copy as Markdown") { paste(session.annotationMarkdown([item])) }
            Button("Copy Link") {
                let link = ReaderLink(path: session.bookURL.path, location: item.cfi ?? item.page.map { "page=\($0)" }, id: item.id)
                paste(link.url)
            }
            if session.usesVault {
                Button("Reveal in Obsidian") { session.revealInObsidian(id: item.id) }
            }
            Button("Remove Highlight & Note") { session.deleteAnnotations(ids: [id]) }
        }
    }

    private var selectionStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text("\(session.annotationSelection.count) selected")
                selectionActions
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(session.annotationSelection.count) selected")
                selectionActions
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
    }

    private var selectionActions: some View {
        HStack(spacing: 10) {
            Button("Delete") { session.deleteSelectedAnnotations() }
                .accessibilityIdentifier(AccessibilityID.annotationDeleteSelected)
                .help("Delete all selected highlights and notes")
            Menu("Recolor") {
                ForEach(1...6, id: \.self) { color in
                    Button(HighlightCallout.name(for: color).capitalized) {
                        session.recolorAnnotations(ids: session.annotationSelection, color: color)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Change highlight color for selected items")
            Button("Export") {
                let items = session.visibleAnnotations.filter { session.annotationSelection.contains($0.id) }
                session.exportAnnotations(items)
            }
            .help("Export selected highlights and notes as Markdown")
        }
    }

    private func paste(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct InlineEdit {
    var itemID: String
    var token: NoteEditToken
    var order: [String]
}

/// The note text lives here, not in the list row, so a later save cannot rebuild the field and drop the caret.
/// Only the user's own changes are sent on, so a stale field never overwrites a newer note.
private struct NoteDraftEditor: View {
    var change: (String) -> Void
    var finish: () -> Void
    @State private var draft: String
    @State private var sent: String
    @FocusState private var focused: Bool

    init(initial: String, change: @escaping (String) -> Void, finish: @escaping () -> Void) {
        self.change = change
        self.finish = finish
        _draft = State(initialValue: initial)
        _sent = State(initialValue: initial)
    }

    var body: some View {
        TextEditor(text: $draft)
            .font(.body)
            .frame(minHeight: 64)
            .focused($focused)
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onChange(of: draft) { _, text in send(text) }
            .onChange(of: focused) { wasFocused, isFocused in
                if wasFocused && !isFocused { close() }
            }
            .onExitCommand { close() }
    }

    private func send(_ text: String) {
        guard text != sent else { return }
        sent = text
        change(text)
    }

    private func close() {
        send(draft)
        finish()
    }
}
