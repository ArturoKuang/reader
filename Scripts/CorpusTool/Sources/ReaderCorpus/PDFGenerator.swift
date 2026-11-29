import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport

// Fixed object numbers, byte offsets, and base-14 fonts keep PDF output byte-identical across
// machines and macOS versions (no Quartz CreationDate, random /ID, or OS-version /Producer).
private final class PDFObjects {
    var objects: [Data] = []

    func reserve() -> Int {
        objects.append(Data())
        return objects.count
    }

    func set(_ id: Int, _ value: String) {
        objects[id - 1] = bytes(value)
    }

    func stream(_ id: Int, _ payload: Data, fields: String = "") {
        let extra = fields.isEmpty ? "" : " " + fields
        objects[id - 1] = bytes("<< /Length \(payload.count)\(extra) >>\nstream\n")
            + payload + bytes("\nendstream")
    }

    func finish(trailer: String = "") -> Data {
        var output = bytes("%PDF-1.4\n")
        var offsets: [Int] = []
        offsets.reserveCapacity(objects.count)
        for (index, object) in objects.enumerated() {
            offsets.append(output.count)
            output += bytes("\(index + 1) 0 obj\n") + object + bytes("\nendobj\n")
        }
        let xref = output.count
        output += bytes("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets {
            output += bytes(String(format: "%010d 00000 n \n", offset))
        }
        let extraTrailer = trailer.isEmpty ? "" : " " + trailer
        output += bytes("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(extraTrailer) >>\nstartxref\n\(xref)\n%%EOF\n")
        return output
    }
}

private func pdfEscape(_ text: String) -> String {
    text
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "(", with: "\\(")
        .replacingOccurrences(of: ")", with: "\\)")
}

private func pdfTextLines(_ lines: [String], startY: Int = 540, leading: Int = 18) -> String {
    var ops = "BT /F1 12 Tf 48 \(startY) Td\n"
    for (index, line) in lines.enumerated() {
        if index > 0 { ops += "0 -\(leading) Td\n" }
        ops += "(\(pdfEscape(line))) Tj\n"
    }
    ops += "ET\n"
    return ops
}

// Standard PDF security handler, revision 2 (RC4-40) with deterministic document ID.
private struct PasswordFixture {
    static let pad: [UInt8] = [
        0x28, 0xbf, 0x4e, 0x5e, 0x4e, 0x75, 0x8a, 0x41, 0x64, 0x00, 0x4e, 0x56, 0xff, 0xfa, 0x01, 0x08,
        0x2e, 0x2e, 0x00, 0xb6, 0xd0, 0x68, 0x3e, 0x80, 0x2f, 0x0c, 0xa9, 0xfe, 0x64, 0x53, 0x69, 0x7a,
    ]
    let documentID = Array("Reader fixture S".utf8)
    let key: [UInt8]
    let dictionary: String

    static func md5(_ data: [UInt8]) -> [UInt8] { Array(Insecure.MD5.hash(data: Data(data))) }
    static func hex(_ data: [UInt8]) -> String { data.map { String(format: "%02x", $0) }.joined() }
    static func padded(_ value: String) -> [UInt8] { Array((Array(value.utf8) + pad).prefix(32)) }

    static func rc4(_ data: [UInt8], key: [UInt8]) -> [UInt8] {
        var s = Array(UInt8.min...UInt8.max)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(key[i % key.count])) & 255
            s.swapAt(i, j)
        }
        var i = 0
        j = 0
        return data.map { value in
            i = (i + 1) & 255
            j = (j + Int(s[i])) & 255
            s.swapAt(i, j)
            return value ^ s[(Int(s[i]) + Int(s[j])) & 255]
        }
    }

    init(userPassword: String) {
        let user = Self.padded(userPassword)
        let ownerKey = Array(Self.md5(Self.padded("fixture-owner")).prefix(5))
        let owner = Self.rc4(user, key: ownerKey)
        key = Array(Self.md5(user + owner + [0xfc, 0xff, 0xff, 0xff] + documentID).prefix(5))
        let u = Self.rc4(Self.pad, key: key)
        dictionary = "<< /Filter /Standard /V 1 /R 2 /O <\(Self.hex(owner))> /U <\(Self.hex(u))> /P -4 >>"
    }

    func encrypt(_ data: Data, object: Int) -> Data {
        let suffix: [UInt8] = [
            UInt8(object & 255),
            UInt8((object >> 8) & 255),
            UInt8((object >> 16) & 255),
            0, 0,
        ]
        let objectKey = Array(Self.md5(key + suffix).prefix(key.count + 5))
        return Data(Self.rc4(Array(data), key: objectKey))
    }
}

