import ReaderCore
import SwiftUI

/// Everything the reader has written, by subject or by book.
struct HomeNotesPage: View {
    @ObservedObject var model: HomeModel
    @AppStorage("home.notesByBook") private var byBook = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if model.notes.isEmpty {
                    if model.loaded {
                        Text("Notes from every book will be here. To write one, select a passage and choose In My Words.")
                            .font(.system(size: 15)).foregroundStyle(Color(nsColor: HelpInk.muted)).padding(.vertical, 24)
                    }
                } else {
                    Picker("Group notes", selection: $byBook) {
                        Text("By idea").tag(false)
                        Text("By book").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityIdentifier(AccessibilityID.homeNotesGrouping)
                    let groups = byBook ? model.byBook : model.ideas
                    ForEach(groups) { group in
                        // With nothing to tell apart yet, the notes need no heading.
                        NoteGroup(title: !byBook && groups.count == 1 && group.name == NoteIdeas.rest ? nil : group.name, detail: !byBook && group.books > 1 ? "\(group.books) books" : nil, notes: group.notes, showsPassage: byBook)
                    }
                }
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier(AccessibilityID.homeNotesPage)
    }
}

struct NoteGroup: View {
    var title: String?
    var detail: String?
    var notes: [EarlierNote]
    var showsPassage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.system(size: 20, weight: .semibold, design: .serif)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted)) }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                ForEach(notes, id: \.address) { NoteCardButton(note: $0, showsPassage: showsPassage) }
            }
        }
    }
}

/// One note as a card. Clicking it shows the passage it came from.
private struct NoteCardButton: View {
    var note: EarlierNote
    var showsPassage: Bool
    @State private var inside = false
    @State private var peeking = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var source: String {
        guard showsPassage else { return note.bookTitle }
        return note.quote.isEmpty ? note.position.section ?? note.bookTitle : note.quote
    }

    var body: some View {
        Button { peeking = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let question = note.question {
                        Text(question).font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.ownMuted)).lineLimit(2)
                    }
                    NoteWords(note: note).font(.system(size: 14.5)).lineSpacing(3).lineLimit(7)
                }
                Spacer(minLength: 0)
                Text(source).font(.system(size: 12)).lineLimit(1)
                    .foregroundStyle(Color(nsColor: note.word == nil ? HelpInk.ownMuted : HelpInk.muted))
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(OwnWordsSurface(word: note.word != nil))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(y: inside && !still ? -2 : 0)
        .shadow(color: .black.opacity(inside ? 0.12 : 0), radius: 3, y: 1)
        .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2), value: inside)
        .onHover { inside = $0 }
        .accessibilityIdentifier(AccessibilityID.homeNoteCard)
        .popover(isPresented: $peeking, arrowEdge: .trailing) {
            NotePeek(note: note, here: "", open: { note in
                peeking = false
                LibraryOpener.open(path: note.bookPath, at: note.position)
            })
        }
    }
}
