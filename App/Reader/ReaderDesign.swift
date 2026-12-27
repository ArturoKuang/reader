import AppKit
import ReaderCore
import SwiftUI

/// Resolve on opaque paper, including when a book overrides the app's color scheme.
/// Swatches for user-created highlights stay in HighlightPalette.
struct ReaderCardPalette {
    let surface: NSColor
    let ink: NSColor
    let rule: NSColor

    static let paper = adaptive(day: 0xfcfbf8, night: 0x1b2026)
    static let primary = adaptive(day: 0x252b29, night: 0xeef2ef)
    static let secondary = adaptive(day: 0x555f59, night: 0xaebbb9)
    static let accent = adaptive(day: 0x235e59, night: 0x93d4c6)
    static let note = dynamic(word: false)
    static let word = dynamic(word: true)

    static func note(on paper: NSColor) -> Self { palette(on: paper, word: false) }
    static func word(on paper: NSColor) -> Self { palette(on: paper, word: true) }

    static func bookPaper(_ state: ViewState) -> NSColor {
        guard let hex = WebAppearance(state: state).backgroundHex else { return paper }
        return color(hex)
    }

    private static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func adaptive(day: Int, night: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day)
        }
    }

    private static func dynamic(word: Bool) -> Self {
        let light = palette(on: color(0xfcfbf8), word: word)
        let dark = palette(on: color(0x1b2026), word: word)
        func pair(_ a: NSColor, _ b: NSColor) -> NSColor {
            NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? b : a }
        }
        return Self(surface: pair(light.surface, dark.surface), ink: pair(light.ink, dark.ink), rule: pair(light.rule, dark.rule))
    }

    private static func palette(on paper: NSColor, word: Bool) -> Self {
        let page = paper.usingColorSpace(.sRGB) ?? color(0xfcfbf8)
        let dark = luminance(page) < 0.17913
        let pigment = color(word ? 0x6287c8 : 0x469981)
        let amount: CGFloat = word ? (dark ? 0.19 : 0.115) : (dark ? 0.21 : 0.145)
        let fill = adjust(mix(page, pigment, amount), toward: color(dark ? 0x12161a : 0xffffff)) {
            dark ? luminance($0) <= 0.118 : luminance($0) >= 0.308
        }
        let edge = (dark ? max(luminance(page), luminance(fill)) : min(luminance(page), luminance(fill))) + 0.05
        func readable(_ seed: Int, minimum: CGFloat) -> NSColor {
            adjust(color(seed), toward: color(dark ? 0xffffff : 0x000000)) {
                let value = luminance($0) + 0.05
                return (dark ? value / edge : edge / value) >= minimum
            }
        }
        let ink = word ? (dark ? 0xb0c6e3 : 0x34496c) : (dark ? 0xa1cbbf : 0x245344)
        let rule = word ? (dark ? 0x8ea6c9 : 0x667e9f) : (dark ? 0x82ab9f : 0x5b8176)
        return Self(surface: fill, ink: readable(ink, minimum: 4.6), rule: readable(rule, minimum: 3.1))
    }

    private static func mix(_ a: NSColor, _ b: NSColor, _ fraction: CGFloat) -> NSColor {
        func blend(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            ((start + (end - start) * fraction) * 255).rounded() / 255
        }
        return NSColor(srgbRed: blend(a.redComponent, b.redComponent),
                       green: blend(a.greenComponent, b.greenComponent),
                       blue: blend(a.blueComponent, b.blueComponent), alpha: 1)
    }

    private static func adjust(_ seed: NSColor, toward limit: NSColor, passes: (NSColor) -> Bool) -> NSColor {
        guard !passes(seed) else { return seed }
        var lower: CGFloat = 0
        var upper: CGFloat = 1
        for _ in 0..<10 {
            let mid = (lower + upper) / 2
            if passes(mix(seed, limit, mid)) { upper = mid } else { lower = mid }
        }
        return mix(seed, limit, upper)
    }

    private static func luminance(_ sRGB: NSColor) -> CGFloat {
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(sRGB.redComponent) + 0.7152 * linear(sRGB.greenComponent) + 0.0722 * linear(sRGB.blueComponent)
    }
}

