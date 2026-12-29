import FeedbackNetwork
import UIKit

// Pins stick to what they point at: the anchor recorded at drop, and where a pin goes when
// pin mode opens again. Only view classes, sibling indexes, accessibility identifiers, frames and
// scroll offsets are read: never text, labels or values. The math is in `PinAnchorMath` (pure);
// the view-tree walks in `PinViewTree` and `PinTargetResolver`.

/// Records what a dropped pin points at.
enum PinAnchorCapture {
    /// The anchor for the point at `normalized` (0 to 1 of `window`'s bounds): the deepest view
    /// there with an `accessibilityIdentifier`, else its structural path; the offset within it;
    /// the nearest scroll view. Nil when nothing is there. Main thread, under 5 ms; never text,
    /// labels or values; at most 1 KB and 24 levels.
    ///
    /// Every anchor passes the spec's `PinAnchor` rules (the server's `anchorSchema`), as the
    /// Android SDK's do: each path level an `AnchorPath` segment (`PinViewTree.path`), an
    /// identifier only when `id:<identifier>` is one (`PinViewTree.anchorIdentifier`), the scroll
    /// offset at least 0 and no `scroll` for a scroll view whose content has no size
    /// (`PinAnchor.sendableScroll`).
    ///
    /// An identifier above the nearest scroll view isn't used (it would pin to the scroll view's
    /// frame, not its content): the path is. Inside table and collection views, a cell is recorded
    /// by its index path (`<CellClass>:s<section>[<row>]`), so the row can be found again after
    /// reuse, even off screen; an identifier inside a cell (rows often share one) goes after the
    /// cell's path as `id:<identifier>`. A point on the scroll view itself (a gap, empty space)
    /// targets the scroll view, the same as its scroll container: placement then goes by the
    /// scroll offset (step 3). pintiv's own windows give nil.
    @MainActor
    static func capture(atNormalized normalized: CGPoint, in window: UIWindow) -> PinAnchor? {
        guard !(window is PintivOverlayWindow), !window.pintivExcludedFromCapture else { return nil }
        let bounds = window.bounds
        guard normalized.x.isFinite, normalized.y.isFinite, (0...1).contains(normalized.x),
              (0...1).contains(normalized.y), bounds.width > 0, bounds.height > 0 else { return nil }
        let point = CGPoint(x: bounds.minX + bounds.width * normalized.x, y: bounds.minY + bounds.height * normalized.y)
        guard let deepest = PinViewTree.deepestView(at: point, in: window), deepest !== window else { return nil }
        // Inside a view a wrapper SDK answered for (a Capacitor app's page, a Flutter view): its
        // element's key and route, when one holds the point (`ContentAnchoring`).
        if let content = ContentAnchoring.capture(at: point, deepest: deepest, in: window) { return content }
        let scrollView = PinViewTree.nearestScrollView(from: deepest)
        let found: (view: UIView, target: String)?
        if let scrollView, PinViewTree.isScrollGap(deepest, of: scrollView) {
            // A gap between cells, or empty space: the target is the scroll view (its scroll
            // container), so the pin moves with its content by the scroll offset (never a view
            // above it, fixed on screen).
            found = PinViewTree.identity(of: scrollView, in: window)
        } else {
            found = PinViewTree.target(for: deepest, boundary: scrollView, in: window,
                                       point: point,
                                       siblingsBehind: PintivWrapper.current?.platform == PinViewTree.flatteningWrapper)
        }
        guard var (targetView, target) = found.map({ ($0.view, $0.target) }) else { return nil }
        // A path cut back (past 24 levels or 512 characters) to the nearest scroll view or a view
        // above it would pin to something that doesn't scroll with that content. Still inside an
        // outer scroll view's content (a carousel's row of a feed), it keeps its path, in that one.
        // Otherwise the pin targets the scroll view as its scroll container, as in a gap (placed by
        // the scroll offset); nil when the scroll view itself can't be named (the pin keeps its x
        // and y).
        var holder = scrollView
        if let scrollView, targetView === scrollView || !targetView.isDescendant(of: scrollView) {
            if targetView !== scrollView, let outer = PinViewTree.nearestScrollView(from: targetView) {
                holder = outer
            } else {
                guard let named = PinViewTree.exactIdentity(of: scrollView, in: window) else { return nil }
                (targetView, target) = (scrollView, named)
            }
        }
        // The container names the scroll view itself (never an ancestor its path stopped at).
        let container = holder.flatMap { PinViewTree.exactIdentity(of: $0, in: window) }
        // A scroll view as the target goes by its container's name (a gap's anchor).
        if let holder, let container, targetView === holder { target = container }
        let offset = PinAnchorMath.offset(of: point, in: PinViewTree.anchorFrame(of: targetView, in: window))
        var scroll: PinAnchor.Scroll?
        if let holder, let container {
            scroll = PinAnchor.sendableScroll(PinAnchor.Scroll(container: container,
                                                               offsetX: Double(PinViewTree.scrollOffset(of: holder).x),
                                                               offsetY: Double(PinViewTree.scrollOffset(of: holder).y),
                                                               contentWidth: Double(holder.contentSize.width),
                                                               contentHeight: Double(holder.contentSize.height)))
        }
        return PinAnchorMath.fitted(PinAnchor(target: target, offsetX: offset.x, offsetY: offset.y, scroll: scroll))
    }
}

/// How a pin was placed, in the order the placement tries.
enum PinPlacementKind: Equatable {
    /// 1. Its target is on screen.
    case anchored
    /// 2. Its target is off screen, above or below: an edge marker.
    case offscreenAbove
    case offscreenBelow
    /// 3. By the scroll view's offset.
    case byScroll
    /// 4. The screenshot's x and y.
    case byScreen
    /// Not shown: a sheet is on top and neither the pin's target nor its scroll container is on it
    /// (the pin belongs to the screen under it, or to another screen).
    case notHere
}

struct PinPlacement: Equatable {
    var kind: PinPlacementKind
    /// Where the pin goes, 0 to 1 of the window (the screenshot). For an edge marker, x is the
    /// target's and y is 0 (above) or 1 (below).
    var normalized: CGPoint
    /// Where the pin's content is now in the window's points, off screen too (unclamped), when it
    /// was found by its target or its scroll view; nil for a pin placed by its screenshot position.
    /// Pin mode orders the stepper by it and scrolls the app to bring the pin to the middle.
    var point: CGPoint? = nil
    /// The view the pin was found by (its target, its row's list or its scroll view): the scroll
    /// views above it are the ones that can bring the pin into view. Held weakly.
    weak var source: UIView?
    /// Where its content can be seen (0 to 1 of the window), for a pin on screen near a bar drawn
    /// over its list: the pin is cut there. Nil: nothing cuts it.
    var clip: CGRect? = nil

    /// Equal by where the pin shows (its kind, spot and cut): the view it was found by isn't compared.
    static func == (lhs: PinPlacement, rhs: PinPlacement) -> Bool {
        lhs.kind == rhs.kind && lhs.normalized == rhs.normalized && lhs.clip == rhs.clip
    }
}

