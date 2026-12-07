import AppKit
import ReaderCore
import SwiftUI

extension ShortcutModifiers {
    var nsEventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }

    var swiftUIModifiers: EventModifiers {
        var flags: EventModifiers = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }
}

extension ShortcutKey {
    var menuKeyEquivalent: String {
        switch self {
        case .character(let value):
            return value
        case .tab:
            return "\t"
        case .backspace:
            return "\u{8}"
        case .returnKey:
            return "\r"
        case .escape:
            return "\u{1B}"
        case .space:
            return " "
        case .upArrow:
            return Self.functionKey(NSUpArrowFunctionKey)
        case .downArrow:
            return Self.functionKey(NSDownArrowFunctionKey)
        case .leftArrow:
            return Self.functionKey(NSLeftArrowFunctionKey)
        case .rightArrow:
            return Self.functionKey(NSRightArrowFunctionKey)
        }
    }

    var swiftUIKeyEquivalent: KeyEquivalent? {
        switch self {
        case .character(let value):
            guard let char = value.first, value.count == 1 else { return nil }
            return KeyEquivalent(char)
        case .tab:
            return .tab
        case .backspace:
            return .delete
        case .returnKey:
            return .return
        case .escape:
            return .escape
        case .space:
            return .space
        case .upArrow:
            return .upArrow
        case .downArrow:
            return .downArrow
        case .leftArrow:
            return .leftArrow
        case .rightArrow:
            return .rightArrow
        }
    }

    private static func functionKey(_ scalar: Int) -> String {
        String(UnicodeScalar(UInt32(scalar))!)
    }
}

extension KeyBinding {
    func apply(to item: NSMenuItem) {
        item.keyEquivalent = key.menuKeyEquivalent
        item.keyEquivalentModifierMask = modifiers.nsEventFlags
    }

    func matches(_ event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let actualFlags = event.modifierFlags.intersection(relevant)
        guard actualFlags == modifiers.nsEventFlags else { return false }
        switch key {
        case .tab:
            return event.keyCode == 48
        case .backspace:
            return event.keyCode == 51
        case .returnKey:
            return event.keyCode == 36 || event.keyCode == 76
        case .escape:
            return event.keyCode == 53
        case .space:
            return event.keyCode == 49
        case .upArrow:
            return event.keyCode == 126
        case .downArrow:
            return event.keyCode == 125
        case .leftArrow:
            return event.keyCode == 123
        case .rightArrow:
            return event.keyCode == 124
        case .character(let expected):
            let actual = event.charactersIgnoringModifiers ?? ""
            return actual.lowercased() == expected.lowercased()
        }
    }
}

extension AppShortcuts {
    /// Builds a visible `NSMenuItem` whose key equivalent comes directly from the unified registry.
    static func menuItem(_ id: ShortcutID, title: String? = nil, action: Selector?) -> NSMenuItem {
        let def = definition(for: id)
        let item = NSMenuItem(title: title ?? def.title, action: action, keyEquivalent: "")
        def.binding?.apply(to: item)
        return item
    }

    /// Builds hidden compatibility alias `NSMenuItem`s (with `allowsKeyEquivalentWhenHidden = true`)
    /// for any shortcut that carries secondary aliases in the unified registry.
    static func aliasMenuItems(for id: ShortcutID, title: String? = nil, action: Selector?) -> [NSMenuItem] {
        let def = definition(for: id)
        return def.aliases.map { alias in
            let item = NSMenuItem(title: title ?? def.title, action: action, keyEquivalent: "")
            alias.apply(to: item)
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            return item
        }
    }

    /// Applies the canonical binding for `id` onto an existing menu item (such as a context menu item).
    static func apply(_ id: ShortcutID, to item: NSMenuItem) {
        definition(for: id).binding?.apply(to: item)
    }

    /// Returns whether `event` matches the primary binding or any alias of `id`.
    static func matches(_ id: ShortcutID, event: NSEvent) -> Bool {
        let def = definition(for: id)
        if let primary = def.binding, primary.matches(event) { return true }
        return def.aliases.contains { $0.matches(event) }
    }
}

extension View {
    /// Applies a SwiftUI `.keyboardShortcut` sourced from the unified `AppShortcuts` registry.
    @ViewBuilder
    func readerKeyboardShortcut(_ id: ShortcutID) -> some View {
        if let binding = AppShortcuts.definition(for: id).binding,
           let key = binding.key.swiftUIKeyEquivalent {
            keyboardShortcut(key, modifiers: binding.modifiers.swiftUIModifiers)
        } else {
            self
        }
    }
}

/// Unified Keyboard Shortcuts reference shared by Help → Keyboard Shortcuts and Settings → Shortcuts.
struct ShortcutsView: View {
    var embedded = false
    @State private var query = ""

    var body: some View {
        let sections = AppShortcuts.sections(matching: query)
        VStack(alignment: .leading, spacing: 10) {
            Text(
                "Viewing shortcuts follow Preview (\(AppShortcuts.display(.continuousScroll))–\(AppShortcuts.display(.twoPages)) layouts, \(AppShortcuts.display(.fitWidth))/\(AppShortcuts.display(.zoomToFit))/\(AppShortcuts.display(.actualSize)) zoom). Split panes use \(AppShortcuts.display(.splitSideBySide)) side by side and \(AppShortcuts.display(.splitHorizontally)) horizontally; inspector tabs use \(AppShortcuts.display(.showNotesTab))–\(AppShortcuts.display(.showAskTab))."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextField("Search shortcuts", text: $query)
                .textFieldStyle(.roundedBorder)

            if sections.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(sections) { section in
                        Section(section.title) {
                            ForEach(section.items) { entry in
                                HStack(spacing: 12) {
                                    Text(entry.title)
                                    Spacer()
                                    Text(entry.displayKeys)
                                        .font(.system(.callout, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(embedded ? 8 : 16)
        .frame(minWidth: embedded ? 460 : 500, minHeight: embedded ? 420 : 580)
    }
}