/// Who is speaking. The book is set in serif, the tutor is red, and the reader's own words
/// are yellow. Controls stay plain ink so they never look like any of the three.
enum HelpInk {
    static let tutor = ReaderCardPalette.adaptive(day: 0xc93d28, night: 0xff7c65)
    static let ownFill = ReaderCardPalette.adaptive(day: 0xfff2bd, night: 0x3d3516)
    static let ownLine = ReaderCardPalette.adaptive(day: 0xefc441, night: 0xcfa836)
    static let ownText = ReaderCardPalette.adaptive(day: 0x40360f, night: 0xf6eabb)
    static let ownMuted = ReaderCardPalette.adaptive(day: 0x6b5e20, night: 0xcfc08a)
    static let panel = ReaderCardPalette.adaptive(day: 0xffffff, night: 0x262625)
    static let text = ReaderCardPalette.adaptive(day: 0x23221f, night: 0xe9e7e2)
    static let muted = ReaderCardPalette.adaptive(day: 0x6b6a66, night: 0xa6a39d)
    static let line = ReaderCardPalette.adaptive(day: 0xe4e3df, night: 0x3f3e3a)
    static let hover = ReaderCardPalette.adaptive(day: 0xf1f1ef, night: 0x343432)
    static let button = ReaderCardPalette.adaptive(day: 0x23221f, night: 0xe9e7e2)
    static let buttonText = ReaderCardPalette.adaptive(day: 0xffffff, night: 0x191918)
}

/// Desktop roles shared with the phone’s Paper components. Keep book-specific ink
/// and the numbered highlighter swatches separate from interface actions.
enum Paper {
    static let ink = Color(nsColor: ReaderCardPalette.primary)
    static let secondary = Color(nsColor: ReaderCardPalette.secondary)
    static let accent = Color(nsColor: ReaderCardPalette.accent)
    static let sheet = Color(nsColor: ReaderCardPalette.paper)
    static let rustInk = ReaderCardPalette.adaptive(day: 0xa33f26, night: 0xf5a68d)
    static let surface = ReaderCardPalette.adaptive(day: 0xf5f3ed, night: 0x11161c)
    static let quiet = ReaderCardPalette.adaptive(day: 0xeeefea, night: 0x293239)
    static let rust = Color(nsColor: rustInk)
    static let canvas = Color(nsColor: surface)
    static let subtle = Color(nsColor: quiet)
    static let line = Color(nsColor: ReaderCardPalette.adaptive(day: 0xd6d7d0, night: 0x3d4a50))

    static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let face = size >= 19 ? "Baskerville" : "Georgia"
        return .custom(italic ? face + "-Italic" : face, size: size)
    }

    static func kicker(_ title: String) -> Text {
        Text(title.uppercased()).font(.system(size: 10, weight: .semibold))
            .tracking(1.5).foregroundColor(rust)
    }
}

@MainActor
enum ReaderMotion {
    static func unfoldDuration(opening: Bool) -> TimeInterval {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : (opening ? 0.31 : 0.21)
    }

    static func unfold(opening: Bool) -> Animation? {
        let duration = unfoldDuration(opening: opening)
        guard duration > 0 else { return nil }
        return opening ? .timingCurve(0.22, 0.75, 0.2, 1, duration: duration)
            : .timingCurve(0.36, 0, 0.5, 1, duration: duration)
    }

    static func slide(_ item: NSSplitViewItem?, collapsed: Bool, visible: Bool) {
        guard let item, item.isCollapsed != collapsed else { return }
        guard visible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            item.isCollapsed = collapsed
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = collapsed ? 0.21 : 0.25
            context.timingFunction = collapsed
                ? CAMediaTimingFunction(controlPoints: 0.36, 0, 0.5, 1)
                : CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.2, 1)
            item.animator().isCollapsed = collapsed
        }
    }
}

struct UnfoldMask: ViewModifier, Animatable {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func body(content: Content) -> some View {
        content.mask(alignment: .top) {
            Rectangle().scaleEffect(x: 1, y: fraction, anchor: .top)
        }
        .opacity(Double(fraction))
    }
}

extension AnyTransition {
    static var readerUnfold: AnyTransition {
        .modifier(active: UnfoldMask(fraction: 0), identity: UnfoldMask(fraction: 1))
    }
}

extension View {
    func readerCard(_ palette: ReaderCardPalette, selected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color(nsColor: palette.ink))
            .background(Color(nsColor: palette.surface), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: selected ? palette.ink : palette.rule), lineWidth: selected ? 2 : 0.75).allowsHitTesting(false))
    }
}
