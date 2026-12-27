import AppKit
import PDFKit
import ReaderCore
import SwiftUI

struct PageThumb: NSViewRepresentable {
    var document: PDFDocument
    /// Stable across reloads of the same book, such as its fingerprint.
    var documentID: String
    var index: Int

    func makeNSView(context: Context) -> ThumbView { ThumbView() }
    func updateNSView(_ view: ThumbView, context: Context) {
        view.show(document.page(at: index), documentID: documentID, index: index)
    }
}

final class ThumbView: NSView {
    private var page: PDFPage?
    private var documentID = ""
    private var index = 0
    /// The image on screen, kept only while the view is in a window.
    private var cached: NSImage?
    private var cachedKey: String?
    private var ticket: ThumbnailRenderer.Ticket?
    private var requestedKey: String?

    func show(_ page: PDFPage?, documentID: String, index: Int) {
        if documentID != self.documentID || index != self.index {
            releaseImage()
        }
        self.page = page
        self.documentID = documentID
        self.index = index
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            releaseImage()
        } else {
            needsDisplay = true
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private func releaseImage() {
        cancelRequest()
        cached = nil
        cachedKey = nil
    }

    private func cancelRequest() {
        if let ticket { ThumbnailRenderer.shared.cancel(ticket) }
        ticket = nil
        requestedKey = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        guard let page else { return }
        let pageBox = page.bounds(for: .mediaBox)
        guard pageBox.width > 0, pageBox.height > 0 else { return }
        let quarterTurned = abs(page.rotation) % 180 == 90
        let aspect = quarterTurned ? pageBox.height / pageBox.width : pageBox.width / pageBox.height
        var target = bounds.insetBy(dx: 4, dy: 4)
        guard target.width > 0, target.height > 0 else { return }
        if target.width / target.height > aspect {
            let width = target.height * aspect
            target.origin.x += (target.width - width) / 2
            target.size.width = width
        } else {
            let height = target.width / aspect
            target.origin.y += (target.height - height) / 2
            target.size.height = height
        }
        let spec = ThumbnailSpec(
            documentID: documentID, pageIndex: index, rotation: page.rotation,
            pointWidth: Double(target.width), pointHeight: Double(target.height),
            scale: Double(window?.backingScaleFactor ?? 2)
        )
        let key = spec.cacheKey
        if cachedKey != key {
            if let stored = ThumbnailRenderer.shared.cachedImage(for: key) {
                cancelRequest()
                cached = stored
                cachedKey = key
            } else if window != nil {
                requestRender(page, spec: spec)
            }
        }
        // While a new size renders, the previous one is scaled into place.
        cached?.draw(in: target)
    }

    private func requestRender(_ page: PDFPage, spec: ThumbnailSpec) {
        let key = spec.cacheKey
        guard requestedKey != key else { return }
        cancelRequest()
        requestedKey = key
        // A page only holds its document weakly, and cannot draw without it.
        let document = page.document
        ticket = ThumbnailRenderer.shared.request(key: key, cost: spec.byteCost, render: {
            withExtendedLifetime(document) {
                page.thumbnail(of: NSSize(width: spec.pixelWidth, height: spec.pixelHeight), for: .mediaBox)
            }
        }, completion: { [weak self] image in
            guard let self, self.requestedKey == key else { return }
            self.ticket = nil
            // A failed render keeps `requestedKey`, so drawing does not retry it in a loop.
            guard let image else { return }
            self.requestedKey = nil
            self.cached = image
            self.cachedKey = key
            self.needsDisplay = true
        })
    }
}

struct ContactSheetView: View {
    var document: PDFDocument
    @ObservedObject var session: ReaderSession
    var select: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                ForEach(0..<document.pageCount, id: \.self) { index in
                    VStack {
                        PageThumb(document: document, documentID: session.fingerprint, index: index)
                            .aspectRatio(pageAspect(index), contentMode: .fit)
                            .frame(height: 180)
                        Text("\(index + 1)").font(.caption)
                    }
                    .onTapGesture { select(index + 1) }
                }
            }
            .padding(20)
        }
        .background(Paper.canvas)
    }

    private func pageAspect(_ index: Int) -> CGFloat {
        let box = document.page(at: index)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        return box.width / max(box.height, 1)
    }
}

struct WebContactSheet: View {
    @ObservedObject var session: ReaderSession
    var select: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180))], spacing: 12) {
                ForEach(Array(session.webThumbnailTitles.enumerated()), id: \.offset) { index, title in
                    Button { select(index) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Paper.kicker("Section \(index + 1)")
                            Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Paper.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
                        .padding(14)
                        .background(Paper.sheet, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Paper.line, lineWidth: 0.75))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .background(Paper.canvas)
    }
}
