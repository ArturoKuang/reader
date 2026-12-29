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
        let start = ttsPosition(of: selection)
        let span = SentenceSpan.sentence(containing: text, in: pageText, atUTF16Offset: start?.utf16Offset)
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
            ttsStart: start
        )
        if showBar { (view.window?.windowController as? ReaderWindowController)?.offerHelp(in: self) }
    }
}
