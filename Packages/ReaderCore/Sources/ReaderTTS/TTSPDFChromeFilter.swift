import Foundation
import ReaderModels
import ReaderFormats

/// Identifies running headers, running footers, and page numbers on PDF pages so
/// Read Aloud skips page chrome while keeping every remaining segment's UTF-16
/// locator aligned with the original `PDFPage.string`.
public enum TTSPDFChromeFilter {
    /// Fraction of visual page height extracted from each vertical edge (top and bottom).
    /// Slightly deeper than `chromeBandFraction` so adjacent body lines are visible for
    /// gap and body-height estimation without ever being eligible for removal.
    public static let extractionBandFraction: Double = 0.22

    /// Fraction of visual page height within which a line may be classified as page chrome.
    public static let chromeBandFraction: Double = 0.18

    /// Maximum character length of a running header or footer line.
    private static let maxChromeCharacters = 120
    private static let maxChromeWords = 16
    /// Maximum vertical height (as a fraction of page height) for running chrome when
    /// no body line height reference is available.
    private static let absoluteMaxChromeHeight = 0.045
    /// Vertical tolerance (fraction of page height) when clustering running chrome across pages.
    private static let bandTolerance = 0.035
    /// Tighter vertical tolerance for an established document-wide chrome slot.
    private static let slotTolerance = 0.022

    private enum Edge: Hashable {
        case top
        case bottom
    }

    private struct VisualRow {
        var items: [TTSTextPlanner.PageLine]
        var minY: Double
        var maxY: Double
        var midY: Double
        var height: Double
        var combinedText: String
        var allRanges: [TTSUTF16Range]
        var nonWhitespaceCount: Int
        /// Normalized distance to the next inward row in the same extraction band, or nil
        /// when no other line appears in that band (meaning body starts beyond the band).
        var gapToNextInward: Double?
    }

    private struct PageLayout {
        var pageIndex: Int
        var utf16Length: Int
        var nonWhitespaceCount: Int
        var topRows: [VisualRow]
        var bottomRows: [VisualRow]

        func rows(for edge: Edge) -> [VisualRow] {
            edge == .top ? topRows : bottomRows
        }

        func hasOtherText(excluding ranges: [TTSUTF16Range], textCount: Int) -> Bool {
            // Count non-whitespace characters outside this row.
            nonWhitespaceCount > textCount
        }
    }

    private enum PageNumberStrength {
        /// Unambiguous standalone page number (bare 1–999, decorated, labeled, or multi-char Roman).
        case strong
        /// Plausible page number that requires corroboration (single-letter Roman, 4-digit Arabic, or section-prefixed).
        case weak
    }

    private struct RepeatedPatternKey: Hashable {
        var edge: Edge
        var normalizedText: String
    }

    private struct RepeatedOccurrence {
        var pageIndex: Int
        var midY: Double
        var height: Double
        var hasOtherText: Bool
        var endsWithSentencePunctuation: Bool
    }

    private struct EstablishedPattern {
        var midY: Double
        var height: Double
    }

    private struct EstablishedSlot {
        var midY: Double
        var height: Double
    }

    private struct EdgeMatch {
        var pageIndex: Int
        var midY: Double
        var height: Double
        var gap: Double?
    }

    private struct OutlineTitleEntry {
        var startPageIndex: Int
        var keys: Set<String>
    }

    // MARK: - Public entry point

