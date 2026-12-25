import QuartzCore
import UIKit

/// What a presented sheet or modal hides of the screen under it: a mask is
/// painted on top of the whole screenshot, so a mask for a view the sheet covers would be drawn
/// over the sheet's own content. Such a mask is trimmed to what can be seen of its view: the parts
/// that are certainly out of sight (drawn behind the sheet, and inside the part of the sheet that
/// is certainly opaque) are left out, and a view wholly out of sight loses its mask. Anything else
/// keeps its mask: the part of a view outside the sheet's opaque part (above a medium detent, in a
/// rounded corner), a sheet that is moving (presented or dismissed now, or not settled where its
/// model says), see-through (a clear background, any alpha, a layer mask, a blur), turned or
/// skewed, or a view whose order against the sheet isn't certain. Over-masking is preferred to
/// under-masking: a visible part of a view never loses its mask. Main thread only.
@MainActor
enum SheetCover {
    /// The most presented view controllers followed from the window's root.
    static let maxPresented = 32
    /// The most ancestors looked at, for a sheet's opacity or a view's order.
    static let maxDepth = 1_000
    /// A rounded corner can show what's under it: each corner of a cover is a square left out of
    /// it, this many times the largest corner radius on the way on each side (continuous corners
    /// curve over about 1.53 radii), and never under `minimumCorner`.
    static let cornerFactor: CGFloat = 1.6
    /// The smallest corner square left out of any cover, in points, whatever the layers say: iOS 26
    /// and later round a sheet without a `cornerRadius` on any layer of its own, its corners
    /// following the display's. 1.6 times 70 pt, more than any iPhone display's corner radius. A
    /// constant of a `Sendable` type, so `Cover` (not main-actor isolated) reads it from anywhere.
    nonisolated static let minimumCorner: CGFloat = 112

    /// A sheet's view and the part of the window it certainly covers: `rect` (inside every clipping
    /// ancestor) less a `corner` × `corner` square at each of its four corners, where a rounded
    /// corner may show what's under it.
    struct Cover {
        let view: UIView
        let rect: CGRect
        let corner: CGFloat

        init(view: UIView, rect: CGRect, corner: CGFloat = SheetCover.minimumCorner) {
            self.view = view
            self.rect = rect
            self.corner = max(corner, SheetCover.minimumCorner)
        }

        /// What the cover certainly hides, as two bands: the full width less a corner's height at
        /// the top and bottom, and the full height less a corner's width at each side. Together
        /// they're `rect` less its four corner squares; a band too thin to keep is left out.
        var bands: [CGRect] {
            [rect.insetBy(dx: 0, dy: corner), rect.insetBy(dx: corner, dy: 0)].filter(MaskGeometry.isUsable)
        }
    }

    /// The corner square for a largest corner radius of `radius` on the way (`minimumCorner` at least).
    static func corner(forRadius radius: CGFloat) -> CGFloat {
        max(radius * cornerFactor, minimumCorner)
    }

    /// The opaque sheets of `window`: the root view of each view controller presented from its
    /// root (followed up to `maxPresented`), that isn't being presented or dismissed, is in this
    /// window, and certainly covers some part of it (`coveredRect`); and the views UIKit wraps it
    /// in for the presentation that do (`wrapperCovers`: a sheet's own background).
    @_optimize(size)
    static func covers(in window: UIWindow) -> [Cover] {
        guard var current = window.rootViewController else { return [] }
        var covers: [Cover] = []
        for _ in 0..<maxPresented {
            guard let presented = current.presentedViewController else { break }
            current = presented
            guard !presented.isBeingPresented, !presented.isBeingDismissed, presented.isViewLoaded,
                  let view = presented.viewIfLoaded, view.window === window else { continue }
            if let covered = coveredRect(of: view, in: window) {
                covers.append(Cover(view: view, rect: covered.rect, corner: covered.corner))
            } else {
                // A root view with no background of its own (React Native's Modal): the large opaque
                // views it holds cover instead.
                covers.append(contentsOf: contentCovers(in: view, window: window))
            }
            // Only under a root view with no background at all, as its view and as its layer (UIKit
            // can draw a view's background on a layer of its own, leaving the view's layer none): a
            // sheet the app made see-through (a clear or translucent background, a blur on a clear
            // one) keeps the masks under it, whatever UIKit draws beneath it.
            if view.backgroundColor == nil, view.layer.backgroundColor == nil {
                covers.append(contentsOf: wrapperCovers(of: view, container: presented.presentationController?.containerView,
                                                        window: window))
            }
        }
        return covers
    }

