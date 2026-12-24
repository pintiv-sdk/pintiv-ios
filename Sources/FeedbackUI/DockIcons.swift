import SwiftUI

/// The comment sheet's icons, from the approved design: each one's vectors,
/// as Figma has them, in its icon box (0...1 on each side), stroked with round caps and joins.
/// No SF Symbols here, so the sheet looks the same on every iOS version.
enum DockGlyph: CaseIterable {
    case photo, paperclip, pen, bell, close, send

    /// The icon box's side in the frames, in points.
    var size: CGFloat {
        switch self {
        case .photo, .paperclip, .pen, .bell: return 18.2
        case .close: return 16.1
        case .send: return 17.85
        }
    }

    /// The stroke's width in the frames, in points.
    var lineWidth: CGFloat {
        switch self {
        case .photo, .paperclip, .pen, .bell: return 2.6
        case .close: return 2.3
        case .send: return 2.625
        }
    }

    /// The vectors in `rect` (the icon box).
    func path(in rect: CGRect) -> Path {
        DockGlyphData.path(DockGlyphData.commands(self), in: rect)
    }
}

/// The glyphs' vectors as data (a short code, then its points; smaller in the SDK than one call per
/// point): 0 move to (x, y), 1 line to (x, y), 2 curve to (x, y) with its two control points,
/// 3 close. Generated from the design's vectors (its icons and their layout), mapped back to
/// each icon box from Figma's SVG export.
enum DockGlyphData {
    static func commands(_ glyph: DockGlyph) -> [Float] {
        switch glyph {
        case .photo: return photo
        case .paperclip: return paperclip
        case .pen: return pen
        case .bell: return bell
        case .close: return close
        case .send: return send
        }
    }

