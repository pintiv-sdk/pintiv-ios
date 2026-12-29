import FeedbackCore
import QuartzCore
import UIKit

// MARK: Scrolling the app under pin mode
//
// Pin mode shows a frozen, masked screenshot. A drag past the touch slop scrolls the app's own
// scroll view under the finger instead: the overlay keeps the touch (UIKit can't hand a touch to
// another window once it began), hides the frozen image so the live app shows under the tint, and
// moves that scroll view's content offset itself, then lets it coast and settle as UIKit would. The
// pins are placed again from the live layout on every frame; once the scroll has settled, a new
// masked screenshot is taken and the screen freezes again where it is. The stepper and the edge
// markers use the same path to bring a pin to the middle of the screen.

/// The axis a scroll moved along: `x` across (a carousel, a page), `y` up and down. A `Bool` (true:
/// across), so it costs no type of its own.
typealias PinScrollAxis = Bool

extension PinScrollAxis {
    /// Across.
    static let x = true
    /// Up and down.
    static let y = false
}

extension UIScrollView {
    /// How far its content moved in the window since its offset was `offset` (the other way from
    /// the offset's change).
    @_optimize(size) @inline(never)
    func pintivContentShift(since offset: CGPoint) -> CGPoint {
        let now = contentOffset
        guard now.x.isFinite, now.y.isFinite else { return .zero }
        let start = convert(CGPoint.zero, to: nil)
        let end = convert(CGPoint(x: now.x - offset.x, y: now.y - offset.y), to: nil)
        return CGPoint(x: start.x - end.x, y: start.y - end.y)
    }
}

/// The scroll math, pure (no views).
enum PinScrollMath {
    /// How far past an edge a drag pulls the content, as UIKit's rubber band does: `overshoot`
    /// points of finger travel past the edge move the content less and less, never past
    /// `dimension`.
    static func rubberBand(_ overshoot: CGFloat, dimension: CGFloat) -> CGFloat {
        guard overshoot.isFinite, dimension > 0, dimension.isFinite else { return 0 }
        let sign: CGFloat = overshoot < 0 ? -1 : 1
        let x = abs(overshoot)
        let constant: CGFloat = 0.55
        return sign * (1 - 1 / (x * constant / dimension + 1)) * dimension
    }

    /// An offset the drag asks for, on one axis: inside `low...high` as is, past it with the rubber
    /// band (`bounces`), or held at the edge (no bounce).
    @_optimize(size)
    static func dragged(_ wanted: CGFloat, low: CGFloat, high: CGFloat, dimension: CGFloat, bounces: Bool) -> CGFloat {
        guard wanted.isFinite else { return low }
        let high = max(low, high)
        if wanted < low { return bounces ? low + rubberBand(wanted - low, dimension: dimension) : low }
        if wanted > high { return bounces ? high + rubberBand(wanted - high, dimension: dimension) : high }
        return wanted
    }

    static func clamped(_ value: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
        guard value.isFinite else { return low }
        return min(max(value, low), max(low, high))
    }

    /// Where a fling of `velocity` points per second coasts to from `start`, slowing by `rate` per
    /// millisecond (a scroll view's `decelerationRate`), as UIKit's deceleration does.
    static func projected(from start: CGFloat, velocity: CGFloat, rate: CGFloat) -> CGFloat {
        guard velocity.isFinite, rate > 0, rate < 1 else { return start }
        return start + velocity / 1000 * rate / (1 - rate)
    }

    /// The offset `elapsed` seconds into that fling, and its speed then (points per second).
    @_optimize(size)
    static func coasting(from start: CGFloat, velocity: CGFloat, rate: CGFloat,
                         elapsed: TimeInterval) -> (offset: CGFloat, velocity: CGFloat) {
        guard velocity.isFinite, rate > 0, rate < 1, elapsed > 0 else { return (start, velocity.isFinite ? velocity : 0) }
        let decay = pow(rate, CGFloat(elapsed * 1000))
        let offset = start + velocity / 1000 * rate * (1 - decay) / (1 - rate)
        return (offset, velocity * decay)
    }

    /// A paging scroll view's resting offset on one axis: the page the fling's projection lands
    /// nearest, at most one page from where the drag started (`startPage`), as UIKit pages.
    @_optimize(size)
    static func paged(offset: CGFloat, velocity: CGFloat, page: CGFloat, startPage: Int,
                      low: CGFloat, high: CGFloat) -> CGFloat {
        guard page > 0, page.isFinite, offset.isFinite, abs(offset / page) < 1e9 else {
            return clamped(offset, low: low, high: high)
        }
        var target = Int((offset / page).rounded())
        if velocity > 300 { target = startPage + 1 } else if velocity < -300 { target = startPage - 1 }
        target = min(max(target, startPage - 1), startPage + 1)
        return clamped(CGFloat(target) * page, low: low, high: high)
    }