    /// The most ancestors of a presented root view looked at for `wrapperCovers`.
    static let maxWrapperDepth = 8

    /// The opaque views UIKit puts between a presented root view and its presentation's container
    /// view: a sheet with no background of its own (a SwiftUI sheet, a UIKit sheet whose view has
    /// none) is drawn on such a wrapper's background. Each ancestor of `view` strictly inside
    /// `container` (up to `maxWrapperDepth`) that certainly covers some part of the window
    /// (`coveredRect`) is a cover. None when there's no container or `view` isn't inside it: the
    /// presentation's own views are the only ones looked at.
    @_optimize(size)
    static func wrapperCovers(of view: UIView, container: UIView?, window: UIWindow) -> [Cover] {
        guard let container, container !== view, view.isDescendant(of: container) else { return [] }
        var covers: [Cover] = []
        var ancestor = view.superview
        for _ in 0..<maxWrapperDepth {
            guard let current = ancestor, current !== container, current !== window else { break }
            if let covered = coveredRect(of: current, in: window) {
                covers.append(Cover(view: current, rect: covered.rect, corner: covered.corner))
            }
            ancestor = current.superview
        }
        return covers
    }

    /// The most views looked at under a sheet's root view for `contentCovers`, and how deep.
    static let maxContentViews = 64
    static let maxContentDepth = 4

    /// Opaque views inside a presented root view that has no opaque background: each one, within
    /// `maxContentDepth` levels and the first `maxContentViews` looked at, that certainly covers at
    /// least a quarter of the root view's area (`coveredRect`). A smaller one is left out (no cover).
    @_optimize(size)
    static func contentCovers(in root: UIView, window: UIWindow) -> [Cover] {
        let rootRect = MaskCollector.narrowWindowRect(of: root, in: window)
        guard MaskGeometry.isUsable(rootRect) else { return [] }
        let minimumArea = rootRect.width * rootRect.height / 4
        var covers = layerCovers(in: root, window: window, minimumArea: minimumArea)
        var queue: [(view: UIView, depth: Int)] = root.subviews.map { ($0, 1) }
        var looked = 0
        while !queue.isEmpty, looked < maxContentViews {
            let (view, depth) = queue.removeFirst()
            looked += 1
            if let covered = coveredRect(of: view, in: window),
               covered.rect.width * covered.rect.height >= minimumArea {
                covers.append(Cover(view: view, rect: covered.rect, corner: covered.corner))
                continue
            }
            if view.layer.backgroundColor == nil {
                covers.append(contentsOf: layerCovers(in: view, window: window, minimumArea: minimumArea))
            }
            if depth < maxContentDepth { queue.append(contentsOf: view.subviews.map { ($0, depth + 1) }) }
        }
        return covers
    }

    /// The part of the window `view` paints opaque but for its corners, in window coordinates: its
    /// bounds where both its model and its presentation layer say it is, inside every clipping
    /// ancestor; and the corner square to leave out of it (`corner(forRadius:)`). Nil when it may be
    /// see-through anywhere: hidden, any alpha or opacity under 1 on the way to the window, a
    /// background that isn't opaque, a layer mask, a transform that turns, skews or is 3D, or not
    /// settled where its model says.
    @_optimize(size)
    static func coveredRect(of view: UIView, in window: UIWindow) -> (rect: CGRect, corner: CGFloat)? {
        guard hasOpaqueBackground(view.layer) else { return nil }
        guard isSettled(view, in: window) else { return nil }
        let rect = MaskCollector.narrowWindowRect(of: view, in: window)
        guard MaskGeometry.isUsable(rect), let chain = clearPath(from: view, in: window) else { return nil }
        let covered = rect.intersection(chain.clip)
        guard MaskGeometry.isUsable(covered) else { return nil }
        return (covered, corner(forRadius: max(chain.radius, view.layer.cornerRadius)))
    }