    /// Returns sorted, non-overlapping, clamped UTF-16 ranges in each page's `text`
    /// that represent running headers, running footers, or page numbers.
    public static func excludedRanges(
        in pages: [TTSTextPlanner.PageSource],
        outline: [TTSTextPlanner.OutlineBound] = [],
        bookTitles: [String] = []
    ) -> [Int: [TTSUTF16Range]] {
        guard pages.contains(where: { !$0.marginLines.isEmpty }) else { return [:] }

        let layouts = pages.map(buildLayout(for:))
        let bodyHeight = medianBodyLineHeight(from: layouts)
        let pageCount = pages.count

        // Index strong & weak page-number positions across the document for corroboration.
        var pageNumberPositions: [Edge: [(pageIndex: Int, midY: Double, strong: Bool)]] = [.top: [], .bottom: []]
        for layout in layouts {
            for edge in [Edge.top, .bottom] {
                guard let row = layout.rows(for: edge).first, isInChromeBand(row, edge: edge) else { continue }
                if let strength = pageNumberStrength(of: row.combinedText) {
                    pageNumberPositions[edge, default: []].append((layout.pageIndex, row.midY, strength == .strong))
                } else if row.items.count > 1 {
                    for item in row.items {
                        if let strength = pageNumberStrength(of: item.text) {
                            pageNumberPositions[edge, default: []].append((layout.pageIndex, item.normalizedMidY, strength == .strong))
                        }
                    }
                }
            }
        }

        func isPageNumber(_ text: String, edge: Edge, midY: Double, height: Double, gap: Double?, pageIndex: Int) -> Bool {
            guard !isOversized(height: height, bodyHeight: bodyHeight) else { return false }
            guard let strength = pageNumberStrength(of: text) else { return false }
            switch strength {
            case .strong:
                return true
            case .weak:
                // Corroborated when another page has a page number at the same edge and vertical band.
                let peers = pageNumberPositions[edge] ?? []
                let corroborated = peers.contains {
                    $0.pageIndex != pageIndex && abs($0.midY - midY) <= bandTolerance
                }
                if corroborated { return true }
                // Bare 4-digit numbers on huge books (e.g. page 1024 of a 1200-page reference)
                // or clearly isolated below/above body on a multi-page book.
                if isFourDigitArabic(text), pageCount >= 500 { return true }
                if isFourDigitArabic(text), pageCount >= 2, let gap, gap >= height * 0.9 { return true }
                return false
            }
        }

        // Signal 2: Build repeated header/footer patterns across pages with body text.
        let repeatedPatterns = detectRepeatedPatterns(
            layouts: layouts,
            bodyHeight: bodyHeight,
            isPageNumber: isPageNumber
        )

        // Signal 3: Prepare normalized book titles and outline chapter titles.
        let bookTitleKeys = buildTitleKeys(from: bookTitles)
        let outlineEntries: [OutlineTitleEntry] = outline.compactMap { bound in
            let keys = buildOutlineKeys(from: bound.title)
            return keys.isEmpty ? nil : OutlineTitleEntry(startPageIndex: bound.startPageIndex, keys: keys)
        }
        let outlineStartPages = Set(outline.map(\.startPageIndex))

        func isChapterStartHeading(_ text: String, edge: Edge, pageIndex: Int) -> Bool {
            guard edge == .top,
                  !hasAttachedEdgePageNumber(text),
                  let key = normalizeChromeKey(text) else {
                return false
            }
            return outlineEntries.contains { $0.startPageIndex == pageIndex && $0.keys.contains(key) }
        }

        func matchesRepeated(_ text: String, edge: Edge, midY: Double, height: Double, pageIndex: Int) -> Bool {
            guard !isChapterStartHeading(text, edge: edge, pageIndex: pageIndex),
                  !isOversized(height: height, bodyHeight: bodyHeight),
                  let key = normalizeChromeKey(text),
                  let patterns = repeatedPatterns[RepeatedPatternKey(edge: edge, normalizedText: key)] else {
                return false
            }
            return patterns.contains { abs($0.midY - midY) <= bandTolerance }
        }

        func matchesTitle(
            _ text: String,
            edge: Edge,
            midY: Double,
            height: Double,
            gap: Double?,
            layout: PageLayout,
            hasOtherText: Bool
        ) -> Bool {
            guard pageCount >= 2,
                  layout.pageIndex > 0,
                  hasOtherText,
                  isInTightTitleBand(midY: midY, edge: edge),
                  !isOversized(height: height, bodyHeight: bodyHeight, strictTitle: true),
                  let key = normalizeChromeKey(text) else {
                return false
            }
            if bookTitleKeys.contains(key) {
                return true
            }
            for entry in outlineEntries where entry.startPageIndex != layout.pageIndex && entry.keys.contains(key) {
                let separated = gap == nil || gap! >= height * 0.5
                if separated || layout.pageIndex > entry.startPageIndex {
                    return true
                }
            }
            return false
        }

        // First pass: evaluate Signals 1, 2, and 3 on every page to discover whether the
        // document has an established running-chrome Y-slot (Signal 4).
        var confirmedByEdge: [Edge: [EdgeMatch]] = [.top: [], .bottom: []]
        var bodyPageCount = 0

        for layout in layouts {
            let hasBody = layout.topRows.count + layout.bottomRows.count >= 2 || layout.nonWhitespaceCount > 160
            if hasBody { bodyPageCount += 1 }
            for edge in [Edge.top, .bottom] {
                guard let row = layout.rows(for: edge).first, isInChromeBand(row, edge: edge) else { continue }
                let hasOther = layout.hasOtherText(excluding: row.allRanges, textCount: row.nonWhitespaceCount)
                let matched = isPageNumber(row.combinedText, edge: edge, midY: row.midY, height: row.height, gap: row.gapToNextInward, pageIndex: layout.pageIndex)
                    || matchesRepeated(row.combinedText, edge: edge, midY: row.midY, height: row.height, pageIndex: layout.pageIndex)
                    || matchesTitle(row.combinedText, edge: edge, midY: row.midY, height: row.height, gap: row.gapToNextInward, layout: layout, hasOtherText: hasOther)
                    || (row.items.count > 1 && row.items.allSatisfy { item in
                        let itemOther = layout.hasOtherText(excluding: item.utf16Ranges, textCount: nonWhitespaceCount(item.text))
                        return isPageNumber(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, gap: row.gapToNextInward, pageIndex: layout.pageIndex)
                            || matchesRepeated(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, pageIndex: layout.pageIndex)
                            || matchesTitle(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, gap: row.gapToNextInward, layout: layout, hasOtherText: itemOther)
                    })
                if matched {
                    confirmedByEdge[edge, default: []].append(
                        EdgeMatch(pageIndex: layout.pageIndex, midY: row.midY, height: row.height, gap: row.gapToNextInward)
                    )
                }
            }
        }

        // Signal 4: Establish document-wide header/footer slot if >= 4 pages and >= 35% of body pages
        // share a crisp, body-separated Y band.
        var establishedSlots: [Edge: EstablishedSlot] = [:]
        for edge in [Edge.top, .bottom] {
            let matches = confirmedByEdge[edge] ?? []
            guard matches.count >= 4 else { continue }
            if let slot = findEstablishedSlot(from: matches, bodyPageCount: bodyPageCount) {
                establishedSlots[edge] = slot
            }
        }

        func matchesEstablishedSlot(
            _ row: VisualRow,
            edge: Edge,
            layout: PageLayout,
            hasOtherText: Bool
        ) -> Bool {
            guard let slot = establishedSlots[edge],
                  layout.pageIndex > 0,
                  hasOtherText,
                  abs(row.midY - slot.midY) <= slotTolerance,
                  row.height <= max(slot.height * 1.35, 0.025),
                  !isOversized(height: row.height, bodyHeight: bodyHeight, strictTitle: true),
                  row.combinedText.count <= maxChromeCharacters,
                  wordCount(row.combinedText) <= maxChromeWords else {
                return false
            }
            if outlineStartPages.contains(layout.pageIndex), row.height > slot.height * 1.2 {
                return false
            }
            // Must be clearly separated from body text.
            if let gap = row.gapToNextInward, gap < row.height * 0.6 {
                return false
            }
            // Protect prose continuation lines that accidentally sit high/low on a page.
            if let last = row.combinedText.last {
                if last == "," || last == ";" { return false }
                if (last == "." || last == "?" || last == "!"), wordCount(row.combinedText) > 6 {
                    return false
                }
            }
            return true
        }

        // Final pass: peel up to 2 outermost rows per edge and collect merged excluded ranges.
        var excludedByPage: [Int: [TTSUTF16Range]] = [:]
        for layout in layouts {
            var excluded: [TTSUTF16Range] = []
            for edge in [Edge.top, .bottom] {
                let rows = layout.rows(for: edge)
                for rowIndex in 0..<min(rows.count, 2) {
                    let row = rows[rowIndex]
                    guard isInChromeBand(row, edge: edge) else { break }
                    let hasOther = layout.hasOtherText(excluding: row.allRanges, textCount: row.nonWhitespaceCount)

                    let rowIsChrome: Bool =
                        isPageNumber(row.combinedText, edge: edge, midY: row.midY, height: row.height, gap: row.gapToNextInward, pageIndex: layout.pageIndex)
                        || matchesRepeated(row.combinedText, edge: edge, midY: row.midY, height: row.height, pageIndex: layout.pageIndex)
                        || matchesTitle(row.combinedText, edge: edge, midY: row.midY, height: row.height, gap: row.gapToNextInward, layout: layout, hasOtherText: hasOther)
                        || (rowIndex == 0 && !isChapterStartHeading(row.combinedText, edge: edge, pageIndex: layout.pageIndex) && matchesEstablishedSlot(row, edge: edge, layout: layout, hasOtherText: hasOther))

                    if rowIsChrome {
                        excluded.append(contentsOf: row.allRanges)
                        continue
                    }

                    if row.items.count > 1 {
                        var matchedCount = 0
                        for item in row.items {
                            let itemOther = layout.hasOtherText(excluding: item.utf16Ranges, textCount: nonWhitespaceCount(item.text))
                            let itemIsChrome =
                                isPageNumber(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, gap: row.gapToNextInward, pageIndex: layout.pageIndex)
                                || matchesRepeated(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, pageIndex: layout.pageIndex)
                                || matchesTitle(item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, gap: row.gapToNextInward, layout: layout, hasOtherText: itemOther)
                            if itemIsChrome {
                                excluded.append(contentsOf: item.utf16Ranges)
                                matchedCount += 1
                            }
                        }
                        if matchedCount == row.items.count {
                            continue
                        }
                    }

                    // Stop peeling inward as soon as we hit non-chrome content.
                    break
                }
            }
            let merged = mergeRanges(excluded, limit: layout.utf16Length)
            if !merged.isEmpty {
                excludedByPage[layout.pageIndex] = merged
            }
        }

        return excludedByPage
    }