/// Renders a deterministic grayscale scanned-page image via CoreGraphics.
private func renderGrayscaleScan(pageIndex: Int, width: Int = 96, height: Int = 64) throws -> Data {
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
        throw Failure("Could not create CoreGraphics grayscale bitmap context")
    }
    ctx.setShouldAntialias(false)
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(gray: 0, alpha: 1)
    for row in 0..<7 {
        let inset = ((row + pageIndex) % 3) * 9
        ctx.fill(CGRect(x: 8, y: 8 + row * 7, width: 76 - inset, height: 2))
    }
    guard let memory = ctx.data else {
        throw Failure("Could not read CoreGraphics bitmap memory")
    }
    return Data(bytes: memory, count: width * height)
}

/// Renders a deterministic RGB image plate via CoreGraphics for the 300 MB image-heavy tier L PDF.
private func renderRGBPlate(pageIndex: Int, width: Int, height: Int) throws -> Data {
    let bytesPerRow = width * 4
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw Failure("Could not create CoreGraphics RGB bitmap context")
    }
    ctx.setShouldAntialias(false)
    let bg = CGFloat(0.92 - Double(pageIndex % 5) * 0.02)
    ctx.setFillColor(red: bg, green: bg, blue: 0.96, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 0.15, green: 0.25, blue: 0.45, alpha: 1)
    for band in 0..<12 {
        let y = 40 + band * (height / 14)
        let w = width - 160 - ((band + pageIndex) % 5) * 80
        ctx.fill(CGRect(x: 80, y: y, width: w, height: 18))
    }
    guard let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        throw Failure("Could not access CoreGraphics RGB buffer")
    }
    // Strip the unused alpha channel into packed 3-byte RGB samples for PDF /DeviceRGB.
    let pixelCount = width * height
    var rgb = Data(count: pixelCount * 3)
    rgb.withUnsafeMutableBytes { dstRaw in
        guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
        for idx in 0..<pixelCount {
            let s = idx * 4
            let d = idx * 3
            dst[d] = raw[s]
            dst[d + 1] = raw[s + 1]
            dst[d + 2] = raw[s + 2]
        }
    }
    return rgb
}

private func extractPDFOutline(_ root: PDFOutline?) -> [CorpusTOCEntry] {
    guard let root else { return [] }
    var entries: [CorpusTOCEntry] = []
    func walk(_ node: PDFOutline, depth: Int) {
        for index in 0..<node.numberOfChildren {
            guard let child = node.child(at: index) else { continue }
            if let label = child.label, !label.isEmpty {
                entries.append(CorpusTOCEntry(label, depth: depth))
            }
            walk(child, depth: depth + 1)
        }
    }
    walk(root, depth: 0)
    return entries
}

func pdfTextPages(from document: PDFDocument) -> [String] {
    (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
}

func pdfTextCorpus(from document: PDFDocument) -> TextCorpus {
    TextCorpus(slices: (0..<document.pageCount).map { index in
        TextSlice(page: index + 1, text: document.page(at: index)?.string ?? "")
    })
}

private func buildText10pPDF(edition2: Bool) -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let pageCount = edition2 ? 11 : 10
    let pages = (0..<pageCount).map { _ in table.reserve() }

    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count \(pageCount) /Kids [\(pages.map { "\($0) 0 R" }.joined(separator: " "))] >>")

    let outline = table.reserve()
    let ch1 = table.reserve()
    let ch2 = table.reserve()
    let ch2Page = edition2 ? pages[6] : pages[5]
    table.set(outline, "<< /Type /Outlines /First \(ch1) 0 R /Last \(ch2) 0 R /Count 2 >>")
    table.set(ch1, "<< /Title (Chapter 1) /Parent \(outline) 0 R /Next \(ch2) 0 R /Dest [\(pages[0]) 0 R /Fit] >>")
    table.set(ch2, "<< /Title (Chapter 2) /Parent \(outline) 0 R /Prev \(ch1) 0 R /Dest [\(ch2Page) 0 R /Fit] >>")
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R /Outlines \(outline) 0 R /PageMode /UseOutlines >>")

    let resources = "<< /Font << /F1 \(font) 0 R >> >>"
    for (index, pageObj) in pages.enumerated() {
        let streamObj = table.reserve()
        table.set(pageObj, "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 420 600] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R >>")
        let lines: [String]
        if !edition2 {
            switch index {
            case 2:
                lines = [
                    "Field journal page 3.",
                    "The quick brown fox jumps over the lazy dog.",
                ]
            case 4:
                lines = [
                    "Field journal page 5.",
                    "From the jetty the harbor beacon blinked twice.",
                ]
            case 7:
                lines = [
                    "Field journal page 8.",
                    "Inside the oak box a copper compass pointed north.",
                ]
            default:
                lines = ["Field journal page \(index + 1)."]
            }
        } else {
            switch index {
            case 0:
                lines = [
                    "Preface to the revised edition.",
                    "A new tide table precedes the original chapters.",
                ]
            case 3:
                lines = [
                    "Field journal page 4.",
                    "The quick brown fox jumps over the lazy dog.",
                ]
            case 5:
                lines = [
                    "Field journal page 6.",
                    "Near the breakwater a harbor beacon shone steadily.",
                ]
            case 8:
                lines = [
                    "Field journal page 9.",
                    "Inside the oak box a brass barometer rested quietly.",
                ]
            default:
                lines = ["Revised field journal page \(index + 1)."]
            }
        }
        table.stream(streamObj, bytes(pdfTextLines(lines)))
    }
    let docID = edition2 ? "7265616465722d746578742d76323030" : "7265616465722d746578742d76313030"
    return table.finish(trailer: "/ID [<\(docID)> <\(docID)>]")
}