    /// The offset, on one axis, that puts the content at `point` (in the scroll view's own
    /// coordinates, which move with the offset) at `middle` (the same coordinates), as near as the
    /// range allows.
    @_optimize(size)
    static func centering(point: CGPoint, middle: CGPoint, offset: CGPoint, axis: PinScrollAxis,
                          low: CGFloat, high: CGFloat) -> CGFloat {
        axis == .x ? clamped(offset.x + (point.x - middle.x), low: low, high: high)
            : clamped(offset.y + (point.y - middle.y), low: low, high: high)
    }

    /// Ease in and out, 0 to 1.
    static func eased(_ t: CGFloat) -> CGFloat {
        let t = min(max(t, 0), 1)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    /// The axis a drag mostly moved along.
    static func axis(of translation: CGPoint) -> PinScrollAxis {
        abs(translation.x) > abs(translation.y) ? .x : .y
    }
}

/// A scroll view's offset range: from its top-left inset to its content's end.
struct PinScrollRange: Equatable {
    var low: CGPoint
    var high: CGPoint

    @MainActor
    @_optimize(size)
    init(_ scrollView: UIScrollView) {
        let inset = scrollView.adjustedContentInset
        let size = scrollView.contentSize
        let bounds = scrollView.bounds.size
        low = CGPoint(x: -inset.left, y: -inset.top)
        high = CGPoint(x: max(low.x, size.width + inset.right - bounds.width),
                       y: max(low.y, size.height + inset.bottom - bounds.height))
    }

    init(low: CGPoint, high: CGPoint) {
        self.low = low
        self.high = high
    }

    /// Whether the content is longer than the scroll view along `axis`.
    func scrolls(_ axis: PinScrollAxis) -> Bool {
        axis == .x ? high.x - low.x > 0.5 : high.y - low.y > 0.5
    }
}

/// Finds the app's scroll view a drag should move.
@MainActor
enum PinScrollTarget {
    /// The scroll view under `point` (the app window's points) that a drag along `axis` moves: the
    /// innermost one that scrolls along it, else the innermost that scrolls at all (a sideways drag
    /// on a list still moves it, as without pintiv). Never pintiv's own views, a text view or a
    /// list's internal wrapper, nor one with scrolling turned off.
    @_optimize(size)
    static func scrollView(at point: CGPoint, in window: UIWindow, axis: PinScrollAxis) -> UIScrollView? {
        guard !(window is PintivOverlayWindow), window.bounds.contains(point) else { return nil }
        guard let hit = PinViewTree.deepestView(at: point, in: window) else { return nil }
        var fallback: UIScrollView?
        var current: UIView? = hit
        var steps = 0
        while let view = current, view !== window, steps < PinViewTree.maxDepth {
            if let scrollView = view as? UIScrollView, isScrollable(scrollView) {
                let range = PinScrollRange(scrollView)
                if range.scrolls(axis) { return scrollView }
                if fallback == nil, range.scrolls(axis == .x ? .y : .x) { fallback = scrollView }
            }
            current = view.superview
            steps += 1
        }
        return fallback
    }

    @_optimize(size)
    static func isScrollable(_ scrollView: UIScrollView) -> Bool {
        scrollView.isScrollEnabled && !(scrollView is UITextView) && !(scrollView is PinCanvasView)
            && !PinViewTree.isListWrapper(scrollView) && !scrollView.isHidden && scrollView.window != nil
    }
}

/// Where to scroll so a pin sits near the middle of what can be seen.
@MainActor
enum PinCentering {
    /// How far inside a scroll view's visible part a pin must be to count as in full view: its
    /// circle and a little room around it.
    static let inViewMargin: CGFloat = 32

