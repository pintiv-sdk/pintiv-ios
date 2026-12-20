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
    /// An identifier above the nearest scroll view isn't used (it would pin to the scroll view's
    /// frame, not its content): the path is. Inside table and collection views, a cell is recorded
    /// by its index path (`<CellClass>@<section>,<row>`), so the row can be found again after
    /// reuse, even off screen; an identifier inside a cell (rows often share one) goes after the
    /// cell's path as `#<identifier>`. A point on the scroll view itself (a gap, empty space)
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
            found = PinViewTree.identity(of: scrollView, in: window).map { (scrollView, $0) }
        } else {
            found = PinViewTree.target(for: deepest, boundary: scrollView, in: window,
                                       point: point,
                                       siblingsBehind: PintivWrapper.current?.platform == PinViewTree.flatteningWrapper)
        }
        guard let (targetView, target) = found.map({ ($0.view, $0.target) }) else { return nil }
        let offset = PinAnchorMath.offset(of: point, in: PinViewTree.anchorFrame(of: targetView, in: window))
        var scroll: PinAnchor.Scroll?
        if let scrollView, let container = PinViewTree.identity(of: scrollView, in: window) {
            scroll = PinAnchor.Scroll(container: container,
                                      offsetX: Double(scrollView.contentOffset.x), offsetY: Double(scrollView.contentOffset.y),
                                      contentWidth: Double(scrollView.contentSize.width),
                                      contentHeight: Double(scrollView.contentSize.height))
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
}