private func buildScannedPDF() throws -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let pages = [table.reserve(), table.reserve()]
    table.set(tree, "<< /Type /Pages /Count 2 /Kids [\(pages[0]) 0 R \(pages[1]) 0 R] >>")
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")

    for (index, pageObj) in pages.enumerated() {
        let imageObj = table.reserve()
        let streamObj = table.reserve()
        let pixels = try renderGrayscaleScan(pageIndex: index)
        table.stream(
            imageObj,
            pixels,
            fields: "/Type /XObject /Subtype /Image /Width 96 /Height 64 /ColorSpace /DeviceGray /BitsPerComponent 8"
        )
        let resources = "<< /XObject << /Scan\(index) \(imageObj) 0 R >> >>"
        table.set(pageObj, "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 420 600] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R >>")
        table.stream(streamObj, bytes("q 288 0 0 192 48 220 cm /Scan\(index) Do Q\n"))
    }
    return table.finish()
}

private func buildMixedRotationPDF() -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let specs: [(size: [Int], rotate: Int, line: String)] = [
        ([360, 540], 90, "Quarter turn holds the coastal meridian steady."),
        ([500, 340], 180, "Inverted sheet lists the afternoon soundings."),
        ([420, 600], 270, "Final bearing closes the harbor loop."),
    ]
    let pages = specs.map { _ in table.reserve() }
    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count \(specs.count) /Kids [\(pages.map { "\($0) 0 R" }.joined(separator: " "))] >>")
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
    let resources = "<< /Font << /F1 \(font) 0 R >> >>"

    for (index, spec) in specs.enumerated() {
        let streamObj = table.reserve()
        table.set(
            pages[index],
            "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 \(spec.size[0]) \(spec.size[1])] /Rotate \(spec.rotate) /Resources \(resources) /Contents \(streamObj) 0 R >>"
        )
        table.stream(streamObj, bytes(pdfTextLines([spec.line], startY: 220)))
    }
    return table.finish()
}

private func buildPasswordPDF(password: String) -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let pages = [table.reserve(), table.reserve()]
    let lock = PasswordFixture(userPassword: password)
    let encryptObj = table.reserve()

    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count 2 /Kids [\(pages[0]) 0 R \(pages[1]) 0 R] >>")
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
    table.set(encryptObj, lock.dictionary)
    let resources = "<< /Font << /F1 \(font) 0 R >> >>"

    let texts = [
        ["Locked ledger page 1.", "The sealed vault holds the amber astrolabe safely."],
        ["Locked ledger page 2.", "Verification key recorded in the margin."],
    ]
    for (index, pageObj) in pages.enumerated() {
        let streamObj = table.reserve()
        table.set(pageObj, "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 420 600] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R >>")
        let plain = bytes(pdfTextLines(texts[index]))
        table.stream(streamObj, lock.encrypt(plain, object: streamObj))
    }
    let idHex = PasswordFixture.hex(lock.documentID)
    return table.finish(trailer: "/Encrypt \(encryptObj) 0 R /ID [<\(idHex)> <\(idHex)>]")
}

