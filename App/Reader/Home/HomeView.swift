import AppKit
import ReaderCore
import SwiftUI

/// The home window. Books and notes are the only two places, and one search covers both.
final class HomeWindowController: NSWindowController {
    let model = HomeModel()

    init() {
        let host = NSHostingController(rootView: HomeView(model: model))
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.title = "Library"
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 620, height: 420)
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.center()
        super.init(window: window)
        window.setFrameAutosaveName("ReaderHome")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The Find command, when no book is in front.
    @objc func find(_ sender: Any?) { model.searchFocus += 1 }
}

struct HomeView: View {
    @ObservedObject var model: HomeModel
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var dropping = false
    @State private var refreshes = 0
    @FocusState private var searchFocused: Bool

    private var title: String {
        model.isSearching ? "Search" : model.place == .notes ? "Notes" : "Library"
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 212, max: 300)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: HelpInk.page))
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button { withAnimation { columns = columns == .detailOnly ? .all : .detailOnly } } label: { Label("Sidebar", systemImage: "sidebar.left") }
                            .help(columns == .detailOnly ? "Show the sidebar" : "Hide the sidebar")
                            .accessibilityIdentifier(AccessibilityID.homeSidebar)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { NSDocumentController.shared.openDocument(nil) } label: { Label("Add a Book", systemImage: "plus") }
                            .help(AppShortcuts.tooltip("Open a PDF, EPUB, Markdown, or HTML book", for: .openDocument))
                            .accessibilityIdentifier(AccessibilityID.libraryOpenButton)
                    }
                }
                .searchable(text: $model.query, placement: .toolbar, prompt: "Search books and notes")
                .searchFocused($searchFocused)
        }
        .foregroundStyle(Color(nsColor: HelpInk.text))
        .task(id: refreshes) { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refreshes &+= 1 }
        .onReceive(SyncController.shared.$passes.dropFirst()) { _ in Task { await model.refreshShelf() } }
        .onReceive(NotificationCenter.default.publisher(for: .readerLearningDidChange)) { _ in Task { await model.refreshShelf() } }
        .onChange(of: model.searchFocus) { searchFocused = true }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color(nsColor: HelpInk.ownLine), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in LibraryOpener.open(path: url.path) }
            }
            return true
        }
    }

    @ViewBuilder private var page: some View {
        if model.isSearching {
            HomeSearchPage(model: model)
        } else if model.place == .notes {
            HomeNotesPage(model: model)
        } else {
            HomeLibraryPage(model: model)
        }
    }

    private var sidebar: some View {
        // Choosing a place also leaves the search.
        let place = Binding<HomeModel.Place?>(get: { model.isSearching ? nil : model.place }, set: { next in
            guard let next else { return }
            model.query = ""
            model.place = next
        })
        return List(selection: place) {
            Label("Library", systemImage: "books.vertical").tag(HomeModel.Place.library).accessibilityIdentifier(AccessibilityID.homeLibrary)
            Label("Notes", systemImage: "note.text").tag(HomeModel.Place.notes).accessibilityIdentifier(AccessibilityID.homeNotes)
            if !model.books.isEmpty {
                Section("Reading now") {
                    ForEach(model.books.prefix(4), id: \.fingerprint) { book in
                        Button { LibraryOpener.open(path: book.bookPath) } label: {
                            HStack(spacing: 8) {
                                WithFace(entry: book) { CoverView(entry: book, face: $0, tiny: true).frame(width: 15) }.frame(width: 18)
                                Text(book.title).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(book.title)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) {
            // Reading windows show sync only when it needs attention, so its everyday state is here.
            if AppEnvironment.current.sync != .disabled { SyncStatusChipView().padding(10) }
        }
        .tint(Color(nsColor: HelpInk.tutor))
    }
}