    /// The offsets that bring `point` (window points) to the middle of the visible part of each
    /// scroll view it is in (or to `toward`, window points, when given), from `view` up: the innermost scroll view that scrolls along an axis
    /// takes that axis (a carousel inside a feed: the carousel across, the feed up and down). Only
    /// scroll views whose offset changes by more than half a point are listed.
    @_optimize(size)
    /// `keepsInView`: an axis along which the pin is already in full view (`inViewMargin` inside
    /// what the scroll view shows) isn't scrolled (the stepper's and the markers' jumps).
    static func targets(for point: CGPoint, from view: UIView?, in window: UIWindow,
                        toward: CGPoint? = nil, keepsInView: Bool = false) -> [(UIScrollView, CGPoint)] {
        guard point.x.isFinite, point.y.isFinite else { return [] }
        var targets: [(UIScrollView, CGPoint)] = []
        var settled = (x: false, y: false)
        var moved = point
        var current: UIView? = view
        var steps = 0
        while let candidate = current, candidate !== window, steps < PinViewTree.maxDepth, !(settled.x && settled.y) {
            if let scrollView = candidate as? UIScrollView, PinScrollTarget.isScrollable(scrollView) {
                let range = PinScrollRange(scrollView)
                let visible = PinViewTree.visibleArea(from: scrollView, in: window)
                // A goal outside what this scroll view shows is left to the ones around it (a short
                // list inside a feed: the feed moves).
                let reaches = toward.map {
                    visible.insetBy(dx: -0.5, dy: -0.5).contains($0)
                        || scrollView.superview.flatMap(PinViewTree.nearestScrollView(from:)) == nil
                } ?? true
                if visible.width > 0, visible.height > 0, reaches {
                    let local = scrollView.convert(moved, from: window)
                    let goal = toward.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
                        ?? CGPoint(x: visible.midX, y: visible.midY)
                    let middle = scrollView.convert(goal, from: window)
                    let offset = scrollView.contentOffset
                    var target = offset
                    let shown = visible.insetBy(dx: inViewMargin, dy: inViewMargin)
                    if keepsInView, toward == nil, !settled.x, range.scrolls(.x), shown.width > 0,
                       moved.x >= shown.minX, moved.x <= shown.maxX {
                        settled.x = true
                    }
                    if keepsInView, toward == nil, !settled.y, range.scrolls(.y), shown.height > 0,
                       moved.y >= shown.minY, moved.y <= shown.maxY {
                        settled.y = true
                    }
                    if !settled.x, range.scrolls(.x) {
                        target.x = PinScrollMath.centering(point: local, middle: middle, offset: offset, axis: .x,
                                                           low: range.low.x, high: range.high.x)
                        settled.x = true
                    }
                    if !settled.y, range.scrolls(.y) {
                        target.y = PinScrollMath.centering(point: local, middle: middle, offset: offset, axis: .y,
                                                           low: range.low.y, high: range.high.y)
                        // Toward a goal: a list stopped at its edge short of it leaves the rest to the
                        // scroll views around it.
                        settled.y = toward == nil || abs((target.y - offset.y) - (local.y - middle.y)) < 0.5
                    }
                    if abs(target.x - offset.x) > 0.5 || abs(target.y - offset.y) > 0.5 {
                        targets.append((scrollView, target))
                        // The content (and the pin with it) moves the other way in the window.
                        let start = scrollView.convert(CGPoint.zero, to: window)
                        let end = scrollView.convert(CGPoint(x: target.x - offset.x, y: target.y - offset.y), to: window)
                        moved.x -= end.x - start.x
                        moved.y -= end.y - start.y
                    }
                }
            }
            current = candidate.superview
            steps += 1
        }
        return targets
    }
}

/// Calls back on every screen refresh while it runs, without the display link holding its owner.
@MainActor
final class PinScrollFrames {
    private var link: CADisplayLink?
    private var onFrame: ((CFTimeInterval) -> Void)?

    var isRunning: Bool { link != nil }

    @_optimize(size)
    @_semantics("optimize.sil.specialize.generic.never") @inline(never)
    func start(_ onFrame: @escaping (CFTimeInterval) -> Void) {
        stop()
        self.onFrame = onFrame
        let link = CADisplayLink(target: PinScrollFrameProxy(self), selector: #selector(PinScrollFrameProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        onFrame = nil
    }

    @_optimize(size)
    fileprivate func tick(_ link: CADisplayLink) {
        guard let onFrame else { return }
        PintivFailSafe.run(.pins) { onFrame(link.timestamp) }
    }
}

/// The display link's target: it holds the frames object weakly (a display link retains its
/// target), and stops the link once that is gone.
private final class PinScrollFrameProxy: NSObject {
    weak var owner: PinScrollFrames?
    init(_ owner: PinScrollFrames) { self.owner = owner }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let owner else {
                link.invalidate()
                return
            }
            owner.tick(link)
        }
    }
}