enum PinPlacer {
    /// Places each pin (by ID) against the app's window as it is now. A nil window: every pin by
    /// its screenshot position. Main thread.
    ///
    /// In order: (1) the target found and on screen: at its frame plus the offset; (2) the
    /// target found (or its row, by index path) but off screen: an edge marker; (3) the scroll
    /// container found (a scroll view, or a wrapper's `content:` one): the screenshot position moved
    /// by how far it scrolled since (an edge marker when that is off screen); (4) the screenshot
    /// position. The window's views are indexed once per call, so 200 pins cost one walk.
    ///
    /// `scope`: the presented sheet on top (`ScreenName.topSheetView`). Targets and scroll
    /// containers are then found in it alone, and a pin with an anchor found nowhere in it is
    /// `notHere` (never shown or counted) instead of going by its screenshot position.
    @MainActor
    @_optimize(size)
    static func place(_ pins: [PinSummary], in window: UIWindow?, scope: UIView? = nil) -> [String: PinPlacement] {
        var result: [String: PinPlacement] = [:]
        let usable: UIWindow? = window.flatMap { window in
            let bounds = window.bounds
            guard !(window is PintivOverlayWindow), bounds.width > 0, bounds.height > 0 else { return nil }
            return window
        }
        let resolver = usable.map { PinTargetResolver(window: $0, scope: scope?.window === $0 ? scope : nil) }
        for (index, pin) in pins.enumerated() {
            if let resolver, index < PinsPage.maxPins {
                result[pin.id] = placement(for: pin, resolver: resolver)
            } else {
                result[pin.id] = PinPlacement(kind: .byScreen, normalized: PinAnchorMath.screenPoint(pin))
            }
        }
        return result
    }

    @MainActor
    @_optimize(size)
    static func placement(for pin: PinSummary, resolver: PinTargetResolver) -> PinPlacement {
        let screen = PinAnchorMath.screenPoint(pin)
        guard let anchor = pin.anchor else { return PinPlacement(kind: .byScreen, normalized: screen) }
        let window = resolver.window
        let size = window.bounds.size
        // 1 and 2: the target (or its row). A pin in a scroll view's gap targets the scroll view
        // itself (its target is its scroll container): its content position is step 3's, exact
        // even when the content grew, so step 1 is skipped.
        let isGap = anchor.scroll?.container == anchor.target
        // The scroll container, found once: step 3 places by it, and step 1 asks where it says the
        // pin's content is now (`near`), which picks the view an older SDK's path (one that counted
        // UIKit's own views) named under a scroll view.
        let recorded = CGPoint(x: screen.x * size.width, y: screen.y * size.height)
        var now: (offset: CGPoint, visible: CGRect, view: UIView?)?
        // A wrapper's scrolled content (`content:`) is looked up only when step 1 doesn't find the
        // target. A scroll view is measured as recorded (`PinViewTree.scrollOffset`).
        if let scroll = anchor.scroll, !scroll.container.hasPrefix(ContentAnchoring.prefix) {
            now = resolver.scrollView(scroll.container).map {
                (PinViewTree.scrollOffset(of: $0), resolver.visibleArea(from: $0), $0)
            }
        }
        func scrolled(_ scroll: PinAnchor.Scroll, to offset: CGPoint) -> CGPoint {
            PinAnchorMath.scrolled(recorded, recordedOffset: CGPoint(x: scroll.offsetX, y: scroll.offsetY),
                                   currentOffset: offset)
        }
        // Only while the content is the size it was at the drop: content that grew or shrank moved
        // under the pin, and then the view the path names as this SDK counts it is the one to follow.
        let near = anchor.scroll.flatMap { scroll -> CGPoint? in
            guard let now, let scrollView = now.view as? UIScrollView,
                  abs(Double(scrollView.contentSize.width) - scroll.contentWidth) < 1,
                  abs(Double(scrollView.contentSize.height) - scroll.contentHeight) < 1 else { return nil }
            return scrolled(scroll, to: now.offset)
        }
        if !isGap, let location = resolver.locate(anchor.target, near: near) {
            let point = PinAnchorMath.point(in: location.frame, offsetX: anchor.offsetX, offsetY: anchor.offsetY)
            let placed = PinAnchorMath.classify(point, visible: location.visible, windowSize: size, onScreen: .anchored)
            return located(reachable(placed, point: point, from: location.view, resolver: resolver, screen: screen),
                           point: point, view: location.view)
        }
        // 3: the scroll container, by how far it scrolled since the drop: a scroll view, or a wrapper's
        // scrolled content (`content:`, from its last answer: a lazy list's row it let go).
        if let scroll = anchor.scroll, scroll.container.hasPrefix(ContentAnchoring.prefix) {
            now = resolver.locateContentScroll(scroll.container, for: anchor.target).map { ($0.offset, $0.visible, nil) }
        }
        if let scroll = anchor.scroll, let now {
            let point = scrolled(scroll, to: now.offset)
            let placed = PinAnchorMath.classify(point, visible: now.visible, windowSize: size, onScreen: .byScroll)
            return located(reachable(placed, point: point, from: now.view, resolver: resolver, screen: screen),
                           point: point, view: now.view)
        }
        // Not on the sheet on top: never placed by its screenshot position there.
        if resolver.scope != nil { return PinPlacement(kind: .notHere, normalized: screen) }
        // 4.
        return PinPlacement(kind: .byScreen, normalized: screen)
    }

    /// `placed` with where its content is (`point`, window points) and the view it was found by,
    /// unless it fell back to its screenshot position.
    @_optimize(size) @inline(never)
    static func located(_ placed: PinPlacement, point: CGPoint, view: UIView?) -> PinPlacement {
        guard placed.kind != .byScreen, placed.kind != .notHere, point.x.isFinite, point.y.isFinite else { return placed }
        var result = placed
        result.point = point
        result.source = view
        return result
    }

    /// `placed` as is, unless it is an edge marker for a point the scroll views it is in can't bring
    /// on screen (`canScroll`): then the pin's screenshot position (step 4), never a marker pointing
    /// where the screen can't scroll. A `from` of nil (a wrapper's `content:` target) keeps the marker.
    @MainActor
    static func reachable(_ placed: PinPlacement, point: CGPoint, from view: UIView?, resolver: PinTargetResolver,
                          screen: CGPoint) -> PinPlacement {
        guard placed.kind == .offscreenAbove || placed.kind == .offscreenBelow, let view,
              !canScroll(to: point, from: view, resolver: resolver) else { return placed }
        return PinPlacement(kind: .byScreen, normalized: screen)
    }