private func buildFormPDF() -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let page = table.reserve()
    let streamObj = table.reserve()
    let textWidget = table.reserve()
    let checkWidget = table.reserve()
    let choiceWidget = table.reserve()

    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count 1 /Kids [\(page) 0 R] >>")
    let resources = "<< /Font << /F1 \(font) 0 R >> >>"
    table.set(
        catalog,
        "<< /Type /Catalog /Pages \(tree) 0 R /AcroForm << /Fields [\(textWidget) 0 R \(checkWidget) 0 R \(choiceWidget) 0 R] /DR \(resources) /DA (/F1 12 Tf 0 g) /NeedAppearances true >> >>"
    )
    table.set(
        textWidget,
        "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Observer) /V (Ada) /Rect [48 420 220 444] /P \(page) 0 R /F 4 >>"
    )
    table.set(
        checkWidget,
        "<< /Type /Annot /Subtype /Widget /FT /Btn /T (Verified) /V /Yes /AS /Yes /Rect [48 380 68 400] /P \(page) 0 R /F 4 >>"
    )
    table.set(
        choiceWidget,
        "<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (Station) /Opt [(North) (South) (East)] /V (North) /Rect [48 330 220 354] /P \(page) 0 R /F 4 >>"
    )
    table.set(
        page,
        "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 420 600] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R /Annots [\(textWidget) 0 R \(checkWidget) 0 R \(choiceWidget) 0 R] >>"
    )
    table.stream(streamObj, bytes(pdfTextLines([
        "Survey intake sheet.",
        "Complete the station logbook before low tide.",
    ])))
    return table.finish()
}

private func buildOutlinePDF() -> Data {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let pages = (0..<6).map { _ in table.reserve() }
    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count 6 /Kids [\(pages.map { "\($0) 0 R" }.joined(separator: " "))] >>")

    let outline = table.reserve()
    let ch1 = table.reserve()
    let s11 = table.reserve()
    let s12 = table.reserve()
    let ch2 = table.reserve()
    let s21 = table.reserve()

    table.set(outline, "<< /Type /Outlines /First \(ch1) 0 R /Last \(ch2) 0 R /Count 5 >>")
    table.set(ch1, "<< /Title (Chapter 1) /Parent \(outline) 0 R /Next \(ch2) 0 R /First \(s11) 0 R /Last \(s12) 0 R /Count 2 /Dest [\(pages[0]) 0 R /Fit] >>")
    table.set(s11, "<< /Title (Section 1.1) /Parent \(ch1) 0 R /Next \(s12) 0 R /Dest [\(pages[1]) 0 R /Fit] >>")
    table.set(s12, "<< /Title (Section 1.2) /Parent \(ch1) 0 R /Prev \(s11) 0 R /Dest [\(pages[2]) 0 R /Fit] >>")
    table.set(ch2, "<< /Title (Chapter 2) /Parent \(outline) 0 R /Prev \(ch1) 0 R /First \(s21) 0 R /Last \(s21) 0 R /Count 1 /Dest [\(pages[3]) 0 R /Fit] >>")
    table.set(s21, "<< /Title (Section 2.1) /Parent \(ch2) 0 R /Dest [\(pages[4]) 0 R /Fit] >>")
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R /Outlines \(outline) 0 R /PageMode /UseOutlines >>")

    let resources = "<< /Font << /F1 \(font) 0 R >> >>"
    let pageLines = [
        ["Chapter 1 overview.", "The nested chart index begins at the north pier."],
        ["Section 1.1 details.", "Depth readings follow the silver sounding line closely."],
        ["Section 1.2 details.", "Drift observations cross the outer shoal."],
        ["Chapter 2 overview.", "Evening winds shift toward the western channel."],
        ["Section 2.1 details.", "Lantern signals confirm safe anchorage."],
        ["Appendix notes.", "End of outline specimen."],
    ]
    for (index, pageObj) in pages.enumerated() {
        let streamObj = table.reserve()
        table.set(pageObj, "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 420 600] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R >>")
        table.stream(streamObj, bytes(pdfTextLines(pageLines[index])))
    }
    return table.finish()
}

private func buildBrokenXrefPDF() -> Data {
    bytes("""
    %PDF-1.4
    1 0 obj
    << /Type /Catalog /Pages 2 0 R >>
    endobj
    xref
    0 2
    9999999999 00000 n
    trailer
    << /Size 2 /Root 1 0 R >>
    startxref
    999999
    %%EOF
    """)
}

