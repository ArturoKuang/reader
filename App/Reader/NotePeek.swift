import AppKit
import ReaderCore
import SwiftUI

/// Notes are yellow. A saved word is white with a yellow outline.
struct OwnWordsSurface: ViewModifier {
    var word: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .foregroundStyle(Color(nsColor: word ? HelpInk.text : HelpInk.ownText))
            .background(Color(nsColor: word ? HelpInk.panel : HelpInk.ownFill), in: shape)
            .overlay { if word { shape.strokeBorder(Color(nsColor: HelpInk.ownLine), lineWidth: 1.5) } }
    }
}

struct NoteWords: View {
    var note: EarlierNote

    var body: some View {
        if let word = note.word {
            Text(word).fontWeight(.semibold) + Text(": ") + Text(note.body)
        } else {
            Text(note.body)
        }
    }
}

/// One of the reader's notes as a small card with a line under it.
struct OwnNoteRow: View {
    var note: EarlierNote
    var detail: String
    @State private var inside = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            NoteWords(note: note).lineLimit(3)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: note.word == nil ? HelpInk.ownMuted : HelpInk.muted))
                .lineLimit(2)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(OwnWordsSurface(word: note.word != nil))
        .brightness(inside ? -0.02 : 0)
        .contentShape(Rectangle())
        .onHover { inside = $0 }
    }
}

/// An earlier note with the passage it came from, before deciding to go there. Its connected
/// notes open in the same place.
struct NotePeek: View {
    var note: EarlierNote
    var here: String
    /// Nil when the reader is already at the line.
    var open: ((EarlierNote) -> Void)?
    var remove: (() -> Void)?
    @State private var trail: [EarlierNote] = []
    @State private var connected: [EarlierNote] = []

    private var shown: EarlierNote { trail.last ?? note }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                if !trail.isEmpty {
                    Button { trail.removeLast() } label: { Image(systemName: "chevron.left").frame(width: 22, height: 22) }
                        .buttonStyle(HelpQuietButtonStyle(padded: false))
                        .accessibilityLabel("Back")
                }
                Text(shown.bookTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if let spot {
                    Spacer(minLength: 6)
                    Text(spot).font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
            StudyScrollView(inPopover: true) {
                contents
            }
            .frame(maxHeight: 384)
            .id(shown.address)
            HStack(spacing: 6) {
                if let open {
                    Button(shown.fingerprint == here ? "Go to this line" : "Open the book here") { open(shown) }
                        .buttonStyle(HelpPrimaryButtonStyle())
                        .accessibilityIdentifier(AccessibilityID.helpOpenNoteButton)
                }
                if let remove, trail.isEmpty {
                    Button("Remove", action: remove)
                        .buttonStyle(HelpQuietButtonStyle())
                        .accessibilityIdentifier(AccessibilityID.notePeekRemoveButton)
                }
            }
        }
        .font(.system(size: 14))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 360)
        .task(id: shown.address) {
            connected = []
            let notes = await NoteShelf.shared.connected(to: shown)
            if !Task.isCancelled { connected = notes }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.notePeek)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let question = shown.question {
                    Text(question).font(.system(size: 13)).foregroundStyle(Color(nsColor: HelpInk.ownMuted))
                }
                NoteWords(note: shown).lineSpacing(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .modifier(OwnWordsSurface(word: shown.word != nil))
            if !shown.quote.isEmpty, shown.quote != shown.word {
                Text(shown.quote).font(Paper.serif(15)).lineSpacing(4).lineLimit(8)
                    .foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            if !connected.isEmpty {
                Text("Connected").font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted))
                ForEach(connected.prefix(4), id: \.address) { other in
                    Button { trail.append(other) } label: { OwnNoteRow(note: other, detail: other.place(from: here)) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AccessibilityID.notePeekConnected)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var spot: String? {
        let place = [shown.position.section, shown.position.page.map { "p. \($0)" }].compactMap(\.self).filter { !$0.isEmpty }
        return place.isEmpty ? nil : place.joined(separator: " · ")
    }
}

/// Every other note, to connect this one to. Other books come first, since that is what
/// connecting is for.
struct ConnectList: View {
    var notes: [EarlierNote]
    var here: String
    @State var connected: Set<String>
    /// Returns false when the connection could not be changed from here.
    var toggle: (EarlierNote) -> Bool
    @State private var query = ""
    @FocusState private var searching: Bool

    private var books: [(title: String, notes: [EarlierNote])] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = wanted.isEmpty ? notes : notes.filter { note in
            [note.body, note.question ?? "", note.quote, note.bookTitle].contains { $0.localizedStandardContains(wanted) }
        }
        let groups = Dictionary(grouping: shown, by: \.fingerprint).values.map { $0.sorted { $0.updated > $1.updated } }
        return groups.sorted { a, b in
            (a[0].fingerprint == here ? 1 : 0, b[0].updated) < (b[0].fingerprint == here ? 1 : 0, a[0].updated)
        }.map { ($0[0].fingerprint == here ? "This book" : $0[0].bookTitle, $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Find a note", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(nsColor: HelpInk.hover), in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
                .accessibilityIdentifier(AccessibilityID.connectSearchField)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(books, id: \.notes[0].fingerprint) { book in
                        Text(book.title).font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: HelpInk.muted)).lineLimit(1).padding(.top, 6)
                        ForEach(book.notes, id: \.address) { note in row(note) }
                    }
                    if books.isEmpty {
                        Text(notes.isEmpty ? "Your other notes will be listed here." : "No note has those words.")
                            .foregroundStyle(Color(nsColor: HelpInk.muted)).padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 14))
        .frame(width: 330, height: min(420, 70 + CGFloat(max(notes.count, 1)) * 74 + CGFloat(Set(notes.map(\.fingerprint)).count) * 28))
        .onAppear { searching = notes.count > 6 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.connectList)
        .accessibilityLabel("Connect this note")
    }