    /// Whether `point` (window points, off screen) can be scrolled into view, along each axis it is
    /// off on. From `view` up (itself included), each scroll view with a visible part (its bounds
    /// cut to the window and every clipping view above, `visibleArea`) settles the axes the point is
    /// off that part on and it can scroll along (an offset in its range, insets included, that
    /// brings the point into the part); an axis it can't scroll along is left to the scroll views
    /// above (a carousel inside a feed). False when an axis is left unsettled after a scroll view
    /// had it: the point is past the content's top or bottom (outside its content, or the scroll
    /// view already at that end). True when no scroll view has the point off its visible part (a
    /// fixed view off the window keeps its marker, as before).
    @MainActor
    static func canScroll(to point: CGPoint, from view: UIView, resolver: PinTargetResolver) -> Bool {
        let window = resolver.window
        var open = (x: false, y: false)
        var met = false
        var current: UIView? = view
        var steps = 0
        while let candidate = current, candidate !== window, steps < PinViewTree.maxDepth {
            if let scrollView = candidate as? UIScrollView, !(candidate is UITextView) {
                let visible = scrollView.convert(resolver.visibleArea(from: scrollView), from: window)
                if !visible.isNull, visible.width > 0, visible.height > 0 {
                    let local = scrollView.convert(point, from: window)
                    let inset = scrollView.adjustedContentInset
                    let size = scrollView.contentSize
                    let bounds = scrollView.bounds
                    func settles(_ at: CGFloat, _ low: CGFloat, _ high: CGFloat, offset: CGFloat,
                                 min: CGFloat, max: CGFloat) -> Bool? {
                        if at >= low, at <= high { return nil }
                        // The offset moves by d in [min - offset, max - offset]; the part then holds
                        // the point for d in [at - high, at - low].
                        let upper = Swift.max(min, max) - offset
                        return Swift.max(min - offset, at - high) <= Swift.min(upper, at - low)
                    }
                    let alongX = settles(local.x, visible.minX, visible.maxX, offset: scrollView.contentOffset.x,
                                         min: -inset.left, max: size.width + inset.right - bounds.width)
                    let alongY = settles(local.y, visible.minY, visible.maxY, offset: scrollView.contentOffset.y,
                                         min: -inset.top, max: size.height + inset.bottom - bounds.height)
                    if alongX != nil || alongY != nil { met = true }
                    // Off on an axis: settled here when this scroll view can get it there, else left open.
                    if let alongX { open.x = !alongX }
                    if let alongY { open.y = !alongY }
                    if met, !open.x, !open.y { return true }
                }
            }
            current = candidate.superview
            steps += 1
        }
        return !met || (!open.x && !open.y)
    }
}

/// The placement and capture math, pure (no views): each placement step's numbers.
enum PinAnchorMath {
    /// The point within `frame`, 0 to 1 from its top-left corner (0.5 for an empty side).
    static func offset(of point: CGPoint, in frame: CGRect) -> (x: Double, y: Double) {
        func fraction(_ value: CGFloat, _ origin: CGFloat, _ length: CGFloat) -> Double {
            guard length > 0, length.isFinite, value.isFinite else { return 0.5 }
            return Double(min(max((value - origin) / length, 0), 1))
        }
        return (fraction(point.x, frame.minX, frame.width), fraction(point.y, frame.minY, frame.height))
    }

    /// Step 1's point: `frame`'s origin plus the offset (clamped to 0 to 1) of its size.
    static func point(in frame: CGRect, offsetX: Double, offsetY: Double) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * CGFloat(clampedUnit(offsetX)),
                y: frame.minY + frame.height * CGFloat(clampedUnit(offsetY)))
    }

    /// Step 3's point: where the content under `recorded` (window points) is now, the scroll view
    /// having moved from `recordedOffset` to `currentOffset`.
    static func scrolled(_ recorded: CGPoint, recordedOffset: CGPoint, currentOffset: CGPoint) -> CGPoint {
        CGPoint(x: recorded.x + (recordedOffset.x - currentOffset.x), y: recorded.y + (recordedOffset.y - currentOffset.y))
    }

    /// `point` (window points) inside `visible`: `onScreen` there. Otherwise an edge marker: above
    /// or below `visible` (off to a side only: the nearer of the two), x kept within the window.
    static func classify(_ point: CGPoint, visible: CGRect, windowSize: CGSize, onScreen: PinPlacementKind) -> PinPlacement {
        let x = windowSize.width > 0 ? Double(point.x / windowSize.width) : 0.5
        let y = windowSize.height > 0 ? Double(point.y / windowSize.height) : 0.5
        let area = visible.isNull ? CGRect(origin: .zero, size: windowSize) : visible
        if area.width > 0, area.height > 0, point.x >= area.minX, point.x <= area.maxX,
           point.y >= area.minY, point.y <= area.maxY {
            var placed = PinPlacement(kind: onScreen, normalized: CGPoint(x: clampedUnit(x), y: clampedUnit(y)))
            placed.clip = clipRect(area, near: point, windowSize: windowSize)
            return placed
        }
        let above = point.y < area.minY || (point.y <= area.maxY && point.y < area.midY)
        return PinPlacement(kind: above ? .offscreenAbove : .offscreenBelow,
                            normalized: CGPoint(x: clampedUnit(x), y: above ? 0 : 1))
    }

    /// How far a pin reaches around its point (its circle and ring), in points.
    static let pinReach: CGFloat = 18

    /// `visible` as 0 to 1 of the window, when a pin at `point` reaches past one of its edges (it is
    /// cut there); nil when the whole pin shows inside it.
    @_optimize(size)
    static func clipRect(_ visible: CGRect, near point: CGPoint, windowSize: CGSize) -> CGRect? {
        guard windowSize.width > 0, windowSize.height > 0, visible.width > 0, visible.height > 0 else { return nil }
        let pin = CGRect(x: point.x - pinReach, y: point.y - pinReach, width: 2 * pinReach, height: 2 * pinReach)
        if visible.insetBy(dx: -0.5, dy: -0.5).contains(pin) { return nil }
        return CGRect(x: visible.minX / windowSize.width, y: visible.minY / windowSize.height,
                      width: visible.width / windowSize.width, height: visible.height / windowSize.height)
    }

    /// The pin's screenshot position, kept within 0 to 1.
    static func screenPoint(_ pin: PinSummary) -> CGPoint {
        CGPoint(x: clampedUnit(pin.x), y: clampedUnit(pin.y))
    }

    static func clampedUnit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0.5
    }

    /// The anchor as submit sends it (`PinAnchor.sendable`): within the spec's rules and 1 KB,
    /// without its scroll when only that is too much. Nil when its target can't be sent.
    static func fitted(_ anchor: PinAnchor) -> PinAnchor? {
        anchor.sendable
    }
}

/// Walks of the app's view tree for capture.
enum PinViewTree {
    static let idPrefix = "id:"
    static let pathPrefix = "path:"
    /// Between a cell's class and its index path (`<CellClass>:s<section>[<row>]`): a class's
    /// segment never holds `:` (`segmentName`).
    static let cellMarker = ":s"
    /// The longest path a capture writes, in characters: the longest target this SDK reads back.
    static let maxPathLength = 512
    /// The largest index (a sibling's, a row's or a section's) an `AnchorPath` segment holds.
    static let maxIndex = 9999
    static let maxDepth = 128
    static let maxClassNameLength = 64
    static let maxIdentifierLength = 256

    /// The deepest visible view whose bounds hold `point` (in `root`'s coordinates), front-most
    /// first, reaching views with `isUserInteractionEnabled` off too. Hidden and transparent views
    /// (and their subviews) are skipped, as are scroll indicators and UIKit's scroll edge effect
    /// (`isSystemDecoration`). The app's own classes are
    /// never asked anything (their `point(inside:)` or `hitTest` may expect an event or change
    /// state): only UIKit's known touch pass-through containers (such as iOS 26's full-screen
    /// bar host) are, so the content under them is found; one that takes no touch itself is
    /// looked behind.
    @MainActor
    static func deepestView(at point: CGPoint, in root: UIView, depth: Int = 0) -> UIView? {
        guard depth < maxDepth, !root.isHidden, root.alpha > 0.01, root.bounds.contains(point) else { return nil }
        let passThrough = depth > 0 && isSystemPassThrough(root)
        if passThrough, !root.point(inside: point, with: nil) { return nil }
        for subview in root.subviews.reversed()
            where !isScrollIndicator(subview) && !isSystemDecoration(subview) && !isWrapperDecoration(subview) {
            if let hit = deepestView(at: subview.convert(point, from: root), in: subview, depth: depth + 1) {
                return hit
            }
        }
        if passThrough, root.isUserInteractionEnabled, root.hitTest(point, with: nil) == nil { return nil }
        return root
    }

