import UIKit

// Nudge the pin before sending. The dropped pin can be held and dragged
// while the dock is open: the keyboard and the text stay, a dashed outline follows the element
// under the pin, and letting go keeps the new spot (`pinNudged`, a count). VoiceOver's "Move pin"
// steps the pin through the elements nearest it. Only frames and view classes of the app's window
// are read (as the pin's anchor does): never text, labels or values.

enum PinNudgeStrings {
    /// VoiceOver's action on the pin and the screenshot.
    static let movePin = "Move pin"
}

/// What the pin points at on the app's window, as rectangles normalized to the window (0 to 1
/// from its top-left corner, as the pin is).
enum PinElements {
    /// An element this big (of the window's area) or bigger is the screen itself: no outline.
    static let maxAreaFraction: CGFloat = 0.6
    /// "Move pin" steps through this many elements at most, nearest first.
    static let maxCandidates = 12
    /// At most this many views are looked at for "Move pin" (bounded on any screen).
    static let maxViewsVisited = 600

    /// The element under the pin at `normalized`: the view the pin's anchor would target (the
    /// nearest one with an accessibility identifier, else the deepest), normalized; nil when
    /// there's none, or it is the whole screen.
    @MainActor
    @_optimize(size)
    static func frame(atNormalized normalized: CGPoint, in window: UIWindow) -> CGRect? {
        let bounds = window.bounds
        guard normalized.x.isFinite, normalized.y.isFinite, (0...1).contains(normalized.x),
              (0...1).contains(normalized.y), bounds.width > 0, bounds.height > 0 else { return nil }
        let point = CGPoint(x: bounds.minX + bounds.width * normalized.x, y: bounds.minY + bounds.height * normalized.y)
        guard let deepest = PinViewTree.deepestView(at: point, in: window), deepest !== window else { return nil }
        let scrollView = PinViewTree.nearestScrollView(from: deepest)
        // The view the pin's anchor would target (the nearest with an identifier, below the scroll
        // view, else the deepest), found without building its path: this runs on every drag frame.
        var target = deepest
        var current: UIView? = deepest
        var steps = 0
        while let view = current, view !== window, steps < PinViewTree.maxDepth {
            if view === scrollView, view !== deepest { break }
            if PinViewTree.usableIdentifier(view) != nil {
                target = view
                break
            }
            current = view.superview
            steps += 1
        }
        return normalizedRect(target.convert(target.bounds, to: window), in: bounds)
    }

    /// `rect` (window points) as a fraction of `bounds`, clipped to it; nil when it is empty,
    /// not finite, or covers `maxAreaFraction` of the window or more.
    @_optimize(size)
    static func normalizedRect(_ rect: CGRect, in bounds: CGRect) -> CGRect? {
        guard bounds.width > 0, bounds.height > 0, rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        let clipped = rect.intersection(bounds)
        guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4,
              clipped.width * clipped.height < bounds.width * bounds.height * maxAreaFraction else { return nil }
        return CGRect(x: (clipped.minX - bounds.minX) / bounds.width, y: (clipped.minY - bounds.minY) / bounds.height,
                      width: clipped.width / bounds.width, height: clipped.height / bounds.height)
    }

    /// The elements nearest `normalized` for "Move pin": the window's visible accessibility
    /// elements, controls and views with an identifier (none the whole screen), as normalized
    /// rectangles, nearest center first, without the one under the pin. Bounded walk.
    @MainActor
    @_optimize(size)
    static func nearby(_ normalized: CGPoint, in window: UIWindow) -> [CGRect] {
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        var found: [CGRect] = []
        var queue: [UIView] = [window]
        var visited = 0
        while !queue.isEmpty, visited < maxViewsVisited {
            let view = queue.removeFirst()
            visited += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            if view !== window, isElement(view),
               let rect = normalizedRect(view.convert(view.bounds, to: window), in: bounds) {
                found.append(rect)
            }
            queue.append(contentsOf: view.subviews)
        }
        return ordered(found, from: normalized)
    }

    /// `rects` by their centers' distance from `point` (nearest first), without the ones holding
    /// `point` and without near-duplicates (centers within 1% of each other), at most
    /// `maxCandidates`. Pure: the unit tests check it.
    @_optimize(size)
    static func ordered(_ rects: [CGRect], from point: CGPoint) -> [CGRect] {
        // The nearest first, by insertion (no general sort: the list is short, and this keeps the
        // SDK small). Equal distances keep their order. Near-duplicates of a nearer one are left out.
        var kept: [(rect: CGRect, distance: CGFloat)] = []
        for rect in rects where !rect.contains(point) {
            let d = distance(rect.center, point)
            var index = kept.count
            while index > 0, kept[index - 1].distance > d { index -= 1 }
            kept.insert((rect, d), at: index)
        }
        var result: [CGRect] = []
        for entry in kept where !result.contains(where: { distance($0.center, entry.rect.center) < 0.01 }) {
            result.append(entry.rect)
            if result.count == maxCandidates { break }
        }
        return result
    }

    @MainActor
    @_optimize(size)
    private static func isElement(_ view: UIView) -> Bool {
        view.isAccessibilityElement || view is UIControl || PinViewTree.usableIdentifier(view) != nil
    }

    @_optimize(size)
    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// The dashed outline around the element under the pin.
final class ElementOutlineView: UIView {
    private let shape = CAShapeLayer()

    @_optimize(size)
    init(color: UIColor) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        shape.fillColor = UIColor.clear.cgColor
        shape.strokeColor = color.cgColor
        shape.lineWidth = 2
        shape.lineDashPattern = [5, 4]
        layer.addSublayer(shape)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.frame = bounds
        shape.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 8).cgPath
    }
}
