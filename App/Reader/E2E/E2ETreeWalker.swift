#if READER_E2E
import AppKit
import Foundation

/// Short-lived reference target stored by `E2ETreeWalker` for `press` and `click`.
struct E2ERefTarget {
    weak var object: AnyObject?
    weak var window: NSWindow?
    var screenFrame: NSRect
    var role: String
}

/// Walks Reader's in-process AppKit and SwiftUI accessibility hierarchy without requiring
/// macOS Accessibility permission (spec §7.5.2).
final class E2ETreeWalker {
    static let shared = E2ETreeWalker()

    private var refTargets: [String: E2ERefTarget] = [:]
    private var refCounter = 0
    private var didEnableEnhancedUI = false

    private init() {}

    func target(for ref: String) -> E2ERefTarget? {
        refTargets[ref]
    }

    /// Walks Reader's windows (plus sheets, popovers, and optionally the menu bar) and rebuilds the ref cache.
    func buildTree(windowFilter: String?) -> E2EElementTreeResult {
        if !didEnableEnhancedUI {
            didEnableEnhancedUI = true
            // SwiftUI's NSHostingView builds its AccessibilityNode graph lazily when
            // AXEnhancedUserInterface is enabled on NSApplication.
            NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        }
        refTargets.removeAll()
        refCounter = 0

        let visibleWindows = collectVisibleWindows()
        let keyWindow = NSApp.keyWindow ?? NSApp.mainWindow ?? visibleWindows.first { !isPopoverOrSheet($0) }
        var trees: [E2EWindowTree] = []

        for window in visibleWindows {
            let title = resolvedWindowTitle(window)
            if let windowFilter, !matchesWindow(title: title, pattern: windowFilter) {
                continue
            }
            let parentWin = window.sheetParent ?? window.parent
            let effectiveKey = window.isKeyWindow
                || (window === keyWindow)
                || (parentWin != nil && (parentWin === keyWindow || parentWin?.isKeyWindow == true))
            var visited = Set<ObjectIdentifier>()
            let rootNode = buildNode(for: window, in: window, visited: &visited, depth: 0)
            trees.append(E2EWindowTree(
                title: title,
                isKey: effectiveKey,
                frame: E2EElementRect(rect: window.frame),
                root: rootNode
            ))
        }

        if let mainMenu = NSApp.mainMenu {
            let menuTitle = "Menu Bar"
            if windowFilter == nil || matchesWindow(title: menuTitle, pattern: windowFilter ?? "") {
                let menuFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 24)
                let barFrame = NSRect(x: menuFrame.minX, y: menuFrame.maxY - 24, width: menuFrame.width, height: 24)
                let menuRoot = buildMenuNode(menu: mainMenu, frame: barFrame)
                trees.append(E2EWindowTree(
                    title: menuTitle,
                    isKey: false,
                    frame: E2EElementRect(rect: barFrame),
                    root: menuRoot
                ))
            }
        }

