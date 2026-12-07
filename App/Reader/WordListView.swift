import AppKit
import ReaderCore
import SwiftUI

struct WordList: View {
    private enum WordSort: CaseIterable {
        case recent, alpha, page
        var label: String {
            switch self {
            case .recent: return "Recent"
            case .alpha: return "A–Z"
            case .page: return "Page"
            }
        }
    }

    private enum WordFilter: CaseIterable {
        case all, learning, learned
        var label: String {
            switch self {
            case .all: return "All"
            case .learning: return "Learning"
            case .learned: return "Learned"
            }
        }
    }

    @ObservedObject var session: ReaderSession
    @State private var query = ""
    @State private var sort: WordSort = .recent
    @State private var filter: WordFilter = .all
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
                            ForEach(WordSort.allCases, id: \.self) { option in
                                Button(option.label) { sort = option }
                            }
                        }
                        Section("Filter") {
                            ForEach(WordFilter.allCases, id: \.self) { option in
                                Button(option.label) { filter = option }
                            }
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
                if query.isEmpty && filter == .all {
                    ContentUnavailableView("No words yet", systemImage: "character.book.closed", description: Text("Select a word and click Look Up or press \(AppShortcuts.display(.lookUp)). Its definition and context appear here."))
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
                            let def = WordStore.effectiveDefinition(for: word)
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
        let definition = WordStore.effectiveDefinition(for: word)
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
        "\(sort.label) · \(filter.label)"
    }

    private var ordered: [WordEntry] {
        var rows = session.words.filter { word in
            let def = WordStore.effectiveDefinition(for: word)
            let explanation = word.explanation ?? ""
            let sentence = word.lookups.first?.sentence ?? ""
            let matchesQuery = query.isEmpty
                || word.word.localizedCaseInsensitiveContains(query)
                || def.localizedCaseInsensitiveContains(query)
                || explanation.localizedCaseInsensitiveContains(query)
                || sentence.localizedCaseInsensitiveContains(query)
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .learned: matchesFilter = word.learned
            case .learning: matchesFilter = !word.learned
            }
            return matchesQuery && matchesFilter
        }
        switch sort {
        case .recent: break
        case .alpha: rows.sort { $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }
        case .page: rows.sort { ($0.lookups.first?.page ?? Int.max) < ($1.lookups.first?.page ?? Int.max) }
        }
        return rows
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