    private func row(_ note: EarlierNote) -> some View {
        let on = connected.contains(note.address)
        return Button {
            guard toggle(note) else { return }
            if on { connected.remove(note.address) } else { connected.insert(note.address) }
        } label: {
            OwnNoteRow(note: note, detail: on ? "Connected. Choose to disconnect." : note.quote)
                .overlay(alignment: .topTrailing) {
                    if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: HelpInk.ownText)).padding(9) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.connectRow)
    }
}

extension EarlierNote {
    /// The same in every book, unlike `id`.
    var address: String { fingerprint + id }

    /// "This book, page 12" or another book's title.
    func place(from here: String) -> String {
        let spot = position.page.map { "page \($0)" } ?? position.section
        guard fingerprint == here else { return bookTitle }
        return ["This book", spot].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension ReaderWindowController {
    /// Shows one of the reader's notes or words beside the mark it was opened from.
    func peek(_ note: EarlierNote, in pane: any ReadingPaneContent, relativeTo rect: NSRect, of view: NSView, atLine: Bool = false) {
        notePeek?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let open: (EarlierNote) -> Void = { [weak self, weak pane, weak popover] note in
            popover?.close()
            if let self, let pane { self.openNote(note, from: pane) }
        }
        let remove = { [weak pane, weak popover] in
            popover?.close()
            pane?.session.deleteWords(ids: [note.id])
        }
        let content = NotePeek(note: note, here: pane.session.fingerprint, open: atLine ? nil : open, remove: atLine && note.word != nil ? remove : nil)
        popover.contentViewController = NSHostingController(rootView: content)
        notePeek = popover
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxX)
    }

    /// Goes to the note's line here, or opens its book beside this one.
    func openNote(_ note: EarlierNote, from pane: any ReadingPaneContent) {
        let session = pane.session
        guard note.fingerprint == session.fingerprint else {
            openBookInOtherPane(url: URL(fileURLWithPath: note.bookPath), position: note.position)
            return
        }
        session.recordJump(from: currentReadingPosition, to: note.position)
        pane.reveal(note.position)
    }
}
