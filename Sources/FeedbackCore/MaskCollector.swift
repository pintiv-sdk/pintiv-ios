import UIKit

/// Finds the areas to mask in a window's view tree, in canvas points. Main thread only.
///
/// What is masked follows `hiding` (`ScreenshotHiding`, the project's Hide in screenshots).
/// At `standard` (the default), a view is masked when it is a sensitive input (`SensitiveInput`:
/// secure text entry, or a password, one-time code or card `textContentType`), is marked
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
/// At `secureFieldsOnly` the app's own marks are ignored: sensitive inputs and web views (unless
/// opted out) are masked. At `none` only passwords and one-time codes are masked
/// (`SensitiveInput.isAlwaysHidden`: secure text entry, or a password or one-time-code
/// `textContentType`, which every level masks): the tree is walked as at the other levels, and
/// nothing else is masked (no card fields, no marks, no whole web views).
///
/// Web views that aren't covered whole (every one at `none`; the ones the app opted out at the other
/// levels) have their password and one-time-code inputs covered instead, from
/// what `WebFieldProbe` found in them before the capture (`webFields`): each such web view is listed
/// in `webViewsToScan`, and one with no usable answer (none asked, the script failed or timed out,
/// or the web view moved since) is covered whole.
///
/// A view a wrapper SDK answers for (`PintivContentHook`: a Capacitor app's web view, a Flutter view)
/// isn't covered whole by default: the masks of its answer (`content`) are covered instead, `secure`
/// ones at every level and `app` ones at `standard`, and, for a web view, the page's password and
/// one-time-code inputs as above too. With no usable answer (none, late, incomplete, unsettled, a
/// size that isn't the view's) or while the view is moving, the whole view is covered. A view the
/// app marked `pintivMasked = true` is covered whole at `standard` as before. A view with a provider
/// that this capture didn't ask (it got its provider, or its wrapper found it, while the capture
/// waited for the answers) has no answer: it is covered whole at every level, `none` included, as one
/// that didn't answer in time.
///
/// A view of a UI toolkit that draws every pixel itself (`selfDrawingHostNames`: Flutter's), with no
/// provider, is covered whole at `standard` and `secureFieldsOnly`, whatever the app's marks say: the
/// walk can't see its password fields. At `none` nothing in it is covered. Matched by class name (a
/// subclass counts too), looked up once per collector: an app without the toolkit has no such class,
/// and its walk checks nothing more.
///
/// A mask for a view an opaque presented sheet certainly hides (`SheetCover`: drawn behind it and
/// inside its opaque part, the sheet settled) is trimmed to the part of the view that can be seen,
/// and left out when none can, so the screen under a sheet never paints its masks over the sheet.
/// The part of a view outside the sheet's opaque part (above a medium detent, say) keeps its mask.
@MainActor
struct MaskCollector {
    /// Hard cap on views walked per capture. Past it, masking is reported as failed and the capture
    /// returns no screenshot rather than one that might be missing a mask.
    let viewLimit: Int
    /// Hard cap on mask rects per capture, for the same reason.
    let maskLimit: Int
    /// What is masked (the project's Hide in screenshots).
    let hiding: ScreenshotHiding
    /// What the probe found in the web views before this capture. Empty: every web view that
    /// isn't covered whole by the level is covered whole anyway (fail closed).
    let webFields: WebFieldScans
    /// What wrapper SDKs answered for their views before this capture.
    let content: PintivContentAnswers
    /// The views with a content provider (`PintivContentHook`): for the walk before the question,
    /// which has no answers yet (so their web views are listed in `webViewsToScan`), and for the
    /// render's walks, where one that `content` didn't ask is covered whole.
    let providedViews: [UIView]
    /// The self-drawing toolkits' view classes this app has (`selfDrawingHostNames`), empty at `none`
    /// unless the toolkit's pintiv package is in the app (`selfDrawingWrapper`).
    private let selfDrawingHosts: [AnyClass]