    /// The path of `commands` in `rect`; a short or unknown command ends it there (never a crash).
    static func path(_ commands: [Float], in rect: CGRect) -> Path {
        var path = Path()
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: rect.minX + CGFloat(commands[i]) * rect.width, y: rect.minY + CGFloat(commands[i + 1]) * rect.height)
        }
        var i = 0
        while i < commands.count {
            let op = commands[i]
            let arguments = op == 2 ? 6 : (op == 3 ? 0 : 2)
            guard op >= 0, op <= 3, i + arguments < commands.count else { break }
            switch op {
            case 0: path.move(to: point(i + 1))
            case 1: path.addLine(to: point(i + 1))
            case 2: path.addCurve(to: point(i + 1), control1: point(i + 3), control2: point(i + 5))
            default: path.closeSubpath()
            }
            i += 1 + arguments
        }
        return path
    }

    static let photo: [Float] = [
        0, 0.2085, 0.125, 1, 0.7918, 0.125, 2, 0.8752, 0.2083, 0.8379, 0.125, 0.8752, 0.1623, 1, 0.8752, 0.7917,
        2, 0.7918, 0.875, 0.8752, 0.8377, 0.8379, 0.875, 1, 0.2085, 0.875, 2, 0.1252, 0.7917, 0.1625, 0.875, 0.1252,
        0.8377, 1, 0.1252, 0.2083, 2, 0.2085, 0.125, 0.1252, 0.1623, 0.1625, 0.125, 3, 0, 0.4584, 0.375, 2,
        0.3751, 0.4583, 0.4584, 0.421, 0.4211, 0.4583, 2, 0.2917, 0.375, 0.329, 0.4583, 0.2917, 0.421, 2, 0.3751, 0.2917,
        0.2917, 0.329, 0.329, 0.2917, 2, 0.4584, 0.375, 0.4211, 0.2917, 0.4584, 0.329, 3, 0, 0.8747, 0.625, 1,
        0.7455, 0.4958, 2, 0.6872, 0.472, 0.7299, 0.4806, 0.709, 0.472, 2, 0.6288, 0.4958, 0.6653, 0.472, 0.6444, 0.4806,
        1, 0.2497, 0.875,
    ]
    static let paperclip: [Float] = [
        0, 0.8914, 0.4625, 1, 0.508, 0.8458, 2, 0.331, 0.9192, 0.4611, 0.8928, 0.3974, 0.9192, 2, 0.1539, 0.8458,
        0.2645, 0.9192, 0.2008, 0.8928, 2, 0.0805, 0.6687, 0.1069, 0.7988, 0.0805, 0.7351, 2, 0.1539, 0.4916, 0.0805, 0.6023,
        0.1069, 0.5386, 1, 0.5122, 0.1333, 2, 0.631, 0.0841, 0.5437, 0.1018, 0.5864, 0.0841, 2, 0.7497, 0.1333, 0.6755,
        0.0841, 0.7182, 0.1018, 2, 0.7989, 0.2521, 0.7812, 0.1648, 0.7989, 0.2075, 2, 0.7497, 0.3708, 0.7989, 0.2966, 0.7812,
        0.3393, 1, 0.3914, 0.7291, 2, 0.3355, 0.7456, 0.3753, 0.7412, 0.3555, 0.747, 2, 0.2825, 0.7214, 0.3155, 0.7442,
        0.2966, 0.7356, 2, 0.2583, 0.6684, 0.2683, 0.7072, 0.2597, 0.6884, 2, 0.2747, 0.6125, 0.2568, 0.6484, 0.2627, 0.6285,
        1, 0.6289, 0.2583,
    ]
    static let pen: [Float] = [
        0, 0.4995, 0.8333, 1, 0.8745, 0.8333, 0, 0.6835, 0.15, 2, 0.746, 0.1241, 0.7001, 0.1334, 0.7226, 0.1241,
        2, 0.8085, 0.15, 0.7694, 0.1241, 0.7919, 0.1334, 2, 0.8344, 0.2125, 0.8251, 0.1666, 0.8344, 0.189, 2, 0.8085,
        0.275, 0.8344, 0.2359, 0.8251, 0.2584, 1, 0.2918, 0.7917, 1, 0.1252, 0.8333, 1, 0.1668, 0.6667, 1, 0.6835,
        0.15, 3,
    ]
    static let bell: [Float] = [
        0, 0.2502, 0.3333, 2, 0.3234, 0.1565, 0.2502, 0.267, 0.2765, 0.2034, 2, 0.5002, 0.0833, 0.3703, 0.1097, 0.4339,
        0.0833, 2, 0.6769, 0.1565, 0.5665, 0.0833, 0.6301, 0.1097, 2, 0.7502, 0.3333, 0.7238, 0.2034, 0.7502, 0.267, 2,
        0.8752, 0.7083, 0.7502, 0.625, 0.8752, 0.7083, 1, 0.1252, 0.7083, 2, 0.2502, 0.3333, 0.1252, 0.7083, 0.2502, 0.625,
        3, 0, 0.4291, 0.875, 2, 0.4583, 0.907, 0.4357, 0.8881, 0.4458, 0.8992, 2, 0.4999, 0.9188, 0.4708, 0.9147,
        0.4852, 0.9188, 2, 0.5416, 0.907, 0.5146, 0.9188, 0.5291, 0.9147, 2, 0.5708, 0.875, 0.5541, 0.8992, 0.5642, 0.8881,
    ]
    static let close: [Float] = [
        0, 0.1431, 0.1429, 1, 0.8573, 0.8572, 0, 0.8573, 0.1429, 1, 0.1431, 0.8572,
    ]
    static let send: [Float] = [
        0, 0.2083, 0.5, 1, 0.5, 0.2083, 1, 0.7917, 0.5, 0, 0.4998, 0.7917, 1, 0.4998, 0.2083,
    ]
}

/// One of the sheet's icons at its size in the frames, in `color`.
struct DockGlyphView: View {
    let glyph: DockGlyph
    let color: Color

    var body: some View {
        DockGlyphShape(glyph: glyph)
            .stroke(color, style: StrokeStyle(lineWidth: glyph.lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: glyph.size, height: glyph.size)
            .accessibilityHidden(true)
    }
}

struct DockGlyphShape: Shape {
    let glyph: DockGlyph
    func path(in rect: CGRect) -> Path { glyph.path(in: rect) }
}
