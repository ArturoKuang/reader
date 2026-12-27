import Foundation

/// Logical grouping shown in the unified Keyboard Shortcuts reference (both Help → Keyboard Shortcuts
/// and Settings → Shortcuts).
public enum ShortcutCategory: String, CaseIterable, Hashable, Sendable, Identifiable {
    case file
    case edit
    case view
    case zoom
    case panes
    case navigation
    case annotations
    case marks
    case contextual

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .file: return "File & Window"
        case .edit: return "Edit & Find"
        case .view: return "Sidebar & View"
        case .zoom: return "Zoom & Rotation"
        case .panes: return "Split Panes"
        case .navigation: return "Navigation"
        case .annotations: return "Annotations & Reading"
        case .marks: return "Vim Marks & Pane Chords"
        case .contextual: return "Popovers & Controls"
        }
    }
}

/// Pure Foundation modifier bitmask mirroring AppKit/SwiftUI modifier flags in Apple HIG symbol order.
public struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)

    /// Modifiers formatted in standard macOS order: `⌃⌥⇧⌘`.
    public var symbols: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

/// Typed key representation so special keys never rely on raw control characters when formatted.
public enum ShortcutKey: Hashable, Sendable {
    case character(String)
    case tab
    case backspace
    case returnKey
    case escape
    case space
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow

    public var displaySymbol: String {
        switch self {
        case .character(let value):
            return value.uppercased()
        case .tab:
            return "⇥"
        case .backspace:
            return "⌫"
        case .returnKey:
            return "↩"
        case .escape:
            return "Esc"
        case .space:
            return "Space"
        case .upArrow:
            return "↑"
        case .downArrow:
            return "↓"
        case .leftArrow:
            return "←"
        case .rightArrow:
            return "→"
        }
    }

    /// Normalized key used when checking for binding collisions.
    var normalizedForCollision: ShortcutKey {
        switch self {
        case .character(let value):
            return .character(value.lowercased())
        default:
            return self
        }
    }
}

/// A single keystroke (`modifiers` + `key`) that can be bound to a menu item or control.
public struct KeyBinding: Hashable, Sendable {
    public let key: ShortcutKey
    public let modifiers: ShortcutModifiers

    public init(_ key: ShortcutKey, _ modifiers: ShortcutModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public init(_ character: String, _ modifiers: ShortcutModifiers = []) {
        self.key = .character(character)
        self.modifiers = modifiers
    }

    public var displayString: String {
        modifiers.symbols + key.displaySymbol
    }

    var normalizedForCollision: KeyBinding {
        KeyBinding(key.normalizedForCollision, modifiers)
    }
}

/// Stable identifier for every keyboard shortcut in Reader.
public enum ShortcutID: String, CaseIterable, Hashable, Sendable {
    // App & Window / File
    case settings
    case hideReader
    case hideOthers
    case quitReader
    case openDocument
    case exportAllWords
    case exportNotes
    case closePaneOrWindow
    case saveDocument
    case minimizeWindow
    case showWelcome
    case showAllNotes
    case showShortcuts

    // Edit & Find
    case undo
    case redo
    case cut
    case copy
    case copyCitation
    case paste
    case selectAll
    case delete
    case find
    case findNext
    case findPrevious

    // Sidebar & View
    case hideSidebar
    case showThumbnails
    case showContents
    case showHighlightsAndNotes
    case showBookmarks
    case showContactSheet
    case showMarks
    case continuousScroll
    case singlePage
    case twoPages
    case toggleInspector
    case toggleFullScreen
    case slideshow
    case showNotesTab
    case showWordsTab
    case showAskTab
    case showMarginNotes

    // Zoom & Rotation
    case actualSize
    case zoomToFit
    case fitWidth
    case zoomIn
    case zoomOut
    case zoomToSelection
    case rotateLeft
    case rotateRight

    // Split Panes
    case splitSideBySide
    case splitHorizontally
    case focusNextPane
    case focusPreviousPane

    // Navigation
    case goBack
    case goForward
    case goToPage
    case nextPage
    case previousPage
    case nextChapter
    case previousChapter

    // Annotations & Reading
    case highlight1
    case highlight2
    case highlight3
    case highlight4
    case highlight5
    case highlight6
    case highlightLast
    case addNote
    case lookUp
    case askAI
    case showChapterBrief
    case unpackPassage
    case showRecallCheckpoint
    case silentPacer
    case focusSpotlight
    case readAloud
    case bookmarkPage
    case showWordsWindow

