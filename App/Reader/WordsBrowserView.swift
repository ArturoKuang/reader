import AppKit
import ReaderCore
import SwiftUI

struct WordsBrowser: View {
    var books: [LibraryEntry]
    @State private var query = ""
    @State private var sort = "page"
    @State private var book = "All"
    @State private var expanded: Set<String> = []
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
            List(rows) { row in
                let open = expanded.contains(row.id)
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.word).font(.system(size: 19, weight: .semibold, design: .serif))
                                Spacer()
                                Text(row.location.isEmpty ? row.book : "\(row.book) · \(row.location)")
                                    .font(.caption.monospacedDigit())
                                Image(systemName: open ? "chevron.down" : "chevron.right")
                            }
                            if !open { Text(row.definition).lineLimit(2) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    if open {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(row.definition.isEmpty ? "No definition saved yet." : row.definition)
                            if !row.sentence.isEmpty { WordSentence(sentence: row.sentence) }
                        }
                        .textSelection(.enabled)
                        .transition(.readerUnfold)
                    }
                }
                .readerCard(.word, selected: open)
                .animation(ReaderMotion.unfold(opening: open), value: open)
                .padding(.vertical, 3)
            }
            .accessibilityIdentifier(AccessibilityID.wordsList)
            .overlay {
                if rows.isEmpty {
                    if loaded {
                        ContentUnavailableView("No words", systemImage: "character.book.closed")
                    } else {
                        ProgressView()
                    }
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