    /// Class name parts of UIKit's touch pass-through containers.
    static let passThroughNames = ["Passthrough", "PassThrough", "FloatingBar"]
    @MainActor private static var passThroughClasses: [ObjectIdentifier: Bool] = [:]

    /// Whether `view` is one of UIKit's touch pass-through containers: a known name, from a
    /// system framework (never an app's class, whatever its name). Cached per class.
    @MainActor
    static func isSystemPassThrough(_ view: UIView) -> Bool {
        isSystemClass(of: view, named: passThroughNames, cache: &passThroughClasses)
    }

    /// Class name parts of UIKit's decorations over or under a scroll view's content that never
    /// take a touch: iOS 26's scroll edge effect (`ScrollEdgeEffectView` and its backdrop, the blur
    /// along the visible edges, each in a full-size touch pass-through container inside every
    /// table, collection and scroll view). Never a pin's target: the content under them is.
    static let decorationNames = ["ScrollEdgeEffect"]
    @MainActor private static var decorationClasses: [ObjectIdentifier: Bool] = [:]

    /// Whether `view` is one of UIKit's decorations: a known name, from a system framework (never
    /// an app's class, whatever its name). Cached per class. Looked past like a scroll indicator.
    @MainActor
    static func isSystemDecoration(_ view: UIView) -> Bool {
        isSystemClass(of: view, named: decorationNames, cache: &decorationClasses)
    }

    /// A wrapper's own views that draw over the app and are never what a person points at (React
    /// Native's full-screen debugging overlay in development builds), looked past like a scroll
    /// indicator (main thread only; nil in a native app). Set through `Pintiv.setAnchorIgnoredViews`.
    @MainActor static var wrapperDecoration: (@MainActor (UIView) -> Bool)?

    @MainActor
    static func isWrapperDecoration(_ view: UIView) -> Bool {
        wrapperDecoration?(view) ?? false
    }

    /// Whether `view`'s class has one of `names` in its name and comes from a system framework.
    /// Cached per class (at most 512 classes).
    @MainActor
    private static func isSystemClass(of view: UIView, named names: [String],
                                      cache: inout [ObjectIdentifier: Bool]) -> Bool {
        let type: AnyClass = type(of: view)
        let key = ObjectIdentifier(type)
        if let known = cache[key] { return known }
        let name = NSStringFromClass(type)
        let result = names.contains { name.contains($0) }
            && Bundle(for: type).bundlePath.contains("/System/Library/")
        if cache.count < 512 { cache[key] = result }
        return result
    }

    /// The scroll view nearest `view` (itself included). Text views don't count, nor a table's or
    /// collection's internal wrapper (a scroll view directly inside one, which never scrolls).
    @MainActor
    static func nearestScrollView(from view: UIView) -> UIScrollView? {
        var current: UIView? = view
        var steps = 0
        while let candidate = current, steps < maxDepth {
            if let scrollView = candidate as? UIScrollView, !(candidate is UITextView),
               !isListWrapper(scrollView) { return scrollView }
            current = candidate.superview
            steps += 1
        }
        return nil
    }

    /// The target for `deepest`: the nearest view (itself or an ancestor, below `boundary` unless
    /// it is `deepest`) with an identifier, else `deepest`'s path.
    @MainActor
    static func target(for deepest: UIView, boundary: UIView?, in window: UIWindow, point: CGPoint? = nil,
                       siblingsBehind: Bool = false) -> (view: UIView, target: String)? {
        var current: UIView? = deepest
        var steps = 0
        while let view = current, view !== window, steps < maxDepth {
            if view === boundary, view !== deepest { break }
            if anchorIdentifier(view) != nil, let found = identity(of: view, in: window) { return found }
            if siblingsBehind, let point, let behind = identifiedSiblingBehind(view, at: point, in: window),
               let found = identity(of: behind, in: window) {
                return found
            }
            current = view.superview
            steps += 1
        }
        return path(to: deepest, in: window)
    }

    /// The wrapper whose renderer flattens views (React Native's Fabric): only under it does a pin take
    /// an identified view behind the touched one (Capacitor, Flutter and KMP draw no such siblings).
    static let flatteningWrapper = "react_native"

    /// Under React Native: the nearest view behind `view` in the same parent that has an
    /// identifier and holds `point` (window coordinates). React Native's renderer lifts a view's
    /// children out of it into its parent when the view only lays them out (Fabric's view
    /// flattening): a row with a `testID` then sits behind its own text, as a sibling, not around
    /// it. At most 64 siblings are looked at; hidden and transparent ones are skipped.
    @MainActor
    static func identifiedSiblingBehind(_ view: UIView, at point: CGPoint, in window: UIWindow) -> UIView? {
        guard let parent = view.superview, let index = parent.subviews.firstIndex(where: { $0 === view }) else { return nil }
        var looked = 0
        for sibling in parent.subviews[..<index].reversed() {
            looked += 1
            if looked > 64 { break }
            guard !sibling.isHidden, sibling.alpha > 0.01, usableIdentifier(sibling) != nil,
                  sibling.convert(sibling.bounds, to: window).contains(point) else { continue }
            // Its identifier checked against the spec's rules only once it holds the point.
            if anchorIdentifier(sibling) != nil { return sibling }
        }
        return nil
    }

    /// A view's own identity, with the view it names: `id:` with its identifier (inside a table or
    /// collection cell, where rows often share identifiers: the cell's path then `id:<identifier>`),
    /// else its path (which may name an ancestor: see `path`).
    @MainActor
    static func identity(of view: UIView, in window: UIWindow) -> (view: UIView, target: String)? {
        guard let identifier = anchorIdentifier(view) else { return path(to: view, in: window) }
        if let cell = cell(containing: view) {
            return path(to: cell, in: window, leaf: (view, idPrefix + identifier))
        }
        return (view, idPrefix + identifier)
    }

    /// `identity(of:in:)` when it names `view` itself (not an ancestor its path stopped at).
    @MainActor
    static func exactIdentity(of view: UIView, in window: UIWindow) -> String? {
        identity(of: view, in: window).flatMap { $0.view === view ? $0.target : nil }
    }

