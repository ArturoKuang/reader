import AppKit
import XCTest
@testable import Reader

final class ReaderDesignTests: XCTestCase {
    func testCardInkRemainsLegibleInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            var pairs: [(NSColor, NSColor)] = []
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                pairs = [
                    (ReaderCardPalette.note.ink, ReaderCardPalette.note.surface), (ReaderCardPalette.word.ink, ReaderCardPalette.word.surface),
                    (HelpInk.ownText, HelpInk.ownFill), (HelpInk.ownMuted, HelpInk.ownFill), (HelpInk.text, HelpInk.panel), (HelpInk.muted, HelpInk.panel),
                ].compactMap { ink, fill in
                    guard let ink = ink.usingColorSpace(.sRGB), let fill = fill.usingColorSpace(.sRGB) else { return nil }
                    return (ink, fill)
                }
            }
            XCTAssertEqual(pairs.count, 6)
            for (index, pair) in pairs.enumerated() {
                XCTAssertGreaterThanOrEqual(try contrast(pair.0, pair.1), 4.5, "\(name.rawValue) \(index)")
            }
        }
    }

    func testPaperRolesStayReadableAcrossDesktopSurfaces() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            var ratios: [Double] = []
            appearance.performAsCurrentDrawingAppearance {
                for surface in [ReaderCardPalette.paper, Paper.surface, Paper.quiet] {
                    for ink in [ReaderCardPalette.primary, ReaderCardPalette.secondary, HelpInk.tutor] {
                        // The tutor never writes on a control's hover fill.
                        if ink == HelpInk.tutor, surface == Paper.quiet { continue }
                        ratios.append((try? self.contrast(ink, surface)) ?? 0)
                    }
                }
            }
            XCTAssertEqual(ratios.count, 8)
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