    private(set) var visitedViews = 0
    /// The web views not covered whole by the level, whose fields the probe looks for, in walk order.
    private(set) var webViewsToScan: [UIView] = []
    private(set) var rects: [CGRect] = []
    private(set) var failed = false
    /// Masks left out because a sheet hides their view (`SheetCover`), in this collector's walks.
    private(set) var coveredBySheet = 0
    /// Masks cut down to the part of their view a sheet leaves in sight (`SheetCover.visibleParts`).
    private(set) var trimmedBySheet = 0
    /// The opaque sheets of the window being walked.
    private var covers: [SheetCover.Cover] = []

    init(viewLimit: Int = 20_000, maskLimit: Int = 1_000, hiding: ScreenshotHiding = .standard,
         webFields: WebFieldScans = WebFieldScans(), content: PintivContentAnswers = PintivContentAnswers(),
         providedViews: [UIView] = [], selfDrawingWrapper: Bool = false) {
        self.viewLimit = viewLimit
        self.maskLimit = maskLimit
        self.hiding = hiding
        self.webFields = webFields
        self.content = content
        self.providedViews = providedViews
        // With the toolkit's pintiv package in the app, a view of it the package didn't answer for (its
        // finder found none at this capture) is covered at `none` too: the package's fields are never
        // left to a level that trusts it to answer.
        selfDrawingHosts = hiding == .none && !selfDrawingWrapper ? [] : Self.selfDrawingHostClasses()
    }

    /// The class names of views a UI toolkit draws every pixel of itself, so the walk can't find the
    /// password fields in them: Flutter's view.
    nonisolated static let selfDrawingHostNames = ["FlutterView"]

    /// The classes of `selfDrawingHostNames` loaded in this app (none without the toolkit).
    nonisolated static func selfDrawingHostClasses() -> [AnyClass] {
        selfDrawingHostNames.compactMap { NSClassFromString($0) }
    }

    /// Whether `view` is one of `classes`, or a subclass of one.
    static func isSelfDrawingHost(_ view: UIView, among classes: [AnyClass]) -> Bool {
        classes.contains { view.isKind(of: $0) }
    }

    /// Whether a wrapper SDK answers for `view` in this capture: asked, or about to be.
    private func isProvided(_ view: UIView) -> Bool {
        content.wasAsked(view) || providedViews.contains { $0 === view }
    }

