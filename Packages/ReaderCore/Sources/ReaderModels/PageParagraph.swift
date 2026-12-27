import Foundation

/// Finds a paragraph on a PDF page from where its lines sit. A page has no paragraph
/// marks, so this reads what the eye does: a wider gap, an indented line, or a short last line.
public enum PageParagraph {
    public struct Line: Equatable, Sendable {
        public var minX: Double
        public var maxX: Double
        /// Distance from the top of the page to the top and bottom of the line.
        public var top: Double
        public var bottom: Double

        public init(minX: Double, maxX: Double, top: Double, bottom: Double) {
            self.minX = minX
            self.maxX = maxX
            self.top = top
            self.bottom = bottom
        }

        var height: Double { max(bottom - top, 1) }
    }

    /// The lines of the paragraphs that `selected` touches. `lines` are in reading order.
    public static func lines(_ lines: [Line], around selected: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard lines.indices.contains(selected.lowerBound), lines.indices.contains(selected.upperBound) else { return nil }
        var first = selected.lowerBound
        var last = selected.upperBound
        while first > 0, !breaks(lines, after: first - 1) { first -= 1 }
        while last < lines.count - 1, !breaks(lines, after: last) { last += 1 }
        return first...last
    }

    /// True when a paragraph ends with line `index`.
    static func breaks(_ lines: [Line], after index: Int) -> Bool {
        let line = lines[index]
        let next = lines[index + 1]
        // The next line is higher up, or beside this one: another column.
        if next.top < line.top - line.height * 0.5 || next.minX >= line.maxX { return true }
        // A heading or a footnote is set in another size.
        if max(line.height, next.height) > min(line.height, next.height) * 1.45 { return true }
        let gap = next.top - line.bottom
        if gap > max(typicalGap(lines, near: index) * 1.8, line.height * 0.75) { return true }
        // Compare with the lines around these two, so an inset quotation has its own margins.
        let around = lines[max(0, index - 3)...min(lines.count - 1, index + 4)].filter { overlaps($0, line) || overlaps($0, next) }
        let left = around.map(\.minX).min() ?? line.minX
        let right = around.map(\.maxX).max() ?? line.maxX
        let em = line.height * 0.8
        let indented = next.minX - left > em * 0.7 && next.minX - left < em * 6 && line.minX - left < em * 0.7
        if indented { return true }
        // A last line stops well before the margin, and the next starts a new thought at the left.
        let width = max(right - left, 1)
        return right - line.maxX > width * 0.22 && next.maxX - next.minX > width * 0.5 && next.minX - left < em * 0.7
    }

    private static func overlaps(_ a: Line, _ b: Line) -> Bool { a.minX < b.maxX && b.minX < a.maxX }

    private static func typicalGap(_ lines: [Line], near index: Int) -> Double {
        let window = max(0, index - 6)..<min(lines.count - 1, index + 7)
        let gaps = window.map { lines[$0 + 1].top - lines[$0].bottom }.filter { $0 > -lines[index].height }.sorted()
        guard !gaps.isEmpty else { return 0 }
        return max(gaps[(gaps.count - 1) / 2], 0)
    }
}
