import AppKit
import ReaderCore
import SwiftUI

extension ReaderWindowController {
    func configureToolbar() {
        let toolbar = NSToolbar(identifier: "ReaderToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        window?.toolbar = toolbar
        syncTrouble = SyncController.shared.$status.map(\.state.needsAttention).removeDuplicates()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshToolbar() }
        refreshToolbar()
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarModes, .sidebarTrackingSeparator, .library, .backForward, .flexibleSpace, .syncStatus, .vault, .listen, .appearance, .inspectorTrackingSeparator, .inspector]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .sidebarModes:
            return button(itemIdentifier, "Sidebar", symbol: "sidebar.left", help: "Show or hide pages, contents and marks", #selector(toggleSidebar(_:)))
        case .library:
            let item = button(itemIdentifier, "Library", symbol: "books.vertical", help: AppShortcuts.tooltip("Your books and notes", for: .showWelcome), #selector(AppDelegate.showWelcome(_:)))
            item.target = NSApp.delegate
            item.isNavigational = true
            return item
        case .backForward:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = backForwardControl()
            item.label = "History"
            item.toolTip = "Navigate Reading History"
            item.isNavigational = true
            return item
        case .listen:
            return button(itemIdentifier, "Listen", symbol: "waveform", help: AppShortcuts.tooltip("Read Aloud", for: .readAloud), #selector(toggleReadAloud(_:)))
        case .appearance:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "textformat.size", accessibilityDescription: "Text size and theme")
            item.label = "Text Size and Theme"
            item.toolTip = "Text size, theme and page layout"
            item.showsIndicator = false
            item.menu = appearanceMenu()
            return item
        case .inspector:
            return button(itemIdentifier, "Notes", symbol: "note.text", help: AppShortcuts.tooltip("Notes, words and questions in this book", for: .toggleInspector), #selector(togglePanel(_:)))
        case .syncStatus:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let hosting = NSHostingView(rootView: SyncStatusChipView())
            hosting.sizingOptions = [.intrinsicContentSize]
            hosting.setAccessibilityIdentifier(AccessibilityID.syncStatusChip)
            hosting.setAccessibilityLabel("Sync status")
            item.view = hosting
            item.isBordered = true
            item.label = "Sync"
            item.paletteLabel = "Sync"
            item.toolTip = "TailDrive Sync Status"
            return item
        case .vault:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Saving to the vault is paused")
            item.label = "Vault"
            item.toolTip = "Saving to the Obsidian vault is paused"
            item.showsIndicator = false
            item.menu = vaultMenu()
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, symbol: String, help: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = help
        item.target = self
        item.action = action
        return item
    }

    /// Reading needs few buttons. Sync and the vault show up only when they want attention.
    func refreshToolbar() {
        guard let toolbar = window?.toolbar, let session else { return }
        for item in toolbar.items {
            switch item.itemIdentifier {
            case .syncStatus: item.isHidden = !(session.supportsSync && SyncController.shared.status.state.needsAttention)
            case .vault:
                item.isHidden = !session.usesVault || session.vaultEnabled
                if !item.isHidden { (item as? NSMenuToolbarItem)?.menu = vaultMenu() }
            case .appearance:
                // Panes can hold different kinds of book.
                (item as? NSMenuToolbarItem)?.menu = appearanceMenu()
            default: break
            }
        }
        refreshHistoryButtons()
    }

    /// Back and Forward are there once a jump gave them somewhere to go.
    func refreshHistoryButtons() {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == .backForward }), let session else { return }
        item.isHidden = !session.navigation.canGoBack && !session.navigation.canGoForward
        guard let control = item.view as? NSSegmentedControl else { return }
        control.setEnabled(session.navigation.canGoBack, forSegment: 0)
        control.setEnabled(session.navigation.canGoForward, forSegment: 1)
    }