    /// The window's bounds cut to every scroll view (and clipping view) from `start` up: where
    /// content inside `start` can be seen.
    @MainActor
    static func visibleArea(from start: UIView?, in window: UIWindow) -> CGRect {
        var area = window.bounds
        var current: UIView? = start
        var steps = 0
        var seenScrollView = false
        while let candidate = current, candidate !== window, steps < PinViewTree.maxDepth {
            if let scrollView = candidate as? UIScrollView, !(scrollView is UITextView) {
                // Content under the bars a scroll view insets itself for (a translucent navigation
                // bar, a tab bar) is behind them: what shows is inside the insets.
                let inset = scrollView.adjustedContentInset
                var visible = scrollView.bounds
                visible.origin.y += max(0, inset.top)
                visible.size.height = max(0, visible.height - max(0, inset.top) - max(0, inset.bottom))
                area = area.intersection(candidate.convert(visible, to: window))
            } else if candidate is UIScrollView || candidate.clipsToBounds {
                area = area.intersection(candidate.convert(candidate.bounds, to: window))
            }
            // From the nearest scroll view up: an app's bar drawn over the content (a fixed header
            // over a list, a filter row, a bottom bar) hides what scrolls under it.
            if seenScrollView || candidate is UIScrollView {
                seenScrollView = true
                area = coveredBySiblings(of: candidate, area: area, in: window)
            }
            current = candidate.superview
            steps += 1
        }
        return area.isNull ? .zero : area
    }

