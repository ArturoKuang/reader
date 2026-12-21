import AppKit
import XCTest
@testable import Reader

final class ReaderDesignTests: XCTestCase {
    func testCardInkAndEdgesRemainLegibleOnPaperAndFill() throws {
        let grays = (0...255).map { $0 * 0x010101 }
        for hex in grays + [0xfcfbf8, 0x1b2026, 0xf9f3e6, 0x24435e, 0xd5c4bd, 0x867844, 0x188955, 0xa851e4] {
            let paper = NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                                blue: CGFloat(hex & 255) / 255, alpha: 1)
            for palette in [ReaderCardPalette.note(on: paper), .word(on: paper)] {
                XCTAssertEqual(palette.surface.alphaComponent, 1)
                for background in [paper, palette.surface] {
                    XCTAssertGreaterThanOrEqual(try contrast(palette.ink, background), 4.5, String(hex, radix: 16))
                    XCTAssertGreaterThanOrEqual(try contrast(palette.rule, background), 3, String(hex, radix: 16))
                }
            }
        }
    }

    func testPaperRolesStayReadableAcrossDesktopSurfaces() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            var ratios: [Double] = []
            appearance.performAsCurrentDrawingAppearance {
                for surface in [ReaderCardPalette.paper, Paper.surface, Paper.quiet] {
                    for ink in [ReaderCardPalette.primary, ReaderCardPalette.secondary, ReaderCardPalette.accent, Paper.rustInk] {
                        ratios.append((try? self.contrast(ink, surface)) ?? 0)
                    }
                }
            }
            XCTAssertEqual(ratios.count, 12)
            for ratio in ratios { XCTAssertGreaterThanOrEqual(ratio, 4.5) }
        }
    }

    func testDefinitionPreviewLeavesRoomForSourceAndHandlesLongUnbrokenText() {
        let sentence = "An arc bends away from a straight line."
        XCTAssertEqual(WordDefinition.preview(sentence), sentence)
        XCTAssertEqual(WordDefinition.preview(sentence + " " + String(repeating: "Additional details. ", count: 20)), sentence)
        let cluster = "e\u{301}"
        XCTAssertEqual(WordDefinition.preview(String(repeating: cluster, count: 210)), String(repeating: cluster, count: 190) + "…")
    }

    func testFolioBoundsDuringLoadAndRestoration() {
        XCTAssertEqual(ReadingFolio.currentTick(page: 1, count: 0), 0)
        XCTAssertEqual(ReadingFolio.currentTick(page: 1, count: 1), 0)
        XCTAssertEqual(ReadingFolio.currentTick(page: 0, count: 10), 0)
        XCTAssertEqual(ReadingFolio.currentTick(page: 51, count: 101), 4)
        XCTAssertEqual(ReadingFolio.currentTick(page: 105, count: 100), 8)
    }

    private func contrast(_ ink: NSColor, _ background: NSColor) throws -> Double {
        func luminance(_ color: NSColor) throws -> Double {
            let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            let values = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Double($0) }
            let linear = values.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let a = try luminance(ink) + 0.05
        let b = try luminance(background) + 0.05
        return max(a, b) / min(a, b)
    }
}
