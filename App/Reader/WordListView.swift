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
                    guard ids.count == 1, let id = ids.first, !expandedWords.contains(id) else { return }
                    toggleExpanded(id)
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

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(word.word)
                    .font(.system(size: 18, weight: .semibold, design: .serif))
                    .lineLimit(isExpanded ? nil : 1)
                    .layoutPriority(1)
                if let pos = word.partOfSpeech, !pos.isEmpty {
                    Text(pos).font(.caption.italic()).lineLimit(1)
                }
                if word.learned {
                    Image(systemName: "checkmark.circle.fill").accessibilityLabel("Learned")
                }
                Spacer(minLength: 0)
                if !location.isEmpty {
                    Text(location).font(.caption.monospacedDigit()).lineLimit(1)
                }
                if hoveredWordID == word.id || session.wordSelection.contains(word.id) {
                    Button {
                        session.deleteWord(id: word.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                    .help("Remove “\(word.word)”")
                }
                Button { toggleExpanded(word.id) } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(word.word)" : "Expand \(word.word)")
                .help(isExpanded ? "Hide details" : "Show full definition and context")
            }
            Text(definition.isEmpty ? "No definition saved yet." : definition)
                .font(.system(size: 14))
                .lineLimit(isExpanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if hasDistinctExplanation {
                        Text("In this passage").font(.caption.weight(.semibold))
                        Text(explanation).fixedSize(horizontal: false, vertical: true)
                        if let provider = word.explanationProvider, !provider.isEmpty {
                            Text(provider).font(.caption)
                        }
                    }
                    if !sentence.isEmpty { WordSentence(sentence: sentence) }
                    Divider()
                    HStack(spacing: 12) {
                        Button("Go to Page") { jumpToWord(word) }
                            .help("Jump to where “\(word.word)” appears in the book")
                        Spacer(minLength: 0)
                        Button(word.learned ? "Learning" : "Learned") {
                            session.setLearned(id: word.id, learned: !word.learned)
                        }
                        .help(word.learned ? "Mark as still learning" : "Mark as learned")
                        Button("Copy") {
                            copy(definition.isEmpty ? word.word : "\(word.word): \(definition)")
                        }
                        .help("Copy word and definition")
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                }
                .transition(.readerUnfold)
            }
        }
        .readerCard(.word, selected: session.wordSelection.contains(word.id))
        .animation(ReaderMotion.unfold(opening: isExpanded), value: isExpanded)
        .padding(.vertical, 3)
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

struct WordSentence: View {
    let sentence: String

    var body: some View {
        Text("“\(sentence)”")
            .font(.system(size: 14, design: .serif).italic())
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 9)
            .overlay(alignment: .leading) {
                Color(nsColor: ReaderCardPalette.word.rule).frame(width: 2)
            }
    }
}