struct PinPlacement: Equatable {
    var kind: PinPlacementKind
    /// Where the pin goes, 0 to 1 of the window (the screenshot). For an edge marker, x is the
    /// target's and y is 0 (above) or 1 (below).
    var normalized: CGPoint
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
    @MainActor
    static func place(_ pins: [PinSummary], in window: UIWindow?) -> [String: PinPlacement] {
        var result: [String: PinPlacement] = [:]
        let usable: UIWindow? = window.flatMap { window in
            let bounds = window.bounds
            guard !(window is PintivOverlayWindow), bounds.width > 0, bounds.height > 0 else { return nil }
            return window
        }
        let resolver = usable.map(PinTargetResolver.init(window:))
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
    static func placement(for pin: PinSummary, resolver: PinTargetResolver) -> PinPlacement {
        let screen = PinAnchorMath.screenPoint(pin)
        guard let anchor = pin.anchor else { return PinPlacement(kind: .byScreen, normalized: screen) }
        let window = resolver.window
        let size = window.bounds.size
        // 1 and 2: the target (or its row). A pin in a scroll view's gap targets the scroll view
        // itself (its target is its scroll container): its content position is step 3's, exact
        // even when the content grew, so step 1 is skipped.
        let isGap = anchor.scroll?.container == anchor.target
        if !isGap, let location = resolver.locate(anchor.target) {
            let point = PinAnchorMath.point(in: location.frame, offsetX: anchor.offsetX, offsetY: anchor.offsetY)
            return PinAnchorMath.classify(point, visible: location.visible, windowSize: size, onScreen: .anchored)
        }
        // 3: the scroll container, by how far it scrolled since the drop: a scroll view, or a wrapper's
        // scrolled content (`content:`, from its last answer: a lazy list's row it let go).
        if let scroll = anchor.scroll {
            let now: (offset: CGPoint, visible: CGRect)?
            if scroll.container.hasPrefix(ContentAnchoring.prefix) {
                now = resolver.locateContentScroll(scroll.container, for: anchor.target)
            } else {
                now = resolver.scrollView(scroll.container).map { ($0.contentOffset, resolver.visibleArea(from: $0)) }
            }
            if let now {
                let recorded = CGPoint(x: screen.x * size.width, y: screen.y * size.height)
                let point = PinAnchorMath.scrolled(recorded,
                                                   recordedOffset: CGPoint(x: scroll.offsetX, y: scroll.offsetY),
                                                   currentOffset: now.offset)
                return PinAnchorMath.classify(point, visible: now.visible, windowSize: size, onScreen: .byScroll)
            }
        }
        // 4.
        return PinPlacement(kind: .byScreen, normalized: screen)
    }
}

/// The placement and capture math, pure (no views): each placement step's numbers.
enum PinAnchorMath {
    /// The longest target (and scroll container) the spec takes, in code points.
    static let maxTargetLength = 512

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
            return PinPlacement(kind: onScreen, normalized: CGPoint(x: clampedUnit(x), y: clampedUnit(y)))
        }
        let above = point.y < area.minY || (point.y <= area.maxY && point.y < area.midY)
        return PinPlacement(kind: above ? .offscreenAbove : .offscreenBelow,
                            normalized: CGPoint(x: clampedUnit(x), y: above ? 0 : 1))
    }

    /// The pin's screenshot position, kept within 0 to 1.
    static func screenPoint(_ pin: PinSummary) -> CGPoint {
        CGPoint(x: clampedUnit(pin.x), y: clampedUnit(pin.y))
    }

    static func clampedUnit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0.5
    }

    /// The anchor's size as submit sends it (`{target, offset, scroll}` as JSON, slashes escaped,
    /// the largest form).
    static func encodedBytes(_ anchor: PinAnchor) -> Int {
        var object: [String: Any] = ["target": anchor.target, "offset": ["x": anchor.offsetX, "y": anchor.offsetY]]
        if let scroll = anchor.scroll {
            object["scroll"] = ["container": scroll.container,
                                "offset": ["x": scroll.offsetX, "y": scroll.offsetY],
                                "contentSize": ["w": scroll.contentWidth, "h": scroll.contentHeight]]
        }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return Int.max }
        return data.count
    }

    /// The anchor within 1 KB: as is, else without its scroll, else with its path cut from the
    /// top (the deepest levels kept, `*` marking the cut). Nil when nothing fits.
    static func fitted(_ anchor: PinAnchor) -> PinAnchor? {
        guard anchor.offsetX.isFinite, anchor.offsetY.isFinite else { return nil }
        var anchor = anchor
        if let scroll = anchor.scroll, ![scroll.offsetX, scroll.offsetY, scroll.contentWidth, scroll.contentHeight]
            .allSatisfy(\.isFinite) {
            anchor.scroll = nil
        }
        func fits(_ anchor: PinAnchor) -> Bool {
            encodedBytes(anchor) <= PinAnchor.maxEncodedBytes
                && anchor.target.unicodeScalars.count <= maxTargetLength
                && (anchor.scroll.map { $0.container.unicodeScalars.count <= maxTargetLength } ?? true)
        }
        if fits(anchor) { return anchor }
        anchor.scroll = nil
        while !fits(anchor) {
            guard let shorter = shortened(anchor.target) else { return nil }
            anchor.target = shorter
        }
        return anchor
    }

    /// A `path:` target with its top level under the view controller dropped (behind `*`).
    static func shortened(_ target: String) -> String? {
        guard target.hasPrefix(PinViewTree.pathPrefix) else { return nil }
        var parts = target.dropFirst(PinViewTree.pathPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count >= 2 else { return nil }
        let root = parts.removeFirst()
        if parts.first == PinViewTree.cutMarker { parts.removeFirst() }
        guard parts.count >= 2 else { return nil }
        parts.removeFirst()
        return PinViewTree.pathPrefix + ([root, PinViewTree.cutMarker] + parts).joined(separator: "/")
    }
}