    // MARK: - Layout & row grouping

    private static func buildLayout(for page: TTSTextPlanner.PageSource) -> PageLayout {
        let utf16Length = page.text.utf16.count
        let nonWS = nonWhitespaceCount(page.text)

        let validLines = page.marginLines.compactMap { line -> TTSTextPlanner.PageLine? in
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, line.normalizedHeight > 0 else { return nil }
            let clamped = line.utf16Ranges.compactMap { range -> TTSUTF16Range? in
                let start = max(range.location, 0)
                let end = min(range.end, utf16Length)
                return end > start ? TTSUTF16Range(location: start, length: end - start) : nil
            }
            guard !clamped.isEmpty else { return nil }
            return TTSTextPlanner.PageLine(
                utf16Ranges: clamped,
                normalizedMinY: line.normalizedMinY,
                normalizedMaxY: line.normalizedMaxY,
                normalizedHeight: line.normalizedHeight,
                text: trimmed
            )
        }

        let topLines = validLines
            .filter { $0.normalizedMidY <= extractionBandFraction }
            .sorted { ($0.normalizedMidY, $0.utf16Ranges[0].location) < ($1.normalizedMidY, $1.utf16Ranges[0].location) }
        let bottomLines = validLines
            .filter { $0.normalizedMidY >= 1.0 - extractionBandFraction }
            .sorted { ($0.normalizedMidY, -($0.utf16Ranges[0].location)) > ($1.normalizedMidY, -($1.utf16Ranges[0].location)) }

        return PageLayout(
            pageIndex: page.pageIndex,
            utf16Length: utf16Length,
            nonWhitespaceCount: nonWS,
            topRows: groupRows(topLines, edge: .top),
            bottomRows: groupRows(bottomLines, edge: .bottom)
        )
    }