    /// `area` (window points) less the bars drawn over it by `view`'s later siblings: a visible,
    /// filled view across nearly all of its width (90%) that covers its top or bottom edge, and less
    /// than half its height (an overlay over the whole screen is no bar). The area's top moves below
    /// such a bar (its bottom above one at the bottom).
    @MainActor
    @_optimize(size)
    static func coveredBySiblings(of view: UIView, area: CGRect, in window: UIWindow) -> CGRect {
        guard let parent = view.superview, !area.isNull, area.width > 0, area.height > 0,
              let index = parent.subviews.firstIndex(where: { $0 === view }), index + 1 < parent.subviews.count
        else { return area }
        var area = area
        for sibling in parent.subviews[(index + 1)...] where isBar(sibling) {
            let rect = sibling.convert(sibling.bounds, to: window)
            guard rect.width >= area.width * 0.9, rect.height < area.height * 0.5,
                  rect.minX <= area.minX + area.width * 0.05, rect.maxX >= area.maxX - area.width * 0.05 else { continue }
            if rect.minY <= area.minY + 1, rect.maxY > area.minY {
                let top = min(area.maxY, rect.maxY)
                area = CGRect(x: area.minX, y: top, width: area.width, height: max(0, area.maxY - top))
            } else if rect.maxY >= area.maxY - 1, rect.minY < area.maxY {
                let bottom = max(area.minY, rect.minY)
                area = CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, bottom - area.minY))
            }
        }
        return area
    }

    /// A view drawn as a bar: shown, not see-through (its own fill at least half opaque, or a blur
    /// or bar of the system's).
    @MainActor
    @_optimize(size)
    private static func isBar(_ view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0.01, view.window != nil else { return false }
        if view is UIVisualEffectView || view is UINavigationBar || view is UIToolbar || view is UITabBar
            || view is UISearchBar { return true }
        var alpha: CGFloat = 0
        guard let fill = view.backgroundColor, fill.getRed(nil, green: nil, blue: nil, alpha: &alpha) || fill.getWhite(nil, alpha: &alpha)
        else { return false }
        return alpha >= 0.5
    }

    @MainActor
    static func isListWrapper(_ scrollView: UIScrollView) -> Bool {
        guard !(scrollView is UITableView), !(scrollView is UICollectionView) else { return false }
        return scrollView.superview is UITableView || scrollView.superview is UICollectionView
    }

    /// Whether `view` (the deepest under a point) is `scrollView`'s own surface: the scroll view
    /// itself (a gap between cells, empty space) or a table's or collection's background view.
    @MainActor
    static func isScrollGap(_ view: UIView, of scrollView: UIScrollView) -> Bool {
        if view === scrollView { return true }
        if let wrapper = view as? UIScrollView, isListWrapper(wrapper), wrapper.superview === scrollView { return true }
        if let table = scrollView as? UITableView, let background = table.backgroundView { return background === view }
        if let collection = scrollView as? UICollectionView, let background = collection.backgroundView {
            return background === view
        }
        return false
    }

    /// How far `scrollView` has scrolled from its content's top-left corner, insets included (as
    /// `anchorFrame` measures the content, and as Android's scroll offsets are): 0 at rest under a
    /// navigation bar, where `contentOffset` is minus the bar's height; at least 0 (an overscroll as
    /// 0), as the spec takes it. Capture and placement both measure it so, so the difference
    /// between two is exact.
    @MainActor
    static func scrollOffset(of scrollView: UIScrollView) -> CGPoint {
        let inset = scrollView.adjustedContentInset
        let x = scrollView.contentOffset.x + inset.left, y = scrollView.contentOffset.y + inset.top
        return CGPoint(x: x.isFinite ? max(0, x) : 0, y: y.isFinite ? max(0, y) : 0)
    }

    /// The frame (window points) a target's offset is measured in: its bounds; for a scroll view,
    /// its whole scrollable content (insets included, at least its bounds' size), so the point
    /// moves with the content.
    @MainActor
    static func anchorFrame(of view: UIView, in window: UIWindow) -> CGRect {
        guard let scrollView = view as? UIScrollView, !(view is UITextView) else {
            return view.convert(view.bounds, to: window)
        }
        return scrollView.convert(contentRect(of: scrollView), to: window)
    }

    /// A scroll view's whole scrollable content in its own coordinates, insets included, at least
    /// its bounds' size: every point it can scroll into view.
    @MainActor
    static func contentRect(of scrollView: UIScrollView) -> CGRect {
        let inset = scrollView.adjustedContentInset
        let size = scrollView.contentSize
        return CGRect(x: -inset.left, y: -inset.top,
                      width: max(size.width + inset.left + inset.right, scrollView.bounds.width),
                      height: max(size.height + inset.top + inset.bottom, scrollView.bounds.height))
    }

    /// The nearest table or collection cell holding `view` (itself included).
    @MainActor
    static func cell(containing view: UIView) -> UIView? {
        var current: UIView? = view
        var steps = 0
        while let candidate = current, steps < maxDepth {
            if candidate is UITableViewCell || candidate is UICollectionViewCell { return candidate }
            current = candidate.superview
            steps += 1
        }
        return nil
    }

    /// `path:<ViewControllerClass>/<ViewClass>[<index>]/…` from the nearest view controller's
    /// root view (exclusive) down to `view`, then `leaf` when given (an identified view in a cell,
    /// as `id:<identifier>`); a table or collection cell as `<CellClass>:s<section>[<row>]`; with
    /// the view it names. Every level is an `AnchorPath` segment (`segmentName`). A level that
    /// can't be one (an index over 9,999), and every level past 24 in all or past 512 characters,
    /// is left out with the levels under it: the path then names the deepest ancestor that fits,
    /// never a cut one. Nil when `view` isn't in `window`.
    @MainActor
    static func path(to view: UIView, in window: UIWindow,
                     leaf: (view: UIView, segment: String)? = nil) -> (view: UIView, target: String)? {
        var levels: [(view: UIView, segment: String?)] = leaf.map { [($0.view, $0.segment)] } ?? []
        var current: UIView? = view
        var root: (view: UIView, name: String)?
        var steps = 0
        while let candidate = current, steps < maxDepth {
            steps += 1
            if let controller = candidate.next as? UIViewController, controller.viewIfLoaded === candidate {
                root = (candidate, className(controller))
                break
            }
            if candidate === window {
                root = (candidate, className(window))
                break
            }
            guard let superview = candidate.superview else { return nil }
            if let cell = candidate as? UITableViewCell, let table = ancestor(of: cell, as: UITableView.self),
               let indexPath = table.indexPath(for: cell) {
                levels.append((cell, cellSegment(cell, section: indexPath.section, row: indexPath.row)))
                current = table
                continue
            }
            if let cell = candidate as? UICollectionViewCell, let collection = ancestor(of: cell, as: UICollectionView.self),
               let indexPath = collection.indexPath(for: cell) {
                levels.append((cell, cellSegment(cell, section: indexPath.section, row: indexPath.item)))
                current = collection
                continue
            }
            let segment = siblingIndex(of: candidate, in: superview).flatMap { index in
                index <= maxIndex ? segmentName(className(candidate), max: 64) + "[\(index)]" : nil
            }
            levels.append((candidate, segment))
            current = superview
        }
        guard let root else { return nil }
        var target = pathPrefix + rootSegment(root.name)
        var named = root.view
        var count = 1
        for level in levels.reversed() {
            guard let segment = level.segment, count < PinAnchor.maxLevels,
                  target.utf8.count + 1 + segment.utf8.count <= maxPathLength else { break }
            target += "/" + segment
            named = level.view
            count += 1
        }
        return (named, target)
    }

    /// `view`'s index among `parent`'s subviews, as a path level counts it:
    /// under a scroll view, UIKit's own views there (`isScrollChrome`) aren't counted, as UIKit
    /// adds, removes and moves them on its own (the scroll indicators go to the end on every
    /// flash, after content added since). Nil for one of those views itself (no level names it),
    /// or when `view` isn't in `parent`.
    @MainActor
    static func siblingIndex(of view: UIView, in parent: UIView) -> Int? {
        guard let scrollView = parent as? UIScrollView else {
            return parent.subviews.firstIndex { $0 === view }
        }
        var index = 0
        for sibling in scrollView.subviews {
            if isScrollChrome(sibling, in: scrollView) {
                if sibling === view { return nil }
                continue
            }
            if sibling === view { return index }
            index += 1
        }
        return nil
    }

    /// `parent`'s subviews a path level counts (`siblingIndex`), in order.
    @MainActor
    static func countedSubviews(of parent: UIView) -> [UIView] {
        guard let scrollView = parent as? UIScrollView else { return parent.subviews }
        return scrollView.subviews.filter { !isScrollChrome($0, in: scrollView) }
    }

    /// Class name parts of the views UIKit itself adds under every scroll view (tables,
    /// collections and text views included) and moves among its subviews on its own, never the
    /// app's content: the scroll indicators (`_UIScrollViewScrollIndicator`, one per axis shown,
    /// added when the scroll view joins a window, moved after the content on each flash or scroll,
    /// removed when hidden) and iOS 26's scroll edge effect hosts (`_UITouchPassthroughView`, one
    /// under the content and one over it, added at the first layout, holding `ScrollEdgeEffectView`).
    static let scrollChromeNames = ["ScrollIndicator", "TouchPassthrough", "ScrollEdgeEffect"]
    @MainActor private static var scrollChromeClasses: [ObjectIdentifier: Bool] = [:]

    /// Whether `view`, a subview of `scrollView`, is one of UIKit's own (`scrollChromeNames`, from a
    /// system framework) or the scroll view's refresh control (which UIKit puts first among the
    /// subviews whenever the app sets it). Cached per class.
    @MainActor
    static func isScrollChrome(_ view: UIView, in scrollView: UIScrollView) -> Bool {
        if let refresh = scrollView.refreshControl, refresh === view { return true }
        return isSystemClass(of: view, named: scrollChromeNames, cache: &scrollChromeClasses)
    }

    /// A path's first level: `path:` and the root's class, as one segment.
    static func rootSegment(_ name: String) -> String {
        segmentName(name, max: 64 - pathPrefix.count)
    }

    /// A cell's level, `<CellClass>:s<section>[<row>]`; nil when the section or row is over 9,999.
    @MainActor
    static func cellSegment(_ cell: UIView, section: Int, row: Int) -> String? {
        guard (0...maxIndex).contains(section), (0...maxIndex).contains(row) else { return nil }
        let marker = cellMarker + String(section)
        return segmentName(className(cell), max: 64 - marker.count) + marker + "[\(row)]"
    }

    /// `name` as the name part of an `AnchorPath` segment: every character but letters, digits,
    /// `_`, `.` and `-` as `_` (`:` too, which marks a cell), a `_` first when it starts with
    /// neither a letter nor `_`, a digit past 6 in a row left out, at most `max` characters.
    static func segmentName(_ name: String, max: Int) -> String {
        var out = String.UnicodeScalarView()
        var digits = 0
        for scalar in name.unicodeScalars {
            var kept = scalar
            switch scalar {
            case "0"..."9":
                digits += 1
                if digits > 6 { continue }
            case "a"..."z", "A"..."Z", "_", ".", "-":
                digits = 0
            default:
                kept = "_"
                digits = 0
            }
            if out.isEmpty, !("a"..."z").contains(kept), !("A"..."Z").contains(kept), kept != "_" { out.append("_") }
            out.append(kept)
        }
        let named = String(String.UnicodeScalarView(out.prefix(max)))
        return named.isEmpty ? "_" : named
    }

    /// A class's name without generic parameters, at most 64 characters.
    static func className(_ object: AnyObject) -> String {
        var name = String(describing: type(of: object))
        if let generic = name.firstIndex(of: "<") { name = String(name[..<generic]) }
        return String(name.prefix(maxClassNameLength))
    }

    /// The view's identifier when it has a usable one (not empty, at most 256 characters): its
    /// `accessibilityIdentifier`, else what a wrapper's provider gives for it (React Native's
    /// `nativeID`, `Pintiv.setAnchorIdentifierProvider`). Never text, labels or values.
    @MainActor
    static func usableIdentifier(_ view: UIView) -> String? {
        if let identifier = view.accessibilityIdentifier, !identifier.isEmpty, identifier.count <= maxIdentifierLength {
            return identifier
        }
        guard let provider = wrapperIdentifier, let identifier = provider(view), !identifier.isEmpty,
              identifier.count <= maxIdentifierLength else { return nil }
        return identifier
    }

    /// The view's identifier when `id:<identifier>` is an `AnchorPath` segment (the server refuses
    /// an anchor with white space, `@`, 7 digits in a row, `/` or any other character in it): never
    /// rewritten, so a view whose identifier doesn't fit is found by an ancestor's, or its path.
    @MainActor
    static func anchorIdentifier(_ view: UIView) -> String? {
        guard let identifier = usableIdentifier(view), !identifier.contains("/"),
              AnchorPathCheck.isValid(idPrefix + identifier) else { return nil }
        return identifier
    }

    /// A wrapper's own stable ID for a view that has no `accessibilityIdentifier` (main thread only;
    /// nil in a native app). Set through `Pintiv.setAnchorIdentifierProvider`.
    @MainActor static var wrapperIdentifier: (@MainActor (UIView) -> String?)?

    @MainActor
    static func ancestor<T: UIView>(of view: UIView, as type: T.Type) -> T? {
        var current = view.superview
        var steps = 0
        while let candidate = current, steps < maxDepth {
            if let match = candidate as? T { return match }
            current = candidate.superview
            steps += 1
        }
        return nil
    }

    @MainActor
    private static func isScrollIndicator(_ view: UIView) -> Bool {
        String(describing: type(of: view)).contains("ScrollIndicator")
    }
}