@discardableResult
func addPDFs(_ builder: CorpusBuilder) throws -> Data {
    // 1. text-10p (primary 10-page PDF with outline + 3 unique quotes + newEdition)
    let text10p = buildText10pPDF(edition2: false)
    guard let doc10 = PDFDocument(data: text10p) else { throw Failure("pdf-text-10p: PDFKit rejected PDF") }
    let text10Quotes = [
        CorpusQuote(page: 3, quote: "brown fox", prefix: "The quick ", suffix: " jumps"),
        CorpusQuote(page: 5, quote: "harbor beacon", prefix: "From the jetty the ", suffix: " blinked twice."),
        CorpusQuote(page: 8, quote: "copper compass", prefix: "Inside the oak box a ", suffix: " pointed north."),
    ]
    let text10Expect = CorpusExpectations(
        opens: true,
        pages: 10,
        toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2")],
        text: [CorpusTextCheck(page: 3, contains: "The quick brown fox")],
        quotes: text10Quotes
    )
    try validateExpectations(
        text10Expect,
        pages: pdfTextPages(from: doc10),
        toc: extractPDFOutline(doc10.outlineRoot),
        compareTOCDepth: true,
        id: "pdf-text-10p"
    )
    try builder.addSmallBook(
        id: "pdf-text-10p",
        file: "small/text-10p.pdf",
        format: .pdf,
        tags: ["text-layer", "outline"],
        data: text10p,
        expect: text10Expect,
        variants: CorpusVariants(newEdition: "pdf-text-10p-v2")
    )

    // 2. text-10p-v2 (new edition variant for re-anchoring)
    let text10v2 = buildText10pPDF(edition2: true)
    guard let doc10v2 = PDFDocument(data: text10v2) else { throw Failure("pdf-text-10p-v2: PDFKit rejected PDF") }
    let pdfReanchor = CorpusReanchor(
        from: "pdf-text-10p",
        results: [
            CorpusReanchorResult(quote: "brown fox", prefix: "The quick ", suffix: " jumps", page: 3, outcome: .exactContext, newPage: 4),
            CorpusReanchorResult(quote: "harbor beacon", prefix: "From the jetty the ", suffix: " blinked twice.", page: 5, outcome: .quoteOnly, newPage: 6),
            CorpusReanchorResult(quote: "copper compass", prefix: "Inside the oak box a ", suffix: " pointed north.", page: 8, outcome: .unresolved, newPage: nil),
        ]
    )
    let text10v2Expect = CorpusExpectations(
        opens: true,
        pages: 11,
        toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2")],
        text: [CorpusTextCheck(page: 4, contains: "The quick brown fox")],
        quotes: [CorpusQuote(page: 9, quote: "brass barometer", prefix: "Inside the oak box a ", suffix: " rested quietly.")],
        reanchor: pdfReanchor
    )
    try validateExpectations(
        text10v2Expect,
        pages: pdfTextPages(from: doc10v2),
        toc: extractPDFOutline(doc10v2.outlineRoot),
        compareTOCDepth: true,
        id: "pdf-text-10p-v2"
    )
    try validateReanchor(pdfReanchor, in: pdfTextCorpus(from: doc10v2), id: "pdf-text-10p-v2")
    try builder.addSmallBook(
        id: "pdf-text-10p-v2",
        file: "small/text-10p-v2.pdf",
        format: .pdf,
        tags: ["text-layer", "outline", "new-edition", "reanchor"],
        data: text10v2,
        expect: text10v2Expect
    )

    // 3. scanned (image-only, no text layer)
    let scanned = try buildScannedPDF()
    guard let docScan = PDFDocument(data: scanned) else { throw Failure("pdf-scanned: PDFKit rejected PDF") }
    let scanPages = pdfTextPages(from: docScan)
    try require(scanPages.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "pdf-scanned: unexpected text layer")
    let scanExpect = CorpusExpectations(opens: true, pages: 2)
    try validateExpectations(scanExpect, pages: scanPages, id: "pdf-scanned")
    try builder.addSmallBook(
        id: "pdf-scanned",
        file: "small/scanned.pdf",
        format: .pdf,
        tags: ["scanned", "image-only"],
        data: scanned,
        expect: scanExpect
    )

    // 4. mixed-rotation (mixed page sizes & rotations 90/180/270)
    let rotationData = buildMixedRotationPDF()
    guard let docRot = PDFDocument(data: rotationData) else { throw Failure("pdf-mixed-rotation: PDFKit rejected PDF") }
    let actualRotations = (0..<docRot.pageCount).compactMap { docRot.page(at: $0)?.rotation }
    let actualSizes = (0..<docRot.pageCount).compactMap { index -> [Int]? in
        guard let box = docRot.page(at: index)?.bounds(for: .mediaBox) else { return nil }
        return [Int(box.width.rounded()), Int(box.height.rounded())]
    }
    let rotExpect = CorpusExpectations(
        opens: true,
        pages: 3,
        text: [CorpusTextCheck(page: 1, contains: "coastal meridian")],
        quotes: [CorpusQuote(page: 1, quote: "coastal meridian", prefix: "Quarter turn holds the ", suffix: " steady.")],
        rotations: [90, 180, 270],
        pageSizes: [[360, 540], [500, 340], [420, 600]]
    )
    try require(actualRotations == rotExpect.rotations, "pdf-mixed-rotation: rotations \(actualRotations)")
    try require(actualSizes == rotExpect.pageSizes, "pdf-mixed-rotation: pageSizes \(actualSizes)")
    try validateExpectations(rotExpect, pages: pdfTextPages(from: docRot), id: "pdf-mixed-rotation")
    try builder.addSmallBook(
        id: "pdf-mixed-rotation",
        file: "small/mixed-rotation.pdf",
        format: .pdf,
        tags: ["text-layer", "mixed-page-sizes", "rotations"],
        data: rotationData,
        expect: rotExpect
    )

    // 5. password-protected
    let passwordData = buildPasswordPDF(password: "reader")
    guard let docPass = PDFDocument(data: passwordData) else { throw Failure("pdf-password: PDFKit rejected PDF") }
    try require(docPass.isLocked, "pdf-password: expected locked PDF")
    try require(!docPass.unlock(withPassword: "wrong"), "pdf-password: wrong password unlocked PDF")
    try require(docPass.unlock(withPassword: "reader"), "pdf-password: valid password failed to unlock")
    let passExpect = CorpusExpectations(
        opens: true,
        pages: 2,
        text: [CorpusTextCheck(page: 1, contains: "amber astrolabe")],
        quotes: [CorpusQuote(page: 1, quote: "amber astrolabe", prefix: "The sealed vault holds the ", suffix: " safely.")],
        password: "reader"
    )
    try validateExpectations(passExpect, pages: pdfTextPages(from: docPass), id: "pdf-password")
    try builder.addSmallBook(
        id: "pdf-password",
        file: "small/password.pdf",
        format: .pdf,
        tags: ["text-layer", "password"],
        data: passwordData,
        expect: passExpect
    )

    // 6. form fields
    let formData = buildFormPDF()
    guard let docForm = PDFDocument(data: formData), let formPage = docForm.page(at: 0) else {
        throw Failure("pdf-form: PDFKit rejected PDF")
    }
    let widgets = formPage.annotations.filter { $0.type == "Widget" }
    let byName = Dictionary(uniqueKeysWithValues: widgets.compactMap { annot -> (String, PDFAnnotation)? in
        guard let name = annot.fieldName else { return nil }
        return (name, annot)
    })
    try require(byName["Observer"]?.widgetFieldType == .text && byName["Observer"]?.widgetStringValue == "Ada", "pdf-form: missing Observer text field")
    try require(byName["Verified"]?.widgetFieldType == .button, "pdf-form: missing Verified checkbox")
    try require(byName["Station"]?.widgetFieldType == .choice && byName["Station"]?.widgetStringValue == "North", "pdf-form: missing Station choice field")
    let formExpect = CorpusExpectations(
        opens: true,
        pages: 1,
        text: [CorpusTextCheck(page: 1, contains: "station logbook")],
        quotes: [CorpusQuote(page: 1, quote: "station logbook", prefix: "Complete the ", suffix: " before low tide.")],
        formFields: [
            CorpusFormField(name: "Observer", kind: .text, value: "Ada"),
            CorpusFormField(name: "Verified", kind: .checkbox, value: "Yes"),
            CorpusFormField(name: "Station", kind: .choice, value: "North"),
        ]
    )
    try validateExpectations(formExpect, pages: pdfTextPages(from: docForm), id: "pdf-form")
    try builder.addSmallBook(
        id: "pdf-form",
        file: "small/form.pdf",
        format: .pdf,
        tags: ["text-layer", "forms"],
        data: formData,
        expect: formExpect
    )

    // 7. nested outline/TOC
    let outlineData = buildOutlinePDF()
    guard let docOutline = PDFDocument(data: outlineData) else { throw Failure("pdf-outline: PDFKit rejected PDF") }
    let outlineExpect = CorpusExpectations(
        opens: true,
        pages: 6,
        toc: [
            CorpusTOCEntry("Chapter 1", depth: 0),
            CorpusTOCEntry("Section 1.1", depth: 1),
            CorpusTOCEntry("Section 1.2", depth: 1),
            CorpusTOCEntry("Chapter 2", depth: 0),
            CorpusTOCEntry("Section 2.1", depth: 1),
        ],
        text: [CorpusTextCheck(page: 2, contains: "silver sounding line")],
        quotes: [CorpusQuote(page: 2, quote: "silver sounding line", prefix: "Depth readings follow the ", suffix: " closely.")]
    )
    try validateExpectations(
        outlineExpect,
        pages: pdfTextPages(from: docOutline),
        toc: extractPDFOutline(docOutline.outlineRoot),
        compareTOCDepth: true,
        id: "pdf-outline"
    )
    try builder.addSmallBook(
        id: "pdf-outline",
        file: "small/outline.pdf",
        format: .pdf,
        tags: ["text-layer", "outline", "nested-toc"],
        data: outlineData,
        expect: outlineExpect
    )

    // 8. broken (bad xref)
    let broken = buildBrokenXrefPDF()
    try require(PDFDocument(data: broken) == nil, "pdf-bad-xref: PDFKit unexpectedly opened broken PDF")
    try builder.addSmallBook(
        id: "pdf-bad-xref",
        file: "small/bad-xref.pdf",
        format: .pdf,
        tags: ["broken", "bad-xref"],
        data: broken,
        expect: .broken("invalid-pdf")
    )

    // 9. Tier L: 1,200-page PDF (manifest entry; generated via --tier L)
    let large1200Expect = CorpusExpectations(
        opens: true,
        pages: 1200,
        toc: (1...24).map { CorpusTOCEntry("Chapter \($0)") },
        text: [
            CorpusTextCheck(page: 1, contains: "Long survey page 1."),
            CorpusTextCheck(page: 600, contains: "Midpoint barometer reading"),
            CorpusTextCheck(page: 1200, contains: "Closing hydrographic tally"),
        ],
        quotes: [
            CorpusQuote(page: 1, quote: "opening meridian", prefix: "Ledger begins at ", suffix: " station one."),
            CorpusQuote(page: 600, quote: "midpoint barometer", prefix: "Reading logs the ", suffix: " across the sound."),
            CorpusQuote(page: 1200, quote: "hydrographic tally", prefix: "Closing ", suffix: " ends the record."),
        ]
    )
    try builder.addGeneratedBook(
        id: "pdf-1200p",
        file: "generated/large-1200p.pdf",
        format: .pdf,
        tier: .large,
        tags: ["text-layer", "outline", "large"],
        expect: large1200Expect
    )

    // 10. Tier L: 300 MB image-heavy PDF (manifest entry; generated only with --tier L --include-300mb)
    let large300MBExpect = CorpusExpectations(
        opens: true,
        pages: 60,
        text: [CorpusTextCheck(page: 1, contains: "High-resolution plate 1.")],
        quotes: [CorpusQuote(page: 1, quote: "archival plate", prefix: "High-resolution plate 1. Catalog ", suffix: " verified.")]
    )
    try builder.addGeneratedBook(
        id: "pdf-300mb",
        file: "generated/image-heavy-300mb.pdf",
        format: .pdf,
        tier: .large,
        tags: ["text-layer", "image-heavy", "large", "full-only"],
        expect: large300MBExpect
    )

    return text10p
}