    private static func groupRows(_ sortedLines: [TTSTextPlanner.PageLine], edge: Edge) -> [VisualRow] {
        guard !sortedLines.isEmpty else { return [] }
        var groups: [[TTSTextPlanner.PageLine]] = []
        for line in sortedLines {
            if let lastGroup = groups.last, let anchor = lastGroup.first {
                let tolerance = max(max(anchor.normalizedHeight, line.normalizedHeight) * 0.6, 0.008)
                if abs(line.normalizedMidY - anchor.normalizedMidY) <= tolerance {
                    groups[groups.count - 1].append(line)
                    continue
                }
            }
            groups.append([line])
        }

        var rows: [VisualRow] = groups.map { items in
            let ordered = items.sorted { $0.utf16Ranges[0].location < $1.utf16Ranges[0].location }
            let minY = ordered.map(\.normalizedMinY).min() ?? 0
            let maxY = ordered.map(\.normalizedMaxY).max() ?? 0
            let height = ordered.map(\.normalizedHeight).max() ?? max(maxY - minY, 0)
            let combined = ordered.map(\.text).joined(separator: " ")
            let ranges = ordered.flatMap(\.utf16Ranges)
            let nonWS = ordered.reduce(0) { $0 + nonWhitespaceCount($1.text) }
            return VisualRow(
                items: ordered,
                minY: minY,
                maxY: maxY,
                midY: (minY + maxY) * 0.5,
                height: height,
                combinedText: combined,
                allRanges: ranges,
                nonWhitespaceCount: nonWS,
                gapToNextInward: nil
            )
        }

        for index in 0..<(rows.count - 1) {
            let gap: Double
            if edge == .top {
                gap = max(rows[index + 1].minY - rows[index].maxY, 0)
            } else {
                gap = max(rows[index].minY - rows[index + 1].maxY, 0)
            }
            rows[index].gapToNextInward = gap
        }
        return rows
    }

    private static func medianBodyLineHeight(from layouts: [PageLayout]) -> Double? {
        var heights: [Double] = []
        for layout in layouts {
            for row in layout.topRows.dropFirst() where row.height > 0.004 && row.height < 0.08 {
                heights.append(row.height)
            }
            for row in layout.bottomRows.dropFirst() where row.height > 0.004 && row.height < 0.08 {
                heights.append(row.height)
            }
        }
        guard !heights.isEmpty else { return nil }
        heights.sort()
        return heights[heights.count / 2]
    }

    private static func isInChromeBand(_ row: VisualRow, edge: Edge) -> Bool {
        edge == .top ? row.midY <= chromeBandFraction : row.midY >= 1.0 - chromeBandFraction
    }