/// Finds anchors' targets in the app's window as it is now, for placing pins. Indexes the
/// window's identifiers and view controllers once (bounded), on first need.
@MainActor
final class PinTargetResolver {
    /// Where a target is now, in window points, and the part of the window it can be seen in.
    struct Location: Equatable {
        var frame: CGRect
        var visible: CGRect
        /// The view placement asks whether an off-screen point can be scrolled to
        /// (`PinPlacer.canScroll`): the target, or its list for a row. Nil for a wrapper's
        /// `content:` target (an edge marker then, as before).
        var view: UIView?
    }

    let window: UIWindow
    /// The view targets must be in (itself included): the presented sheet on top, so a pin whose
    /// target is on the screen under it (or anywhere else off the sheet) is never placed. Nil: the
    /// whole window.
    let scope: UIView?
    static let maxIndexedViews = 8000
    static let maxIndexedControllers = 500

    private var identifiers: [String: [UIView]]?
    private var controllers: [String: [UIViewController]]?
    /// The wrappers' `content:` targets in this window, built on the first one asked for (`ContentAnchoring`).
    var contentTargets: [String: ContentAnchoring.Located]?
    /// The wrappers' `content:` scroll containers in this window, built on the first one asked for.
    var contentScrolls: [String: ContentAnchoring.ScrollLocated]?

    init(window: UIWindow, scope: UIView? = nil) {
        self.window = window
        self.scope = scope
    }

    /// Whether `view` is in `scope` (always, with no scope).
    func inScope(_ view: UIView?) -> Bool {
        guard let scope else { return true }
        guard let view else { return false }
        return view === scope || view.isDescendant(of: scope)
    }

    /// The target's location: its view (visible, in this window), or its row's when the row is
    /// off screen. Nil when it can't be found. `near` (window points: where the pin's content is
    /// now by its scroll offset, placement's step 3) picks between the views a path an older SDK
    /// (0.7.0 and earlier) wrote can name under a scroll view: the visible one whose frame
    /// holds it (`resolvePath`).
    func locate(_ target: String, near expected: CGPoint? = nil) -> Location? {
        if target.hasPrefix(ContentAnchoring.prefix) {
            return ContentAnchoring.locate(target, in: window, resolver: self)
        }
        if target.hasPrefix(PinViewTree.idPrefix) {
            guard let view = view(withIdentifier: String(target.dropFirst(PinViewTree.idPrefix.count))),
                  inScope(view) else { return nil }
            return location(of: view)
        }
        let prefer = expected.map { point in
            { [self] (resolved: Resolved) -> Bool in
                if case let .view(view) = resolved, !isVisible(view) { return false }
                return frame(of: resolved).insetBy(dx: -1, dy: -1).contains(point)
            }
        }
        guard let resolved = resolvePath(target, prefer: prefer) else { return nil }
        switch resolved {
        case let .view(view):
            guard isVisible(view), inScope(view) else { return nil }
            return location(of: view)
        case let .row(container, _):
            guard inScope(container) else { return nil }
            return Location(frame: frame(of: resolved), visible: visibleArea(from: container), view: container)
        }
    }

    /// A reading's frame in window points (a scroll view's: its whole content, `anchorFrame`).
    private func frame(of resolved: Resolved) -> CGRect {
        switch resolved {
        case let .view(view): return location(of: view).frame
        case let .row(container, rect): return container.convert(rect, to: window)
        }
    }

    /// A wrapper's `content:` scroll container: its offset now and where it can be seen.
    func locateContentScroll(_ container: String, for target: String) -> (offset: CGPoint, visible: CGRect)? {
        ContentAnchoring.locateScroll(container, for: target, in: window, resolver: self)
    }

    /// The scroll view a scroll anchor's `container` names, when it is in the window and visible.
    func scrollView(_ container: String) -> UIScrollView? {
        let view: UIView?
        if container.hasPrefix(PinViewTree.idPrefix) {
            view = self.view(withIdentifier: String(container.dropFirst(PinViewTree.idPrefix.count)))
        } else if case let .view(found)? = resolvePath(container, prefer: { [self] resolved in
            if case let .view(view) = resolved { return view is UIScrollView && isVisible(view) }
            return false
        }) {
            view = found
        } else {
            view = nil
        }
        guard let scrollView = view as? UIScrollView, isVisible(scrollView), inScope(scrollView) else { return nil }
        return scrollView
    }

    /// The window's bounds cut to every scroll view (and clipping view) from `start` up: where
    /// content inside `start` can be seen.
    func visibleArea(from start: UIView?) -> CGRect {
        PinViewTree.visibleArea(from: start, in: window)
    }

    // MARK: Resolving

    private enum Resolved {
        case view(UIView)
        case row(UIScrollView, CGRect)
    }

    private func location(of view: UIView) -> Location {
        // A scroll view as a target (a pin in a gap): its content, seen through itself.
        if view is UIScrollView, !(view is UITextView) {
            return Location(frame: PinViewTree.anchorFrame(of: view, in: window), visible: visibleArea(from: view), view: view)
        }
        return Location(frame: view.convert(view.bounds, to: window), visible: visibleArea(from: view.superview), view: view)
    }

    /// The one visible view with `identifier`; nil when none or several have it (which one was
    /// meant can't be told).
    private func view(withIdentifier identifier: String) -> UIView? {
        if identifiers == nil { buildIdentifierIndex() }
        guard let views = identifiers?[identifier], views.count == 1 else { return nil }
        return views.first
    }

    /// The most ways one path is read (`resolvePath`), and the most levels walked in all.
    static let maxReadings = 8
    static let maxWalkSteps = 512
    /// How many of UIKit's views under a scroll view a level an older SDK wrote may
    /// have counted (`candidates`): two scroll indicators, two scroll edge effect hosts and a
    /// refresh control.
    static let maxChromeCounted = 5

