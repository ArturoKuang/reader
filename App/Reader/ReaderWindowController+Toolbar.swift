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
        let indexes = toolbar.items.enumerated().compactMap { index, item in
            item.itemIdentifier == .search || item.itemIdentifier == .findCount ? index : nil
        }.reversed()
        for index in indexes {
            toolbar.removeItem(at: index)
        }
        for item in toolbar.items where item.itemIdentifier == .toggleInspector {
            item.toolTip = "Toggle Inspector (⌘I)"
        }
    }

    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        if item.itemIdentifier == .toggleInspector {
            item.toolTip = "Toggle Inspector (⌘I)"
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarModes, .sidebarTrackingSeparator, .backForward, .highlight, .zoomOut, .zoomIn, .appearance, .listen, .flexibleSpace, .syncStatus, .vault, .inspectorTrackingSeparator, .toggleInspector]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarModes, .sidebarTrackingSeparator, .backForward, .highlight, .zoomOut, .zoomIn, .appearance, .listen, .flexibleSpace, .syncStatus, .vault, .inspectorTrackingSeparator, .toggleInspector]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .sidebarModes:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = sidebarModeControl()
            item.label = "Sidebar"
            item.toolTip = "Toggle Sidebar & Layout Options"
            return item
        case .backForward:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = backForwardControl()
            item.label = "History"
            item.toolTip = "Navigate Reading History"
            item.isNavigational = true
            return item
        case .sidebarTrackingSeparator:
            return nil
        case .appearance:
            guard let session, !session.isPDF else { return nil }
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "textformat.size", accessibilityDescription: "Appearance")
            item.label = "Appearance"
            item.toolTip = "Reading Appearance (Theme, Font, Spacing)"
            item.menu = appearanceMenu()
            return item
        case .listen:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = readAloudImage()
            item.action = #selector(toggleReadAloud(_:))
            item.target = self
            item.label = "Read Aloud"
            item.toolTip = "Read Aloud (⌥⌘R)"
            return item
        case .zoomIn:
            let zoom = NSToolbarItem(itemIdentifier: itemIdentifier)
            zoom.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "Zoom In")
            zoom.action = #selector(zoomIn(_:))
            zoom.target = self
            zoom.label = "Zoom In"
            zoom.toolTip = "Zoom In (⌘+)"
            return zoom
        case .zoomOut:
            let zoom = NSToolbarItem(itemIdentifier: itemIdentifier)
            zoom.image = NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: "Zoom Out")
            zoom.action = #selector(zoomOut(_:))
            zoom.target = self
            zoom.label = "Zoom Out"
            zoom.toolTip = "Zoom Out (⌘-)"
            return zoom
        case .highlight:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = highlightControl()
            item.label = "Highlight"
            item.toolTip = "Highlight Selected Text (⌃⌘H)"
            return item
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.searchField.placeholderString = "Find"
            item.searchField.target = self
            item.searchField.action = #selector(submitSearch(_:))
            item.searchField.delegate = self
            (item.searchField.cell as? NSActionCell)?.sendsActionOnEndEditing = false
            searchItem = item
            item.label = "Find"
            item.toolTip = "Find in Book (⌘F)"
            return item
        case .findCount:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = findCountLabel
            item.label = "Matches"
            return item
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
            guard let session else { return nil }
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            let writing = session.usesVault && session.vaultEnabled
            let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: "Vault")
            if writing, let symbol {
                item.image = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor]))
            } else {
                item.image = symbol
            }
            item.title = session.vaultName ?? "Vault"
            item.label = "Vault"
            item.toolTip = session.usesVault
                ? "Obsidian Vault (\(session.vaultName ?? "Vault")) — Reveal notes or configure vault"
                : "Not linked to an Obsidian vault"
            item.menu = vaultMenu()
            item.isEnabled = session.usesVault
            return item
        case .toggleInspector, .inspectorTrackingSeparator:
            return nil
        default:
            return nil
        }
    }

    private func sidebarModeControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle sidebar"), forSegment: 0)
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Sidebar options")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        control.setImage(chevron, forSegment: 1)
        control.setWidth(32, forSegment: 0)
        control.setWidth(22, forSegment: 1)
        control.setToolTip("Toggle Sidebar (⌥⌘1)", forSegment: 0)
        control.setToolTip("Sidebar & Page Layout Options", forSegment: 1)
        control.setAccessibilityIdentifier(AccessibilityID.toolbarSidebar)
        control.setAccessibilityLabel("Sidebar")
        control.target = self
        control.action = #selector(sidebarSegmentClicked(_:))
        return control
    }

    private func highlightControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "highlighter", accessibilityDescription: "Highlight"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Highlight color"), forSegment: 1)
        control.setWidth(32, forSegment: 0)
        control.setWidth(18, forSegment: 1)
        control.setToolTip("Highlight Selection with Last Color (⌃⌘H)", forSegment: 0)
        control.setToolTip("Choose Highlight Color or Remove Highlight", forSegment: 1)
        control.setAccessibilityIdentifier(AccessibilityID.toolbarHighlight)
        control.setAccessibilityLabel("Highlight")
        control.target = self
        control.action = #selector(highlightSegment(_:))
        return control
    }

    @objc private func highlightSegment(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            highlightLast(sender)
            return
        }
        let menu = NSMenu()
        for index in 1...6 {
            let item = NSMenuItem(title: HighlightCallout.name(for: index).capitalized, action: #selector(highlightFromMenu(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: item.title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [ReaderColor.nsColor(index)]))
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let remove = NSMenuItem(title: "Remove Highlight", action: #selector(removeHighlightUnderSelection(_:)), keyEquivalent: "")
        remove.target = self
        menu.addItem(remove)
        let origin = NSPoint(x: sender.width(forSegment: 0), y: sender.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: sender)
    }

    @objc private func highlightFromMenu(_ sender: NSMenuItem) { highlight(sender.tag) }

    @objc private func removeHighlightUnderSelection(_ sender: Any?) {
        if let session, let id = session.lastAnnotationHit {
            session.removeAnnotationCompletely(id: id)
        }
    }

    private func backForwardControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward"), forSegment: 1)
        control.setWidth(36, forSegment: 0)
        control.setWidth(36, forSegment: 1)
        control.setToolTip("Go Back (⌘[)", forSegment: 0)
        control.setToolTip("Go Forward (⌘])", forSegment: 1)
        control.setAccessibilityIdentifier(AccessibilityID.toolbarBackForward)
        control.setAccessibilityLabel("History")
        control.target = self
        control.action = #selector(backForwardClicked(_:))
        return control
    }

    @objc private func sidebarSegmentClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            toggleSidebar(sender)
            return
        }
        let menu = sidebarMenu()
        let origin = NSPoint(x: sender.width(forSegment: 0), y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: sender)
    }

    @objc private func backForwardClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            goBack(sender)
        } else {
            goForward(sender)
        }
    }

    private func sidebarMenu() -> NSMenu {
        let menu = NSMenu()
        guard let session else { return menu }
        let entries: [(String, Selector, SidebarMode?)] = [
            ("Hide Sidebar", #selector(hideSidebar(_:)), .hidden),
            ("Thumbnails", #selector(showThumbnails(_:)), .thumbnails),
            ("Table of Contents", #selector(showContents(_:)), .tableOfContents),
            ("Highlights and Notes", #selector(showHighlightsAndNotes(_:)), .highlightsAndNotes),
            ("Bookmarks", #selector(showBookmarks(_:)), .bookmarks),
            ("Marks", #selector(showMarks(_:)), .marks),
        ]
        for entry in entries {
            let item = NSMenuItem(title: entry.0, action: entry.1, keyEquivalent: "")
            item.target = self
            item.state = session.sidebar == entry.2 ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for mode in ReadingLayout.allCases {
            let item = NSMenuItem(title: mode.title, action: mode.action, keyEquivalent: "")
            item.target = self
            item.state = readingLayout == mode ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    func appearanceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = true
        guard let session else { return menu }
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
    static let search = NSToolbarItem.Identifier("search")
    static let findCount = NSToolbarItem.Identifier("findCount")
    static let highlight = NSToolbarItem.Identifier(AccessibilityID.toolbarHighlight)
    static let addNote = NSToolbarItem.Identifier("addNote")
    static let zoomIn = NSToolbarItem.Identifier(AccessibilityID.toolbarZoomIn)
    static let zoomOut = NSToolbarItem.Identifier(AccessibilityID.toolbarZoomOut)
    static let appearance = NSToolbarItem.Identifier(AccessibilityID.toolbarAppearance)
    static let inspector = NSToolbarItem.Identifier(AccessibilityID.toolbarInspector)
    static let syncStatus = NSToolbarItem.Identifier(AccessibilityID.syncStatusChip)
    static let vault = NSToolbarItem.Identifier(AccessibilityID.toolbarVault)
    static let listen = NSToolbarItem.Identifier(AccessibilityID.toolbarReadAloud)
}