    // Vim Marks & Pane Chords
    case markSet
    case markJump
    case markJumpBack
    case markShow
    case paneChordSplitSideBySide
    case paneChordSplitHorizontally
    case paneChordFocusNext
    case paneChordFocusPrevious
    case paneChordClose

    // Contextual / Popovers
    case refreshLookup
    case saveNote
    case sendAskAI
    case ttsPlayPause
    case dismissOverlay
}

/// Canonical definition of one keyboard shortcut: title, category, primary binding, compatibility
/// aliases, and formatted display string.
public struct ShortcutDefinition: Identifiable, Hashable, Sendable {
    public let id: ShortcutID
    public let title: String
    public let category: ShortcutCategory
    public let binding: KeyBinding?
    public let aliases: [KeyBinding]
    public let chordDescription: String?
    public let isGlobalMenuShortcut: Bool

    public init(
        id: ShortcutID,
        title: String,
        category: ShortcutCategory,
        binding: KeyBinding? = nil,
        aliases: [KeyBinding] = [],
        chordDescription: String? = nil,
        isGlobalMenuShortcut: Bool = true
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.binding = binding
        self.aliases = aliases
        self.chordDescription = chordDescription
        self.isGlobalMenuShortcut = isGlobalMenuShortcut
    }

    public var displayKeys: String {
        if let binding { return binding.displayString }
        return chordDescription ?? ""
    }

    public func tooltip(_ label: String? = nil) -> String {
        let base = label ?? title
        guard !displayKeys.isEmpty else { return base }
        return "\(base) (\(displayKeys))"
    }
}

/// Grouped section for presenting shortcuts in UI lists.
public struct ShortcutSection: Identifiable, Hashable, Sendable {
    public let category: ShortcutCategory
    public let items: [ShortcutDefinition]

    public var id: ShortcutCategory { category }
    public var title: String { category.title }