/// Moves app scroll views: by a drag (then its fling and settle), or to given offsets (the stepper).
/// Main thread. Every step is bounded: a fling stops within `maxCoast` seconds, an animation within
/// its duration, and a scroll view that goes away ends it.
@MainActor
final class PinAppScroller {
    /// A scroll view that went away, or one that moved under us, ends the scroll.
    private weak var scrollView: UIScrollView?
    private let frames = PinScrollFrames()
    private var dragStart: CGPoint = .zero
    private var startPage: (x: Int, y: Int) = (0, 0)
    private var onFrame: () -> Void
    private var onSettled: (() -> Void)?
    /// The scroll views and offsets of an animation, and where each started.
    private var animation: [(view: UIScrollView, from: CGPoint, to: CGPoint)] = []
    /// The longest a fling coasts, in seconds.
    static let maxCoast: TimeInterval = 3
    /// Below this speed (points per second) a fling has stopped.
    static let restingSpeed: CGFloat = 8
    /// How long the stepper's scroll takes.
    static let centeringDuration: TimeInterval = 0.25
    /// How long a page snaps, or the content springs back from past its edge.
    static let snapDuration: TimeInterval = 0.25

    /// Whether the drag's scroll view (or an animation's) is still moving: a fling or a snap.
    private(set) var isMoving = false
    /// How far the drag moved the content, on each axis (for the event's `axis`).
    private(set) var travel: CGPoint = .zero

    init(onFrame: @escaping () -> Void) {
        self.onFrame = onFrame
    }

    var target: UIScrollView? { scrollView }

    /// Whether one scroll view moves (a drag, or an animation of one): the pins inside it can follow
    /// its offset alone between full placements.
    var movesOneView: Bool { animation.count <= 1 }

    // MARK: A drag

    /// The finger passed the touch slop on `scrollView`: anything it was doing (its own fling)
    /// stops, and the drag starts from where it is.
    @_optimize(size)
    func beginDrag(_ scrollView: UIScrollView) {
        stop()
        self.scrollView = scrollView
        // Setting the offset it is at stops the app's own deceleration.
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        dragStart = scrollView.contentOffset
        travel = .zero
        let size = scrollView.bounds.size
        startPage = (Self.page(of: dragStart.x, size: size.width), Self.page(of: dragStart.y, size: size.height))
    }

    /// The page `offset` is on, for pages `size` long (0 for an offset or size that isn't a number).
    static func page(of offset: CGFloat, size: CGFloat) -> Int {
        guard size > 0, size.isFinite, offset.isFinite, abs(offset / size) < 1e9 else { return 0 }
        return Int((offset / size).rounded())
    }

    /// The finger moved `translation` (overlay points) since the drag began.
    @_optimize(size)
    func drag(by translation: CGPoint) {
        guard let scrollView else { return }
        let range = PinScrollRange(scrollView)
        let size = scrollView.bounds.size
        var offset = scrollView.contentOffset
        let lock = scrollView.isDirectionalLockEnabled ? PinScrollMath.axis(of: translation) : nil
        if range.scrolls(.x) || scrollView.alwaysBounceHorizontal, lock != .y {
            offset.x = PinScrollMath.dragged(dragStart.x - translation.x, low: range.low.x, high: range.high.x,
                                             dimension: size.width, bounces: scrollView.bounces)
        }
        if range.scrolls(.y) || scrollView.alwaysBounceVertical, lock != .x {
            offset.y = PinScrollMath.dragged(dragStart.y - translation.y, low: range.low.y, high: range.high.y,
                                             dimension: size.height, bounces: scrollView.bounces)
        }
        set(scrollView, offset)
        travel = CGPoint(x: max(travel.x, abs(offset.x - dragStart.x)), y: max(travel.y, abs(offset.y - dragStart.y)))
        onFrame()
    }

    /// The finger lifted with `velocity` (overlay points per second): the content coasts, snaps to
    /// a page or springs back inside its edges, then `settled` is called once.
    @_optimize(size)
    @inline(never)
    @_semantics("optimize.sil.specialize.generic.never")
    func release(velocity: CGPoint, reduceMotion: Bool, settled: @escaping () -> Void) {
        guard let scrollView else {
            settled()
            return
        }
        onSettled = settled
        let range = PinScrollRange(scrollView)
        let offset = scrollView.contentOffset
        // The content moves against the finger.
        var speed = CGPoint(x: range.scrolls(.x) ? -velocity.x : 0, y: range.scrolls(.y) ? -velocity.y : 0)
        if !speed.x.isFinite { speed.x = 0 }
        if !speed.y.isFinite { speed.y = 0 }
        if scrollView.isPagingEnabled {
            let size = scrollView.bounds.size
            let target = CGPoint(
                x: range.scrolls(.x) ? PinScrollMath.paged(offset: offset.x, velocity: speed.x, page: size.width,
                                                           startPage: startPage.x, low: range.low.x, high: range.high.x) : offset.x,
                y: range.scrolls(.y) ? PinScrollMath.paged(offset: offset.y, velocity: speed.y, page: size.height,
                                                           startPage: startPage.y, low: range.low.y, high: range.high.y) : offset.y)
            animate([(scrollView, target)], duration: reduceMotion ? 0 : Self.snapDuration, settled: settled)
            return
        }
        let inside = CGPoint(x: PinScrollMath.clamped(offset.x, low: range.low.x, high: range.high.x),
                             y: PinScrollMath.clamped(offset.y, low: range.low.y, high: range.high.y))
        if inside != offset || (abs(speed.x) < Self.restingSpeed && abs(speed.y) < Self.restingSpeed) {
            // Past an edge (rubber band): back inside. At rest: done.
            animate([(scrollView, inside)], duration: inside == offset || reduceMotion ? 0 : Self.snapDuration,
                    settled: settled)
            return
        }
        coast(scrollView, from: offset, speed: speed, range: range)
    }

