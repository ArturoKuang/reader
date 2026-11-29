import Foundation

public struct MatchedElement: Equatable, Sendable {
    public var window: WindowTree
    public var node: ElementNode

    public init(window: WindowTree, node: ElementNode) {
        self.window = window
        self.node = node
    }

    /// True when the element has a non-empty frame that intersects its window's visible area.
    public var isVisible: Bool {
        node.frame.intersects(window.frame)
    }
}

public enum SelectorError: Error, CustomStringConvertible, Equatable, Sendable {
    case invalidRegex(pattern: String, detail: String)
    case noMatch(selector: Selector, availableSummary: String)
    case indexOutOfBounds(selector: Selector, index: Int, matchCount: Int)

    public var description: String {
        switch self {
        case .invalidRegex(let pattern, let detail):
            return "Invalid regex '\(pattern)': \(detail)"
        case .noMatch(let selector, let summary):
            return "No element matched selector (\(selector)). Visible elements: \(summary)"
        case .indexOutOfBounds(let selector, let index, let count):
            return "Selector (\(selector)) requested index \(index), but only \(count) match(es) found"
        }
    }
}

public enum SelectorMatcher {
    /// Finds all elements matching `selector` in `tree` (before applying `index:`).
    public static func matchAll(
        _ selector: Selector,
        in tree: ElementTreeResult,
        requireVisible: Bool = false
    ) throws -> [MatchedElement] {
        let windows = try selectWindows(windowPattern: selector.window, in: tree)
        var results: [MatchedElement] = []

        for window in windows {
            let searchRoots: [ElementNode]
            if let parentBox = selector.childOf {
                let parentMatches = try collectMatches(
                    for: parentBox.selector,
                    under: window.root,
                    in: window,
                    requireVisible: false
                )
                searchRoots = parentMatches.flatMap(\.node.children)
            } else {
                searchRoots = [window.root]
            }

            var seenRefs: Set<String> = []
            for root in searchRoots {
                let matches = try collectMatches(
                    for: selector,
                    under: root,
                    in: window,
                    requireVisible: requireVisible,
                    ignoreChildOf: true
                )
                for item in matches where seenRefs.insert(item.node.ref).inserted {
                    results.append(item)
                }
            }
        }
        return results
    }

    /// Resolves a single element for `selector`, honoring `index:` (default 0).
    public static func resolve(
        _ selector: Selector,
        in tree: ElementTreeResult,
        requireVisible: Bool = false
    ) throws -> MatchedElement {
        let matches = try matchAll(selector, in: tree, requireVisible: requireVisible)
        guard !matches.isEmpty else {
            throw SelectorError.noMatch(selector: selector, availableSummary: summarizeElements(in: tree))
        }
        let targetIndex = selector.index ?? 0
        guard targetIndex >= 0 && targetIndex < matches.count else {
            throw SelectorError.indexOutOfBounds(
                selector: selector,
                index: targetIndex,
                matchCount: matches.count
            )
        }
        return matches[targetIndex]
    }