    private static func isInTightTitleBand(midY: Double, edge: Edge) -> Bool {
        edge == .top ? midY <= 0.14 : midY >= 0.86
    }

    private static func isOversized(height: Double, bodyHeight: Double?, strictTitle: Bool = false) -> Bool {
        if height > absoluteMaxChromeHeight { return true }
        guard let bodyHeight else { return false }
        let factor = strictTitle ? 1.18 : 1.35
        return height > max(bodyHeight * factor, 0.025)
    }

    // MARK: - Signal 2: Cross-page repetition

    private static func detectRepeatedPatterns(
        layouts: [PageLayout],
        bodyHeight: Double?,
        isPageNumber: (_ text: String, _ edge: Edge, _ midY: Double, _ height: Double, _ gap: Double?, _ pageIndex: Int) -> Bool
    ) -> [RepeatedPatternKey: [EstablishedPattern]] {
        var buckets: [RepeatedPatternKey: [RepeatedOccurrence]] = [:]

        func record(text: String, edge: Edge, midY: Double, height: Double, pageIndex: Int, hasOther: Bool) {
            guard hasOther,
                  !isOversized(height: height, bodyHeight: bodyHeight),
                  let key = normalizeChromeKey(text) else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let endsSentence = endsWithSentencePunctuation(trimmed)
            buckets[RepeatedPatternKey(edge: edge, normalizedText: key), default: []].append(
                RepeatedOccurrence(
                    pageIndex: pageIndex,
                    midY: midY,
                    height: height,
                    hasOtherText: hasOther,
                    endsWithSentencePunctuation: endsSentence
                )
            )
        }

        for layout in layouts {
            for edge in [Edge.top, .bottom] {
                let rows = layout.rows(for: edge)
                guard let first = rows.first, isInChromeBand(first, edge: edge) else { continue }
                let firstOther = layout.hasOtherText(excluding: first.allRanges, textCount: first.nonWhitespaceCount)
                record(text: first.combinedText, edge: edge, midY: first.midY, height: first.height, pageIndex: layout.pageIndex, hasOther: firstOther)
                if first.items.count > 1 {
                    for item in first.items {
                        let itemOther = layout.hasOtherText(excluding: item.utf16Ranges, textCount: nonWhitespaceCount(item.text))
                        record(text: item.text, edge: edge, midY: item.normalizedMidY, height: item.normalizedHeight, pageIndex: layout.pageIndex, hasOther: itemOther)
                    }
                }
                // Allow a second chrome row when the outermost row is a page number (e.g. number above/below title).
                if rows.count > 1,
                   isPageNumber(first.combinedText, edge, first.midY, first.height, first.gapToNextInward, layout.pageIndex) {
                    let second = rows[1]
                    if isInChromeBand(second, edge: edge) {
                        let bothCount = first.nonWhitespaceCount + second.nonWhitespaceCount
                        let secondOther = layout.nonWhitespaceCount > bothCount
                        record(text: second.combinedText, edge: edge, midY: second.midY, height: second.height, pageIndex: layout.pageIndex, hasOther: secondOther)
                    }
                }
            }
        }

        var established: [RepeatedPatternKey: [EstablishedPattern]] = [:]
        for (key, occurrences) in buckets {
            guard occurrences.count >= 2 else { continue }
            // Cluster by vertical position (`midY` within `bandTolerance`).
            let sorted = occurrences.sorted { $0.midY < $1.midY }
            var clusters: [[RepeatedOccurrence]] = []
            for item in sorted {
                if let last = clusters.last, abs(item.midY - last[0].midY) <= bandTolerance {
                    clusters[clusters.count - 1].append(item)
                } else {
                    clusters.append([item])
                }
            }
            for cluster in clusters {
                let pages = Array(Set(cluster.map(\.pageIndex))).sorted()
                guard pages.count >= 2 else { continue }
                let qualifies: Bool
                if pages.count >= 3 {
                    qualifies = true
                } else {
                    // For a 2-page match (e.g. a short 4-page chapter with 2 recto pages), require
                    // proximity (gap <= 4 pages) and no trailing sentence punctuation.
                    let minGap = zip(pages, pages.dropFirst()).map { $1 - $0 }.min() ?? Int.max
                    let anySentenceEnd = cluster.contains(where: \.endsWithSentencePunctuation)
                    qualifies = minGap <= 4 && !anySentenceEnd
                }
                if qualifies {
                    let midYs = cluster.map(\.midY).sorted()
                    let heights = cluster.map(\.height).sorted()
                    established[key, default: []].append(
                        EstablishedPattern(midY: midYs[midYs.count / 2], height: heights[heights.count / 2])
                    )
                }
            }
        }
        return established
    }

    // MARK: - Signal 4: Established chrome slot

