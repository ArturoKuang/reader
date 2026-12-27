import SwiftUI

/// The mobile Library's cloth bindings in the same coordinate space, 76 wide and as tall as
/// the book. A book with a cover of its own shows that instead.
struct BookCover: View {
    let seed: Int
    let gravity: Bool

    private static let cloth = [0x294561, 0x27574F, 0x864538, 0x60485F, 0x41553C, 0x75512F]
    private let foil = Color(red: 240/255, green: 212/255, blue: 157/255)
    private let stock = Color(red: 1, green: 242/255, blue: 203/255)

    var body: some View {
        let rgb = Self.cloth[gravity ? 2 : seed % Self.cloth.count]
        let plate = gravity ? 3 : (seed / Self.cloth.count) % 4
        Canvas { context, size in
            let scale = max(size.width, 1) / 76
            let height = size.height / scale
            context.scaleBy(x: scale, y: scale)
            let fabric = Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
            context.fill(Path(CGRect(x: 0, y: 0, width: 76, height: height)), with: .color(fabric))
            func line(_ points: [(CGFloat, CGFloat)], color: Color? = nil, width: CGFloat = 1) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                context.stroke(path, with: .color(color ?? foil), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2)), with: .color(color))
            }
            for x: CGFloat in [1, 5] {
                line([(x, 0), (x, height)], color: .black.opacity(0.32), width: 2)
                line([(x+2, 0), (x+2, height)], color: stock.opacity(0.28))
            }
            let edge = foil.opacity(0.8)
            context.stroke(Path(CGRect(x: 11, y: 6, width: 59, height: height - 12)), with: .color(edge), lineWidth: 0.8)
            for y in [11, height - 11] { line([(13, y), (68, y)], color: edge, width: 0.8) }
            line([(41, 15), (41, 23)], color: stock, width: 1.8)
            line([(37, 19), (45, 19)], color: stock, width: 1.8)
            for x: CGFloat in [21, 61] { dot(x, 19, 1, stock) }
            context.translateBy(x: 0, y: (height - 106) / 2)

            switch plate {
            case 3:
                for r: CGFloat in [17, 24] {
                    let ring = Path(ellipseIn: CGRect(x: 41-r, y: 54-r, width: 2*r, height: 2*r))
                    context.stroke(ring, with: .color(foil), lineWidth: 0.9)
                }
                for degrees in [-26.0, 54.0] {
                    var orbit = context
                    orbit.translateBy(x: 41, y: 54)
                    orbit.rotate(by: .degrees(degrees))
                    orbit.stroke(Path(ellipseIn: CGRect(x: -30, y: -7, width: 60, height: 14)), with: .color(foil), lineWidth: 0.9)
                }
                dot(41, 54, 8, stock)
                dot(62, 42, 3, foil)
                dot(28, 66, 2, foil)
                line([(41, 82), (41, 89)])
                line([(36, 89), (46, 89)])
            case 2:
                dot(50, 42, 11, foil)
                line([(13, 63), (34, 33), (49, 59), (57, 48), (68, 65)])
                line([(13, 68), (34, 49), (45, 65), (56, 58), (68, 72)])
                line([(14, 72), (29, 61), (45, 72), (58, 67), (68, 75)])
                line([(26, 45), (31, 43), (33, 46), (35, 42), (41, 45)], color: stock)
                for n: CGFloat in [0, 1, 2] { line([(16+n*10, 77+n*4), (66-n*10, 77+n*4)]) }
            default:
                if plate == 1 {
                    dot(25, 36, 7, foil)
                    line([(20, 63), (28, 69), (57, 69), (64, 63), (20, 63)])
                    line([(44, 63), (44, 27), (52, 30), (44, 32)])
                    let sails = Path { path in
                        path.move(to: CGPoint(x: 40, y: 34))
                        path.addQuadCurve(to: CGPoint(x: 24, y: 59), control: CGPoint(x: 34, y: 51))
                        path.addLines([CGPoint(x: 40, y: 56), CGPoint(x: 40, y: 34)])
                        path.move(to: CGPoint(x: 48, y: 36))
                        path.addQuadCurve(to: CGPoint(x: 63, y: 57), control: CGPoint(x: 56, y: 52))
                        path.addLines([CGPoint(x: 48, y: 55), CGPoint(x: 48, y: 36)])
                    }
                    context.fill(sails, with: .color(stock))
                } else {
                    dot(41, 57, 13, stock)
                    for x: CGFloat in [17, 57] { line([(x, 39), (x+3, 37), (x+6, 39), (x+9, 37)]) }
                    line([(41, 29), (41, 38)])
                    line([(24, 48), (18, 44)])
                    line([(58, 48), (64, 44)])
                    line([(23, 55), (15, 55)])
                    line([(59, 55), (67, 55)])
                }
                for y: CGFloat in [70, 75, 80, 85] {
                    var wave = Path()
                    wave.move(to: CGPoint(x: 14, y: y))
                    for x: CGFloat in [14, 27, 40, 53] {
                        wave.addCurve(to: CGPoint(x: x+13, y: y), control1: CGPoint(x: x+5, y: y-5), control2: CGPoint(x: x+9, y: y+5))
                    }
                    context.stroke(wave, with: .color(foil), lineWidth: 1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