    public init(category: ShortcutCategory, items: [ShortcutDefinition]) {
        self.category = category
        self.items = items
    }
}

/// Single source of truth for every keyboard shortcut in Reader.
/// Main menus, context menus, toolbar/popover tooltips, empty-state hints,
/// Settings → Shortcuts, and Help → Keyboard Shortcuts all read from here.
public enum AppShortcuts {
    public static let all: [ShortcutDefinition] = [
        // File & Window
        ShortcutDefinition(id: .settings, title: "Settings…", category: .file, binding: KeyBinding(",", .command)),
        ShortcutDefinition(id: .hideReader, title: "Hide Reader", category: .file, binding: KeyBinding("h", .command)),
        ShortcutDefinition(id: .hideOthers, title: "Hide Others", category: .file, binding: KeyBinding("h", [.command, .option])),
        ShortcutDefinition(id: .quitReader, title: "Quit Reader", category: .file, binding: KeyBinding("q", .command)),
        ShortcutDefinition(id: .openDocument, title: "Open…", category: .file, binding: KeyBinding("o", .command)),
        ShortcutDefinition(id: .saveDocument, title: "Save", category: .file, binding: KeyBinding("s", .command)),
        ShortcutDefinition(id: .closePaneOrWindow, title: "Close Pane or Window", category: .file, binding: KeyBinding("w", .command)),
        ShortcutDefinition(id: .exportAllWords, title: "Export All Words…", category: .file, binding: KeyBinding("e", [.command, .shift])),
        ShortcutDefinition(id: .exportNotes, title: "Export Notes as Markdown…", category: .file, binding: KeyBinding("e", [.command, .shift, .option])),
        ShortcutDefinition(id: .minimizeWindow, title: "Minimize", category: .file, binding: KeyBinding("m", .command)),
        ShortcutDefinition(id: .showWelcome, title: "Library", category: .file, binding: KeyBinding("1", [.command, .shift])),
        ShortcutDefinition(id: .showAllNotes, title: "Notes from Every Book", category: .file, binding: KeyBinding("2", [.command, .shift])),
        ShortcutDefinition(id: .showShortcuts, title: "Keyboard Shortcuts", category: .file, binding: KeyBinding("?", .command)),

        // Edit & Find
        ShortcutDefinition(id: .undo, title: "Undo", category: .edit, binding: KeyBinding("z", .command)),
        ShortcutDefinition(id: .redo, title: "Redo", category: .edit, binding: KeyBinding("z", [.command, .shift])),
        ShortcutDefinition(id: .cut, title: "Cut", category: .edit, binding: KeyBinding("x", .command)),
        ShortcutDefinition(id: .copy, title: "Copy", category: .edit, binding: KeyBinding("c", .command)),
        ShortcutDefinition(id: .copyCitation, title: "Copy with Citation", category: .edit, binding: KeyBinding("c", [.command, .shift])),
        ShortcutDefinition(id: .paste, title: "Paste", category: .edit, binding: KeyBinding("v", .command)),
        ShortcutDefinition(id: .selectAll, title: "Select All", category: .edit, binding: KeyBinding("a", .command)),
        ShortcutDefinition(id: .delete, title: "Delete", category: .edit, binding: KeyBinding(.backspace, .command)),
        ShortcutDefinition(id: .find, title: "Find…", category: .edit, binding: KeyBinding("f", .command)),
        ShortcutDefinition(id: .findNext, title: "Find Next", category: .edit, binding: KeyBinding("g", .command)),
        ShortcutDefinition(id: .findPrevious, title: "Find Previous", category: .edit, binding: KeyBinding("g", [.command, .shift])),

        // Sidebar & View
        ShortcutDefinition(id: .hideSidebar, title: "Hide Sidebar", category: .view, binding: KeyBinding("1", [.command, .option])),
        ShortcutDefinition(id: .showThumbnails, title: "Thumbnails", category: .view, binding: KeyBinding("2", [.command, .option])),
        ShortcutDefinition(id: .showContents, title: "Table of Contents", category: .view, binding: KeyBinding("3", [.command, .option])),
        ShortcutDefinition(id: .showHighlightsAndNotes, title: "Highlights and Notes", category: .view, binding: KeyBinding("4", [.command, .option])),
        ShortcutDefinition(id: .showBookmarks, title: "Bookmarks", category: .view, binding: KeyBinding("5", [.command, .option])),
        ShortcutDefinition(id: .showContactSheet, title: "Contact Sheet", category: .view, binding: KeyBinding("6", [.command, .option])),
        ShortcutDefinition(id: .showMarks, title: "Marks", category: .view, binding: KeyBinding("7", [.command, .option])),
        ShortcutDefinition(id: .continuousScroll, title: "Continuous Scroll", category: .view, binding: KeyBinding("1", .command)),
        ShortcutDefinition(id: .singlePage, title: "Single Page", category: .view, binding: KeyBinding("2", .command)),
        ShortcutDefinition(id: .twoPages, title: "Two Pages", category: .view, binding: KeyBinding("3", .command)),
        ShortcutDefinition(id: .toggleInspector, title: "Show Inspector", category: .view, binding: KeyBinding("i", .command)),
        ShortcutDefinition(id: .showNotesTab, title: "Inspector: Notes", category: .view, binding: KeyBinding("1", .control)),
        ShortcutDefinition(id: .showWordsTab, title: "Inspector: Words", category: .view, binding: KeyBinding("2", .control)),
        ShortcutDefinition(
            id: .showAskTab,
            title: "Inspector: Ask AI",
            category: .view,
            binding: KeyBinding("3", .control),
            aliases: [KeyBinding("4", .control)]
        ),
        ShortcutDefinition(id: .showMarginNotes, title: "Show Notes in Margin", category: .view, binding: KeyBinding("e", [.command, .option])),
        ShortcutDefinition(id: .toggleFullScreen, title: "Enter Full Screen", category: .view, binding: KeyBinding("f", [.command, .control])),
        ShortcutDefinition(id: .slideshow, title: "Slideshow", category: .view, binding: KeyBinding("f", [.command, .shift])),

        // Zoom & Rotation
        ShortcutDefinition(id: .actualSize, title: "Actual Size", category: .zoom, binding: KeyBinding("0", .command)),
        ShortcutDefinition(id: .zoomToFit, title: "Zoom to Fit", category: .zoom, binding: KeyBinding("9", .command)),
        ShortcutDefinition(id: .fitWidth, title: "Fit Width", category: .zoom, binding: KeyBinding("8", .command)),
        ShortcutDefinition(
            id: .zoomIn,
            title: "Zoom In",
            category: .zoom,
            binding: KeyBinding("+", .command),
            aliases: [KeyBinding("=", .command)]
        ),
        ShortcutDefinition(id: .zoomOut, title: "Zoom Out", category: .zoom, binding: KeyBinding("-", [.command, .option])),
        ShortcutDefinition(id: .zoomToSelection, title: "Zoom to Selection", category: .zoom, binding: KeyBinding("*", .command)),
        ShortcutDefinition(id: .rotateLeft, title: "Rotate Left", category: .zoom, binding: KeyBinding("l", .command)),
        ShortcutDefinition(id: .rotateRight, title: "Rotate Right", category: .zoom, binding: KeyBinding("r", .command)),

        // Split Panes
        ShortcutDefinition(id: .splitSideBySide, title: "Split Side by Side", category: .panes, binding: KeyBinding("\\", .command)),
        ShortcutDefinition(id: .splitHorizontally, title: "Split Horizontally", category: .panes, binding: KeyBinding("-", .command)),
        ShortcutDefinition(id: .focusNextPane, title: "Focus Next Pane", category: .panes, binding: KeyBinding(.tab, .control)),
        ShortcutDefinition(id: .focusPreviousPane, title: "Focus Previous Pane", category: .panes, binding: KeyBinding(.tab, [.control, .shift])),

        // Navigation
        ShortcutDefinition(id: .goBack, title: "Back", category: .navigation, binding: KeyBinding("[", .command)),
        ShortcutDefinition(id: .goForward, title: "Forward", category: .navigation, binding: KeyBinding("]", .command)),
        ShortcutDefinition(id: .goToPage, title: "Go to Page…", category: .navigation, binding: KeyBinding("g", [.command, .option])),
        ShortcutDefinition(id: .nextPage, title: "Next Page", category: .navigation, binding: KeyBinding(.downArrow, [.command, .option])),
        ShortcutDefinition(id: .previousPage, title: "Previous Page", category: .navigation, binding: KeyBinding(.upArrow, [.command, .option])),
        ShortcutDefinition(id: .nextChapter, title: "Next Chapter", category: .navigation, binding: KeyBinding(.rightArrow, [.command, .option])),
        ShortcutDefinition(id: .previousChapter, title: "Previous Chapter", category: .navigation, binding: KeyBinding(.leftArrow, [.command, .option])),

        // Annotations & Reading
        ShortcutDefinition(id: .highlight1, title: "Highlight Yellow", category: .annotations, binding: KeyBinding("1", [.command, .control])),
        ShortcutDefinition(id: .highlight2, title: "Highlight Green", category: .annotations, binding: KeyBinding("2", [.command, .control])),
        ShortcutDefinition(id: .highlight3, title: "Highlight Blue", category: .annotations, binding: KeyBinding("3", [.command, .control])),
        ShortcutDefinition(id: .highlight4, title: "Highlight Pink", category: .annotations, binding: KeyBinding("4", [.command, .control])),
        ShortcutDefinition(id: .highlight5, title: "Highlight Purple", category: .annotations, binding: KeyBinding("5", [.command, .control])),
        ShortcutDefinition(id: .highlight6, title: "Highlight Orange", category: .annotations, binding: KeyBinding("6", [.command, .control])),
        ShortcutDefinition(id: .highlightLast, title: "Highlight with Last Color", category: .annotations, binding: KeyBinding("h", [.command, .control])),
        ShortcutDefinition(
            id: .addNote,
            title: "Add Note",
            category: .annotations,
            binding: KeyBinding("n", [.command, .shift]),
            aliases: [KeyBinding("n", [.command, .control])]
        ),
        ShortcutDefinition(id: .lookUp, title: "Look Up", category: .annotations, binding: KeyBinding("d", [.command, .control])),
        ShortcutDefinition(id: .askAI, title: "Ask AI…", category: .annotations, binding: KeyBinding("k", .command)),
        ShortcutDefinition(id: .showChapterBrief, title: "Pre-Read Chapter Brief", category: .annotations, binding: KeyBinding("b", [.command, .shift])),
        ShortcutDefinition(id: .unpackPassage, title: "Unpack Passage", category: .annotations, binding: KeyBinding("u", [.command, .shift])),
        ShortcutDefinition(id: .showRecallCheckpoint, title: "Recall Checkpoint…", category: .annotations, binding: KeyBinding("r", [.command, .shift])),
        ShortcutDefinition(id: .silentPacer, title: "Silent Visual Pacer", category: .annotations, binding: KeyBinding("p", [.command, .option])),
        ShortcutDefinition(id: .focusSpotlight, title: "Focus Spotlight", category: .annotations, binding: KeyBinding("s", [.command, .option])),
        ShortcutDefinition(id: .readAloud, title: "Read Aloud", category: .annotations, binding: KeyBinding("r", [.command, .option])),
        ShortcutDefinition(id: .bookmarkPage, title: "Bookmark This Page", category: .annotations, binding: KeyBinding("d", .command)),
        ShortcutDefinition(id: .showWordsWindow, title: "All Words Window", category: .annotations, binding: KeyBinding("w", [.command, .shift])),

        // Vim Marks & Pane Chords
        ShortcutDefinition(id: .markSet, title: "Set a Mark", category: .marks, chordDescription: "m, then key", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .markJump, title: "Jump to a Mark", category: .marks, chordDescription: "` or ', then key", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .markJumpBack, title: "Jump Back to Previous Mark", category: .marks, chordDescription: "`, then `", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .markShow, title: "Show Marks", category: .marks, chordDescription: "`, then ?", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .paneChordSplitSideBySide, title: "Split Side by Side (Chord)", category: .marks, chordDescription: "⌃W, then v", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .paneChordSplitHorizontally, title: "Split Horizontally (Chord)", category: .marks, chordDescription: "⌃W, then s", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .paneChordFocusNext, title: "Focus Next Pane (Chord)", category: .marks, chordDescription: "⌃W, then w", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .paneChordFocusPrevious, title: "Focus Previous Pane (Chord)", category: .marks, chordDescription: "⌃W, then W", isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .paneChordClose, title: "Close Pane (Chord)", category: .marks, chordDescription: "⌃W, then q", isGlobalMenuShortcut: false),

        // Popovers & Controls
        ShortcutDefinition(id: .refreshLookup, title: "Refresh Lookup Definition", category: .contextual, binding: KeyBinding("r", .command), isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .saveNote, title: "Save & Close Note Popover", category: .contextual, binding: KeyBinding(.returnKey, .command), isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .sendAskAI, title: "Send Ask AI Question", category: .contextual, binding: KeyBinding(.returnKey), isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .ttsPlayPause, title: "Play / Pause Read Aloud", category: .contextual, binding: KeyBinding(.space), isGlobalMenuShortcut: false),
        ShortcutDefinition(id: .dismissOverlay, title: "Dismiss Find / Popover / Stop", category: .contextual, binding: KeyBinding(.escape), isGlobalMenuShortcut: false),
    ]

