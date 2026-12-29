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
                HStack(spacing: 8) {
                    NotebookSearch(prompt: "Search words", text: $query).help("Search words or definitions")
                    if !rows.isEmpty {
                        let shown = Set(rows.map(\.id))
                        let allExpanded = shown.isSubset(of: expandedWords)
                        Button {
                            if allExpanded { expandedWords.subtract(shown) }
                            else { expandedWords.formUnion(shown) }
                        } label: {
                            Image(systemName: allExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(allExpanded ? "Collapse all word details" : "Expand all word details")
                        .help(allExpanded ? "Collapse all word details" : "Expand all word details")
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
                HStack(spacing: 10) {
                    ForEach(WordFilter.allCases, id: \.self) { option in
                        Button(option.label) { filter = option }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: filter == option ? .semibold : .regular))
                            .foregroundStyle(filter == option ? Paper.ink : Paper.secondary)
                            .accessibilityAddTraits(filter == option ? .isSelected : [])
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(WordSort.allCases, id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(sort.label, systemImage: "arrow.up.arrow.down")
                    }
                    .font(.system(size: 12))
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Sort words, \(sort.label)")
                    .help("Sort saved words")
                }
                Paper.line.frame(height: 0.5)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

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
                            .listRowSeparator(.hidden)
                            .tag(word.id)
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { rows[$0].id })
                        session.deleteWords(ids: ids)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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
                        let inReview = session.learning.isInReview(id: word.id)
                        Button(inReview ? "Remove from Review" : "Bring Back in 3 Days") {
                            if inReview {
                                session.learning.removeFromReview(id: word.id)
                            } else {
                                session.learning.addToReview(wordID: word.id)
                            }
                        }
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
        let location = word.locationSummary

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(word.word)
                    .font(Paper.serif(21))
                    .lineLimit(isExpanded ? nil : 1)
                    .layoutPriority(1)
                if let pos = word.partOfSpeech, !pos.isEmpty {
                    Text(pos).font(.system(size: 12)).lineLimit(1).foregroundStyle(Paper.secondary)
                }
                if word.learned {
                    Image(systemName: "checkmark.circle.fill").accessibilityLabel("Learned")
                }
                WordReviewBadge(learning: session.learning, wordID: word.id)
                Spacer(minLength: 0)
                if !location.isEmpty {
                    Text(location).font(.caption.monospacedDigit()).lineLimit(1).foregroundStyle(Paper.secondary)
                }
                let showRemove = hoveredWordID == word.id || session.wordSelection.contains(word.id)
                Button {
                    session.deleteWord(id: word.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .opacity(showRemove ? 1 : 0)
                .allowsHitTesting(showRemove)
                .accessibilityLabel("Remove \(word.word)")
                .help("Remove “\(word.word)”")
                Button { toggleExpanded(word.id) } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(word.word)" : "Expand \(word.word)")
                .help(isExpanded ? "Hide details" : "Show definition and context")
            }
            if !isExpanded {
                Text(definition.isEmpty ? "No definition saved yet." : definition)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    WordDefinition(text: definition)
                    SavedWordDetails(word: word) { lookup in
                        var occurrence = word
                        occurrence.lookups = [lookup]
                        jumpToWord(occurrence)
                    }
                    Paper.line.frame(height: 0.5)
                    HStack(spacing: 10) {
                        if word.lookups.isEmpty {
                            Button("Go to Page") { jumpToWord(word) }
                        }
                        Spacer(minLength: 0)
                        Button(word.learned ? "Mark Learning" : "Mark Learned") {
                            session.setLearned(id: word.id, learned: !word.learned)
                        }
                        .help(word.learned ? "Mark as still learning" : "Mark as learned")
                        WordReviewToggleButton(learning: session.learning, wordID: word.id)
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
        .wordBubble(expanded: isExpanded, selected: session.wordSelection.contains(word.id))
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

    private var ordered: [WordEntry] {
        var rows = session.words.filter { word in
            let def = WordStore.effectiveDefinition(for: word)
            let explanation = word.explanation ?? ""
            let matchesQuery = query.isEmpty
                || word.word.localizedCaseInsensitiveContains(query)
                || def.localizedCaseInsensitiveContains(query)
                || explanation.localizedCaseInsensitiveContains(query)
                || word.lookups.contains { $0.sentence.localizedCaseInsensitiveContains(query) }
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

private struct WordReviewBadge: View {
    @ObservedObject var learning: LearningController
    let wordID: String

    var body: some View {
        if learning.isInReview(id: wordID) {
            Text("In Review")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AITheme.ruleAccent)
        }
    }
}

private struct WordReviewToggleButton: View {
    @ObservedObject var learning: LearningController
    let wordID: String

    var body: some View {
        let inReview = learning.isInReview(id: wordID)
        Button(inReview ? "Remove Review" : "Review in 3d") {
            if inReview {
                learning.removeFromReview(id: wordID)
            } else {
                learning.addToReview(wordID: wordID)
            }
        }
        .help(inReview ? "Remove this word from spaced review" : "Bring this word back in 3 days")
    }
}

extension WordEntry {
    var locationSummary: String {
        if lookups.count > 1 { return "\(lookups.count) passages" }
        return lookups.first?.page.map { "p. \($0)" } ?? lookups.first?.section ?? ""
    }
}

extension View {
    func wordBubble(expanded: Bool, selected: Bool) -> some View {
        let palette = ReaderCardPalette.word
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let border = selected ? Color(nsColor: palette.ink) : expanded ? Color(nsColor: palette.rule) : Paper.line
        return self
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Paper.ink)
            .background(expanded ? Color(nsColor: palette.surface) : Paper.sheet, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: selected ? 1.5 : 0.75).allowsHitTesting(false))
    }
}

/// Long dictionary entries can contain an entire screen of examples. Keep
/// the passage accessible and the original entry selectable in the same row.
struct WordDefinition: View {
    let text: String
    @State private var showAll = false

    static func preview(_ text: String) -> String {
        guard text.prefix(201).count > 200 else { return text }
        let prefix = String(text.prefix(190))
        var first: String?
        prefix.enumerateSubstrings(in: prefix.startIndex..., options: .bySentences) { sentence, range, _, stop in
            if range.upperBound < prefix.endIndex { first = sentence }
            stop = true
        }
        if let first, first.count >= 24 { return first.trimmingCharacters(in: .whitespacesAndNewlines) }
        let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
        let clip = prefix.distance(from: prefix.startIndex, to: end) < 120 ? prefix.endIndex : end
        return String(prefix[..<clip]) + "…"
    }

    var body: some View {
        let brief = Self.preview(text)
        VStack(alignment: .leading, spacing: 6) {
            Text(text.isEmpty ? "No definition saved yet." : (showAll ? text : brief))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if brief != text {
                Button { showAll.toggle() } label: {
                    Text(showAll ? "Show less" : "Full definition").underline()
                }
                    .font(.system(size: 12, weight: .medium))
                    .buttonStyle(.plain)
            }
        }
        .animation(ReaderMotion.unfold(opening: showAll), value: showAll)
        .onChange(of: text) { _, _ in showAll = false }
    }
}

/// The bank and the inspector share each occurrence. A source button navigates
/// explicitly, leaving the row and its current disclosure state in place.
struct SavedWordDetails: View {
    let word: WordEntry
    var open: (LookupEntry) -> Void

    private func source(_ lookup: LookupEntry) -> String {
        let parts = [lookup.section, lookup.page.map { "p. \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Passage" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let pronunciation = word.pronunciation, !pronunciation.isEmpty {
                Text(pronunciation).font(.callout).foregroundStyle(Paper.secondary)
            }
            ForEach(word.lookups) { lookup in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Paper.kicker(source(lookup))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button { open(lookup) } label: {
                            Label(lookup.page == nil ? "Open in book" : "Go to Page", systemImage: "arrow.right")
                                .labelStyle(.titleAndIcon)
                        }
                        .foregroundStyle(Paper.ink)
                        .buttonStyle(.plain)
                        .fixedSize()
                        .font(.caption.weight(.medium))
                        .help("Open this passage in the book")
                    }
                    if !lookup.sentence.isEmpty {
                        WordSentence(sentence: lookup.sentence, word: word.word)
                    }
                }
            }
            if let explanation = word.explanation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !explanation.isEmpty,
               explanation.caseInsensitiveCompare(WordStore.effectiveDefinition(for: word)) != .orderedSame {
                Text("In this passage").font(.caption.weight(.semibold)).foregroundStyle(Paper.ink)
                Text(explanation).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let provider = word.explanationProvider, !provider.isEmpty {
                    Text(provider).font(.caption).foregroundStyle(Paper.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WordSentence: View {
    let sentence: String
    let word: String

    private var excerpt: AttributedString {
        var text = AttributedString(sentence)
        if !word.isEmpty, let range = text.range(of: word, options: .caseInsensitive) {
            text[range].underlineStyle = .single
            text[range].foregroundColor = Color(nsColor: ReaderCardPalette.word.ink)
        }
        return text
    }

    var body: some View {
        Text(excerpt)
            .font(Paper.serif(15))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Color(nsColor: HelpInk.ownLine).frame(width: 1.5) }
    }
}