/// Generates `generated/large-1200p.pdf` deterministically and validates it with PDFKit.
func generateLarge1200PagePDF(to destination: URL, expected: CorpusExpectations) throws {
    let table = PDFObjects()
    let catalog = table.reserve()
    let tree = table.reserve()
    let font = table.reserve()
    let pageCount = 1200
    let pages = (0..<pageCount).map { _ in table.reserve() }
    table.set(font, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    table.set(tree, "<< /Type /Pages /Count \(pageCount) /Kids [\(pages.map { "\($0) 0 R" }.joined(separator: " "))] >>")

    let outline = table.reserve()
    let chapterCount = 24
    let chapterObjs = (0..<chapterCount).map { _ in table.reserve() }
    table.set(outline, "<< /Type /Outlines /First \(chapterObjs[0]) 0 R /Last \(chapterObjs[chapterCount - 1]) 0 R /Count \(chapterCount) >>")
    for idx in 0..<chapterCount {
        let prev = idx > 0 ? " /Prev \(chapterObjs[idx - 1]) 0 R" : ""
        let next = idx + 1 < chapterCount ? " /Next \(chapterObjs[idx + 1]) 0 R" : ""
        let destPage = pages[idx * 50]
        table.set(chapterObjs[idx], "<< /Title (Chapter \(idx + 1)) /Parent \(outline) 0 R\(prev)\(next) /Dest [\(destPage) 0 R /Fit] >>")
    }
    table.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R /Outlines \(outline) 0 R /PageMode /UseOutlines >>")
    let resources = "<< /Font << /F1 \(font) 0 R >> >>"

    for (index, pageObj) in pages.enumerated() {
        let pageNumber = index + 1
        let streamObj = table.reserve()
        table.set(pageObj, "<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 612 792] /Rotate 0 /Resources \(resources) /Contents \(streamObj) 0 R >>")
        var lines = [
            "Long survey page \(pageNumber).",
            "Station \(pageNumber % 48 + 1) logged depth \((pageNumber * 7) % 90 + 10) meters at slack water.",
            "Current drift vector \((pageNumber * 13) % 360) degrees under steady pressure.",
            "Observer note \(pageNumber): instruments calibrated before departure.",
        ]
        if pageNumber == 1 {
            lines.append("Ledger begins at opening meridian station one.")
        } else if pageNumber == 600 {
            lines.append("Midpoint barometer reading on station.")
            lines.append("Reading logs the midpoint barometer across the sound.")
        } else if pageNumber == 1200 {
            lines.append("Closing hydrographic tally ends the record.")
        }
        table.stream(streamObj, bytes(pdfTextLines(lines, startY: 720)))
    }
    let idHex = "7265616465722d6c617267652d313230"
    let data = table.finish(trailer: "/ID [<\(idHex)> <\(idHex)>]")

    guard let doc = PDFDocument(data: data) else { throw Failure("pdf-1200p: PDFKit rejected generated PDF") }
    try validateExpectations(
        expected,
        pages: pdfTextPages(from: doc),
        toc: extractPDFOutline(doc.outlineRoot),
        compareTOCDepth: true,
        id: "pdf-1200p"
    )
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: destination, options: .atomic)
}