    @_optimize(size)
    private func coast(_ scrollView: UIScrollView, from start: CGPoint, speed: CGPoint, range: PinScrollRange) {
        isMoving = true
        let rate = scrollView.decelerationRate.rawValue
        var began: CFTimeInterval?
        frames.start { [weak self] now in
            guard let self else { return }
            guard let view = self.scrollView else {
                self.finish()
                return
            }
            let startTime = began ?? now
            began = startTime
            let elapsed = now - startTime
            let x = PinScrollMath.coasting(from: start.x, velocity: speed.x, rate: rate, elapsed: elapsed)
            let y = PinScrollMath.coasting(from: start.y, velocity: speed.y, rate: rate, elapsed: elapsed)
            var offset = CGPoint(x: x.offset, y: y.offset)
            // At an edge the content stops there (no bounce past it once the finger is up).
            let clamped = CGPoint(x: PinScrollMath.clamped(offset.x, low: range.low.x, high: range.high.x),
                                  y: PinScrollMath.clamped(offset.y, low: range.low.y, high: range.high.y))
            let hitX = clamped.x != offset.x, hitY = clamped.y != offset.y
            offset = clamped
            self.set(view, offset)
            self.onFrame()
            let restingX = abs(x.velocity) < Self.restingSpeed || hitX || speed.x == 0
            let restingY = abs(y.velocity) < Self.restingSpeed || hitY || speed.y == 0
            if (restingX && restingY) || elapsed >= Self.maxCoast { self.finish() }
        }
    }

    // MARK: To given offsets

    /// Moves each scroll view to its offset, eased over `duration` (at once for 0), then calls
    /// `settled` once.
    @_optimize(size)
    @inline(never)
    @_semantics("optimize.sil.specialize.generic.never")
    func animate(_ targets: [(UIScrollView, CGPoint)], duration: TimeInterval, settled: @escaping () -> Void) {
        frames.stop()
        onSettled = settled
        animation = targets.map { ($0.0, $0.0.contentOffset, $0.1) }
        if let first = targets.first?.0 { scrollView = first }
        if let first = animation.first {
            travel = CGPoint(x: max(travel.x, abs(first.to.x - first.from.x)), y: max(travel.y, abs(first.to.y - first.from.y)))
        }
        guard duration > 0, !animation.isEmpty else {
            for item in animation { set(item.view, item.to) }
            onFrame()
            finish()
            return
        }
        isMoving = true
        var began: CFTimeInterval?
        frames.start { [weak self] now in
            guard let self else { return }
            let startTime = began ?? now
            began = startTime
            let progress = CGFloat((now - startTime) / duration)
            let eased = PinScrollMath.eased(progress)
            for item in self.animation {
                self.set(item.view, CGPoint(x: item.from.x + (item.to.x - item.from.x) * eased,
                                            y: item.from.y + (item.to.y - item.from.y) * eased))
            }
            self.onFrame()
            if progress >= 1 { self.finish() }
        }
    }

    /// Stops at once where the content is (a finger down on a fling stops it, as in UIKit), without
    /// the settled callback: the caller goes on from here.
    @_optimize(size)
    func stop() {
        frames.stop()
        isMoving = false
        animation = []
        onSettled = nil
    }

    @_optimize(size)
    private func finish() {
        frames.stop()
        isMoving = false
        animation = []
        let settled = onSettled
        onSettled = nil
        settled?()
    }

    private func set(_ view: UIScrollView, _ offset: CGPoint) {
        guard offset.x.isFinite, offset.y.isFinite, view.contentOffset != offset else { return }
        view.contentOffset = offset
    }
}
