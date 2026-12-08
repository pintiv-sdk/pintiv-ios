import Foundation

// The drawing marks sent with a screenshot (`meta.annotations`, §4): arrows, boxes, pen and
// highlight strokes, in points 0 to 1 of the screenshot. "Hide" is never one of them: it is a
// redaction, painted into the JPEG's pixels before upload (`CustomerMaskPainter`), so the server
// never learns where it was.

/// A point on the screenshot, as a fraction of its width and height from its top-left corner.
package struct DrawPoint: Sendable, Equatable {
    package var x: Double
    package var y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One drawing mark, as `meta.annotations` carries it.
package struct DrawAnnotation: Sendable, Equatable {
    /// What the mark is. There is no `hide`: the server answers `400` to one.
    package enum Kind: String, Sendable, CaseIterable {
        case arrow, box, pen, highlight

        /// Arrow (tail, then head) and box (opposite corners) are exactly 2 points.
        package var isTwoPoint: Bool { self == .arrow || self == .box }
    }

    package enum Color: String, Sendable, CaseIterable {
        case red, yellow, blue, white
    }

    package var kind: Kind
    package var color: Color
    package var points: [DrawPoint]

    package init(kind: Kind, color: Color, points: [DrawPoint]) {
        self.kind = kind
        self.color = color
        self.points = points
    }

    /// The JSON the spec asks for, each coordinate rounded to four places as `meta.annotation`'s.
    func jsonObject() -> [String: Any] {
        ["kind": kind.rawValue, "color": color.rawValue,
         "points": points.map { [SubmissionMeta.decimal($0.x), SubmissionMeta.decimal($0.y)] }]
    }
}

/// The server's limits on `meta.annotations`, and the thinning that keeps marks inside them.
package enum DrawAnnotations {
    /// At most this many marks.
    package static let maxMarks = 64
    /// At most this many points in all the marks together (and so in one stroke).
    package static let maxPoints = 2000
    /// How far (0 to 1 of the screenshot) a thinned stroke may stray from the drawn one before even
    /// spacing takes over.
    static let thinningTolerance = 0.0015

    /// The marks as the server accepts them: points not finite dropped and the rest clamped to 0...1;
    /// arrow and box with exactly 2 points (more: the first and the last; fewer: dropped); pen and
    /// highlight with 2 at least (fewer: dropped); the first `maxMarks` kept; then, while all the
    /// points together are over `maxPoints`, the strokes are thinned (Ramer–Douglas–Peucker, then
    /// even spacing), always keeping their ends. Pure and bounded: safe off the main thread.
    package static func sendable(_ marks: [DrawAnnotation]) -> [DrawAnnotation] {
        var kept: [DrawAnnotation] = []
        for mark in marks {
            guard kept.count < maxMarks else { break }
            var points = mark.points.compactMap(clamped)
            if mark.kind.isTwoPoint {
                guard points.count >= 2, let first = points.first, let last = points.last else { continue }
                points = [first, last]
            } else {
                guard points.count >= 2 else { continue }
                // Bounded before any thinning work: no stroke needs more than the whole budget.
                if points.count > maxPoints { points = evenlySpaced(points, count: maxPoints) }
            }
            kept.append(DrawAnnotation(kind: mark.kind, color: mark.color, points: points))
        }
        guard totalPoints(kept) > maxPoints else { return kept }

        // Over the budget: the strokes first lose the points that barely change their shape.
        for index in kept.indices where !kept[index].kind.isTwoPoint {
            kept[index].points = simplified(kept[index].points, tolerance: thinningTolerance)
        }
        guard totalPoints(kept) > maxPoints else { return kept }

        // Still over: each stroke keeps 2 points and a share of the rest of the budget in
        // proportion to its length in points, evenly spaced.
        let strokes = kept.indices.filter { !kept[$0].kind.isTwoPoint }
        let fixed = kept.count * 2
        let spare = maxPoints - fixed
        let extra = strokes.reduce(0) { $0 + kept[$1].points.count - 2 }
        guard spare >= 0, extra > 0 else { return kept }
        for index in strokes {
            let own = kept[index].points.count - 2
            let share = 2 + Int((Double(own) * Double(spare) / Double(extra)).rounded(.down))
            if share < kept[index].points.count {
                kept[index].points = evenlySpaced(kept[index].points, count: share)
            }
        }
        return kept
    }

    static func totalPoints(_ marks: [DrawAnnotation]) -> Int {
        marks.reduce(0) { $0 + $1.points.count }
    }

    private static func clamped(_ point: DrawPoint) -> DrawPoint? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return DrawPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }

    /// `count` points (2 at least) evenly spaced along `points` by index, the first and the last
    /// kept.
    static func evenlySpaced(_ points: [DrawPoint], count: Int) -> [DrawPoint] {
        let count = max(2, count)
        guard points.count > count, let last = points.last else { return points }
        let step = Double(points.count - 1) / Double(count - 1)
        var result: [DrawPoint] = []
        result.reserveCapacity(count)
        for slot in 0..<(count - 1) {
            result.append(points[min(points.count - 1, Int((Double(slot) * step).rounded()))])
        }
        result.append(last)
        return result
    }

    /// Ramer–Douglas–Peucker: the points whose removal would move the line by more than
    /// `tolerance`, with both ends. Iterative (no recursion depth to worry about).
    static func simplified(_ points: [DrawPoint], tolerance: Double) -> [DrawPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (start, end) = stack.popLast() {
            guard end - start > 1 else { continue }
            var farthest = start
            var distance = 0.0
            for index in (start + 1)..<end {
                let value = segmentDistance(points[index], points[start], points[end])
                if value > distance {
                    distance = value
                    farthest = index
                }
            }
            if distance > tolerance {
                keep[farthest] = true
                stack.append((start, farthest))
                stack.append((farthest, end))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// The distance from `point` to the segment `a`–`b`.
    static func segmentDistance(_ point: DrawPoint, _ a: DrawPoint, _ b: DrawPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}