    /// Walks `window` and appends its masks, converted to canvas points.
    mutating func collect(in window: UIWindow, windowFrameOnCanvas: CGRect) {
        guard !failed else { return }
        // Walked at every level, `none` included: passwords and one-time codes are always masked.
        let windowBounds = window.bounds
        covers = SheetCover.covers(in: window)
        defer { covers = [] }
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

            var kind = Self.maskKind(view, hiding: hiding)
            if kind != .masked && isProvided(view) {
                kind = .provided
            } else if !selfDrawingHosts.isEmpty, kind != .masked,
                      Self.isSelfDrawingHost(view, among: selfDrawingHosts) {
                // A Flutter view nothing answers for: the walk can't see its password fields.
                kind = .masked
            }
            switch kind {
            case .masked:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    guard append(rect, of: view, windowFrameOnCanvas: windowFrameOnCanvas) else { return }
                }
                // The whole view is covered: its subviews need no separate masks.
                continue
            case .webViewByDefault:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    // Searched from the superview: a web view that is a view controller's own view
                    // belongs with the controller that shows it.
                    defaultWebViews.append(OptOutCandidate(rect: rect, owner: Self.owner(startingAt: view.superview),
                                                           view: view))
                }
                // Its subviews are still walked: if an opt-out area unmasks the web view, a
                // private native view inside it must keep its own mask.
            case .webViewScanned:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    guard coverFields(of: view, visibleRect: rect, in: window,
                                      windowFrameOnCanvas: windowFrameOnCanvas) else { return }
                }
                // Its subviews are still walked: a native private view inside keeps its own mask.
            case .provided:
                let rect = Self.windowRect(of: view, in: window).intersection(clip)
                if MaskGeometry.isUsable(rect) {
                    guard coverContent(of: view, visibleRect: rect, in: window,
                                       windowFrameOnCanvas: windowFrameOnCanvas) else { return }
                }
                // Its subviews are still walked: a native private view inside keeps its own mask.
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

        for webView in defaultWebViews {
            if Self.isOptedOut(webView, by: webViewOptOuts), let view = webView.view {
                // Opted out by a SwiftUI area: its page's password and code fields are still covered.
                guard coverFields(of: view, visibleRect: webView.rect, in: window,
                                  windowFrameOnCanvas: windowFrameOnCanvas) else { return }
            } else if let view = webView.view {
                guard append(webView.rect, of: view, windowFrameOnCanvas: windowFrameOnCanvas) else { return }
            } else {
                guard append(webView.rect, windowFrameOnCanvas: windowFrameOnCanvas) else { return }
            }
        }
    }

    /// Covers the password and one-time-code inputs the probe found in `webView` (`visibleRect`:
    /// its visible rect in window coordinates), each clipped to the web view; or the whole visible
    /// web view when there's no usable answer: none, a failure, or the web view moved, scrolled,
    /// zoomed or is animating since the page answered. Returns false when the mask cap is reached.
    private mutating func coverFields(of webView: UIView, visibleRect: CGRect, in window: UIWindow,
                                      windowFrameOnCanvas: CGRect) -> Bool {
        if !webViewsToScan.contains(where: { $0 === webView }) { webViewsToScan.append(webView) }
        guard case .fields(let documentRects, let geometry) = webFields.scan(for: webView),
              PintivWebViews.boolProperty(webView, "isLoading") == false,
              let now = WebViewGeometry(of: webView), now.matches(geometry),
              Self.isStill(webView, in: window) else {
            return append(visibleRect, of: webView, windowFrameOnCanvas: windowFrameOnCanvas)
        }
        var fieldRects: [CGRect] = []
        fieldRects.reserveCapacity(documentRects.count)
        for documentRect in documentRects {
            guard let local = WebFieldProbe.webViewRect(forDocumentRect: documentRect, in: webView) else {
                return append(visibleRect, of: webView, windowFrameOnCanvas: windowFrameOnCanvas)
            }
            let rect = webView.convert(local, to: window).intersection(visibleRect)
            if MaskGeometry.isUsable(rect) { fieldRects.append(rect) }
        }
        for rect in fieldRects {
            guard append(rect, of: webView, windowFrameOnCanvas: windowFrameOnCanvas) else { return false }
        }
        return true
    }

    /// Covers what a wrapper SDK's answer for `view` lists (`visibleRect`: its visible rect in window
    /// coordinates), each mask clipped to the view, and for a web view also its page's password and
    /// one-time-code inputs (`coverFields`); or the whole visible view when there's no usable answer
    /// or the view is moving. Returns false when the mask cap is reached.
    @_optimize(size)
    private mutating func coverContent(of view: UIView, visibleRect: CGRect, in window: UIWindow,
                                       windowFrameOnCanvas: CGRect) -> Bool {
        let isWebView = PintivWebViews.isWebView(view)
        // Before the question (the walk that lists the web views to scan): nothing to paint yet. In
        // the render's walks: a view that got its provider while the capture waited, never asked.
        if !content.wasAsked(view) {
            if isWebView, !webViewsToScan.contains(where: { $0 === view }) { webViewsToScan.append(view) }
            return append(visibleRect, of: view, windowFrameOnCanvas: windowFrameOnCanvas)
        }
        guard let answer = content.usable(for: view), Self.isStill(view, in: window) else {
            if isWebView, !webViewsToScan.contains(where: { $0 === view }) { webViewsToScan.append(view) }
            return append(visibleRect, of: view, windowFrameOnCanvas: windowFrameOnCanvas)
        }
        if isWebView {
            guard coverFields(of: view, visibleRect: visibleRect, in: window,
                              windowFrameOnCanvas: windowFrameOnCanvas) else { return false }
        }
        for local in ContentAnswerCheck.maskRects(answer, hiding: hiding) {
            let rect = view.convert(local, to: window).intersection(visibleRect)
            guard MaskGeometry.isUsable(rect) else { continue }
            guard append(rect, of: view, windowFrameOnCanvas: windowFrameOnCanvas) else { return false }
        }
        return true
    }

    /// Whether the view is drawn where its model says (no animation moving it or an ancestor), to
    /// within half a point: the probe's rects are placed by the model.
    static func isStill(_ view: UIView, in window: UIWindow) -> Bool {
        let model = view.convert(view.bounds, to: window)
        let drawn = windowRect(of: view, in: window)
        guard MaskGeometry.isUsable(model), MaskGeometry.isUsable(drawn) else { return false }
        return abs(model.minX - drawn.minX) <= 0.5 && abs(model.minY - drawn.minY) <= 0.5 &&
            abs(model.maxX - drawn.maxX) <= 0.5 && abs(model.maxY - drawn.maxY) <= 0.5
    }

    /// A default-masked web view or an opt-out area: its rect in window coordinates, and the view
    /// controller whose view holds it.
    struct OptOutCandidate {
        let rect: CGRect
        let owner: ObjectIdentifier?
        /// The web view, for a default-masked one (nil for an opt-out area).
        var view: UIView?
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

    /// Appends a mask for `view` (window coordinates in, canvas points stored), less what opaque
    /// sheets certainly hide of it (`SheetCover.visibleParts`): left out when they hide all of it,
    /// cut to the parts in sight when they hide some, each counted. Returns false, and marks the
    /// collection failed, when the mask cap is reached.
    private mutating func append(_ windowRect: CGRect, of view: UIView, windowFrameOnCanvas: CGRect) -> Bool {
        guard !covers.isEmpty else { return append(windowRect, windowFrameOnCanvas: windowFrameOnCanvas) }
        let parts = SheetCover.visibleParts(of: windowRect, of: view, covers: covers)
        if parts.isEmpty {
            coveredBySheet += 1
            return true
        }
        if parts.count != 1 || parts[0] != windowRect { trimmedBySheet += 1 }
        for part in parts {
            guard append(part, windowFrameOnCanvas: windowFrameOnCanvas) else { return false }
        }
        return true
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
        /// A web view the level doesn't cover whole (any at `none`; one opted out with
        /// `pintivMasked = false` at the others): its password and one-time-code inputs are covered,
        /// from the probe's answer, or the whole web view without one.
        case webViewScanned
        /// The marker of a SwiftUI `.pintivMask(false)`.
        case webViewOptOutArea
        /// A view a wrapper SDK answers for (`PintivContentHook`): its answer's masks are covered,
        /// or the whole view without a usable answer. Never returned by `maskKind`: the walk sets it.
        case provided
        case notMasked
    }

    /// At `standard`: sensitive inputs of any kind (UITextField, UITextView, or a custom UITextInput
    /// view: secure text entry, or a password, one-time code or card `textContentType`) and views
    /// the developer marked private are masked; web views are masked by default (see
    /// `MaskKind.webViewByDefault`). At `secureFieldsOnly` the same without the developer's marks:
    /// a web view marked `pintivMasked = true` is masked as any web view (by default, so a SwiftUI
    /// opt-out area can still unmask it), and other marked views aren't masked. At `none`: only
    /// passwords and one-time codes (`SensitiveInput.isAlwaysHidden`), masked whatever the app's
    /// marks say, and the password and one-time-code inputs of web pages (`webViewScanned`);
    /// nothing else (card fields, marked views and the rest of web views show). A web view opted
    /// out at the other levels is `webViewScanned` too.
    static func maskKind(_ view: UIView, hiding: ScreenshotHiding = .standard) -> MaskKind {
        if hiding == .none {
            if SensitiveInput.isAlwaysHidden(view) { return .masked }
            return PintivWebViews.isWebView(view) ? .webViewScanned : .notMasked
        }
        if SensitiveInput.isSensitive(view) { return .masked }
        switch view.pintivMaskSetting {
        case true?:
            if hiding == .secureFieldsOnly {
                return PintivWebViews.isWebView(view) ? .webViewByDefault : .notMasked
            }
            return .masked
        case false?:
            // An explicit opt-out. A SwiftUI opt-out marker sets false too.
            if let marker = view as? PintivMaskMarkerView, marker.unmasksWebViews { return .webViewOptOutArea }
            return PintivWebViews.isWebView(view) ? .webViewScanned : .notMasked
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
