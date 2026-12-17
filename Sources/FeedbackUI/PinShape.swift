import SwiftUI
import UIKit

/// The pin's outline (the design's "Feedback pin"): a teardrop with a speech-bubble cut out
/// of it (even-odd fill). The design's path, in its own 54 × 64 box with the tip at the bottom
/// center; drawn scaled to any rect.
enum PintivPinPath {
    /// The design's box: width over height.
    static let designSize = CGSize(width: 54.1164, height: 64)
    /// The tip, as a fraction of the box (bottom center).
    static let tip = CGPoint(x: 0.5, y: 1)

    /// The pin scaled to fit `rect` (keeping its proportions, centered horizontally, its tip on
    /// `rect`'s bottom edge). Fill it with the even-odd rule.
    static func path(in rect: CGRect) -> CGPath {
        let scale = min(rect.width / designSize.width, rect.height / designSize.height)
        let width = designSize.width * scale
        let height = designSize.height * scale
        let origin = CGPoint(x: rect.midX - width / 2, y: rect.maxY - height)
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        return designPath.copy(using: &transform) ?? designPath
    }

    /// The outline alone (no cut-out), for the dropped pin's white backing (filled white, with
    /// the white edge stroked around it).
    static func outline(in rect: CGRect) -> CGPath {
        let scale = min(rect.width / designSize.width, rect.height / designSize.height)
        let width = designSize.width * scale
        let height = designSize.height * scale
        let origin = CGPoint(x: rect.midX - width / 2, y: rect.maxY - height)
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        return outerPath.copy(using: &transform) ?? outerPath
    }

    /// The pin with its bubble as a hole under the non-zero rule, for the pin layer's
    /// `shadowPath` (a set shadow path spares Core Animation an offscreen pass per frame).
    static func shadowPath(in rect: CGRect) -> CGPath {
        let scale = min(rect.width / designSize.width, rect.height / designSize.height)
        let width = designSize.width * scale
        let height = designSize.height * scale
        let origin = CGPoint(x: rect.midX - width / 2, y: rect.maxY - height)
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        return designShadowPath.copy(using: &transform) ?? designShadowPath
    }

    /// The backing's `shadowPath`: the white edge's ring (`edgeWidth` outside the outline, as
    /// much inside). The opaque white fill covers the rest, so the shadow looks the same as the
    /// whole backing's.
    static func backingShadowPath(in rect: CGRect, edgeWidth: CGFloat) -> CGPath {
        outline(in: rect).copy(strokingWithWidth: edgeWidth * 2, lineCap: .butt, lineJoin: .round, miterLimit: 10)
    }

    /// The design's pin shadow (both layers of the dropped pin cast it): #040838 at 30 %, 2 pt
    /// down, a 4 pt blur.
    static func applyShadow(to layer: CALayer) {
        layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }

    /// The SVG path of the design's pin, moved so its box starts at (0, 0).
    private static let designPath: CGPath = {
        let path = CGMutablePath()
        addOuter(to: path)
        addBubble(to: path, reversed: false)
        return path
    }()

    /// The pin for a layer's `shadowPath`, which is filled with the non-zero rule: the bubble
    /// is wound the other way round from the outline, so it stays a hole.
    private static let designShadowPath: CGPath = {
        let path = CGMutablePath()
        addOuter(to: path)
        addBubble(to: path, reversed: true)
        return path
    }()