/// Walks of the app's view tree for capture.
enum PinViewTree {
    static let idPrefix = "id:"
    static let pathPrefix = "path:"
    /// Stands for the levels cut from the top of a path deeper than 24.
    static let cutMarker = "*"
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
            if usableIdentifier(view) != nil, let target = identity(of: view, in: window) { return (view, target) }
            if siblingsBehind, let point, let behind = identifiedSiblingBehind(view, at: point, in: window),
               let target = identity(of: behind, in: window) {
                return (behind, target)
            }
            current = view.superview
            steps += 1
        }
        guard let path = path(to: deepest, in: window) else { return nil }
        return (deepest, path)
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
            guard !sibling.isHidden, sibling.alpha > 0.01, usableIdentifier(sibling) != nil else { continue }
            if sibling.convert(sibling.bounds, to: window).contains(point) { return sibling }
        }
        return nil
    }

    /// A view's own identity: `id:` with its identifier (inside a table or collection cell, where
    /// rows often share identifiers: the cell's path then `#<identifier>`), else its path.
    @MainActor
    static func identity(of view: UIView, in window: UIWindow) -> String? {
        guard let identifier = usableIdentifier(view) else { return path(to: view, in: window) }
        if let cell = cell(containing: view) {
            return path(to: cell, in: window, leaf: identifierComponent(identifier))
        }
        return idPrefix + identifier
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

    /// The frame (window points) a target's offset is measured in: its bounds; for a scroll view,
    /// its whole scrollable content (insets included, at least its bounds' size), so the point
    /// moves with the content.
    @MainActor
    static func anchorFrame(of view: UIView, in window: UIWindow) -> CGRect {
        guard let scrollView = view as? UIScrollView, !(view is UITextView) else {
            return view.convert(view.bounds, to: window)
        }
        let inset = scrollView.adjustedContentInset
        let size = scrollView.contentSize
        let content = CGRect(x: -inset.left, y: -inset.top,
                             width: max(size.width + inset.left + inset.right, scrollView.bounds.width),
                             height: max(size.height + inset.top + inset.bottom, scrollView.bounds.height))
        return scrollView.convert(content, to: window)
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

    /// Marks a path's last component as an identifier within the view above it.
    static let identifierMarker = "#"

    /// `#<identifier>`, with `%` and `/` escaped.
    static func identifierComponent(_ identifier: String) -> String {
        identifierMarker + identifier.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
    }

    /// The identifier in a `#<identifier>` component.
    static func identifier(inComponent component: String) -> String? {
        guard component.hasPrefix(identifierMarker) else { return nil }
        let escaped = String(component.dropFirst(identifierMarker.count))
        guard let identifier = escaped.removingPercentEncoding, !identifier.isEmpty else { return nil }
        return identifier
    }

    /// `path:<ViewControllerClass>/<ViewClass>[<index>]/…` from the nearest view controller's
    /// root view (exclusive) down to `view`, then `leaf` when given; a table or collection cell as
    /// `<CellClass>@<section>,<row>`. At most 24 levels: deeper paths keep the deepest 24 behind
    /// `*`. Nil when `view` isn't in `window`.
    @MainActor
    static func path(to view: UIView, in window: UIWindow, leaf: String? = nil) -> String? {
        var components: [String] = leaf.map { [$0] } ?? []
        var current: UIView? = view
        var rootName: String?
        var steps = 0
        while let candidate = current, steps < maxDepth {
            steps += 1
            if let controller = candidate.next as? UIViewController, controller.viewIfLoaded === candidate {
                rootName = className(controller)
                break
            }
            if candidate === window {
                rootName = className(window)
                break
            }
            guard let superview = candidate.superview else { return nil }
            if let cell = candidate as? UITableViewCell, let table = ancestor(of: cell, as: UITableView.self),
               let indexPath = table.indexPath(for: cell) {
                components.append("\(className(cell))@\(indexPath.section),\(indexPath.row)")
                current = table
                continue
            }
            if let cell = candidate as? UICollectionViewCell, let collection = ancestor(of: cell, as: UICollectionView.self),
               let indexPath = collection.indexPath(for: cell) {
                components.append("\(className(cell))@\(indexPath.section),\(indexPath.item)")
                current = collection
                continue
            }
            let index = superview.subviews.firstIndex { $0 === candidate } ?? 0
            components.append("\(className(candidate))[\(index)]")
            current = superview
        }
        guard let rootName else { return nil }
        components.reverse()
        if components.count > PinAnchor.maxLevels {
            components = [cutMarker] + components.suffix(PinAnchor.maxLevels)
        }
        return pathPrefix + ([rootName] + components).joined(separator: "/")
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
    }

    let window: UIWindow
    static let maxIndexedViews = 8000
    static let maxIndexedControllers = 500

    private var identifiers: [String: [UIView]]?
    private var controllers: [String: [UIViewController]]?
    private var descendants: [ObjectIdentifier: DescendantIndex] = [:]
    /// The wrappers' `content:` targets in this window, built on the first one asked for (`ContentAnchoring`).
    var contentTargets: [String: ContentAnchoring.Located]?
    /// The wrappers' `content:` scroll containers in this window, built on the first one asked for.
    var contentScrolls: [String: ContentAnchoring.ScrollLocated]?

    init(window: UIWindow) {
        self.window = window
    }

    /// The target's location: its view (visible, in this window), or its row's when the row is
    /// off screen. Nil when it can't be found.
    func locate(_ target: String) -> Location? {
        if target.hasPrefix(ContentAnchoring.prefix) {
            return ContentAnchoring.locate(target, in: window, resolver: self)
        }
        if target.hasPrefix(PinViewTree.idPrefix) {
            guard let view = view(withIdentifier: String(target.dropFirst(PinViewTree.idPrefix.count))) else { return nil }
            return location(of: view)
        }
        guard let resolved = resolvePath(target) else { return nil }
        switch resolved {
        case let .view(view):
            guard isVisible(view) else { return nil }
            return location(of: view)
        case let .row(container, rect):
            let frame = container.convert(rect, to: window)
            return Location(frame: frame, visible: visibleArea(from: container))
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
        } else if case let .view(found)? = resolvePath(container) {
            view = found
        } else {
            view = nil
        }
        guard let scrollView = view as? UIScrollView, isVisible(scrollView) else { return nil }
        return scrollView
    }

    /// The window's bounds cut to every scroll view (and clipping view) from `start` up: where
    /// content inside `start` can be seen.
    func visibleArea(from start: UIView?) -> CGRect {
        var area = window.bounds
        var current: UIView? = start
        var steps = 0
        while let candidate = current, candidate !== window, steps < PinViewTree.maxDepth {
            if candidate is UIScrollView || candidate.clipsToBounds {
                area = area.intersection(candidate.convert(candidate.bounds, to: window))
            }
            current = candidate.superview
            steps += 1
        }
        return area.isNull ? .zero : area
    }

    // MARK: Resolving

    private enum Resolved {
        case view(UIView)
        case row(UIScrollView, CGRect)
    }

    private func location(of view: UIView) -> Location {
        // A scroll view as a target (a pin in a gap): its content, seen through itself.
        if view is UIScrollView, !(view is UITextView) {
            return Location(frame: PinViewTree.anchorFrame(of: view, in: window), visible: visibleArea(from: view))
        }
        return Location(frame: view.convert(view.bounds, to: window), visible: visibleArea(from: view.superview))
    }

    /// The one visible view with `identifier`; nil when none or several have it (which one was
    /// meant can't be told).
    private func view(withIdentifier identifier: String) -> UIView? {
        if identifiers == nil { buildIdentifierIndex() }
        guard let views = identifiers?[identifier], views.count == 1 else { return nil }
        return views.first
    }

    private func resolvePath(_ target: String) -> Resolved? {
        guard target.hasPrefix(PinViewTree.pathPrefix) else { return nil }
        let parts = target.dropFirst(PinViewTree.pathPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard let rootName = parts.first else { return nil }
        var components = Array(parts.dropFirst())
        let cut = components.first == PinViewTree.cutMarker
        if cut { components.removeFirst() }
        guard !components.contains(PinViewTree.cutMarker), components.count <= PinAnchor.maxLevels,
              !(cut && components.isEmpty) else { return nil }
        // An identifier component only last.
        if let marked = components.firstIndex(where: { $0.hasPrefix(PinViewTree.identifierMarker) }),
           marked != components.count - 1 { return nil }
        for root in roots(named: rootName) {
            let resolved = cut ? searchCut(components, under: root) : walk(components, from: root)
            if let resolved { return resolved }
        }
        return nil
    }

    /// The most starting views a cut path is tried from (the first ones, breadth first).
    static let maxCutCandidates = 50

    /// A path cut at the top (`root/*/suffix`): the first view under `root` (breadth first) the
    /// kept suffix walks from. Bounded: the per-root index, the candidates per (root, first
    /// component) found once per resolver, at most `maxCutCandidates` of them tried.
    private func searchCut(_ components: [String], under root: UIView) -> Resolved? {
        guard let first = components.first else { return nil }
        for candidate in cutCandidates(first, under: root) {
            cutWalksForTests += 1
            if let resolved = walk(components, from: candidate) { return resolved }
        }
        return nil
    }

    private struct CutKey: Hashable {
        var root: ObjectIdentifier
        var first: String
    }

    private var cutCandidateCache: [CutKey: [UIView]] = [:]

    /// The views a cut path's first component can start from under `root`, cached.
    private func cutCandidates(_ first: String, under root: UIView) -> [UIView] {
        let key = CutKey(root: ObjectIdentifier(root), first: first)
        if let cached = cutCandidateCache[key] { return cached }
        let index = descendantIndex(of: root)
        var candidates: [UIView]
        if first.hasPrefix(PinViewTree.identifierMarker) {
            candidates = [root]
        } else if first.contains("@") {
            candidates = index.lists
        } else if first.hasSuffix("]"), let open = first.lastIndex(of: "["),
                  let position = Int(first[first.index(after: open)..<first.index(before: first.endIndex)]),
                  position >= 0 {
            let name = String(first[..<open])
            candidates = []
            for view in index.byClass[name] ?? [] where candidates.count < Self.maxCutCandidates {
                guard let parent = view.superview, parent !== root else { continue }
                let siblings = parent.subviews
                if position < siblings.count, siblings[position] === view { candidates.append(parent) }
            }
        } else {
            candidates = []
        }
        candidates = Array(candidates.prefix(Self.maxCutCandidates))
        cutCandidateCache[key] = candidates
        return candidates
    }

    /// How many cut-path walks were tried. For tests.
    private(set) var cutWalksForTests = 0

    /// How many (root, first component) candidate lists were built. For tests.
    var cutCandidateListsBuiltForTests: Int { cutCandidateCache.count }

    private struct DescendantIndex {
        var byClass: [String: [UIView]] = [:]
        var lists: [UIView] = []
    }

    /// `root`'s visible descendants by class name, and its tables and collections, breadth first,
    /// at most `maxIndexedViews`; built once per root.
    private func descendantIndex(of root: UIView) -> DescendantIndex {
        let key = ObjectIdentifier(root)
        if let built = descendants[key] { return built }
        var index = DescendantIndex()
        var queue: [UIView] = root.subviews
        var head = 0
        while head < queue.count, head < Self.maxIndexedViews {
            let view = queue[head]
            head += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            index.byClass[PinViewTree.className(view), default: []].append(view)
            if view is UITableView || view is UICollectionView { index.lists.append(view) }
            if queue.count < Self.maxIndexedViews { queue.append(contentsOf: view.subviews) }
        }
        descendants[key] = index
        return index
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
        if roots.isEmpty, PinViewTree.className(window) == name { roots = [window] }
        return roots
    }

    private func walk(_ components: [String], from root: UIView) -> Resolved? {
        var current = root
        for component in components {
            if component.hasPrefix(PinViewTree.identifierMarker) {
                guard let identifier = PinViewTree.identifier(inComponent: component),
                      let found = descendant(of: current, withIdentifier: identifier) else { return nil }
                current = found
                continue
            }
            if let at = component.firstIndex(of: "@") {
                let numbers = component[component.index(after: at)...].split(separator: ",").compactMap { Int($0) }
                guard numbers.count == 2, numbers[0] >= 0, numbers[1] >= 0 else { return nil }
                let section = numbers[0], row = numbers[1]
                if let table = current as? UITableView {
                    guard section < table.numberOfSections, row < table.numberOfRows(inSection: section) else { return nil }
                    let indexPath = IndexPath(row: row, section: section)
                    if let cell = table.cellForRow(at: indexPath) {
                        current = cell
                        continue
                    }
                    return .row(table, table.rectForRow(at: indexPath))
                }
                if let collection = current as? UICollectionView {
                    guard section < collection.numberOfSections,
                          row < collection.numberOfItems(inSection: section) else { return nil }
                    let indexPath = IndexPath(item: row, section: section)
                    if let cell = collection.cellForItem(at: indexPath) {
                        current = cell
                        continue
                    }
                    guard let attributes = collection.layoutAttributesForItem(at: indexPath) else { return nil }
                    return .row(collection, attributes.frame)
                }
                return nil
            }
            guard component.hasSuffix("]"), let open = component.lastIndex(of: "["),
                  let index = Int(component[component.index(after: open)..<component.index(before: component.endIndex)]),
                  index >= 0 else { return nil }
            let name = String(component[..<open])
            let subviews = current.subviews
            guard index < subviews.count, PinViewTree.className(subviews[index]) == name else { return nil }
            current = subviews[index]
        }
        return .view(current)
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
        var queue: [UIView] = [window]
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
            index[PinViewTree.className(controller), default: []].append(controller)
            queue.append(contentsOf: controller.children)
            if let presented = controller.presentedViewController, presented.presentingViewController === controller {
                queue.append(presented)
            }
        }
        controllers = index
    }
}