    private static func findEstablishedSlot(
        from matches: [EdgeMatch],
        bodyPageCount: Int
    ) -> EstablishedSlot? {
        let sorted = matches.sorted { $0.midY < $1.midY }
        var bestCluster: [EdgeMatch] = []
        for i in sorted.indices {
            let anchor = sorted[i].midY
            let cluster = sorted.filter { abs($0.midY - anchor) <= 0.025 }
            if cluster.count > bestCluster.count {
                bestCluster = cluster
            }
        }
        let distinctPages = Set(bestCluster.map(\.pageIndex)).count
        guard distinctPages >= 4,
              Double(distinctPages) / Double(max(bodyPageCount, 1)) >= 0.35 else {
            return nil
        }
        let midYs = bestCluster.map(\.midY).sorted()
        let heights = bestCluster.map(\.height).sorted()
        let bandY = midYs[midYs.count / 2]
        let bandHeight = heights[heights.count / 2]

        // Require evidence that the slot sits apart from body text.
        let gaps = bestCluster.compactMap(\.gap).sorted()
        if gaps.count > bestCluster.count / 2 {
            let medianGap = gaps[gaps.count / 2]
            if medianGap < bandHeight * 0.6 { return nil }
        }
        return EstablishedSlot(midY: bandY, height: bandHeight)
    }

    // MARK: - Page number recognition

    /// Classifies standalone page number strings (e.g. `260`, `- 260 -`, `Page 260`, `260 / 412`, `xiv`).
    static func isStandalonePageNumber(_ raw: String) -> Bool {
        pageNumberStrength(of: raw) != nil
    }

