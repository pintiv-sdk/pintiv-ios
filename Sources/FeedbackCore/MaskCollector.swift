import UIKit

/// Finds the areas to mask in a window's view tree, in canvas points. Main thread only.
///
/// A view is masked when it is a secure text input (`isSecureTextEntry`), is marked
/// `pintivMasked` (UIKit) / `.pintivMask()` (SwiftUI), or is a `WKWebView` that wasn't opted out
/// (`pintivMasked = false` on it, or `.pintivMask(false)` on a SwiftUI view of the same view
/// controller whose visible frame holds it entirely). Web views are masked by default because HTML password fields are invisible to the
/// walk. Subtrees that are hidden or fully
/// transparent in both the model and the presentation layer are skipped (they draw nothing).
/// A view removed from its superview in the current run-loop turn is not walked; with the default
/// mode (afterScreenUpdates: true) the removal is committed before drawing, so it isn't drawn
/// either. Each rect is the union of the view's model and presentation (on-screen, mid-animation)
/// geometry, clipped by ancestors that clip to bounds, so a mask covers the view wherever it is
/// drawn. Over-masking is preferred to under-masking.
@MainActor
struct MaskCollector {
    /// Hard cap on views walked per capture. Past it, masking is reported as failed and the capture
    /// returns no screenshot rather than one that might be missing a mask.
    let viewLimit: Int
    /// Hard cap on mask rects per capture, for the same reason.
    let maskLimit: Int

    private(set) var visitedViews = 0
    private(set) var rects: [CGRect] = []
    private(set) var failed = false

    init(viewLimit: Int = 20_000, maskLimit: Int = 1_000) {
        self.viewLimit = viewLimit
        self.maskLimit = maskLimit
    }