    private func backForwardControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward"), forSegment: 1)
        control.setWidth(30, forSegment: 0)
        control.setWidth(30, forSegment: 1)
        control.setToolTip(AppShortcuts.tooltip("Go Back", for: .goBack), forSegment: 0)
        control.setToolTip(AppShortcuts.tooltip("Go Forward", for: .goForward), forSegment: 1)
        control.setAccessibilityIdentifier(AccessibilityID.toolbarBackForward)
        control.setAccessibilityLabel("History")
        control.target = self
        control.action = #selector(backForwardClicked(_:))
        return control
    }

    @objc private func backForwardClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            goBack(sender)
        } else {
            goForward(sender)
        }
    }

    func appearanceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = true
        guard let session else { return menu }
        let sizes: [(String, Selector)] = session.isPDF
            ? [("Zoom In", #selector(zoomIn(_:))), ("Zoom Out", #selector(zoomOut(_:))), ("Zoom to Fit", #selector(zoomToFit(_:))), ("Fit Width", #selector(fitWidth(_:)))]
            : [("Bigger Text", #selector(zoomIn(_:))), ("Smaller Text", #selector(zoomOut(_:)))]
        for (title, action) in sizes { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        menu.addItem(.separator())
        for layout in ReadingLayout.allCases { menu.addItem(withTitle: layout.title, action: layout.action, keyEquivalent: "").target = self }
        if session.isPDF { return menu }
        menu.addItem(.separator())
        for theme in ["original", "paper", "quiet", "night"] {
            let item = NSMenuItem(title: theme.capitalized, action: #selector(chooseTheme(_:)), keyEquivalent: "")
            item.target = self
            item.state = session.package.state.epubTheme == theme ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for font in ["Original", "New York", "San Francisco", "Georgia", "Charter", "Iowan"] {
            let item = NSMenuItem(title: font, action: #selector(chooseFont(_:)), keyEquivalent: "")
            item.target = self
            item.state = session.package.state.epubFont == font ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, tag) in [("Tight", 0), ("Comfortable", 1), ("Loose", 2)] {
            let item = NSMenuItem(title: title, action: #selector(chooseLineSpacing(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = session.package.state.epubLine == tag ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, tag) in [("Narrow Margins", 0), ("Normal Margins", 1), ("Wide Margins", 2)] {
            let item = NSMenuItem(title: title, action: #selector(chooseMargin(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = session.package.state.epubMargin == tag ? .on : .off
            menu.addItem(item)
        }
        let justify = NSMenuItem(title: "Justify", action: #selector(chooseJustify(_:)), keyEquivalent: "")
        justify.target = self
        justify.state = session.package.state.epubJustify ? .on : .off
        menu.addItem(justify)
        return menu
    }

    /// The live checkmark for an appearance item, or nil for any other item. Fonts and
    /// themes both offer "Original", so only the action tells them apart.
    func appearanceState(for item: NSMenuItem) -> NSControl.StateValue? {
        guard let session else { return nil }
        let state = session.package.state
        let checked: Bool
        switch item.action {
        case #selector(chooseTheme(_:)): checked = state.epubTheme == item.title.lowercased()
        case #selector(chooseFont(_:)): checked = state.epubFont == item.title
        case #selector(chooseLineSpacing(_:)): checked = state.epubLine == item.tag
        case #selector(chooseMargin(_:)): checked = state.epubMargin == item.tag
        case #selector(chooseJustify(_:)): checked = state.epubJustify
        default: return nil
        }
        return checked && webController != nil ? .on : .off
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            if let state = appearanceState(for: item) { item.state = state }
        }
    }

    /// Restyles the page, saves shortly after, and moves the checkmarks at once.
    func appearanceDidChange(from sender: NSMenuItem) {
        webController?.applyLiveStyle()
        if let session { updateFolio(session) }
        session?.scheduleViewStateSave()
        let toolbarMenu = (window?.toolbar?.items.first { $0.itemIdentifier == .appearance } as? NSMenuToolbarItem)?.menu
        for menu in [sender.menu, toolbarMenu].compactMap({ $0 }) { menuNeedsUpdate(menu) }
    }

    func vaultMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Reveal Chapter", action: #selector(revealInObsidian(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Reveal Vocabulary", action: #selector(revealVocabulary(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Open Vault Folder", action: #selector(openVaultFolder(_:)), keyEquivalent: "")
        menu.addItem(withTitle: session?.vaultEnabled == true ? "Pause Saving" : "Resume Saving", action: #selector(pauseVault(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Vault Settings…", action: #selector(showVaultSettings(_:)), keyEquivalent: "")
        for item in menu.items {
            item.target = self
        }
        return menu
    }
}

enum ReadingLayout: CaseIterable {
    case continuous, single, twoPages, contact

    var title: String {
        switch self {
        case .continuous: return "Continuous Scroll"
        case .single: return "Single Page"
        case .twoPages: return "Two Pages"
        case .contact: return "Contact Sheet"
        }
    }

    var action: Selector {
        switch self {
        case .continuous: return #selector(ReaderWindowController.toggleContinuous(_:))
        case .single: return #selector(ReaderWindowController.singlePage(_:))
        case .twoPages: return #selector(ReaderWindowController.twoPages(_:))
        case .contact: return #selector(ReaderWindowController.showContactSheet(_:))
        }
    }
}

extension ReaderWindowController {
    var readingLayout: ReadingLayout {
        guard let session else { return .single }
        if session.sidebar == .contactSheet { return .contact }
        if session.twoPages { return .twoPages }
        if session.continuous { return .continuous }
        return .single
    }
}

extension NSToolbarItem.Identifier {
    static let sidebarModes = NSToolbarItem.Identifier(AccessibilityID.toolbarSidebar)
    static let backForward = NSToolbarItem.Identifier(AccessibilityID.toolbarBackForward)
    static let library = NSToolbarItem.Identifier(AccessibilityID.toolbarLibrary)
    static let appearance = NSToolbarItem.Identifier(AccessibilityID.toolbarAppearance)
    static let inspector = NSToolbarItem.Identifier(AccessibilityID.toolbarInspector)
    static let syncStatus = NSToolbarItem.Identifier(AccessibilityID.syncStatusChip)
    static let vault = NSToolbarItem.Identifier(AccessibilityID.toolbarVault)
    static let listen = NSToolbarItem.Identifier(AccessibilityID.toolbarReadAloud)
}