    /// The speech bubble's start and its curves (end point, first control, second control), in
    /// the pin's box (the SVG's, moved). A straight line closes it back to the start.
    private static let bubbleStart = p(24.42, 33.8155)
    private static let bubbleCurves: [(end: CGPoint, control1: CGPoint, control2: CGPoint)] = [
        (p(26.9716, 25.492), p(24.42, 30.8435), p(25.3097, 27.9413)),
        (p(33.7287, 20.0963), p(28.6335, 23.0427), p(30.9895, 21.1614)),
        (p(42.3146, 19.5261), p(36.4679, 19.0312), p(39.4616, 18.8324)),
        (p(49.7093, 23.9822), p(45.1676, 20.2199), p(47.746, 21.7736)),
        (p(53.3118, 31.897), p(51.6726, 26.1908), p(52.9287, 28.9504)),
        (p(51.855, 40.4867), p(53.6949, 34.8436), p(53.1869, 37.8386)),
        (p(45.8513, 46.7299), p(50.5231, 43.1348), p(48.4297, 45.3117)),
        (p(37.4124, 48.4307), p(43.2728, 48.1482), p(40.3304, 48.7412)),
        (p(26.9688, 52.9196), p(32.7576, 47.9348), p(29.9172, 50.8265)),
        (p(26.1453, 53.2126), p(26.7259, 53.0918), p(26.4411, 53.1931)),
        (p(25.2913, 53.0303), p(25.8495, 53.2321), p(25.5541, 53.1691)),
        (p(24.6546, 52.4256), p(25.0284, 52.8915), p(24.8082, 52.6824)),
        (p(24.42, 51.574), p(24.5009, 52.1688), p(24.4198, 51.8743)),
    ]

    /// Adds the closed bubble: as the design draws it, or the same shape wound the other way.
    private static func addBubble(to path: CGMutablePath, reversed: Bool) {
        guard reversed else {
            path.move(to: bubbleStart)
            for curve in bubbleCurves {
                path.addCurve(to: curve.end, control1: curve.control1, control2: curve.control2)
            }
            path.closeSubpath()
            return
        }
        // Backwards: the closing line first, then each curve from its end to its start, with
        // its controls swapped.
        let starts = [bubbleStart] + bubbleCurves.map(\.end)
        path.move(to: bubbleStart)
        path.addLine(to: starts[bubbleCurves.count])
        for index in bubbleCurves.indices.reversed() {
            let curve = bubbleCurves[index]
            path.addCurve(to: starts[index], control1: curve.control2, control2: curve.control1)
        }
        path.closeSubpath()
    }

    private static let outerPath: CGPath = {
        let path = CGMutablePath()
        addOuter(to: path)
        return path
    }()

    private static func addOuter(to path: CGMutablePath) {
        path.move(to: p(20.2944, 55.0711))
        path.addCurve(to: p(12.6009, 41.0869), control1: p(16.4103, 51.2913), control2: p(13.731, 46.4212))
        path.addCurve(to: p(13.953, 25.1366), control1: p(11.4709, 35.7525), control2: p(11.9418, 30.1977))
        path.addCurve(to: p(23.8874, 12.6855), control1: p(15.9643, 20.0754), control2: p(19.424, 15.7393))
        path.addCurve(to: p(39, 8), control1: p(28.3508, 9.63176), control2: p(33.6138, 8))
        path.addCurve(to: p(54.1126, 12.6855), control1: p(44.3862, 8), control2: p(49.6492, 9.63176))
        path.addCurve(to: p(64.047, 25.1366), control1: p(58.576, 15.7393), control2: p(62.0357, 20.0754))
        path.addCurve(to: p(65.3991, 41.0869), control1: p(66.0582, 30.1977), control2: p(66.5291, 35.7525))
        path.addCurve(to: p(57.7056, 55.0711), control1: p(64.269, 46.4212), control2: p(61.5897, 51.2913))
        path.addLine(to: p(41.2428, 71.0866))
        path.addCurve(to: p(39, 72), control1: p(40.6395, 71.6727), control2: p(39.8359, 72))
        path.addCurve(to: p(36.7572, 71.0866), control1: p(38.1641, 72), control2: p(37.3605, 71.6727))
        path.closeSubpath()
    }

    /// A point of the SVG, moved so the pin's box starts at (0, 0).
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x - 11.9418, y: y - 8)
    }
}

struct PinShape: Shape {
    func path(in rect: CGRect) -> Path { Path(PintivPinPath.path(in: rect)) }
}

