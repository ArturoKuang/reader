import ReaderCore
import SwiftUI

/// Notes first, then lines from the books, then the books themselves.
struct HomeSearchPage: View {
    @ObservedObject var model: HomeModel

    var body: some View {
        let found = model.found
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if !found.notes.isEmpty { NoteGroup(title: "Your notes", notes: found.notes) }
                if !found.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("In your books").font(.system(size: 20, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(found.lines) { FoundLine(line: $0) }
                        }
                        .frame(maxWidth: 760)
                    }
                }
                if !found.books.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("Books").font(.system(size: 20, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 190), spacing: 26, alignment: .top)], alignment: .leading, spacing: 28) {
                            ForEach(found.books, id: \.fingerprint) { ShelfBook(book: $0) }
                        }
                    }
                }
                if found.reading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking through your books").foregroundStyle(Color(nsColor: HelpInk.muted))
                    }
                    .font(.system(size: 13))
                } else if found.isEmpty {
                    Text("Nothing matches “\(model.query.trimmingCharacters(in: .whitespaces))”.")
                        .font(.system(size: 15)).foregroundStyle(Color(nsColor: HelpInk.muted)).padding(.vertical, 24)
                }
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier(AccessibilityID.homeSearchPage)
    }
}

private struct FoundLine: View {
    var line: BookLine
    @State private var inside = false

    private var words: AttributedString {
        var hit = AttributedString(line.match)
        hit.backgroundColor = Color(nsColor: HelpInk.ownFill)
        hit.foregroundColor = Color(nsColor: HelpInk.ownText)
        return AttributedString(line.before) + hit + AttributedString(line.after)
    }

    var body: some View {
        Button { LibraryOpener.open(path: line.entry.bookPath, at: line.position) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(words).font(.system(size: 16, design: .serif)).lineSpacing(5)
                    .foregroundStyle(Color(nsColor: inside ? HelpInk.tutor : HelpInk.text))
                Text([line.entry.title, line.position.section == line.entry.title ? nil : line.position.section].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted)).lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: HelpInk.line)).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside = $0 }
        .accessibilityIdentifier(AccessibilityID.homeFoundLine)
    }
}
