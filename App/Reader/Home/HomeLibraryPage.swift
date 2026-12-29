import AppKit
import ReaderCore
import SwiftUI

/// The book the reader is in, with the line they stopped at, and the rest of the shelf.
struct HomeLibraryPage: View {
    @ObservedObject var model: HomeModel
    @ObservedObject private var updater = AppUpdater.shared

    private var showsSample: Bool {
        model.loaded && !LibraryIndexRepository.shared.load().documents.contains { $0.fingerprint == ReaderSample.fingerprint || ReaderSample.matches(URL(fileURLWithPath: $0.bookPath)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 38) {
                if updater.shouldShowBanner, let release = updater.state.availableRelease {
                    HomeUpdateBanner(updater: updater, release: release)
                }
                if model.dueReviewCount > 0 {
                    HomeReviewBanner(dueCount: model.dueReviewCount)
                }
                if let book = model.books.first { ContinueBook(book: book) } else if model.loaded { welcome }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 190), spacing: 26, alignment: .top)], alignment: .leading, spacing: 28) {
                    ForEach(model.books.dropFirst(), id: \.fingerprint) { book in
                        ShelfBook(book: book) { model.hide(book) }
                    }
                    if showsSample { SampleBook() }
                }
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier(AccessibilityID.homeLibraryPage)
    }

    private var welcome: some View {
        Button { NSDocumentController.shared.openDocument(nil) } label: {
            VStack(spacing: 7) {
                Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .light)).foregroundStyle(Color(nsColor: HelpInk.tutor))
                Text("Drop a book here").font(.system(size: 19, weight: .semibold))
                Text("PDF, EPUB, Markdown or HTML").foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .background { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: HelpInk.line), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HomeReviewBanner: View {
    let dueCount: Int

    var body: some View {
        Button {
            (NSApp.delegate as? AppDelegate)?.showReview(nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16))
                    .foregroundStyle(Color(nsColor: HelpInk.tutor))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review · \(dueCount) due")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Open your focused FSRS-6 recall session.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: HelpInk.muted))
                }
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            .padding(14)
            .background(Color(nsColor: HelpInk.page), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: HelpInk.line), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 760, alignment: .leading)
        .accessibilityIdentifier(AccessibilityID.homeReviewBanner)
    }
}

/// A cover rises a little under the pointer.
private struct Lift: ViewModifier {
    var on: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content.offset(y: on && !still ? -3 : 0).animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.3), value: on)
    }
}

private struct ContinueBook: View {
    var book: LibraryEntry
    @State private var inside = false

    var body: some View {
        Button { LibraryOpener.open(path: book.bookPath) } label: {
            HStack(spacing: 26) {
                WithFace(entry: book) { CoverView(entry: book, face: $0) }.frame(width: 148).modifier(Lift(on: inside))
                VStack(alignment: .leading, spacing: 9) {
                    Text(book.title).font(.system(size: 24, weight: .semibold, design: .serif)).lineLimit(3)
                    if let line = book.line, !line.isEmpty {
                        Text(line).font(.system(size: 17, design: .serif)).lineSpacing(6).lineLimit(4)
                            .padding(.leading, 17)
                            .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: HelpInk.ownLine)).frame(width: 3) }
                    }
                    if let place = book.lastPlace {
                        Text(place).font(.system(size: 13)).foregroundStyle(Color(nsColor: HelpInk.muted)).lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: 760, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside = $0 }
        .help("Continue reading")
        .accessibilityIdentifier(AccessibilityID.homeContinue)
        .accessibilityLabel(["Continue \(book.title)", book.lastPlace, book.line].compactMap(\.self).joined(separator: ". "))
        .contextMenu { BookMenu(book: book, hide: nil) }
    }
}

struct ShelfBook: View {
    var book: LibraryEntry
    var hide: (() -> Void)?
    @State private var inside = false

    var body: some View {
        Button { LibraryOpener.open(path: book.bookPath) } label: {
            WithFace(entry: book) { face in
                VStack(alignment: .leading, spacing: 1) {
                    CoverView(entry: book, face: face).modifier(Lift(on: inside)).padding(.bottom, 9)
                    Text(book.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                    Text(face?.author ?? BookKind.from(path: book.bookPath)?.label ?? "").font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted)).lineLimit(1)
                }
                .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside = $0 }
        .help(book.title)
        .accessibilityIdentifier(AccessibilityID.homeBook)
        .accessibilityLabel(book.title)
        .contextMenu { BookMenu(book: book, hide: hide) }
    }
}

private struct SampleBook: View {
    @State private var inside = false

    var body: some View {
        Button { LibraryOpener.openSample() } label: {
            VStack(alignment: .leading, spacing: 1) {
                CoverView(entry: LibraryEntry(fingerprint: ReaderSample.fingerprint ?? "", pdfID: nil, epubID: nil, title: ReaderSample.title, bookPath: ReaderSample.url.path,
                                              sidecarPath: "", placement: .sibling, updated: ""))
                    .modifier(Lift(on: inside)).padding(.bottom, 9)
                Text(ReaderSample.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                Text("A sample to try").font(.system(size: 12.5)).foregroundStyle(Color(nsColor: HelpInk.muted))
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside = $0 }
        .help("Open the sample book")
        .accessibilityIdentifier(AccessibilityID.librarySampleButton)
    }
}

struct BookMenu: View {
    var book: LibraryEntry
    var hide: (() -> Void)?

    var body: some View {
        Button("Open") { LibraryOpener.open(path: book.bookPath) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: book.bookPath)]) }
        if let hide {
            Divider()
            // The file and the notes stay where they are.
            Button("Remove from Library", action: hide)
        }
    }
}

extension BookKind {
    var label: String {
        switch self {
        case .pdf: "PDF"
        case .epub: "EPUB"
        case .markdown: "Markdown"
        case .html: "HTML"
        }
    }
}
