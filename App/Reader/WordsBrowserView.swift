import AppKit
import ReaderCore
import SwiftUI

struct WordsBrowser: View {
    var books: [LibraryEntry]
    @State private var query = ""
    @State private var sort = "page"
    @State private var book = "All"
    @State private var selected: String?
    @State private var allRows: [WordRow] = []
    @State private var loaded = false

    private var filteredRows: [WordRow] {
        let matched = allRows.filter { row in
            (book == "All" || row.book == book)
                && (query.isEmpty
                    || row.word.localizedCaseInsensitiveContains(query)
                    || row.definition.localizedCaseInsensitiveContains(query)
                    || row.sentence.localizedCaseInsensitiveContains(query))
        }
        return matched.sorted { sort == "az" ? $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending : $0.page < $1.page }
    }

    var body: some View {
        let rows = filteredRows
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search words or definitions", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AccessibilityID.wordsSearchField)
                    .accessibilityLabel("Search words or definitions")
                Picker("Book", selection: $book) {
                    Text("All books").tag("All")
                    ForEach(Array(Set(books.map(\.title))).sorted(), id: \.self) { title in
                        Text(title).tag(title)
                    }
                }
                .frame(maxWidth: 220)
                Picker("Sort", selection: $sort) {
                    Text("Page").tag("page")
                    Text("A–Z").tag("az")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
            }
            .padding(10)
            Divider()
            HSplitView {
                List(rows, selection: $selected) { row in
                    VStack(alignment: .leading) {
                        Text(row.word).font(.body.weight(.semibold))
                        Text(row.definition).font(.caption).lineLimit(2)
                        Text(row.location.isEmpty ? row.book : "\(row.book) · \(row.location)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(row.id)
                }
                .frame(minWidth: 280)
                .accessibilityIdentifier(AccessibilityID.wordsList)
                if let row = rows.first(where: { $0.id == selected }) ?? rows.first {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(row.word).font(.largeTitle)
                        Text(row.definition).textSelection(.enabled)
                        if !row.sentence.isEmpty {
                            Text("“\(row.sentence)”").italic().textSelection(.enabled)
                        }
                        Text(row.location.isEmpty ? row.book : "\(row.book) · \(row.location)")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if loaded {
                    ContentUnavailableView("No words", systemImage: "character.book.closed")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.wordsBrowser)
        .task {
            let entries = books
            let fs = AppEnvironment.current.fs
            let loadedRows: [WordRow] = await Task.detached(priority: .userInitiated) {
                var rows: [WordRow] = []
                for entry in entries {
                    let directory = entry.vaultBookFolder ?? entry.sidecarPath
                    let words = WordLibrary.words(in: directory, fs: fs)
                    for word in words {
                        let lookup = word.lookups.first
                        let location = lookup?.page.map { "p. \($0)" } ?? lookup?.section ?? ""
                        rows.append(WordRow(
                            id: "\(entry.bookPath)::\(word.id)",
                            word: word.word,
                            definition: WordStore.effectiveDefinition(for: word),
                            sentence: lookup?.sentence ?? "",
                            book: entry.title,
                            location: location,
                            page: lookup?.page ?? Int.max
                        ))
                    }
                }
                return rows
            }.value
            allRows = loadedRows
            loaded = true
        }
    }
}

private struct WordRow: Identifiable {
    var id: String
    var word: String
    var definition: String
    var sentence: String
    var book: String
    var location: String
    var page: Int
}

struct ShortcutsView: View {
    @State private var query = ""
    @State private var catalog: [ShortcutRow] = []

    var body: some View {
        let rows = catalog.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.keys.localizedCaseInsensitiveContains(query) }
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
        .onAppear {
            if catalog.isEmpty { catalog = ShortcutCatalog.current() }
        }
    }
}
