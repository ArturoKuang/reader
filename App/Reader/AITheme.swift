import AppKit
import SwiftUI

/// Centralized semantic tokens for Reader's Quiet Editorial Utility AI surfaces.
/// All status colors hit WCAG AA >= 4.5:1 on both Light and Dark macOS appearances.
enum AITheme {
    static let inkPrimary = Color(nsColor: ReaderCardPalette.primary)
    static let inkSecondary = Color(nsColor: ReaderCardPalette.secondary)
    static let hairline = Color(nsColor: .separatorColor)
    static let ruleAccent = Color(nsColor: ReaderCardPalette.accent)
    static let ruleUser = Color(nsColor: .tertiaryLabelColor)

    static let statusReady = adaptiveColor(
        light: NSColor(srgbRed: 0x1E / 255.0, green: 0x70 / 255.0, blue: 0x4B / 255.0, alpha: 1),
        dark: NSColor(srgbRed: 0x34 / 255.0, green: 0xC7 / 255.0, blue: 0x59 / 255.0, alpha: 1)
    )
    static let statusWarn = adaptiveColor(
        light: NSColor(srgbRed: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x00 / 255.0, alpha: 1),
        dark: NSColor(srgbRed: 0xF2 / 255.0, green: 0xA6 / 255.0, blue: 0x5A / 255.0, alpha: 1)
    )
    static let statusError = adaptiveColor(
        light: NSColor(srgbRed: 0xB9 / 255.0, green: 0x1C / 255.0, blue: 0x1C / 255.0, alpha: 1),
        dark: NSColor(srgbRed: 0xFF / 255.0, green: 0x69 / 255.0, blue: 0x61 / 255.0, alpha: 1)
    )

    static let codeBackground = Color(nsColor: .quaternaryLabelColor).opacity(0.18)

    static let proseFont = Font.system(size: 13.5, design: .serif)
    static let quoteFont = Font.system(size: 14, design: .serif).italic()
    static let headingFont = Font.system(size: 13.5, weight: .semibold)
    static let subheadingFont = Font.system(size: 12.5, weight: .semibold)
    static let metaFont = Font.system(size: 11).monospacedDigit()
    static let codeFont = Font.system(size: 11.5, design: .monospaced)

    static func nsStatusError() -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0xFF / 255.0, green: 0x69 / 255.0, blue: 0x61 / 255.0, alpha: 1)
                : NSColor(srgbRed: 0xB9 / 255.0, green: 0x1C / 255.0, blue: 0x1C / 255.0, alpha: 1)
        }
    }

    private static func adaptiveColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}
