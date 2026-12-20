import QuartzCore
import UIKit

/// What a presented sheet or modal hides of the screen under it: a mask is
/// painted on top of the whole screenshot, so a mask for a view the sheet covers would be drawn
/// over the sheet's own content. Such a mask is left out, but only when the view is certainly
/// out of sight: drawn behind the sheet, and inside the part of the sheet that is certainly
/// opaque. Anything else keeps its mask: a view only partly covered, a sheet that is moving
/// (presented or dismissed now), see-through (a clear background, any alpha, a layer mask),
/// turned or skewed, or a view whose order against the sheet isn't certain. Over-masking is
/// preferred to under-masking: a visible view never loses its mask. Main thread only.
@MainActor
enum SheetCover {
    /// The most presented view controllers followed from the window's root.
    static let maxPresented = 32
    /// The most ancestors looked at, for a sheet's opacity or a view's order.
    static let maxDepth = 1_000
    /// A rounded corner can show what's under it: each side of the cover is moved in by this many
    /// times the largest corner radius on the way (continuous corners curve over about 1.53 radii).
    static let cornerFactor: CGFloat = 1.6

    /// A sheet's view and the part of the window it certainly covers.
    struct Cover {
        let view: UIView
        let rect: CGRect
    }

    /// The opaque sheets of `window`: the root view of each view controller presented from its
    /// root (followed up to `maxPresented`), that isn't being presented or dismissed, is in this
    /// window, and certainly covers some part of it (`coveredRect`).
    @_optimize(size)
    static func covers(in window: UIWindow) -> [Cover] {
        guard var current = window.rootViewController else { return [] }
        var covers: [Cover] = []
        for _ in 0..<maxPresented {
            guard let presented = current.presentedViewController else { break }
            current = presented
            guard !presented.isBeingPresented, !presented.isBeingDismissed, presented.isViewLoaded,
                  let view = presented.viewIfLoaded, view.window === window else { continue }
            if let rect = coveredRect(of: view, in: window) {
                covers.append(Cover(view: view, rect: rect))
            } else {
                // A root view with no background of its own (React Native's Modal): the large opaque
                // views it holds cover instead.
                covers.append(contentsOf: contentCovers(in: view, window: window))
            }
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
            if let rect = coveredRect(of: view, in: window), rect.width * rect.height >= minimumArea {
                covers.append(Cover(view: view, rect: rect))
                continue
            }
            if view.layer.backgroundColor == nil {
                covers.append(contentsOf: layerCovers(in: view, window: window, minimumArea: minimumArea))
            }
            if depth < maxContentDepth { queue.append(contentsOf: view.subviews.map { ($0, depth + 1) }) }
        }
        return covers
    }

    /// The part of the window `view` certainly paints opaque, in window coordinates: its bounds
    /// where both its model and its presentation layer say it is, inside every clipping ancestor,
    /// moved in for rounded corners. Nil when it may be see-through anywhere: hidden, any alpha or
    /// opacity under 1 on the way to the window, a background that isn't opaque, a layer mask, a
    /// transform that turns, skews or is 3D, or not settled where its model says.
    @_optimize(size)
    static func coveredRect(of view: UIView, in window: UIWindow) -> CGRect? {
        guard isOpaque(view.layer.backgroundColor) else { return nil }
        guard MaskCollector.isStill(view, in: window) else { return nil }
        let rect = MaskCollector.narrowWindowRect(of: view, in: window)
        guard MaskGeometry.isUsable(rect), let chain = clearPath(from: view, in: window) else { return nil }
        let inset = max(chain.radius, view.layer.cornerRadius) * cornerFactor
        let covered = rect.intersection(chain.clip).insetBy(dx: inset, dy: inset)
        return MaskGeometry.isUsable(covered) ? covered : nil
    }

    /// An opaque colour: alpha 1, and not a pattern image (whose colour says alpha 1 whatever the
    /// image's own pixels are).
    @_optimize(size)
    static func isOpaque(_ color: CGColor?) -> Bool {
        guard let color, color.alpha >= 0.999, color.pattern == nil else { return false }
        return color.colorSpace?.model != .pattern
    }

    /// Whether `layer` (model and presentation) could let what's under it show: hidden, any
    /// opacity under 1, a mask, or a transform that turns, skews or is 3D.
    @_optimize(size)
    static func mayShowThrough(_ layer: CALayer, ownTransformOnly: Bool) -> Bool {
        if layer.isHidden || layer.opacity < 0.999 || layer.mask != nil || !isAxisAligned(layer.transform) { return true }
        if !ownTransformOnly, !isAxisAligned(layer.sublayerTransform) { return true }
        if let presentation = layer.presentation() {
            if presentation.isHidden || presentation.opacity < 0.999 || presentation.mask != nil ||
                !isAxisAligned(presentation.transform) { return true }
            if !ownTransformOnly, !isAxisAligned(presentation.sublayerTransform) { return true }
        }
        return false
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
            current = layerView.superview
        }
        return nil
    }

    /// Opaque layers that aren't a view's own (SwiftUI paints a sheet's `Color` this way), within
    /// two levels under `view`'s layer, that certainly cover at least `minimumArea` of the window:
    /// each as a cover of `view`. `view` must be still and its path clear (`clearPath`).
    @_optimize(size)
    static func layerCovers(in view: UIView, window: UIWindow, minimumArea: CGFloat) -> [Cover] {
        guard MaskCollector.isStill(view, in: window), var chain = clearPath(from: view, in: window),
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
            if isOpaque(layer.backgroundColor) {
                let model = layer.convert(layer.bounds, to: windowLayer)
                var rect = model
                if let presentation = layer.presentation(), let windowPresentation = windowLayer.presentation() {
                    rect = model.intersection(presentation.convert(presentation.bounds, to: windowPresentation))
                }
                let inset = cornerRadius * cornerFactor
                rect = rect.intersection(chain.clip).insetBy(dx: inset, dy: inset)
                if MaskGeometry.isUsable(rect), rect.width * rect.height >= minimumArea {
                    covers.append(Cover(view: view, rect: rect))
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

    /// Whether a mask over `rect` (window coordinates) for `view` is out of sight behind one of
    /// `covers`: inside a cover's rect, and `view` drawn behind that cover's view.
    @_optimize(size)
    static func hides(_ rect: CGRect, of view: UIView, covers: [Cover]) -> Bool {
        guard MaskGeometry.isUsable(rect) else { return false }
        return covers.contains { cover in
            cover.rect.contains(rect) && isBehind(view, cover.view)
        }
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