    private static func pageNumberStrength(of raw: String) -> PageNumberStrength? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }

        // 1. Bare Arabic numeral: 1...9999.
        if let value = parseArabicPageNumber(trimmed) {
            return value <= 999 ? .strong : .weak
        }

        // 2. Bare Roman numeral: i...cc (case-uniform).
        if let roman = parseRomanPageNumber(trimmed) {
            return roman.count >= 2 ? .strong : .weak
        }

        // 3. Decorated Arabic or Roman numeral: - 260 -, [260], (260), · 260 ·, | 260 |, 260 |, | 260.
        let stripped = stripPageNumberFraming(trimmed)
        if stripped != trimmed, !stripped.isEmpty {
            if parseArabicPageNumber(stripped) != nil {
                return .strong
            }
            if let roman = parseRomanPageNumber(stripped) {
                return roman.count >= 2 ? .strong : .weak
            }
        }

        // 4. Labeled page numbers: "Page 260", "p. 260", "260 / 412", "Page 260 of 412", "第 260 页".
        if isLabeledPageNumber(trimmed) {
            return .strong
        }

        // 5. Section-prefixed page numbers: "3-12", "A-4", "B-14".
        if isSectionPrefixedPageNumber(trimmed) {
            return .weak
        }

        return nil
    }

    private static func isFourDigitArabic(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = parseArabicPageNumber(trimmed) else { return false }
        return value >= 1000
    }

    private static func parseArabicPageNumber(_ text: String) -> Int? {
        guard (1...4).contains(text.count),
              text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text),
              (1...9999).contains(value) else {
            return nil
        }
        return value
    }

    /// Strict canonical Roman numeral in `1...399`, requiring uniform case (`xiv` or `XIV`, never `Xiv`).
    private static func parseRomanPageNumber(_ text: String) -> String? {
        guard (1...9).contains(text.count) else { return nil }
        let allLower = text.allSatisfy { $0.isASCII && $0.isLowercase }
        let allUpper = text.allSatisfy { $0.isASCII && $0.isUppercase }
        guard allLower || allUpper else { return nil }
        let lower = text.lowercased()
        guard let value = romanValue(lower), (1...399).contains(value) else { return nil }
        // Require canonical spelling so random letter combos like "iiiv" or "xlx" are rejected.
        return toCanonicalRoman(value) == lower ? lower : nil
    }

    private static func romanValue(_ lower: String) -> Int? {
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        var total = 0
        var prev = 0
        for ch in lower.reversed() {
            guard let v = values[ch] else { return nil }
            if v < prev { total -= v } else { total += v }
            prev = v
        }
        return total > 0 ? total : nil
    }

    private static func toCanonicalRoman(_ number: Int) -> String {
        let table: [(Int, String)] = [
            (100, "c"), (90, "xc"), (50, "l"), (40, "xl"),
            (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
        ]
        var n = number
        var out = ""
        for (v, sym) in table {
            while n >= v { out += sym; n -= v }
        }
        return out
    }

    private static let framingChars: Set<Character> = [
        "-", "–", "—", "·", "•", "|", "[", "]", "(", ")", "~", "‹", "›", "«", "»", "▪", "♦",
    ]

    private static func stripPageNumberFraming(_ text: String) -> String {
        var chars = Array(text)
        while let first = chars.first, first.isWhitespace || framingChars.contains(first) {
            chars.removeFirst()
        }
        while let last = chars.last, last.isWhitespace || framingChars.contains(last) {
            chars.removeLast()
        }
        return String(chars)
    }

    private static let pageLabels: Set<String> = [
        "page", "p.", "p", "pg.", "pg", "pp.", "pp", "pág.", "pág", "pag.", "pag", "seite", "s.",
    ]

    private static func isLabeledPageNumber(_ text: String) -> Bool {
        // CJK: "第 260 页", "第260頁", "260 页"
        if text.hasSuffix("页") || text.hasSuffix("頁") {
            var body = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("第") {
                body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if parseArabicPageNumber(body) != nil { return true }
        }

        let lower = text.lowercased()
        // Normalize "260/412" -> "260 / 412".
        let spaced = lower.replacingOccurrences(of: "/", with: " / ")
        let tokens = spaced.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return false }

        // "page 260" / "p. xiv"
        if tokens.count == 2, pageLabels.contains(tokens[0]) {
            return parseArabicPageNumber(tokens[1]) != nil || parseRomanPageNumber(tokens[1]) != nil
        }
        // "260 / 412" or "260 of 412"
        if tokens.count == 3, (tokens[1] == "/" || tokens[1] == "of"),
           let current = parseArabicPageNumber(tokens[0]),
           let total = parseArabicPageNumber(tokens[2]),
           total >= 2, current <= total {
            return true
        }
        // "page 260 of 412" or "page 260 / 412"
        if tokens.count == 4, pageLabels.contains(tokens[0]),
           (tokens[2] == "/" || tokens[2] == "of"),
           let current = parseArabicPageNumber(tokens[1]),
           let total = parseArabicPageNumber(tokens[3]),
           total >= 2, current <= total {
            return true
        }
        return false
    }

    private static func isSectionPrefixedPageNumber(_ text: String) -> Bool {
        let separators: [Character] = ["-", "–"]
        for sep in separators {
            let parts = text.split(separator: sep, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let left = String(parts[0])
            let right = String(parts[1])
            let validLeft = ((1...2).contains(left.count) && left.allSatisfy { $0.isASCII && $0.isLetter })
                || ((1...2).contains(left.count) && left.allSatisfy { $0.isASCII && $0.isNumber })
            if validLeft, parseArabicPageNumber(right) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - Chrome text & title normalization

    private static let edgeSeparators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "|·•—–-:/~▪♦§"))

    /// Structural words before a trailing number that mean the number is a heading label
    /// (`Chapter 1`, `Section 2`), NOT a page number tacked onto a running header.
    private static let structuralPrefixes: Set<String> = [
        "chapter", "ch", "ch.", "section", "sec", "sec.", "part", "appendix", "unit", "lesson",
        "act", "scene", "book", "volume", "vol", "vol.", "figure", "fig", "fig.", "table",
        "exercise", "problem", "question", "step", "article", "lecture", "week", "day", "module",
        "no", "no.", "number", "phase", "stage", "level", "grade", "version",
    ]

    /// Normalizes a running header/footer candidate for cross-page comparison by stripping
    /// leading/trailing page numbers and edge separators while keeping interior numbers intact.
    static func normalizeChromeKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= maxChromeCharacters,
              wordCount(trimmed) <= maxChromeWords else {
            return nil
        }

        var working = trimmed.trimmingCharacters(in: edgeSeparators)
        var tokens = working.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }

        // Strip leading "Page N" or bare page number if text remains after it.
        if tokens.count >= 3, pageLabels.contains(tokens[0].lowercased()),
           isEdgeNumberToken(tokens[1]) {
            tokens.removeFirst(2)
        } else if tokens.count >= 2, isEdgeNumberToken(tokens[0]) {
            tokens.removeFirst()
        }
        while let first = tokens.first, first.trimmingCharacters(in: edgeSeparators).isEmpty {
            tokens.removeFirst()
        }

        // Strip trailing "Page N" or bare page number (when not preceded by a structural label).
        if tokens.count >= 3,
           pageLabels.contains(tokens[tokens.count - 2].lowercased()),
           isEdgeNumberToken(tokens[tokens.count - 1]) {
            tokens.removeLast(2)
        } else if tokens.count >= 2,
                  isEdgeNumberToken(tokens[tokens.count - 1]),
                  !structuralPrefixes.contains(tokens[tokens.count - 2].lowercased()) {
            tokens.removeLast()
        }
        while let last = tokens.last, last.trimmingCharacters(in: edgeSeparators).isEmpty {
            tokens.removeLast()
        }

        working = tokens.joined(separator: " ")
            .trimmingCharacters(in: edgeSeparators)
            .lowercased()

        // Collapse whitespace and check it still carries real letters (not just digits/symbols).
        let normalized = working.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard normalized.count >= 2, normalized.contains(where: \.isLetter) else {
            return nil
        }
        return normalized
    }

    private static func hasAttachedEdgePageNumber(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: edgeSeparators)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 2 else { return false }
        if isEdgeNumberToken(tokens[0]) { return true }
        if tokens.count >= 3, pageLabels.contains(tokens[0].lowercased()), isEdgeNumberToken(tokens[1]) { return true }
        if tokens.count >= 3, pageLabels.contains(tokens[tokens.count - 2].lowercased()), isEdgeNumberToken(tokens[tokens.count - 1]) { return true }
        if isEdgeNumberToken(tokens[tokens.count - 1]), !structuralPrefixes.contains(tokens[tokens.count - 2].lowercased()) { return true }
        return false
    }

    private static func isEdgeNumberToken(_ token: String) -> Bool {
        let stripped = stripPageNumberFraming(token)
        guard !stripped.isEmpty else { return false }
        if parseArabicPageNumber(stripped) != nil { return true }
        if let roman = parseRomanPageNumber(stripped), roman.count >= 2 { return true }
        return false
    }

    private static func buildTitleKeys(from titles: [String]) -> Set<String> {
        var keys = Set<String>()
        for raw in titles {
            addTitleVariants(raw, into: &keys)
        }
        return keys
    }

    private static func buildOutlineKeys(from title: String) -> Set<String> {
        var keys = Set<String>()
        addTitleVariants(title, into: &keys)
        // Strip leading chapter/section prefix like "Chapter 10: The Multiverse" or "10. The Multiverse".
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count >= 2 {
            var rest = tokens
            let firstClean = rest[0].trimmingCharacters(in: CharacterSet(charactersIn: ".:—–-"))
            if structuralPrefixes.contains(firstClean.lowercased()), rest.count >= 3 {
                let secondClean = rest[1].trimmingCharacters(in: CharacterSet(charactersIn: ".:—–-"))
                if parseArabicPageNumber(secondClean) != nil || parseRomanPageNumber(secondClean) != nil {
                    rest.removeFirst(2)
                    addTitleVariants(rest.joined(separator: " "), into: &keys)
                }
            } else if parseArabicPageNumber(firstClean) != nil || parseRomanPageNumber(firstClean) != nil {
                rest.removeFirst()
                addTitleVariants(rest.joined(separator: " "), into: &keys)
            }
        }
        return keys
    }

    private static func addTitleVariants(_ raw: String, into keys: inout Set<String>) {
        if let full = normalizeTitleKey(raw) {
            keys.insert(full)
        }
        // Also accept main title before subtitle separator (":", " — ", " - ").
        for separator in [":", " — ", " – ", " - "] {
            if let range = raw.range(of: separator) {
                let prefix = String(raw[..<range.lowerBound])
                if let main = normalizeTitleKey(prefix), main.count >= 4 {
                    keys.insert(main)
                }
            }
        }
    }

    private static func normalizeTitleKey(_ raw: String) -> String? {
        let cleaned = raw
            .trimmingCharacters(in: edgeSeparators)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard cleaned.count >= 2, cleaned.contains(where: \.isLetter) else { return nil }
        return cleaned
    }

    // MARK: - Small helpers

    private static func nonWhitespaceCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.properties.isWhitespace ? 0 : 1) }
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        if last == "!" || last == "?" { return true }
        guard last == "." else { return false }
        // Allow abbreviations like "Inc.", "Jr.", "Vol.", "al."
        let lastWord = text.split(whereSeparator: \.isWhitespace).last.map { String($0.dropLast()).lowercased() } ?? ""
        let abbrevs: Set<String> = ["inc", "ltd", "co", "jr", "sr", "al", "etc", "vol", "no", "ed", "eds", "st", "dr", "mr", "mrs", "ms", "prof"]
        return !abbrevs.contains(lastWord)
    }

    private static func mergeRanges(_ ranges: [TTSUTF16Range], limit: Int) -> [TTSUTF16Range] {
        let clamped = ranges.compactMap { range -> TTSUTF16Range? in
            let start = max(range.location, 0)
            let end = min(range.end, limit)
            return end > start ? TTSUTF16Range(location: start, length: end - start) : nil
        }.sorted { ($0.location, $0.length) < ($1.location, $1.length) }

        var merged: [TTSUTF16Range] = []
        for range in clamped {
            if let last = merged.last, range.location <= last.end {
                let newEnd = max(last.end, range.end)
                merged[merged.count - 1] = TTSUTF16Range(location: last.location, length: newEnd - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
