import AppKit
import PDFKit
import ReaderCore

extension PDFContainerViewController {
    var hasActiveSelection: Bool {
        pdfView.currentSelection?.string?.contains { !$0.isWhitespace } ?? false
    }

    func captureSelection(showBar: Bool = true) {
        guard let selection = pdfView.currentSelection, let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines).nativeUTF8Copy, !text.isEmpty else {
            session.selection = nil
            return
        }
        let page = selection.pages.first
        let pageNumber = page.flatMap { pdfView.document?.index(for: $0) }.map { $0 + 1 }
        let pageText = (page?.string ?? "").nativeUTF8Copy
        let span = SentenceSpan.sentence(containing: text, in: pageText)
        var rects: [[Double]] = []
        if let page {
            for line in selection.selectionsByLine() {
                let bounds = line.bounds(for: page)
                rects.append([bounds.minX, bounds.minY, bounds.maxX, bounds.maxY])
            }
        }
        session.selection = SelectionContext(
            text: text,
            page: pageNumber,
            section: session.sectionTitle,
            prefix: span?.prefix ?? "",
            suffix: span?.suffix ?? "",
            sentence: span?.sentence ?? text,
            rects: rects,
            ttsStart: ttsPosition(of: selection)
        )
        if showBar, session.settings.showSelectionBar, let union = selectionBounds(of: pdfView.currentSelection) {
            (view.window?.windowController as? ReaderWindowController)?.showSelectionBar(relativeTo: union, in: pdfView)
        }
    }

    private func selectionBounds(of selection: PDFSelection?) -> NSRect? {
        guard let selection else { return nil }
        var union: NSRect?
        for line in selection.selectionsByLine() {
            guard let page = line.pages.first else { continue }
            let converted = pdfView.convert(line.bounds(for: page), from: page)
            guard converted.width > 0, converted.height > 0 else { continue }
            union = union.map { $0.union(converted) } ?? converted
        }
        return union
    }

    @discardableResult
    func dismissLookupIfShown() -> Bool {
        lookupPopover.dismissIfShown(session: session)
    }

    func showLookup() {
        var anchorRect: NSRect?
        if let sel = pdfView.currentSelection, let page = sel.pages.first ?? pdfView.currentPage {
            anchorRect = pdfView.convert(sel.bounds(for: page), from: page)
        }
        lookupPopover.show(session: session, relativeTo: anchorRect, of: pdfView) { [weak self] in
            self?.refreshAnnotations()
        }
    }
}