        return E2EElementTreeResult(windows: trees)
    }

    func collectVisibleWindows() -> [NSWindow] {
        var result: [NSWindow] = []
        var seen = Set<ObjectIdentifier>()

        func add(_ window: NSWindow) {
            let id = ObjectIdentifier(window)
            guard seen.insert(id).inserted else { return }
            guard window.isVisible, window.frame.width > 1, window.frame.height > 1 else { return }
            // Skip transient system tooltip/status helper windows.
            let className = NSStringFromClass(type(of: window))
            if className.contains("NSHelp") || className.contains("ToolTip") || className.contains("NSCarbonMenuWindow") {
                return
            }
            result.append(window)
            if let sheet = window.attachedSheet {
                add(sheet)
            }
            for child in window.childWindows ?? [] {
                add(child)
            }
        }

        for window in NSApp.windows {
            add(window)
        }
        return result
    }

    func resolvedWindowTitle(_ window: NSWindow) -> String {
        if !window.title.isEmpty { return window.title }
        if let sheet = window.sheetParent {
            let parentTitle = sheet.title.isEmpty ? "Window" : sheet.title
            return "\(parentTitle) Sheet"
        }
        if let parent = window.parent {
            let parentTitle = parent.title.isEmpty ? "Window" : parent.title
            return "\(parentTitle) Popover"
        }
        return NSStringFromClass(type(of: window))
    }

    // MARK: - Accessibility Node Construction

    private func nextRef(for object: AnyObject?, in window: NSWindow?, frame: NSRect, role: String) -> String {
        refCounter += 1
        let ref = "e\(refCounter)"
        refTargets[ref] = E2ERefTarget(object: object, window: window, screenFrame: frame, role: role)
        return ref
    }

    private func buildNode(
        for element: AnyObject,
        in window: NSWindow,
        visited: inout Set<ObjectIdentifier>,
        depth: Int
    ) -> E2EElementNode {
        let objID = ObjectIdentifier(element)
        let role = readRole(of: element)
        let screenFrame = readScreenFrame(of: element, in: window)
        let ref = nextRef(for: element, in: window, frame: screenFrame, role: role)

        var childrenNodes: [E2EElementNode] = []
        let className = NSStringFromClass(type(of: element))
        let isOpaqueDocumentContent = role == "AXWebArea"
            || className == "PDFDocumentView"
            || className == "WKWebView"
            || className == "WKContentView"
        if !isOpaqueDocumentContent, depth < 48, visited.insert(objID).inserted {
            if element === window {
                // Plain toolbar buttons have no view of their own to walk.
                childrenNodes += (window.toolbar?.visibleItems ?? []).filter { $0.view == nil && !$0.isHidden && !$0.label.isEmpty }.map(toolbarNode)
            }
            let childObjects = collectChildren(of: element, in: window)
            for child in childObjects {
                if let view = child as? NSView, view.isHiddenOrHasHiddenAncestor {
                    continue
                }
                let childID = ObjectIdentifier(child)
                guard !visited.contains(childID) else { continue }
                childrenNodes.append(buildNode(for: child, in: window, visited: &visited, depth: depth + 1))
            }
        }

        return E2EElementNode(
            ref: ref,
            role: role,
            title: readTitle(of: element),
            label: readLabel(of: element),
            value: readValue(of: element),
            identifier: readIdentifier(of: element),
            frame: E2EElementRect(rect: screenFrame),
            enabled: readEnabled(of: element),
            focused: readFocused(of: element, in: window),
            children: childrenNodes
        )
    }

    private func collectChildren(of element: AnyObject, in window: NSWindow) -> [AnyObject] {
        var result: [AnyObject] = []
        var seen = Set<ObjectIdentifier>()

        func appendUnique(_ item: AnyObject) {
            let id = ObjectIdentifier(item)
            if seen.insert(id).inserted {
                result.append(item)
            }
        }

        var gotAXChildren = false
        if let proto = element as? NSAccessibilityProtocol,
           let axChildren = proto.accessibilityChildren(),
           !axChildren.isEmpty {
            gotAXChildren = true
            for raw in axChildren {
                appendUnique(raw as AnyObject)
            }
        }
        if !gotAXChildren, let obj = element as? NSObject {
            if let axChildren = callObjectSelector(obj, "accessibilityChildren") as? [AnyObject],
               !axChildren.isEmpty {
                gotAXChildren = true
                for raw in axChildren {
                    appendUnique(raw)
                }
            } else if let axChildren = obj.accessibilityAttributeValue(.children) as? [AnyObject],
                      !axChildren.isEmpty {
                gotAXChildren = true
                for raw in axChildren {
                    appendUnique(raw)
                }
            }
        }

        // Supplement with visible NSView subviews so custom AppKit containers are reachable,
        // but avoid re-walking raw SwiftUI platform subviews under NSHostingView when SwiftUI's
        // AccessibilityNode graph already supplied the children.
        if let win = element as? NSWindow {
            if let content = win.contentView {
                appendUnique(content)
            }
            if let toolbar = win.toolbar {
                for item in toolbar.visibleItems ?? toolbar.items {
                    if let itemView = item.view, !itemView.isHidden {
                        appendUnique(itemView)
                    }
                }
            }
        } else if let view = element as? NSView {
            let isHostingView = NSStringFromClass(type(of: view)).contains("NSHostingView")
            if !(isHostingView && gotAXChildren) {
                for subview in view.subviews where !subview.isHidden {
                    appendUnique(subview)
                }
            }
        }

        return result
    }

    private func toolbarNode(_ item: NSToolbarItem) -> E2EElementNode {
        E2EElementNode(
            ref: nextRef(for: item, in: nil, frame: .zero, role: "AXButton"), role: "AXButton", title: item.label, label: item.label, value: nil,
            identifier: item.itemIdentifier.rawValue, frame: E2EElementRect(rect: .zero), enabled: item.isEnabled, focused: false, children: []
        )
    }

    private func buildMenuNode(menu: NSMenu, frame: NSRect) -> E2EElementNode {
        let ref = nextRef(for: menu, in: nil, frame: frame, role: "AXMenuBar")
        let children = menu.items.compactMap { item -> E2EElementNode? in
            if item.isSeparatorItem || item.isHidden { return nil }
            return buildMenuItemNode(item: item, frame: frame)
        }
        return E2EElementNode(
            ref: ref,
            role: "AXMenuBar",
            title: menu.title.isEmpty ? "Menu Bar" : menu.title,
            label: "Menu Bar",
            value: nil,
            identifier: "menu-bar",
            frame: E2EElementRect(rect: frame),
            enabled: true,
            focused: false,
            children: children
        )
    }

    private func buildMenuItemNode(item: NSMenuItem, frame: NSRect) -> E2EElementNode {
        let role = item.hasSubmenu ? "AXMenuBarItem" : "AXMenuItem"
        let ref = nextRef(for: item, in: nil, frame: frame, role: role)
        let children: [E2EElementNode]
        if let submenu = item.submenu {
            children = submenu.items.compactMap { sub -> E2EElementNode? in
                if sub.isSeparatorItem || sub.isHidden { return nil }
                return buildMenuItemNode(item: sub, frame: frame)
            }
        } else {
            children = []
        }
        return E2EElementNode(
            ref: ref,
            role: role,
            title: item.title,
            label: item.title,
            value: item.keyEquivalent.isEmpty ? nil : item.keyEquivalent,
            identifier: item.identifier?.rawValue,
            frame: E2EElementRect(rect: frame),
            enabled: item.isEnabled,
            focused: false,
            children: children
        )
    }

    // MARK: - Attribute Readers

    private func callObjectSelector(_ obj: NSObject, _ selectorName: String) -> AnyObject? {
        let sel = NSSelectorFromString(selectorName)
        guard obj.responds(to: sel) else { return nil }
        return obj.perform(sel)?.takeUnretainedValue()
    }

    private func callBoolSelector(_ obj: NSObject, _ selectorName: String) -> Bool? {
        let sel = NSSelectorFromString(selectorName)
        guard obj.responds(to: sel) else { return nil }
        let imp = obj.method(for: sel)
        let fn = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector) -> ObjCBool).self)
        return fn(obj, sel).boolValue
    }

    private func readRole(of element: AnyObject) -> String {
        if let proto = element as? NSAccessibilityProtocol, let role = proto.accessibilityRole() {
            return role.rawValue
        }
        if let obj = element as? NSObject,
           let role = nonEmpty(callObjectSelector(obj, "accessibilityRole") as? String) {
            return role
        }
        if element is NSWindow { return NSAccessibility.Role.window.rawValue }
        if element is NSButton { return NSAccessibility.Role.button.rawValue }
        if element is NSSearchField { return NSAccessibility.Role.textField.rawValue }
        if element is NSTextField { return NSAccessibility.Role.staticText.rawValue }
        if element is NSTextView { return NSAccessibility.Role.textArea.rawValue }
        return NSAccessibility.Role.group.rawValue
    }

    private func readTitle(of element: AnyObject) -> String? {
        if let window = element as? NSWindow {
            return nonEmpty(window.title)
        }
        if let proto = element as? NSAccessibilityProtocol, let title = nonEmpty(proto.accessibilityTitle()) {
            return title
        }
        if let obj = element as? NSObject,
           let title = nonEmpty(callObjectSelector(obj, "accessibilityTitle") as? String) {
            return title
        }
        if let button = element as? NSButton {
            return nonEmpty(button.title)
        }
        return nil
    }

    private func readLabel(of element: AnyObject) -> String? {
        if let proto = element as? NSAccessibilityProtocol, let label = nonEmpty(proto.accessibilityLabel()) {
            return label
        }
        if let obj = element as? NSObject,
           let label = nonEmpty(callObjectSelector(obj, "accessibilityLabel") as? String) {
            return label
        }
        if let view = element as? NSView {
            return nonEmpty(view.toolTip)
        }
        return nil
    }

    private func readValue(of element: AnyObject) -> String? {
        let raw: Any?
        if let proto = element as? NSAccessibilityProtocol {
            raw = proto.accessibilityValue()
        } else if let obj = element as? NSObject {
            raw = callObjectSelector(obj, "accessibilityValue")
        } else {
            raw = nil
        }
        if let str = raw as? String {
            return nonEmpty(str)
        }
        if let num = raw as? NSNumber {
            return num.stringValue
        }
        if let field = element as? NSTextField {
            return nonEmpty(field.stringValue)
        }
        if let textView = element as? NSTextView {
            return nonEmpty(textView.string)
        }
        return nil
    }

    private func readIdentifier(of element: AnyObject) -> String? {
        if let proto = element as? NSAccessibilityProtocol, let id = nonEmpty(proto.accessibilityIdentifier()) {
            return id
        }
        if let obj = element as? NSObject,
           let id = nonEmpty(callObjectSelector(obj, "accessibilityIdentifier") as? String) {
            return id
        }
        if let obj = element as? NSObject,
           let id = nonEmpty(obj.accessibilityAttributeValue(.identifier) as? String) {
            return id
        }
        if let view = element as? NSView, let id = nonEmpty(view.identifier?.rawValue) {
            return id
        }
        return nil
    }

    private func readScreenFrame(of element: AnyObject, in window: NSWindow) -> NSRect {
        if let win = element as? NSWindow {
            return win.frame
        }
        if let view = element as? NSView, view.window != nil {
            let inWindow = view.convert(view.bounds, to: nil)
            return window.convertToScreen(inWindow)
        }
        if let proto = element as? NSAccessibilityProtocol {
            let rect = proto.accessibilityFrame()
            if rect.width > 0 || rect.height > 0 { return rect }
        }
        if let obj = element as? NSObject,
           obj.responds(to: NSSelectorFromString("accessibilityFrame")),
           let rectVal = obj.value(forKey: "accessibilityFrame") as? NSValue {
            let rect = rectVal.rectValue
            if rect.width > 0 || rect.height > 0 { return rect }
        }
        if let obj = element as? NSObject,
           let posVal = obj.accessibilityAttributeValue(.position) as? NSValue,
           let sizeVal = obj.accessibilityAttributeValue(.size) as? NSValue {
            let pos = posVal.pointValue
            let size = sizeVal.sizeValue
            if size.width > 0 || size.height > 0 {
                // AXPosition is top-left in primary screen coordinates; flip Y to AppKit screen coordinates.
                let screenHeight = NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? 1080
                let flippedY = screenHeight - pos.y - size.height
                return NSRect(x: pos.x, y: flippedY, width: size.width, height: size.height)
            }
        }
        return .zero
    }

    private func readEnabled(of element: AnyObject) -> Bool {
        if let control = element as? NSControl {
            return control.isEnabled
        }
        if let item = element as? NSMenuItem {
            return item.isEnabled
        }
        if let proto = element as? NSAccessibilityProtocol,
           proto.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.isAccessibilityEnabled)) {
            return proto.isAccessibilityEnabled()
        }
        if let obj = element as? NSObject,
           let enabled = callBoolSelector(obj, "isAccessibilityEnabled") {
            return enabled
        }
        return true
    }

    private func readFocused(of element: AnyObject, in window: NSWindow) -> Bool {
        if let responder = element as? NSResponder, window.firstResponder === responder {
            return true
        }
        if let proto = element as? NSAccessibilityProtocol {
            return proto.isAccessibilityFocused()
        }
        if let obj = element as? NSObject,
           let focused = callBoolSelector(obj, "isAccessibilityFocused") {
            return focused
        }
        return false
    }

    private func isPopoverOrSheet(_ window: NSWindow) -> Bool {
        window.parent != nil || window.sheetParent != nil
    }

    private func matchesWindow(title: String, pattern: String) -> Bool {
        if title == pattern { return true }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        return regex.firstMatch(in: title, options: [], range: range) != nil
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
#endif