    /// What `target` names. A level under a scroll view can be read more than one way (a path
    /// written by 0.7.0 and earlier counted UIKit's own views there, which move: `candidates`),
    /// so the readings are walked in order, likeliest first: with `prefer`, the first reading it
    /// takes (of at most `maxReadings`), else the first. Every reading's levels match by class.
    /// With a `scope`, only readings in it count (`inScope`): one outside it (the screen under a sheet
    /// with a view at the same path) is passed over, never taken or kept as the first, and the walk
    /// goes on to the one in it. Roots that can't hold the scope's views aren't walked.
    private func resolvePath(_ target: String, prefer: ((Resolved) -> Bool)? = nil) -> Resolved? {
        guard target.hasPrefix(PinViewTree.pathPrefix) else { return nil }
        let parts = target.dropFirst(PinViewTree.pathPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard let rootName = parts.first, parts.count <= PinAnchor.maxLevels else { return nil }
        let components = parts.dropFirst()
        // An identifier only last.
        if let marked = components.firstIndex(where: { $0.hasPrefix(PinViewTree.idPrefix) }),
           marked != components.endIndex - 1 { return nil }
        var first: Resolved?
        var chosen: Resolved?
        var readings = 0
        var steps = 0
        for root in roots(named: String(rootName)) where mayHoldScope(root) {
            let stopped = walk(components, from: root, steps: &steps) { resolved in
                guard inScope(resolved) else { return false }
                readings += 1
                if first == nil { first = resolved }
                if let prefer, prefer(resolved) {
                    chosen = resolved
                    return true
                }
                return prefer == nil || readings >= Self.maxReadings
            }
            if stopped || steps >= Self.maxWalkSteps { break }
        }
        return chosen ?? first
    }

    /// Whether a reading is in `scope` (always, with no scope): its view, or a row's list.
    private func inScope(_ resolved: Resolved) -> Bool {
        switch resolved {
        case let .view(view): return inScope(view)
        case let .row(container, _): return inScope(container)
        }
    }

    /// Whether a walk from `root` can reach a view in `scope`: `root` is in it or holds it (always,
    /// with no scope).
    private func mayHoldScope(_ root: UIView) -> Bool {
        guard let scope else { return true }
        return inScope(root) || scope.isDescendant(of: root)
    }

    /// The visible view with `identifier` in `root`'s subtree (itself included), breadth first,
    /// bounded.
    private func descendant(of root: UIView, withIdentifier identifier: String) -> UIView? {
        var queue: [UIView] = [root]
        var head = 0
        while head < queue.count, head < Self.maxIndexedViews {
            let view = queue[head]
            head += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            if PinViewTree.usableIdentifier(view) == identifier { return view }
            if queue.count < Self.maxIndexedViews { queue.append(contentsOf: view.subviews) }
        }
        return nil
    }

    private func roots(named name: String) -> [UIView] {
        if controllers == nil { buildControllerIndex() }
        var roots = (controllers?[name] ?? []).compactMap { controller -> UIView? in
            guard let view = controller.viewIfLoaded, view.window === window else { return nil }
            return view
        }
        if roots.isEmpty, PinViewTree.rootSegment(PinViewTree.className(window)) == name { roots = [window] }
        return roots
    }

    /// Hands `found` each reading of `components` from `current`, in `candidates`' order, until it
    /// returns true (then true). False when every reading was handed over; true too when the walk
    /// ran out of steps (`maxWalkSteps`).
    private func walk(_ components: ArraySlice<Substring>, from current: UIView, steps: inout Int,
                      found: (Resolved) -> Bool) -> Bool {
        steps += 1
        guard steps <= Self.maxWalkSteps else { return true }
        guard let component = components.first else { return found(.view(current)) }
        let rest = components.dropFirst()
        if component.hasPrefix(PinViewTree.idPrefix) {
            let identifier = String(component.dropFirst(PinViewTree.idPrefix.count))
            guard let next = descendant(of: current, withIdentifier: identifier) else { return false }
            return walk(rest, from: next, steps: &steps, found: found)
        }
        guard component.hasSuffix("]"), let open = component.lastIndex(of: "["),
              let index = Int(component[component.index(after: open)..<component.index(before: component.endIndex)]),
              index >= 0 else { return false }
        let name = component[..<open]
        // A cell, by its index path: `<CellClass>:s<section>[<row>]`.
        if let marker = name.range(of: PinViewTree.cellMarker, options: .backwards) {
            guard let section = Int(name[marker.upperBound...]), section >= 0 else { return false }
            let row = index
            if let table = current as? UITableView {
                guard section < table.numberOfSections, row < table.numberOfRows(inSection: section) else { return false }
                let indexPath = IndexPath(row: row, section: section)
                if let cell = table.cellForRow(at: indexPath) { return walk(rest, from: cell, steps: &steps, found: found) }
                return found(.row(table, table.rectForRow(at: indexPath)))
            }
            if let collection = current as? UICollectionView {
                guard section < collection.numberOfSections,
                      row < collection.numberOfItems(inSection: section) else { return false }
                let indexPath = IndexPath(item: row, section: section)
                if let cell = collection.cellForItem(at: indexPath) {
                    return walk(rest, from: cell, steps: &steps, found: found)
                }
                guard let attributes = collection.layoutAttributesForItem(at: indexPath) else { return false }
                return found(.row(collection, attributes.frame))
            }
            return false
        }
        for candidate in candidates(named: name, index: index, in: current) {
            if walk(rest, from: candidate, steps: &steps, found: found) { return true }
        }
        return false
    }

    /// The subviews of `parent` a level `<name>[<index>]` can name, of that class, likeliest first.
    /// Outside a scroll view: the subview at `index`. Under one: (1) as this SDK
    /// counts (`PinViewTree.siblingIndex`, UIKit's own views left out); (2) as iOS 0.7.0 and earlier
    /// counted (every subview), with UIKit's views where they are now; (3) as those counted with up
    /// to `maxChromeCounted` of UIKit's views ahead of it then that have moved since (the scroll
    /// indicators after a flash): 1, 2, … fewer, as this SDK counts.
    private func candidates(named name: Substring, index: Int, in parent: UIView) -> [UIView] {
        func matches(_ view: UIView) -> Bool {
            PinViewTree.segmentName(PinViewTree.className(view), max: 64) == name
        }
        let subviews = parent.subviews
        guard let scrollView = parent as? UIScrollView else {
            return index < subviews.count && matches(subviews[index]) ? [subviews[index]] : []
        }
        let counted = PinViewTree.countedSubviews(of: scrollView)
        var found: [UIView] = []
        func add(_ view: UIView) {
            if matches(view), !found.contains(where: { $0 === view }) { found.append(view) }
        }
        if index < counted.count { add(counted[index]) }
        if index < subviews.count, !PinViewTree.isScrollChrome(subviews[index], in: scrollView) { add(subviews[index]) }
        for fewer in 1...Self.maxChromeCounted where index - fewer >= 0 && index - fewer < counted.count {
            add(counted[index - fewer])
        }
        return found
    }

    private func isVisible(_ view: UIView) -> Bool {
        guard view.window === window else { return false }
        var current: UIView? = view
        var steps = 0
        while let candidate = current, steps < PinViewTree.maxDepth {
            if candidate.isHidden || candidate.alpha <= 0.01 { return false }
            current = candidate.superview
            steps += 1
        }
        return true
    }

    // MARK: Indexes

    /// Visible views by identifier, in front-to-back walk order (breadth first), bounded.
    private func buildIdentifierIndex() {
        var index: [String: [UIView]] = [:]
        var queue: [UIView] = [scope ?? window]
        var head = 0
        while head < queue.count, head < Self.maxIndexedViews {
            let view = queue[head]
            head += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            if let identifier = PinViewTree.usableIdentifier(view) { index[identifier, default: []].append(view) }
            if queue.count < Self.maxIndexedViews { queue.append(contentsOf: view.subviews) }
        }
        identifiers = index
    }

    private func buildControllerIndex() {
        var index: [String: [UIViewController]] = [:]
        var queue: [UIViewController] = window.rootViewController.map { [$0] } ?? []
        var head = 0
        while head < queue.count, head < Self.maxIndexedControllers {
            let controller = queue[head]
            head += 1
            index[PinViewTree.rootSegment(PinViewTree.className(controller)), default: []].append(controller)
            queue.append(contentsOf: controller.children)
            if let presented = controller.presentedViewController, presented.presentingViewController === controller {
                queue.append(presented)
            }
        }
        controllers = index
    }
}