/// Streams a deterministic ~305 MB image-heavy PDF directly to disk so memory usage stays low.
func generateLarge300MBPDF(to destination: URL) throws {
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temp = destination.appendingPathExtension("tmp")
    FileManager.default.createFile(atPath: temp.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: temp) }

    let handle = try FileHandle(forWritingTo: temp)
    var offset = 0
    var offsets: [Int] = []

    func writeData(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += data.count
    }

    func writeObject(_ id: Int, body: Data) throws {
        offsets.append(offset)
        try writeData(bytes("\(id) 0 obj\n"))
        try writeData(body)
        try writeData(bytes("\nendobj\n"))
    }

    let pageCount = 60
    let imgWidth = 1600
    let imgHeight = 1100 // 1600 * 1100 * 3 = 5,280,000 bytes/page -> ~316.8 MB total

    // Object numbering:
    // 1: Catalog, 2: Pages, 3: Font
    // For each page i in 0..<pageCount:
    //   pageObj   = 4 + i * 3
    //   imageObj  = 5 + i * 3
    //   streamObj = 6 + i * 3
    let totalObjects = 3 + pageCount * 3
    let pageIDs = (0..<pageCount).map { 4 + $0 * 3 }

    try writeData(bytes("%PDF-1.4\n"))
    try writeObject(1, body: bytes("<< /Type /Catalog /Pages 2 0 R >>"))
    try writeObject(2, body: bytes("<< /Type /Pages /Count \(pageCount) /Kids [\(pageIDs.map { "\($0) 0 R" }.joined(separator: " "))] >>"))
    try writeObject(3, body: bytes("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"))

    for idx in 0..<pageCount {
        let pageID = 4 + idx * 3
        let imageID = 5 + idx * 3
        let streamID = 6 + idx * 3

        let pageDict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Rotate 0 /Resources << /Font << /F1 3 0 R >> /XObject << /Plate \(imageID) 0 R >> >> /Contents \(streamID) 0 R >>"
        try writeObject(pageID, body: bytes(pageDict))

        let pixels = try renderRGBPlate(pageIndex: idx, width: imgWidth, height: imgHeight)
        offsets.append(offset)
        try writeData(bytes("\(imageID) 0 obj\n<< /Length \(pixels.count) /Type /XObject /Subtype /Image /Width \(imgWidth) /Height \(imgHeight) /ColorSpace /DeviceRGB /BitsPerComponent 8 >>\nstream\n"))
        try writeData(pixels)
        try writeData(bytes("\nendstream\nendobj\n"))

        let caption = idx == 0
            ? "High-resolution plate 1. Catalog archival plate verified."
            : "High-resolution plate \(idx + 1)."
        let content = "q 516 0 0 355 48 360 cm /Plate Do Q\n" + pdfTextLines([caption], startY: 320)
        let contentBytes = bytes(content)
        offsets.append(offset)
        try writeData(bytes("\(streamID) 0 obj\n<< /Length \(contentBytes.count) >>\nstream\n"))
        try writeData(contentBytes)
        try writeData(bytes("\nendstream\nendobj\n"))
    }

    let xrefOffset = offset
    try writeData(bytes("xref\n0 \(totalObjects + 1)\n0000000000 65535 f \n"))
    for objOffset in offsets {
        try writeData(bytes(String(format: "%010d 00000 n \n", objOffset)))
    }
    let idHex = "7265616465722d3330306d622d706466"
    try writeData(bytes("trailer\n<< /Size \(totalObjects + 1) /Root 1 0 R /ID [<\(idHex)> <\(idHex)>] >>\nstartxref\n\(xrefOffset)\n%%EOF\n"))
    try handle.close()

    if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(atPath: destination.path)
    }
    try FileManager.default.moveItem(at: temp, to: destination)

    guard let doc = PDFDocument(url: destination) else {
        throw Failure("pdf-300mb: PDFKit rejected generated 300 MB PDF")
    }
    try require(doc.pageCount == pageCount, "pdf-300mb: expected \(pageCount) pages, got \(doc.pageCount)")
    let size = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? 0
    try require(size >= 300 * 1024 * 1024, "pdf-300mb: generated size \(size) is below 300 MiB")
}
