import AppKit
import ReaderCore
import SwiftUI

struct WordsBrowser: View {
    var books: [LibraryEntry]
    @State private var query = ""
    @State private var sort = "page"
    @State private var bookPath = ""
    @State private var expanded: Set<String> = []
    @State private var allRows: [WordRow] = []
    @State private var loaded = false

    private var filteredRows: [WordRow] {
        let matched = allRows.filter { row in
            (bookPath.isEmpty || row.path == bookPath)
                && (query.isEmpty
                    || row.entry.word.localizedCaseInsensitiveContains(query)
                    || row.definition.localizedCaseInsensitiveContains(query)
                    || row.entry.explanation?.localizedCaseInsensitiveContains(query) == true
                    || row.entry.lookups.contains { $0.sentence.localizedCaseInsensitiveContains(query) })
        }
        return matched.sorted {
            sort == "az" ? $0.entry.word.localizedCaseInsensitiveCompare($1.entry.word) == .orderedAscending : $0.page < $1.page
        }
    }

    var body: some View {
        let rows = filteredRows
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Word Bank").font(Paper.serif(29)).foregroundStyle(Paper.ink)
                Text("\(rows.count)").font(Paper.serif(19, italic: true)).foregroundStyle(Paper.rust)
                Spacer()
                Button {
                    (NSApp.delegate as? AppDelegate)?.exportAllWords(nil)
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Export all books’ words")
                .help("Export all books’ words")
            }
            .padding(.top, 16)
            controls.padding(.vertical, 12)
            Paper.line.frame(height: 0.5)
            List(rows) { row in
                wordRow(row)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier(AccessibilityID.wordsList)
            .overlay {
                if rows.isEmpty {
                    if !loaded {
                        ProgressView()
                    } else if !query.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView("No words", systemImage: "character.book.closed")
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(minWidth: 460, minHeight: 280)
        .tint(Paper.accent)
        .background(Paper.sheet)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.wordsBrowser)
        .task {
            let entries = books
            let fs = AppEnvironment.current.fs
            let loadedRows: [WordRow] = await Task.detached(priority: .userInitiated) {
                var rows: [WordRow] = []
                for entry in entries {
                    let directory = entry.vaultBookFolder ?? entry.sidecarPath
                    for word in WordLibrary.words(in: directory, fs: fs) {
                        rows.append(WordRow(entry: word, book: entry.title, path: entry.bookPath, fingerprint: entry.fingerprint))
                    }
                }
                return rows
            }.value
            allRows = loadedRows
            loaded = true
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            NotebookSearch(prompt: "Search words or definitions", text: $query, identifier: .wordsSearchField)
            Picker("Book", selection: $bookPath) {
                Text("All books").tag("")
                ForEach(books.sorted { $0.title < $1.title }, id: \.bookPath) { book in
                    Text(book.title).tag(book.bookPath)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 90, maxWidth: 200)
            .layoutPriority(-1)
            HStack(spacing: 12) {
                NotebookTabButton(title: "Page", selected: sort == "page", size: 16) { sort = "page" }
                NotebookTabButton(title: "A–Z", selected: sort == "az", size: 16) { sort = "az" }
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sort")
        }
    }

    private func wordRow(_ row: WordRow) -> some View {
        let open = expanded.contains(row.id)
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(row.entry.word).font(Paper.serif(22)).layoutPriority(1)
                        if let pos = row.entry.partOfSpeech {
                            Text(pos).font(Paper.serif(14, italic: true)).foregroundStyle(Paper.secondary)
                        }
                        if row.entry.learned {
                            Image(systemName: "checkmark").foregroundStyle(Paper.accent).accessibilityLabel("Learned")
                        }
                        Spacer(minLength: 4)
                        Text(row.source)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(Paper.secondary)
                            .lineLimit(2)
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Paper.accent)
                    }
                    if !open { Text(row.definition).lineLimit(2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                VStack(alignment: .leading, spacing: 9) {
                    WordDefinition(text: row.definition)
                    SavedWordDetails(word: row.entry) { lookup in
                        let location = lookup.cfi ?? lookup.page.map { "page=\($0)" }
                        let link = ReaderLink(path: row.path, location: location, fingerprint: row.fingerprint)
                        if let url = URL(string: link.url) {
                            (NSApp.delegate as? AppDelegate)?.application(NSApp, open: [url])
                        }
                    }
                }
                .transition(.readerUnfold)
            }
        }
        .wordBubble(expanded: open, selected: false)
        .animation(ReaderMotion.unfold(opening: open), value: open)
        .padding(.vertical, 4)
    }
}

private struct WordRow: Identifiable, Sendable {
    var entry: WordEntry
    var book: String
    var path: String
    var fingerprint: String
    var id: String { "\(path)::\(entry.id)" }
    var definition: String { WordStore.effectiveDefinition(for: entry) }
    var page: Int { entry.lookups.first?.page ?? Int.max }
    var source: String {
        let location = entry.locationSummary
        return location.isEmpty ? book : "\(book) · \(location)"
    }
}