    /// Walks `window` and appends its masks, converted to canvas points.
    mutating func collect(in window: UIWindow, windowFrameOnCanvas: CGRect) {
        guard !failed else { return }
        let windowBounds = window.bounds
        // Each entry carries the clip in effect for that view, in window coordinates.
        var stack: [(view: UIView, clip: CGRect)] = [(window, windowBounds)]
        // Web views masked by default, and SwiftUI opt-out areas, in window coordinates, with the
        // view controller each belongs to. Resolved after the walk, because an opt-out marker can
        // come after its web view in the walk.
        var defaultWebViews: [OptOutCandidate] = []
        var webViewOptOuts: [OptOutCandidate] = []
        while let (view, clip) = stack.popLast() {
            visitedViews += 1
            if visitedViews > viewLimit {
                failed = true
                PintivLog.debug("mask walk exceeded \(viewLimit) views; capture dropped")
                return
            }
            if Self.drawsNothing(view) { continue }

            switch Self.maskKind(view) {
            case .masked:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    guard append(rect, windowFrameOnCanvas: windowFrameOnCanvas) else { return }
                }
                // The whole view is covered: its subviews need no separate masks.
                continue
            case .webViewByDefault:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    // Searched from the superview: a web view that is a view controller's own view
                    // belongs with the controller that shows it.
                    defaultWebViews.append(OptOutCandidate(rect: rect, owner: Self.owner(startingAt: view.superview)))
                }
                // Its subviews are still walked: if an opt-out area unmasks the web view, a
                // private native view inside it must keep its own mask.
            case .webViewOptOutArea:
                // The narrowest rect: only where the area is both in the model and on screen,
                // inside every clipping ancestor. A larger area would unmask more.
                let rect = Self.narrowWindowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    webViewOptOuts.append(OptOutCandidate(rect: rect, owner: Self.owner(startingAt: view)))
                }
            case .notMasked:
                break
            }

            var childClip = clip
            if view.clipsToBounds || view.layer.masksToBounds {
                childClip = clip.intersection(Self.windowRect(of: view, in: window))
                if childClip.isNull || childClip.isEmpty { continue }
            }
            for subview in view.subviews {
                stack.append((subview, childClip))
            }
        }

        for webView in defaultWebViews where !Self.isOptedOut(webView, by: webViewOptOuts) {
            guard append(webView.rect, windowFrameOnCanvas: windowFrameOnCanvas) else { return }
        }
    }

    /// A default-masked web view or an opt-out area: its rect in window coordinates, and the view
    /// controller whose view holds it.
    struct OptOutCandidate {
        let rect: CGRect
        let owner: ObjectIdentifier?
    }

    /// The root view of the nearest view controller above `view` (found through the responder
    /// chain), or the topmost view when none is. Nil past 1,000 levels: the candidate then
    /// matches nothing, so the web view stays masked.
    static func owner(startingAt view: UIView?) -> ObjectIdentifier? {
        var current = view
        var last: UIView?
        for _ in 0..<1_000 {
            guard let candidate = current else { return last.map(ObjectIdentifier.init) }
            if candidate.next is UIViewController { return ObjectIdentifier(candidate) }
            last = candidate
            current = candidate.superview
        }
        return nil
    }

    /// Appends a mask (window coordinates in, canvas points stored). Returns false, and marks the
    /// collection failed, when the mask cap is reached.
    private mutating func append(_ windowRect: CGRect, windowFrameOnCanvas: CGRect) -> Bool {
        if rects.count >= maskLimit {
            failed = true
            PintivLog.debug("mask count exceeded \(maskLimit); capture dropped")
            return false
        }
        rects.append(MaskGeometry.canvasRect(forWindowRect: windowRect, windowFrameOnCanvas: windowFrameOnCanvas))
        return true
    }

    /// A default-masked web view is unmasked only when one opt-out area of the same view
    /// controller holds it entirely (to within half a point, for rounding). A web view in another
    /// controller (a sheet, a cover, a pushed screen mid-transition) drawn over an opt-out area
    /// stays masked, and so does one only partly covered: over-masking is preferred.
    static func isOptedOut(_ webView: OptOutCandidate, by optOuts: [OptOutCandidate]) -> Bool {
        guard let owner = webView.owner else { return false }
        return optOuts.contains { area in
            area.owner == owner && isContained(webView.rect, in: area.rect)
        }
    }

    /// Whether `rect` lies inside `area`, to within half a point.
    static func isContained(_ rect: CGRect, in area: CGRect) -> Bool {
        MaskGeometry.isUsable(area) && area.insetBy(dx: -0.5, dy: -0.5).contains(rect)
    }

    /// A view (and its subtree) is skipped only when both its model and its presentation layer
    /// say it draws nothing. Checking the model alone would skip a container that is fading out
    /// (model alpha already 0, still half visible on screen) or was hidden in this run-loop turn
    /// (not yet committed, still in the last drawn frame), and leave its secure fields unmasked.
    static func drawsNothing(_ view: UIView) -> Bool {
        guard view.isHidden || view.alpha <= 0.01 else { return false }
        guard let presentation = view.layer.presentation() else { return true }
        return presentation.isHidden || presentation.opacity <= 0.01
    }

    enum MaskKind: Equatable {
        /// Masked whatever else is around it.
        case masked
        /// A web view the developer didn't set `pintivMasked` on: masked unless a SwiftUI
        /// `.pintivMask(false)` area of the same view controller holds it entirely.
        case webViewByDefault
        /// The marker of a SwiftUI `.pintivMask(false)`.
        case webViewOptOutArea
        case notMasked
    }

    /// Secure text input of any kind (UITextField, UITextView, or a custom UITextInput view that
    /// reports `isSecureTextEntry`) and views the developer marked private are masked; web views
    /// are masked by default (see `MaskKind.webViewByDefault`).
    static func maskKind(_ view: UIView) -> MaskKind {
        if let traits = view as? UITextInputTraits, traits.isSecureTextEntry == true { return .masked }
        switch view.pintivMaskSetting {
        case true?:
            return .masked
        case false?:
            // An explicit opt-out. A SwiftUI opt-out marker sets false too.
            if let marker = view as? PintivMaskMarkerView, marker.unmasksWebViews { return .webViewOptOutArea }
            return .notMasked
        case nil:
            return PintivWebViews.isWebView(view) ? .webViewByDefault : .notMasked
        }
    }

    /// Where the view is in both its model and its presentation layer: the intersection, used for
    /// areas that unmask (the opposite of `windowRect(of:in:)`). Null when they don't overlap.
    static func narrowWindowRect(of view: UIView, in window: UIWindow) -> CGRect {
        let model = view.convert(view.bounds, to: window)
        guard let presentation = view.layer.presentation(),
              let windowPresentation = window.layer.presentation() else { return model }
        let drawn = presentation.convert(presentation.bounds, to: windowPresentation)
        guard MaskGeometry.isUsable(drawn), MaskGeometry.isUsable(model) else { return .null }
        return model.intersection(drawn)
    }

    /// The view's bounds in window coordinates: the union of where the model says it is and where
    /// it is drawn right now (its presentation layer), so animations stay covered.
    static func windowRect(of view: UIView, in window: UIWindow) -> CGRect {
        let model = view.convert(view.bounds, to: window)
        guard let presentation = view.layer.presentation(),
              let windowPresentation = window.layer.presentation() else { return model }
        let drawn = presentation.convert(presentation.bounds, to: windowPresentation)
        guard MaskGeometry.isUsable(drawn) else { return model }
        guard MaskGeometry.isUsable(model) else { return drawn }
        return model.union(drawn)
    }
}
