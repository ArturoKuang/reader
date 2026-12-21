import SwiftUI
import ReaderCore

/// One strip for the active pane. Native title bar and navigation history stay
/// available even when the player takes the place of the strip.
struct ReadingFolio: View {
    @ObservedObject var session: ReaderSession
    let controller: () -> ReaderWindowController?

    static func currentTick(page: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let bounded = min(count, max(1, page))
        return Int((Double(bounded - 1) * 8 / Double(count - 1)).rounded())
    }

    private var position: String {
        if session.isPDF { return "Page \(session.page) of \(session.pageCount)" }
        return session.sectionTitle.isEmpty ? "Section \(session.page) of \(session.pageCount)" : session.sectionTitle
    }

    var body: some View {
        let bookmarked = session.bookmarkExistsForCurrentPosition()
        let tick = Self.currentTick(page: session.page, count: session.pageCount)
        GeometryReader { proxy in
            let compact = proxy.size.width < 490
            HStack(spacing: 6) {
                Button {
                    guard let owner = controller() else { return }
                    if session.sidebar == .tableOfContents { owner.hideSidebar(nil) }
                    else { owner.showContents(nil) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "list.bullet")
                        if !compact {
                            HStack(spacing: 4) {
                                ForEach(0..<9, id: \.self) { index in
                                    Capsule().fill(index == tick ? Paper.rust : Paper.secondary.opacity(index < tick ? 0.85 : 0.32))
                                        .frame(width: index == tick ? 2 : 1, height: index == tick ? 13 : 7)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 5).frame(height: 30).contentShape(Rectangle())
                }
                .accessibilityLabel("Table of contents")
                .accessibilityValue("\(session.page) of \(session.pageCount)")
                .accessibilityIdentifier(AccessibilityID.folioContents)
                .help("Toggle table of contents")
                Button { controller()?.bookmarkPage(nil) } label: {
                    Image(systemName: bookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(bookmarked ? Paper.rust : Paper.accent)
                        .frame(width: 26, height: 30).contentShape(Rectangle())
                }
                .accessibilityLabel(bookmarked ? "Remove bookmark" : "Bookmark this position")
                .accessibilityIdentifier(AccessibilityID.folioBookmark)
                .help(AppShortcuts.tooltip(bookmarked ? "Remove Bookmark" : "Add Bookmark", for: .bookmarkPage))
                Spacer(minLength: 0)
                Button { controller()?.showNotesTab(nil) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "book.pages")
                        if !compact { Text("Notebook").font(.system(size: 13, weight: .medium)) }
                    }
                    .padding(.horizontal, 5).frame(height: 30).contentShape(Rectangle())
                }
                .accessibilityIdentifier(AccessibilityID.folioNotebook)
                .accessibilityLabel("Open Notebook")
                .help("Show all notes and highlights for this book")
            }
            .padding(.horizontal, 14)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay {
                Button { controller()?.goToPage(nil) } label: {
                    Text(position).font(Paper.serif(15, italic: true)).foregroundStyle(Paper.ink)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: max(60, proxy.size.width - (compact ? 168 : 268)))
                        .frame(height: 30).contentShape(Rectangle())
                }
                .accessibilityIdentifier(AccessibilityID.folioPosition)
                .help(session.isPDF ? "Go to page" : "Go to section")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Paper.accent)
        .background(session.isPDF ? Paper.sheet : Color(nsColor: ReaderCardPalette.bookPaper(session.package.state)))
        .overlay(alignment: .top) { Rectangle().fill(Paper.line).frame(height: 0.5) }
    }
}