    /// Whether `view` is drawn where its model says, to within half a point on every edge: its model
    /// rect and its presentation rect (through every ancestor's presentation) in the window. A view
    /// moving now (a sheet changing detent, sliding in or out, a moving ancestor) isn't, whatever
    /// part of it stays in both. With no presentation tree (nothing ever drawn), the model is all
    /// there is.
    @_optimize(size)
    static func isSettled(_ view: UIView, in window: UIWindow) -> Bool {
        let model = view.convert(view.bounds, to: window)
        guard MaskGeometry.isUsable(model) else { return false }
        guard let presentation = view.layer.presentation(), let windowPresentation = window.layer.presentation() else {
            return MaskCollector.isStill(view, in: window)
        }
        let drawn = presentation.convert(presentation.bounds, to: windowPresentation)
        guard MaskGeometry.isUsable(drawn) else { return false }
        return abs(model.minX - drawn.minX) <= 0.5 && abs(model.minY - drawn.minY) <= 0.5 &&
            abs(model.maxX - drawn.maxX) <= 0.5 && abs(model.maxY - drawn.maxY) <= 0.5
    }

    /// Whether `layer` paints an opaque background where it's drawn now: in its model and in its
    /// presentation layer (a background animating from clear isn't opaque yet).
    @_optimize(size)
    static func hasOpaqueBackground(_ layer: CALayer) -> Bool {
        guard isOpaque(layer.backgroundColor) else { return false }
        guard let presentation = layer.presentation() else { return true }
        return isOpaque(presentation.backgroundColor)
    }

    /// An opaque colour: alpha 1, and not a pattern image (whose colour says alpha 1 whatever the
    /// image's own pixels are).
    @_optimize(size)
    static func isOpaque(_ color: CGColor?) -> Bool {
        guard let color, color.alpha >= 0.999, color.pattern == nil else { return false }
        return color.colorSpace?.model != .pattern
    }

    /// Whether `layer` (model and presentation) could let what's under it show: hidden, any
    /// opacity under 1, a mask, a filter or blend mode (`hasFilters`), or a transform that turns,
    /// skews or is 3D.
    @_optimize(size)
    static func mayShowThrough(_ layer: CALayer, ownTransformOnly: Bool) -> Bool {
        if layer.isHidden || layer.opacity < 0.999 || layer.mask != nil || hasFilters(layer) ||
            !isAxisAligned(layer.transform) { return true }
        if !ownTransformOnly, !isAxisAligned(layer.sublayerTransform) { return true }
        if let presentation = layer.presentation() {
            if presentation.isHidden || presentation.opacity < 0.999 || presentation.mask != nil ||
                hasFilters(presentation) || !isAxisAligned(presentation.transform) { return true }
            if !ownTransformOnly, !isAxisAligned(presentation.sublayerTransform) { return true }
        }
        return false
    }

    /// Whether `layer` blends with or filters what it draws or what's under it (a blend mode, a
    /// filter, a background filter): its pixels may then mix in what's behind it, opaque or not.
    @_optimize(size)
    static func hasFilters(_ layer: CALayer) -> Bool {
        layer.compositingFilter != nil || !(layer.filters ?? []).isEmpty || !(layer.backgroundFilters ?? []).isEmpty
    }

