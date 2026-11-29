import AppKit
import ReaderCore
import SwiftUI

struct RightPanelView: View {
    @ObservedObject var session: ReaderSession
    @FocusState private var questionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Panel", selection: $session.panelTab) {
                Text("Notes \(session.annotations.count)").tag(PanelTab.notes)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabNotes)
                Text("Words \(session.words.count)").tag(PanelTab.words)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabWords)
                Text("Ask AI").tag(PanelTab.askAI)
                    .accessibilityIdentifier(AccessibilityID.inspectorTabAskAI)
            }
            .pickerStyle(.segmented)
            .padding(8)
            .labelsHidden()
            .accessibilityIdentifier(AccessibilityID.inspectorPicker)
            .accessibilityLabel("Inspector tab")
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
                    .accessibilityIdentifier(AccessibilityID.askAIExplainButton)
                    .help("Explain the selected passage in plain language")
                Button("Summarize") { session.withSelection { session.ask(purpose: .summarizeSection) } }
                    .accessibilityIdentifier(AccessibilityID.askAISummarizeButton)
                    .help("Summarize the current section")
                Button("Define Terms") { session.withSelection { session.ask(purpose: .ask("Define the difficult terms in this passage.")) } }
                    .accessibilityIdentifier(AccessibilityID.askAIDefineButton)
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
                                    Text(line.text)
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .background(line.mine ? Color.accentColor.opacity(0.15) : Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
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
                    .accessibilityIdentifier(AccessibilityID.askAIInput)
                    .accessibilityLabel("Ask AI question")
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
                Picker("Provider", selection: $session.askTarget) {
                    if session.tutorAvailable {
                        Text("Tutor (Claude Code · this book)").tag(AskTarget.tutor)
                    }
                    ForEach(ProviderID.allCases, id: \.self) { Text($0.label).tag(AskTarget.provider($0)) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityIdentifier(AccessibilityID.askAIProviderPicker)
                .accessibilityLabel("AI provider")
                .help("Choose the AI provider for questions")
                if session.askTarget == .tutor {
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
        "\(sort.label) · \(filter.label)"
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

struct LookupCard: View {
    @ObservedObject var session: ReaderSession
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let lookup = session.lookup {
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
                        switch lookup.status {
                        case .loading(let preliminary):
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Looking up with \(lookup.providerLabel)…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if let preliminary, !preliminary.isEmpty {
                                Text(preliminary)
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        case .ready(let definition, let explanation):
                            if !definition.isEmpty {
                                Text(definition)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            let cleanExplanation = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleanExplanation.isEmpty && cleanExplanation.caseInsensitiveCompare(definition) != .orderedSame {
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
                        case .failed(let message, let fallbackDefinition, let needsSettings):
                            if let fallbackDefinition, !fallbackDefinition.isEmpty {
                                Text(fallbackDefinition)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 10) {
                                    Button("Retry") { session.retryLookup() }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    if needsSettings {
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
                        var allowed = CharacterSet.alphanumerics
                        allowed.insert(charactersIn: "-._~")
                        let encoded = lookup.word.addingPercentEncoding(withAllowedCharacters: allowed) ?? lookup.word
                        if let url = URL(string: "dict://\(encoded)") {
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
