#if READER_E2E
import AppKit
import Carbon.HIToolbox
import Foundation

/// Implements pointer, keyboard, text insertion, and menu commands for the in-app E2E driver.
enum E2EInputActions {
    static func press(ref: String) throws -> E2EPressResult {
        guard let target = E2ETreeWalker.shared.target(for: ref) else {
            throw E2EDriverCommandError(code: "not_found", message: "Unknown element ref '\(ref)'")
        }

        if let menuItem = target.object as? NSMenuItem,
           let menu = menuItem.menu {
            menu.update()
            guard menuItem.isEnabled else {
                throw E2EDriverCommandError(code: "disabled", message: "Menu item '\(menuItem.title)' is disabled")
            }
            let idx = menu.index(of: menuItem)
            if idx >= 0 {
                menu.performActionForItem(at: idx)
                return E2EPressResult(performed: "menu")
            }
        }

        if let item = target.object as? NSToolbarItem, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) {
            return E2EPressResult(performed: "sendAction")
        }

        if let control = target.object as? NSControl {
            guard control.isEnabled else {
                throw E2EDriverCommandError(code: "disabled", message: "Control '\(ref)' is disabled")
            }
            if control.accessibilityPerformPress() {
                return E2EPressResult(performed: "accessibilityPress")
            }
            if let button = control as? NSButton {
                button.performClick(nil)
                return E2EPressResult(performed: "performClick")
            }
            if let action = control.action, control.sendAction(action, to: control.target) {
                return E2EPressResult(performed: "sendAction")
            }
        }

        if let proto = target.object as? NSAccessibilityProtocol,
           proto.accessibilityPerformPress() {
            return E2EPressResult(performed: "accessibilityPress")
        }