    /// From `view` up to the window: nil when a view on the way may be see-through
    /// (`mayShowThrough`) or the window isn't reached; else what clipping ancestors leave (window
    /// coordinates) and the largest corner radius on the way.
    @_optimize(size)
    static func clearPath(from view: UIView, in window: UIWindow) -> (clip: CGRect, radius: CGFloat)? {
        var clip = window.bounds
        var radius: CGFloat = 0
        var current: UIView? = view
        for _ in 0..<maxDepth {
            guard let layerView = current else { return nil }
            let layer = layerView.layer
            if layerView.isHidden || layerView.alpha < 0.999 { return nil }
            if mayShowThrough(layer, ownTransformOnly: layerView === view) { return nil }
            if layerView !== view {
                radius = max(radius, layer.cornerRadius)
                if layerView.clipsToBounds || layer.masksToBounds {
                    clip = clip.intersection(MaskCollector.narrowWindowRect(of: layerView, in: window))
                }
            }
            if layerView === window { return (clip, radius) }
            // The layers UIKit may put between a view's layer and its superview's (iOS 26 and later
            // wrap some): each must be clear too, and its corners and clipping count.
            guard let wrappers = wrapperLayers(of: layerView) else { return nil }
            for wrapper in wrappers {
                if mayShowThrough(wrapper, ownTransformOnly: false) { return nil }
                radius = max(radius, wrapper.cornerRadius)
                if wrapper.masksToBounds {
                    clip = clip.intersection(wrapper.convert(wrapper.bounds, to: window.layer))
                }
            }
            current = layerView.superview
        }
        return nil
    }

    /// The most layers looked at between a view's layer and its superview's (`wrapperLayers`).
    static let maxWrapperLayers = 8

    /// The layers between `view`'s layer and its superview's layer, nearest first: none when the
    /// superview's layer holds `view`'s directly (or there's no superview). Nil when the superview's
    /// layer isn't reached within `maxWrapperLayers`: the path isn't known.
    @_optimize(size)
    static func wrapperLayers(of view: UIView) -> [CALayer]? {
        guard let superview = view.superview else { return [] }
        var layers: [CALayer] = []
        var current = view.layer.superlayer
        for _ in 0..<maxWrapperLayers {
            guard let layer = current else { return nil }
            if layer === superview.layer { return layers }
            layers.append(layer)
            current = layer.superlayer
        }
        return nil
    }

    /// Opaque layers that aren't a view's own (SwiftUI paints a sheet's `Color` this way), within
    /// two levels under `view`'s layer, that certainly cover at least `minimumArea` of the window:
    /// each as a cover of `view`. `view` must be still and its path clear (`clearPath`).
    @_optimize(size)
    static func layerCovers(in view: UIView, window: UIWindow, minimumArea: CGFloat) -> [Cover] {
        guard isSettled(view, in: window), var chain = clearPath(from: view, in: window),
              let windowLayer = window.layer as CALayer? else { return [] }
        // Its sublayers are drawn through its own sublayer transform, and inside it when it clips.
        let host = view.layer
        guard isAxisAligned(host.sublayerTransform),
              host.presentation().map({ isAxisAligned($0.sublayerTransform) }) ?? true else { return [] }
        if view.clipsToBounds || host.masksToBounds {
            chain.clip = chain.clip.intersection(MaskCollector.narrowWindowRect(of: view, in: window))
        }
        var covers: [Cover] = []
        var queue: [(layer: CALayer, depth: Int, radius: CGFloat)] =
            (view.layer.sublayers ?? []).map { ($0, 1, max(chain.radius, view.layer.cornerRadius)) }
        var looked = 0
        while !queue.isEmpty, looked < maxContentViews {
            let (layer, depth, radius) = queue.removeFirst()
            looked += 1
            // A view's own layer is looked at as a view (`contentCovers`), with its subtree.
            if layer.delegate is UIView || mayShowThrough(layer, ownTransformOnly: false) { continue }
            let cornerRadius = max(radius, layer.cornerRadius)
            if hasOpaqueBackground(layer) {
                let model = layer.convert(layer.bounds, to: windowLayer)
                var rect = model
                if let presentation = layer.presentation(), let windowPresentation = windowLayer.presentation() {
                    rect = model.intersection(presentation.convert(presentation.bounds, to: windowPresentation))
                }
                rect = rect.intersection(chain.clip)
                if MaskGeometry.isUsable(rect), rect.width * rect.height >= minimumArea {
                    covers.append(Cover(view: view, rect: rect, corner: corner(forRadius: cornerRadius)))
                    continue
                }
            }
            // A clipping layer's sublayers draw less than their bounds: not looked into.
            if depth < 2, !layer.masksToBounds {
                queue.append(contentsOf: (layer.sublayers ?? []).map { ($0, depth + 1, cornerRadius) })
            }
        }
        return covers
    }

