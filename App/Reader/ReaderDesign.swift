import AppKit
import ReaderCore
import SwiftUI

/// Swatches for user-created highlights stay in HighlightPalette.
struct ReaderCardPalette {
    let surface: NSColor
    let ink: NSColor
    let rule: NSColor

    static let paper = HelpInk.page
    static let primary = HelpInk.text
    static let secondary = HelpInk.muted
    /// The reader's own words.
    static let note = Self(surface: HelpInk.ownFill, ink: HelpInk.ownText, rule: HelpInk.ownLine)
    /// A word they kept, with its meaning.
    static let word = Self(surface: HelpInk.panel, ink: HelpInk.text, rule: HelpInk.ownLine)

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

}

/// Who is speaking. The book is set in serif, the tutor is red, and the reader's own words
/// are yellow. Controls stay plain ink so they never look like any of the three.
enum HelpInk {
    static let tutor = ReaderCardPalette.adaptive(day: 0xc93d28, night: 0xff7c65)
    static let ownFill = ReaderCardPalette.adaptive(day: 0xfff2bd, night: 0x3d3516)
    static let ownLine = ReaderCardPalette.adaptive(day: 0xefc441, night: 0xcfa836)
    static let ownText = ReaderCardPalette.adaptive(day: 0x40360f, night: 0xf6eabb)
    static let ownMuted = ReaderCardPalette.adaptive(day: 0x6b5e20, night: 0xcfc08a)
    static let page = ReaderCardPalette.adaptive(day: 0xffffff, night: 0x191918)
    static let panel = ReaderCardPalette.adaptive(day: 0xffffff, night: 0x262625)
    static let text = ReaderCardPalette.adaptive(day: 0x23221f, night: 0xe9e7e2)
    static let muted = ReaderCardPalette.adaptive(day: 0x6b6a66, night: 0xa6a39d)
    static let line = ReaderCardPalette.adaptive(day: 0xe4e3df, night: 0x3f3e3a)
    static let hover = ReaderCardPalette.adaptive(day: 0xf1f1ef, night: 0x343432)
    static let button = ReaderCardPalette.adaptive(day: 0x23221f, night: 0xe9e7e2)
    static let buttonText = ReaderCardPalette.adaptive(day: 0xffffff, night: 0x191918)
}

/// The interface around a book. It is plain ink on plain paper in the system font: serif is
/// for the book's own words, red for the tutor and yellow for the reader's notes.
enum Paper {
    static let ink = Color(nsColor: ReaderCardPalette.primary)
    static let secondary = Color(nsColor: ReaderCardPalette.secondary)
    static let sheet = Color(nsColor: ReaderCardPalette.paper)
    static let surface = ReaderCardPalette.adaptive(day: 0xf6f6f4, night: 0x212120)
    static let quiet = HelpInk.hover
    static let canvas = Color(nsColor: surface)
    static let subtle = Color(nsColor: quiet)
    static let line = Color(nsColor: HelpInk.line)

    static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let face = size >= 19 ? "Baskerville" : "Georgia"
        return .custom(italic ? face + "-Italic" : face, size: size)
    }

    static func kicker(_ title: String) -> Text {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(secondary)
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