    private static let lookup: [ShortcutID: ShortcutDefinition] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }()

    public static func definition(for id: ShortcutID) -> ShortcutDefinition {
        guard let definition = lookup[id] else {
            preconditionFailure("Missing shortcut definition for \(id.rawValue)")
        }
        return definition
    }

    public static func display(_ id: ShortcutID) -> String {
        definition(for: id).displayKeys
    }

    public static func tooltip(_ label: String, for id: ShortcutID) -> String {
        definition(for: id).tooltip(label)
    }

    public static func sections(matching query: String = "") -> [ShortcutSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutCategory.allCases.compactMap { category in
            let matches = all.filter { entry in
                guard entry.category == category else { return false }
                guard !trimmed.isEmpty else { return true }
                return entry.title.localizedCaseInsensitiveContains(trimmed)
                    || entry.displayKeys.localizedCaseInsensitiveContains(trimmed)
                    || category.title.localizedCaseInsensitiveContains(trimmed)
            }
            return matches.isEmpty ? nil : ShortcutSection(category: category, items: matches)
        }
    }

    /// Returns any global menu key bindings (including hidden compatibility aliases) claimed by more than one shortcut.
    public static func duplicateGlobalBindings() -> [(KeyBinding, [ShortcutID])] {
        var owners: [KeyBinding: [ShortcutID]] = [:]
        for entry in all where entry.isGlobalMenuShortcut {
            var bindings: [KeyBinding] = []
            if let primary = entry.binding {
                bindings.append(primary)
            }
            bindings.append(contentsOf: entry.aliases)
            for binding in bindings {
                owners[binding.normalizedForCollision, default: []].append(entry.id)
            }
        }
        return owners
            .filter { $0.value.count > 1 }
            .sorted { $0.key.displayString < $1.key.displayString }
    }
}