    /// No turn, skew or 3D: only a scale and a move, so a view's bounding box is what it paints.
    @_optimize(size)
    static func isAxisAligned(_ transform: CATransform3D) -> Bool {
        guard CATransform3DIsAffine(transform) else { return false }
        let affine = CATransform3DGetAffineTransform(transform)
        return affine.b == 0 && affine.c == 0
    }

    /// The most pieces a trimmed mask is cut into (`visibleParts`); past it, the mask is kept whole.
    static let maxParts = 16

    /// What of a mask over `rect` (window coordinates) for `view` can be seen: `rect` less what
    /// every cover whose view `view` is drawn behind (`isBehind`) certainly hides (its `bands`), as
    /// at most `maxParts` rects that together hold every point of `rect` outside those bands
    /// (`MaskGeometry.subtract`).
    /// Empty when the covers hide all of it. `[rect]` whole when nothing hides any of it, when
    /// `rect` isn't usable, or when the cut would take more than `maxParts` pieces.
    @_optimize(size)
    static func visibleParts(of rect: CGRect, of view: UIView, covers: [Cover]) -> [CGRect] {
        guard MaskGeometry.isUsable(rect) else { return [rect] }
        var parts = [rect]
        for cover in covers where cover.rect.intersects(rect) && isBehind(view, cover.view) {
            for band in cover.bands {
                var next: [CGRect] = []
                for part in parts { next.append(contentsOf: MaskGeometry.subtract(band, from: part)) }
                guard next.count <= maxParts else { return [rect] }
                parts = next
                if parts.isEmpty { return [] }
            }
        }
        return parts
    }

    /// Whether `view` is drawn behind `cover` (and none of it inside or over it): neither holds the
    /// other, and at their nearest common ancestor the branch holding `cover` is drawn later (a
    /// higher `zPosition`, or the same and a later sublayer). False when it isn't certain: no
    /// common ancestor, a 3D (`CATransformLayer`) ancestor, or a branch's layer not found.
    @_optimize(size)
    static func isBehind(_ view: UIView, _ cover: UIView) -> Bool {
        guard view !== cover, !view.isDescendant(of: cover), !cover.isDescendant(of: view) else { return false }
        // The cover's ancestors, nearest first: each with the child on the cover's side.
        var coverBranch: [ObjectIdentifier: UIView] = [:]
        var child: UIView = cover
        var ancestor = cover.superview
        for _ in 0..<maxDepth {
            guard let current = ancestor else { break }
            coverBranch[ObjectIdentifier(current)] = child
            child = current
            ancestor = current.superview
        }
        var viewChild: UIView = view
        var viewAncestor = view.superview
        for _ in 0..<maxDepth {
            guard let common = viewAncestor else { return false }
            if let coverChild = coverBranch[ObjectIdentifier(common)] {
                return isDrawnBefore(viewChild, coverChild, in: common)
            }
            viewChild = common
            viewAncestor = common.superview
        }
        return false
    }

    /// Whether sibling `first` is drawn before (under) sibling `second` in `parent`.
    @_optimize(size)
    static func isDrawnBefore(_ first: UIView, _ second: UIView, in parent: UIView) -> Bool {
        guard !(parent.layer is CATransformLayer), let sublayers = parent.layer.sublayers,
              let firstIndex = sublayers.firstIndex(where: { $0 === first.layer }),
              let secondIndex = sublayers.firstIndex(where: { $0 === second.layer }) else { return false }
        let firstZ = first.layer.zPosition, secondZ = second.layer.zPosition
        if firstZ != secondZ { return firstZ < secondZ }
        return firstIndex < secondIndex
    }
}

