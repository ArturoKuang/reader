import SwiftUI
import ReaderCore

/// Where the reader is in the book, in one quiet line under the active pane.
/// The listening player takes its place.
struct ReadingFolio: View {
    @ObservedObject var session: ReaderSession
    let controller: () -> ReaderWindowController?

    private var position: String {
        if session.isPDF { return "Page \(session.page) of \(session.pageCount)" }
        return session.sectionTitle.isEmpty ? "Section \(session.page) of \(session.pageCount)" : session.sectionTitle
    }

    @State private var hovering = false

    var body: some View {
        let bookmarked = session.bookmarkExistsForCurrentPosition()
        HStack(spacing: 8) {
            Button {
                guard let owner = controller() else { return }
                if session.sidebar == .tableOfContents { owner.hideSidebar(nil) } else { owner.showContents(nil) }
            } label: { icon("list.bullet") }
                .accessibilityLabel("Table of contents")
                .accessibilityValue("\(session.page) of \(session.pageCount)")
                .accessibilityIdentifier(AccessibilityID.folioContents)
                .help("Toggle table of contents")
                .opacity(hovering ? 1 : 0.45)
            Spacer(minLength: 0)
            Button { controller()?.goToPage(nil) } label: {
                Text(position).font(.system(size: 12).monospacedDigit()).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }
            .accessibilityIdentifier(AccessibilityID.folioPosition)
            .help(session.isPDF ? "Go to page" : "Go to section")
            Spacer(minLength: 0)
            Button { controller()?.bookmarkPage(nil) } label: { icon(bookmarked ? "bookmark.fill" : "bookmark") }
                .foregroundStyle(bookmarked ? Paper.ink : Paper.secondary)
                .accessibilityLabel(bookmarked ? "Remove bookmark" : "Bookmark this position")
                .accessibilityIdentifier(AccessibilityID.folioBookmark)
                .help(AppShortcuts.tooltip(bookmarked ? "Remove Bookmark" : "Add Bookmark", for: .bookmarkPage))
                .opacity(hovering || bookmarked ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Paper.secondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(session.isPDF ? Paper.sheet : Color(nsColor: ReaderCardPalette.bookPaper(session.package.state)))
        .onHover { hovering = $0 }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle())
    }
}