        if let obj = target.object as? NSObject {
            let pressSel = NSSelectorFromString("accessibilityPerformPress")
            if obj.responds(to: pressSel) {
                let imp = obj.method(for: pressSel)
                let fn = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector) -> ObjCBool).self)
                if fn(obj, pressSel).boolValue {
                    return E2EPressResult(performed: "accessibilityPress")
                }
            }
            let actions = (obj.accessibilityActionNames() as? [NSAccessibility.Action]) ?? []
            if actions.contains(.press) {
                obj.accessibilityPerformAction(.press)
                return E2EPressResult(performed: "accessibilityPerformAction")
            }
        }

        _ = try click(ref: ref, point: nil, windowName: nil, count: 1, button: "left")
        return E2EPressResult(performed: "click")
    }

    static func click(
        ref: String?,
        point: E2EElementPoint?,
        windowName: String?,
        count: Int,
        button: String
    ) throws -> E2EClickResult {
        let targetWindow: NSWindow
        let windowPoint: NSPoint

        if let ref {
            guard let target = E2ETreeWalker.shared.target(for: ref) else {
                throw E2EDriverCommandError(code: "not_found", message: "Unknown element ref '\(ref)'")
            }
            guard let win = target.window ?? resolveWindow(named: windowName) else {
                throw E2EDriverCommandError(code: "no_window", message: "No target window for ref '\(ref)'")
            }
            targetWindow = win
            let center = NSPoint(x: target.screenFrame.midX, y: target.screenFrame.midY)
            windowPoint = win.convertPoint(fromScreen: center)
        } else if let point {
            guard let win = resolveWindow(named: windowName) else {
                throw E2EDriverCommandError(code: "no_window", message: "No visible window found for click")
            }
            targetWindow = win
            let candidate = NSPoint(x: point.x, y: point.y)
            if win.frame.contains(candidate) {
                windowPoint = win.convertPoint(fromScreen: candidate)
            } else {
                windowPoint = candidate
            }
        } else {
            throw E2EDriverCommandError(code: "invalid_params", message: "click requires either 'ref' or 'point'")
        }

        let isRight = button.lowercased() == "right"
        let downType: NSEvent.EventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: NSEvent.EventType = isRight ? .rightMouseUp : .leftMouseUp
        let clicks = max(1, count)
        let timestamp = ProcessInfo.processInfo.systemUptime

        for clickIndex in 1...clicks {
            guard let down = NSEvent.mouseEvent(
                with: downType,
                location: windowPoint,
                modifierFlags: [],
                timestamp: timestamp,
                windowNumber: targetWindow.windowNumber,
                context: nil,
                eventNumber: clickIndex * 2 - 1,
                clickCount: clickIndex,
                pressure: 1.0
            ),
            let up = NSEvent.mouseEvent(
                with: upType,
                location: windowPoint,
                modifierFlags: [],
                timestamp: timestamp + 0.01,
                windowNumber: targetWindow.windowNumber,
                context: nil,
                eventNumber: clickIndex * 2,
                clickCount: clickIndex,
                pressure: 0.0
            ) else {
                throw E2EDriverCommandError(code: "event_failed", message: "Failed to construct synthetic mouse event")
            }
            // Tables and segmented controls wait for the button to come up before mouseDown returns.
            // They take it from the queue, so it has to be there first.
            NSApp.postEvent(up, atStart: true)
            targetWindow.sendEvent(down)
            let left = NSApp.nextEvent(matching: isRight ? .rightMouseUp : .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
            if let left { targetWindow.sendEvent(left) }
        }

        return E2EClickResult(clicked: true)
    }

    static func key(key rawKey: String, modifiers rawModifiers: [String]) throws -> E2EKeyResult {
        let flags = parseModifiers(rawModifiers)
        let mapped = mapKey(rawKey, modifiers: flags)
        let targetWindow = resolveWindow(named: nil)
        let windowNumber = targetWindow?.windowNumber ?? 0
        let timestamp = ProcessInfo.processInfo.systemUptime

        guard let keyDown = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp,
            windowNumber: windowNumber,
            context: nil,
            characters: mapped.characters,
            charactersIgnoringModifiers: mapped.ignoringModifiers,
            isARepeat: false,
            keyCode: mapped.keyCode
        ),
        let keyUp = NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp + 0.01,
            windowNumber: windowNumber,
            context: nil,
            characters: mapped.characters,
            charactersIgnoringModifiers: mapped.ignoringModifiers,
            isARepeat: false,
            keyCode: mapped.keyCode
        ) else {
            throw E2EDriverCommandError(code: "event_failed", message: "Failed to construct key event for '\(rawKey)'")
        }

        if flags.contains(.command) || flags.contains(.control) {
            if NSApp.keyWindow == nil,
               let mainMenu = NSApp.mainMenu,
               let item = findMenuItemMatchingKeyEquivalent(in: mainMenu, key: mapped.ignoringModifiers, modifiers: flags) {
                // When running in background over SSH, NSApp.keyWindow/mainWindow are nil so
                // AppKit's NSMenu.performKeyEquivalent disables document items and returns true.
                // Dispatch through the target window's real responder chain while still honoring
                // NSMenuItemValidation.
                _ = dispatchMenuItem(item, in: targetWindow)
                return E2EKeyResult(sent: true)
            }
            if let targetWindow, targetWindow.performKeyEquivalent(with: keyDown) {
                return E2EKeyResult(sent: true)
            }
            NSApp.mainMenu?.update()
            if NSApp.mainMenu?.performKeyEquivalent(with: keyDown) == true {
                return E2EKeyResult(sent: true)
            }
        }

        // Always post via NSApp so local event monitors (vim marks, pane chords, Escape,
        // TTS Space toggle) receive the event even when running in background over SSH.
        NSApp.postEvent(keyDown, atStart: false)
        NSApp.postEvent(keyUp, atStart: false)
        return E2EKeyResult(sent: true)
    }

    static func insertText(_ string: String) -> E2ETextResult {
        guard let targetWindow = resolveTextTargetWindow() else {
            return E2ETextResult(inserted: false)
        }
        guard let responder = targetWindow.firstResponder else {
            return E2ETextResult(inserted: false)
        }

        if let textView = responder as? NSTextView {
            textView.insertText(string, replacementRange: textView.selectedRange())
            return E2ETextResult(inserted: true)
        }
        if let field = responder as? NSTextField {
            if let editor = targetWindow.fieldEditor(true, for: field) as? NSTextView {
                editor.insertText(string, replacementRange: editor.selectedRange())
                return E2ETextResult(inserted: true)
            }
            field.stringValue += string
            return E2ETextResult(inserted: true)
        }
        if let inputClient = responder as? NSTextInputClient {
            inputClient.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
            return E2ETextResult(inserted: true)
        }
        responder.insertText(string)
        return E2ETextResult(inserted: true)
    }

    static func menu(path: [String]) throws -> E2EMenuResult {
        guard !path.isEmpty else {
            throw E2EDriverCommandError(code: "invalid_params", message: "menu path must not be empty")
        }
        guard let mainMenu = NSApp.mainMenu else {
            throw E2EDriverCommandError(code: "no_menu", message: "Application main menu is not initialized")
        }

        var currentMenu = mainMenu
        var finalItem: NSMenuItem?
        var finalParent: NSMenu?

        for (depth, segment) in path.enumerated() {
            currentMenu.update()
            if NSApp.keyWindow == nil {
                validateMenuInBackground(currentMenu, window: resolveWindow(named: nil))
            }
            guard let matched = findMenuItem(named: segment, in: currentMenu) else {
                throw E2EDriverCommandError(
                    code: "not_found",
                    message: "Menu item '\(segment)' not found at step \(depth) of '\(path.joined(separator: " > "))'"
                )
            }
            if depth == path.count - 1 {
                finalItem = matched
                finalParent = currentMenu
            } else {
                guard let submenu = matched.submenu else {
                    throw E2EDriverCommandError(
                        code: "not_found",
                        message: "Menu item '\(segment)' has no submenu"
                    )
                }
                currentMenu = submenu
            }
        }

        guard let item = finalItem, let parent = finalParent else {
            return E2EMenuResult(invoked: false, title: nil)
        }
        parent.update()
        if item.isEnabled {
            let idx = parent.index(of: item)
            if idx >= 0 {
                parent.performActionForItem(at: idx)
                return E2EMenuResult(invoked: true, title: item.title)
            }
        }
        // Background-process fallback when NSApp.keyWindow/mainWindow are nil.
        if NSApp.keyWindow == nil,
           dispatchMenuItem(item, in: resolveWindow(named: nil)) {
            return E2EMenuResult(invoked: true, title: item.title)
        }
        return E2EMenuResult(invoked: false, title: item.title)
    }

    // MARK: - Background Responder Chain Dispatch

    private static func findMenuItemMatchingKeyEquivalent(
        in menu: NSMenu,
        key: String,
        modifiers: NSEvent.ModifierFlags
    ) -> NSMenuItem? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let wantedMods = modifiers.intersection(relevant)
        for item in menu.items {
            if let submenu = item.submenu,
               let found = findMenuItemMatchingKeyEquivalent(in: submenu, key: key, modifiers: modifiers) {
                return found
            }
            guard !item.keyEquivalent.isEmpty else { continue }
            var itemMods = item.keyEquivalentModifierMask.intersection(relevant)
            var itemKey = item.keyEquivalent
            if itemKey.count == 1, itemKey != itemKey.lowercased() {
                itemMods.insert(.shift)
                itemKey = itemKey.lowercased()
            }
            if itemKey.lowercased() == key.lowercased() && itemMods == wantedMods {
                return item
            }
        }
        return nil
    }

    private static func validateMenuInBackground(_ menu: NSMenu, window: NSWindow?) {
        for item in menu.items {
            guard !item.isSeparatorItem, let action = item.action else { continue }
            let target: AnyObject? = item.target ?? resolveResponderTarget(for: action, in: window)
            if let validator = target as? NSMenuItemValidation {
                item.isEnabled = validator.validateMenuItem(item)
            }
        }
    }

    private static func dispatchMenuItem(_ item: NSMenuItem, in window: NSWindow?) -> Bool {
        guard let action = item.action else { return false }
        let target: AnyObject?
        if let explicit = item.target {
            target = explicit
        } else {
            target = resolveResponderTarget(for: action, in: window)
        }
        guard let resolvedTarget = target else { return false }
        if let validator = resolvedTarget as? NSMenuItemValidation,
           !validator.validateMenuItem(item) {
            return false
        }
        return NSApp.sendAction(action, to: resolvedTarget, from: item)
    }

    private static func resolveResponderTarget(for action: Selector, in window: NSWindow?) -> AnyObject? {
        var candidates: [AnyObject] = []
        if let window {
            var responder: NSResponder? = window.firstResponder
            while let current = responder {
                candidates.append(current)
                responder = current.nextResponder
            }
            candidates.append(window)
            if let delegate = window.delegate {
                candidates.append(delegate)
            }
            if let controller = window.windowController {
                candidates.append(controller)
                if let doc = controller.document as AnyObject? {
                    candidates.append(doc)
                }
            }
        }
        candidates.append(NSDocumentController.shared)
        if let appDelegate = NSApp.delegate {
            candidates.append(appDelegate)
        }
        candidates.append(NSApp)

        for candidate in candidates {
            if let obj = candidate as? NSObject, obj.responds(to: action) {
                return obj
            }
        }
        return nil
    }

    // MARK: - Helpers

    static func resolveWindow(named title: String?) -> NSWindow? {
        let windows = E2ETreeWalker.shared.collectVisibleWindows()
        if let title, !title.isEmpty {
            if let exact = windows.first(where: { E2ETreeWalker.shared.resolvedWindowTitle($0) == title }) {
                return exact
            }
            if let regex = try? NSRegularExpression(pattern: title, options: []) {
                if let matched = windows.first(where: { win in
                    let candidate = E2ETreeWalker.shared.resolvedWindowTitle(win)
                    let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
                    return regex.firstMatch(in: candidate, options: [], range: range) != nil
                }) {
                    return matched
                }
            }
        }
        if let key = NSApp.keyWindow, key.isVisible { return key }
        if let main = NSApp.mainWindow, main.isVisible { return main }
        return windows.first
    }

    private static func resolveTextTargetWindow() -> NSWindow? {
        let windows = E2ETreeWalker.shared.collectVisibleWindows()
        // Prefer any visible popover/sheet whose first responder is an active text view.
        if let popover = windows.first(where: { ($0.parent != nil || $0.sheetParent != nil) && ($0.firstResponder is NSTextView || $0.firstResponder is NSTextField) }) {
            return popover
        }
        if let key = NSApp.keyWindow, key.isVisible { return key }
        if let withText = windows.first(where: { $0.firstResponder is NSTextView || $0.firstResponder is NSTextField }) {
            return withText
        }
        return resolveWindow(named: nil)
    }

    private static func findMenuItem(named title: String, in menu: NSMenu) -> NSMenuItem? {
        if let exact = menu.items.first(where: { $0.title == title }) {
            return exact
        }
        let normalizedTarget = normalizeMenuTitle(title)
        return menu.items.first { normalizeMenuTitle($0.title) == normalizedTarget }
    }

    private static func normalizeMenuTitle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func parseModifiers(_ raw: [String]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for entry in raw {
            switch entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cmd", "command", "meta", "super": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "opt", "option", "alt": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: break
            }
        }
        return flags
    }

    private struct MappedKey {
        var keyCode: UInt16
        var characters: String
        var ignoringModifiers: String
    }

    private static func mapKey(_ raw: String, modifiers: NSEvent.ModifierFlags) -> MappedKey {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "return", "enter":
            return MappedKey(keyCode: UInt16(kVK_Return), characters: "\r", ignoringModifiers: "\r")
        case "escape", "esc":
            return MappedKey(keyCode: UInt16(kVK_Escape), characters: "\u{1B}", ignoringModifiers: "\u{1B}")
        case "tab":
            return MappedKey(keyCode: UInt16(kVK_Tab), characters: "\t", ignoringModifiers: "\t")
        case "space", " ":
            return MappedKey(keyCode: UInt16(kVK_Space), characters: " ", ignoringModifiers: " ")
        case "backspace", "delete":
            return MappedKey(keyCode: UInt16(kVK_Delete), characters: "\u{7F}", ignoringModifiers: "\u{7F}")
        case "forwarddelete":
            let scalar = String(UnicodeScalar(NSDeleteFunctionKey) ?? "\u{7F}")
            return MappedKey(keyCode: UInt16(kVK_ForwardDelete), characters: scalar, ignoringModifiers: scalar)
        case "up", "arrowup":
            let scalar = String(UnicodeScalar(NSUpArrowFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_UpArrow), characters: scalar, ignoringModifiers: scalar)
        case "down", "arrowdown":
            let scalar = String(UnicodeScalar(NSDownArrowFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_DownArrow), characters: scalar, ignoringModifiers: scalar)
        case "left", "arrowleft":
            let scalar = String(UnicodeScalar(NSLeftArrowFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_LeftArrow), characters: scalar, ignoringModifiers: scalar)
        case "right", "arrowright":
            let scalar = String(UnicodeScalar(NSRightArrowFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_RightArrow), characters: scalar, ignoringModifiers: scalar)
        case "pageup":
            let scalar = String(UnicodeScalar(NSPageUpFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_PageUp), characters: scalar, ignoringModifiers: scalar)
        case "pagedown":
            let scalar = String(UnicodeScalar(NSPageDownFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_PageDown), characters: scalar, ignoringModifiers: scalar)
        case "home":
            let scalar = String(UnicodeScalar(NSHomeFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_Home), characters: scalar, ignoringModifiers: scalar)
        case "end":
            let scalar = String(UnicodeScalar(NSEndFunctionKey) ?? " ")
            return MappedKey(keyCode: UInt16(kVK_End), characters: scalar, ignoringModifiers: scalar)
        default:
            let base = raw.isEmpty ? "" : String(raw.prefix(1))
            let effective = modifiers.contains(.shift) ? base.uppercased() : base
            let code = virtualKeyCode(for: base.lowercased())
            return MappedKey(keyCode: code, characters: effective, ignoringModifiers: base.lowercased())
        }
    }

    private static func virtualKeyCode(for char: String) -> UInt16 {
        let table: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
            "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
            "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma,
            ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "?": kVK_ANSI_Slash,
            "`": kVK_ANSI_Grave,
        ]
        return UInt16(table[char] ?? 0)
    }
}
#endif