    /// Formats the accessibility tree into an indented human-readable hierarchy (like `maestro hierarchy`).
    public static func formatHierarchy(_ tree: ElementTreeResult) -> String {
        if tree.windows.isEmpty {
            return "(no windows)"
        }
        var lines: [String] = []
        for window in tree.windows {
            let keyTag = window.isKey ? " [key]" : ""
            lines.append(
                "Window \"\(window.title)\"\(keyTag) frame=(\(Int(window.frame.x)),\(Int(window.frame.y)),\(Int(window.frame.width))x\(Int(window.frame.height)))"
            )
            appendNode(window.root, depth: 1, lines: &lines)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Private Helpers

    private static func selectWindows(
        windowPattern: String?,
        in tree: ElementTreeResult
    ) throws -> [WindowTree] {
        if let pattern = windowPattern {
            let regex = try compileRegex(pattern)
            return tree.windows.filter { window in
                matchesRegex(regex, in: window.title) || window.title == pattern
            }
        }
        let keyWindows = tree.windows.filter(\.isKey)
        return keyWindows.isEmpty ? tree.windows : keyWindows
    }

    private static func collectMatches(
        for selector: Selector,
        under node: ElementNode,
        in window: WindowTree,
        requireVisible: Bool,
        ignoreChildOf: Bool = false
    ) throws -> [MatchedElement] {
        if !ignoreChildOf, let parentBox = selector.childOf {
            let parents = try collectMatches(
                for: parentBox.selector,
                under: node,
                in: window,
                requireVisible: false
            )
            var nested: [MatchedElement] = []
            for parent in parents {
                for child in parent.node.children {
                    nested.append(contentsOf: try collectMatches(
                        for: selector,
                        under: child,
                        in: window,
                        requireVisible: requireVisible,
                        ignoreChildOf: true
                    ))
                }
            }
            return nested
        }

        let textRegex = try selector.text.map(compileRegex)
        let roleRegex = try selector.role.map(compileRegex)

        var out: [MatchedElement] = []
        func walk(_ current: ElementNode) {
            if nodeMatches(
                current,
                selector: selector,
                textRegex: textRegex,
                roleRegex: roleRegex
            ) {
                let candidate = MatchedElement(window: window, node: current)
                if !requireVisible || candidate.isVisible {
                    out.append(candidate)
                }
            }
            for child in current.children {
                walk(child)
            }
        }
        walk(node)
        return out
    }

    private static func nodeMatches(
        _ node: ElementNode,
        selector: Selector,
        textRegex: NSRegularExpression?,
        roleRegex: NSRegularExpression?
    ) -> Bool {
        if let id = selector.id, node.identifier != id {
            return false
        }
        if let enabled = selector.enabled, node.enabled != enabled {
            return false
        }
        if let focused = selector.focused, node.focused != focused {
            return false
        }
        if let roleRegex {
            if !matchesRegex(roleRegex, in: node.role) {
                return false
            }
        }
        if let textRegex {
            let candidates = [node.title, node.label, node.value].compactMap { $0 }
            let matched = candidates.contains { matchesRegex(textRegex, in: $0) }
            if !matched { return false }
        }
        return true
    }

    private static func compileRegex(_ pattern: String) throws -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            throw SelectorError.invalidRegex(pattern: pattern, detail: error.localizedDescription)
        }
    }

    private static func matchesRegex(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func summarizeElements(in tree: ElementTreeResult, limit: Int = 12) -> String {
        var summaries: [String] = []
        func walk(_ node: ElementNode) {
            guard summaries.count < limit else { return }
            let parts = [
                node.identifier.map { "id=\($0)" },
                node.title.map { "title=\"\($0)\"" },
                node.label.map { "label=\"\($0)\"" },
            ].compactMap { $0 }
            if !parts.isEmpty {
                summaries.append("[\(node.role) \(parts.joined(separator: " "))]")
            }
            for child in node.children {
                walk(child)
            }
        }
        for window in tree.windows {
            walk(window.root)
        }
        return summaries.isEmpty ? "(none)" : summaries.joined(separator: ", ")
    }

    private static func appendNode(_ node: ElementNode, depth: Int, lines: inout [String]) {
        let indent = String(repeating: "  ", count: depth)
        var attrs: [String] = ["ref=\(node.ref)"]
        if let id = node.identifier, !id.isEmpty { attrs.append("id=\(id)") }
        if let title = node.title, !title.isEmpty { attrs.append("title=\"\(title)\"") }
        if let label = node.label, !label.isEmpty { attrs.append("label=\"\(label)\"") }
        if let value = node.value, !value.isEmpty { attrs.append("value=\"\(value)\"") }
        if !node.enabled { attrs.append("disabled") }
        if node.focused { attrs.append("focused") }
        lines.append("\(indent)\(node.role) (\(attrs.joined(separator: ", ")))")
        for child in node.children {
            appendNode(child, depth: depth + 1, lines: &lines)
        }
    }
}
