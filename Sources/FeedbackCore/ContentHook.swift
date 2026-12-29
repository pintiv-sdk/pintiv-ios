import FeedbackCoreObjC
import QuartzCore
import UIKit

// The content hook: how a wrapper SDK (Capacitor, Flutter, Kotlin Multiplatform)
// tells the capture what is inside a view the view walk can't see into: a web view, or a view a
// framework draws every pixel of itself. Wrappers only: it's SPI (`@_spi(PintivWrapper)`), never
// public API.
//
// A wrapper registers a provider for its view. At capture time, once the web pages' own probe has
// answered, the SDK asks each registered view on screen for its layout, asynchronously, and waits a short, bounded time (`PintivContentHook.timeout`):
// the main thread stays free while the wrapper answers (a Flutter or JavaScript answer may need the
// main thread itself). The answer gives, in the view's logical pixels (points) from its top-left
// corner, the masks (`app`: what the app marked private; `card`: card fields; `secure`: password and
// one-time-code fields) and the anchors a pin can point at (a key or identifier and its route, never text). It is
// the shape of the Flutter SDK's layout answer (`PintivLayoutAnswer`), so each wrapper
// passes its answer through as it is.
//
// It fails closed: the whole view is covered, as the SDK does today for a web view without the page
// script, when no answer comes in time, the provider answers nil, the answer isn't complete or
// settled, its protocol version is newer than this SDK knows, it is too old by the time the wait ends,
// its size or pixel ratio isn't the view's, a box in it isn't a finite number, or it holds more masks
// than the capture's cap. A view that is also a web view still has the page script's password and
// one-time-code fields covered (`WebFieldProbe`), whatever the provider says.

/// A box in a view, in that view's logical pixels (points) from its top-left corner.
@_spi(PintivWrapper)
public struct PintivContentBox: Sendable {
    public var left: Double
    public var top: Double
    public var width: Double
    public var height: Double

    public init(left: Double, top: Double, width: Double, height: Double) {
        self.left = left
        self.top = top
        self.width = width
        self.height = height
    }

    /// The box as a rect, or nil when a number isn't finite or a side is negative. SPI, as the rest of
    /// the hook: a wrapper's own package (Flutter's Swift Package Manager half) reads it.
    @_spi(PintivWrapper)
    public var rect: CGRect? {
        guard left.isFinite, top.isFinite, width.isFinite, height.isFinite, width >= 0, height >= 0 else { return nil }
        return CGRect(x: left, y: top, width: width, height: height)
    }
}

/// What a mask covers: `app`, what the app marked private (dropped at the "Hide passwords and card
/// details only" and "Hide nothing" levels); `card`, a card field (dropped at "Hide nothing" only, as a native card
/// field is); `secure`, a password or one-time-code field, or a field the wrapper can't tell apart
/// from one (kept at every level). A wrapper that doesn't tell cards apart sends them as `secure`.
@_spi(PintivWrapper)
public enum PintivContentMaskKind: String, Sendable {
    case app
    case card
    case secure
}

@_spi(PintivWrapper)
public struct PintivContentMask: Sendable {
    public var box: PintivContentBox
    public var kind: PintivContentMaskKind

    public init(box: PintivContentBox, kind: PintivContentMaskKind) {
        self.box = box
        self.kind = kind
    }
}

/// Something a pin can point at inside the view: its key or identifier (an AnchorPath, never
/// text), the route it is in, its box (not clipped, so a pin stays on it as it scrolls) and whether
/// any of it is on screen.
@_spi(PintivWrapper)
public struct PintivContentAnchor: Sendable {
    public var id: String
    public var route: String?
    public var box: PintivContentBox
    public var visible: Bool
    /// Where the id comes from, as the wrapper names it (Flutter: `key` or `semantics`); nil for one kind.
    /// A kind other than nil or `key` goes into the pin's target, so two kinds of the same id stay apart.
    public var source: String?
    /// The nearest scrolling ancestor's offset (logical pixels) and its axis (`vertical` or
    /// `horizontal`), when it scrolls. A pin dropped on the anchor records it, and is placed by it
    /// once the anchor is in no answer (a lazy list let its row go).
    public var scrollOffset: Double?
    public var scrollAxis: String?

    public init(id: String, route: String?, box: PintivContentBox, visible: Bool, source: String? = nil,
                scrollOffset: Double? = nil, scrollAxis: String? = nil) {
        self.id = id
        self.route = route
        self.box = box
        self.visible = visible
        self.source = source
        self.scrollOffset = scrollOffset
        self.scrollAxis = scrollAxis
    }
}

/// A provider's answer.
@_spi(PintivWrapper)
public struct PintivContentAnswer: Sendable {
    /// 1 for this shape. A newer version covers the view whole.
    public var protocolVersion: Int
    /// False when the provider couldn't collect every mask (a limit or an error).
    public var complete: Bool
    /// False while something scrolls or a route is in transition: not trusted for a screenshot.
    public var settled: Bool
    /// The view's size in logical pixels and its pixel ratio, as the provider measured it.
    public var viewWidth: Double
    public var viewHeight: Double
    public var devicePixelRatio: Double
    public var masks: [PintivContentMask]
    public var anchors: [PintivContentAnchor]
    /// The screen name the wrapper last set, when it has one.
    public var screen: String?
    /// The tour anchor's box (Flutter's `PintivTourAnchor`), when one is on screen. Kept with the
    /// answer; the tour doesn't ask for it yet.
    public var tourAnchor: PintivContentBox?

    public init(protocolVersion: Int, complete: Bool, settled: Bool, viewWidth: Double, viewHeight: Double,
                devicePixelRatio: Double, masks: [PintivContentMask], anchors: [PintivContentAnchor],
                screen: String? = nil, tourAnchor: PintivContentBox? = nil) {
        self.tourAnchor = tourAnchor
        self.protocolVersion = protocolVersion
        self.complete = complete
        self.settled = settled
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        self.devicePixelRatio = devicePixelRatio
        self.masks = masks
        self.anchors = anchors
        self.screen = screen
    }
}

/// Why the SDK asks.
@_spi(PintivWrapper)
public enum PintivContentReason: String, Sendable {
    case screenshot
    case pin
    case pins
    case tour
}

/// Answers the SDK's question about one view. Called on the main thread; `reply` must be called on
/// the main thread, at most once (later calls are ignored), and may be called before the method
/// returns. Never block the main thread waiting for the answer: a wrapper whose UI runs on the main
/// thread (Flutter, a web view's bridge) answers in a later turn.
@_spi(PintivWrapper)
@MainActor
public protocol PintivContentProvider: AnyObject {
    func pintivContent(of view: UIView, reason: PintivContentReason,
                       reply: @escaping @MainActor (PintivContentAnswer?) -> Void)
}

/// The registry of views with a content provider. Main thread only. Views and providers are held
/// weakly: a view that goes away leaves the registry.
@_spi(PintivWrapper)
@MainActor
public enum PintivContentHook {
    /// How long the providers have to answer, together.
    public nonisolated static let timeout: TimeInterval = 0.15
    /// The newest answer shape this SDK knows.
    public nonisolated static let protocolVersion = 1
    /// At most this many views are registered: the oldest one goes first.
    nonisolated static let maxViews = 20
    /// At most this many anchors are kept from one answer (they aren't a privacy matter).
    package nonisolated static let maxAnchors = 200
    /// At most this many masks in one answer: more covers the view whole.
    package nonisolated static let maxMasks = 500
    /// An answer older than this when the wait ends is stale: the view may have changed since.
    nonisolated static let maxAnswerAge: TimeInterval = 0.05
    /// Points added around each mask, so a field that moved a little since the answer stays covered.
    nonisolated static let padding: CGFloat = 2

    struct Entry {
        weak var view: UIView?
        weak var provider: PintivContentProvider?
        /// Finds the provider's view again at each capture, for a wrapper whose view may come later or
        /// change (Flutter's engine gets its view controller after its plugins register): nil for a
        /// view registered as it is.
        var finder: (@MainActor () -> UIView?)?
        /// Finds every view of the provider at each capture (Compose Multiplatform's views, as many as are on
        /// screen): nil for the other kinds.
        var viewsFinder: (@MainActor () -> [UIView])?
        /// What `viewsFinder` found at the last capture, weakly held.
        var found: [WeakFoundView] = []
    }

    struct WeakFoundView {
        weak var view: UIView?
    }

    static var entries: [Entry] = []

    /// True once a wrapper for a toolkit that draws every pixel itself (pintiv's Flutter package) said
    /// it is in the app: a view of that toolkit it doesn't answer for at a capture (its finder found
    /// none) is then covered whole at every level, "Hide nothing" included (`MaskCollector`). Without
    /// the wrapper, such a view is covered at the other levels only.
    public static var selfDrawingWrapperPresent = false

    /// Registers `provider` for `view`, replacing any earlier one for that view. Safe to call again.
    @_optimize(size)
    public static func register(_ provider: PintivContentProvider, for view: UIView) {
        PNTVPerformGuarded {
            entries.removeAll { ($0.view == nil && $0.finder == nil && $0.viewsFinder == nil) || $0.provider == nil || ($0.view === view && $0.finder == nil && $0.viewsFinder == nil) }
            entries.append(Entry(view: view, provider: provider))
            if entries.count > maxViews { entries.removeFirst(entries.count - maxViews) }
        }
    }

    /// Registers `provider` for whatever view `finder` returns at each capture (none: nothing is asked),
    /// replacing any earlier registration of the same provider. For a wrapper whose view can come after
    /// it registers, or change, so a view is never left out of the hook (and captured unmasked) because
    /// it came late. Safe to call again.
    @_optimize(size)
    public static func register(_ provider: PintivContentProvider, finder: @escaping @MainActor () -> UIView?) {
        PNTVPerformGuarded {
            entries.removeAll { $0.provider == nil || $0.provider === provider || ($0.view == nil && $0.finder == nil && $0.viewsFinder == nil) }
            entries.append(Entry(view: nil, provider: provider, finder: finder))
            if entries.count > maxViews { entries.removeFirst(entries.count - maxViews) }
        }
    }

    /// Registers `provider` for every view `finder` returns at each capture (each one asked on its own), replacing
    /// any earlier registration of the same provider: for a wrapper with any number of views, none of which is ever
    /// left out of the hook (and captured unmasked) for being one too many. Safe to call again.
    @_optimize(size)
    package static func register(_ provider: PintivContentProvider, viewsFinder: @escaping @MainActor () -> [UIView]) {
        PNTVPerformGuarded {
            entries.removeAll { $0.provider == nil || $0.provider === provider || ($0.view == nil && $0.finder == nil && $0.viewsFinder == nil) }
            entries.append(Entry(view: nil, provider: provider, finder: nil, viewsFinder: viewsFinder))
            if entries.count > maxViews { entries.removeFirst(entries.count - maxViews) }
        }
    }

    /// The provider that answers for `view`: registered for it, found for it by a finder, or by a views finder.
    @_optimize(size)
    package static func provider(for view: UIView) -> PintivContentProvider? {
        entries.first(where: { $0.view === view || $0.found.contains { $0.view === view } })?.provider
    }

    /// Points each finder's entry at its view now (nil when there is none).
    @_optimize(size)
    package static func refreshFinders() {
        for index in entries.indices {
            if let viewsFinder = entries[index].viewsFinder {
                var views: [UIView] = []
                _ = PNTVPerformGuarded { views = viewsFinder() }
                entries[index].found = views.map { WeakFoundView(view: $0) }
                continue
            }
            guard let finder = entries[index].finder else { continue }
            var found: UIView?
            _ = PNTVPerformGuarded { found = finder() }
            entries[index].view = found
        }
    }

    /// Removes `view`'s provider: the view is captured by the SDK's own rules again.
    @_optimize(size)
    public static func unregister(_ view: UIView) {
        PNTVPerformGuarded {
            entries.removeAll { ($0.view == nil && $0.finder == nil && $0.viewsFinder == nil) || ($0.view === view && $0.finder == nil && $0.viewsFinder == nil) }
        }
    }

    /// Removes `provider`'s registrations, by view or by finder.
    @_optimize(size)
    public static func unregister(provider: PintivContentProvider) {
        PNTVPerformGuarded {
            entries.removeAll { $0.provider == nil || $0.provider === provider }
        }
    }

    /// Whether `view` has a provider.
    @_optimize(size)
    static func isRegistered(_ view: UIView) -> Bool {
        entries.contains { ($0.view === view || $0.found.contains { $0.view === view }) && $0.provider != nil }
    }

    /// The registered views in `windows`, in registration order.
    @_optimize(size)
    static func registeredViews(in windows: [UIWindow]) -> [UIView] {
        refreshFinders()
        var views: [UIView] = []
        for entry in entries where entry.provider != nil {
            for view in [entry.view].compactMap({ $0 }) + entry.found.compactMap(\.view) {
                guard let window = view.window, windows.contains(where: { $0 === window }),
                      !views.contains(where: { $0 === view }) else { continue }
                views.append(view)
            }
        }
        return views
    }

    /// Asks each of `views` for its layout, all at once, and returns what each answered in time.
    /// The main thread is free while they answer.
    @_optimize(size)
    static func ask(_ views: [UIView], reason: PintivContentReason,
                    timeout: TimeInterval = PintivContentHook.timeout) async -> PintivContentAnswers {
        guard !views.isEmpty else { return PintivContentAnswers() }
        let state = ContentAskState(views: views)
        let start = CACurrentMediaTime()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            state.continuation = continuation
            send(views, reason: reason, state: state, timeout: timeout)
        }
        var answers = state.answers(staleBefore: CACurrentMediaTime() - maxAnswerAge)
        answers.wallMilliseconds = (CACurrentMediaTime() - start) * 1000
        return answers
    }

    @inline(never)
    @_optimize(size)
    private static func send(_ views: [UIView], reason: PintivContentReason, state: ContentAskState,
                             timeout: TimeInterval) {
        for (index, view) in views.enumerated() {
            guard let provider = provider(for: view) else {
                state.finish(index, nil)
                continue
            }
            // A provider that raises an Objective-C exception counts as no answer.
            let asked = PNTVPerformGuarded {
                provider.pintivContent(of: view, reason: reason) { [weak state] answer in
                    state?.finish(index, answer, at: CACurrentMediaTime())
                }
            }
            if !asked { state.finish(index, nil) }
        }
        if state.isDone { return state.resumeNow() }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, timeout)) { [weak state] in
            MainActor.assumeIsolated { state?.expire() }
        }
    }

    /// The last usable answer of each view, kept for pins dropped after the screenshot (the pin's
    /// anchor) and pins placed again: one per view, at most `maxViews`, weakly held.
    package static var lastAnswers = PintivContentAnswers()

    /// Remembers a capture's answers for pin anchoring: each asked view's usable answer replaces its
    /// earlier one, and an asked view with none (late, nil, incomplete) forgets its earlier one, so a pin
    /// never anchors to an older page.
    @_optimize(size)
    static func remember(_ answers: PintivContentAnswers) {
        let now = CACurrentMediaTime()
        for entry in answers.entries {
            guard let view = entry.view else { continue }
            let valid = entry.answer.flatMap { ContentAnswerCheck.validated($0, for: view, requireSettled: false) }
            lastAnswers.set(valid, for: view, at: now)
        }
    }
}

extension PintivContentHook {
    /// Keeps `answer`, asked while `view`'s content scrolls under pin mode, as the view's last answer
    /// for placing pins (validated without the settled rule: the content is moving). An answer that
    /// isn't usable leaves the last one as it was. True when it was kept.
    @discardableResult
    @_optimize(size)
    package static func rememberLive(_ answer: PintivContentAnswer?, for view: UIView) -> Bool {
        guard let answer, let valid = ContentAnswerCheck.validated(answer, for: view, requireSettled: false) else {
            return false
        }
        lastAnswers.set(valid, for: view, at: CACurrentMediaTime())
        return true
    }
}

/// The answers of one ask, by view (weakly held).
@_spi(PintivWrapper)
public struct PintivContentAnswers {
    struct Entry {
        weak var view: UIView?
        let answer: PintivContentAnswer?
        let answeredAt: CFTimeInterval
    }

    private(set) var entries: [Entry] = []
    /// The time from the question to the last answer (the main thread is free meanwhile).
    var wallMilliseconds: Double = 0

    package init() {}

    @_optimize(size)
    package mutating func set(_ answer: PintivContentAnswer?, for view: UIView, at time: CFTimeInterval) {
        entries.removeAll { $0.view == nil || $0.view === view }
        entries.append(Entry(view: view, answer: answer, answeredAt: time))
        if entries.count > PintivContentHook.maxViews { entries.removeFirst(entries.count - PintivContentHook.maxViews) }
    }

    /// The same answers, with each one read before `cutoff` dropped (its view covered whole): the age
    /// rule applied when the capture is about to draw, after every wait.
    @_optimize(size)
    func droppingStale(before cutoff: CFTimeInterval) -> PintivContentAnswers {
        var fresh = self
        fresh.entries = entries.map { entry in
            entry.answeredAt < cutoff ? Entry(view: entry.view, answer: nil, answeredAt: entry.answeredAt) : entry
        }
        return fresh
    }

    /// Whether `view` was asked.
    @MainActor
    @_optimize(size)
    func wasAsked(_ view: UIView) -> Bool { entries.contains { $0.view === view } }

    /// The answer for `view` when the capture may use it now: complete, settled, a version this SDK
    /// knows, the view's size and pixel ratio, every box finite, at most `maxMasks` masks (its
    /// anchors cut to `maxAnchors`). Nil otherwise: the view is covered whole.
    @MainActor
    @_optimize(size)
    func usable(for view: UIView, requireSettled: Bool = true) -> PintivContentAnswer? {
        guard let answer = entries.first(where: { $0.view === view })?.answer else { return nil }
        return ContentAnswerCheck.validated(answer, for: view, requireSettled: requireSettled)
    }

    /// The anchors of `view`'s answer (validated, without the settled rule: a pin may point at
    /// something in a list that moves), when there is one.
    @MainActor
    @_optimize(size)
    func anchors(for view: UIView) -> [PintivContentAnchor]? {
        usable(for: view, requireSettled: false)?.anchors
    }

    @MainActor
    @_optimize(size)
    package func validEntries() -> [(UIView, PintivContentAnswer)] {
        entries.compactMap { entry in
            guard let view = entry.view, let answer = entry.answer,
                  let valid = ContentAnswerCheck.validated(answer, for: view, requireSettled: false) else { return nil }
            return (view, valid)
        }
    }
}

/// The checks an answer passes before the capture uses it. Pure but for the view's size and scale.
enum ContentAnswerCheck {
    /// The physical size may differ by at most this many pixels, and the pixel ratio by this much.
    static let pixelTolerance: Double = 1
    static let ratioTolerance: Double = 0.001

    @MainActor
    @_optimize(size)
    static func validated(_ answer: PintivContentAnswer, for view: UIView, requireSettled: Bool) -> PintivContentAnswer? {
        let scale = Double(view.window?.screen.scale ?? view.traitCollection.displayScale)
        return validated(answer, viewSize: view.bounds.size, scale: scale, requireSettled: requireSettled)
    }

    @_optimize(size)
    static func validated(_ answer: PintivContentAnswer, viewSize: CGSize, scale: Double,
                          requireSettled: Bool) -> PintivContentAnswer? {
        guard answer.protocolVersion >= 1, answer.protocolVersion <= PintivContentHook.protocolVersion,
              answer.complete, !requireSettled || answer.settled,
              matches(answer, viewSize: viewSize, scale: scale),
              answer.masks.count <= PintivContentHook.maxMasks,
              answer.masks.allSatisfy({ $0.box.rect != nil }) else { return nil }
        var valid = answer
        valid.anchors = Array(answer.anchors.lazy.filter { $0.box.rect != nil }.prefix(PintivContentHook.maxAnchors))
        return valid
    }

    /// The answer's physical size within a pixel of the view's, and its ratio within 0.001.
    @_optimize(size)
    static func matches(_ answer: PintivContentAnswer, viewSize: CGSize, scale: Double) -> Bool {
        let values = [answer.viewWidth, answer.viewHeight, answer.devicePixelRatio, Double(viewSize.width),
                      Double(viewSize.height), scale]
        guard values.allSatisfy(\.isFinite), answer.devicePixelRatio > 0, scale > 0,
              viewSize.width > 0, viewSize.height > 0 else { return false }
        return abs(answer.viewWidth * answer.devicePixelRatio - Double(viewSize.width) * scale) <= pixelTolerance &&
            abs(answer.viewHeight * answer.devicePixelRatio - Double(viewSize.height) * scale) <= pixelTolerance &&
            abs(answer.devicePixelRatio - scale) <= ratioTolerance
    }

    /// The masks to paint at `hiding`, as rects in the view's coordinates, padded: `secure` ones at
    /// every level, `card` ones at every level but `none`, `app` ones at `standard` only.
    @_optimize(size)
    static func maskRects(_ answer: PintivContentAnswer, hiding: ScreenshotHiding) -> [CGRect] {
        answer.masks.compactMap { mask in
            guard isPainted(mask.kind, hiding: hiding), let rect = mask.box.rect else { return nil }
            return rect.insetBy(dx: -PintivContentHook.padding, dy: -PintivContentHook.padding)
        }
    }

    /// Whether a mask of `kind` is painted at `hiding`.
    @_optimize(size)
    static func isPainted(_ kind: PintivContentMaskKind, hiding: ScreenshotHiding) -> Bool {
        switch kind {
        case .secure: return true
        case .card: return hiding != .none
        case .app: return hiding == .standard
        }
    }
}

/// One ask's in-flight state: an answer slot per view, and the continuation, resumed once. Main
/// thread only.
@MainActor
private final class ContentAskState {
    struct Weak {
        weak var view: UIView?
    }

    let views: [Weak]
    var finished: [Bool]
    var results: [PintivContentAnswer?]
    var answeredAt: [CFTimeInterval]
    var continuation: CheckedContinuation<Void, Never>?

    init(views: [UIView]) {
        self.views = views.map { Weak(view: $0) }
        finished = Array(repeating: false, count: views.count)
        results = Array(repeating: nil, count: views.count)
        answeredAt = Array(repeating: -.infinity, count: views.count)
    }

    var isDone: Bool { !finished.contains(false) }

    @_optimize(size)
    func finish(_ index: Int, _ answer: PintivContentAnswer?, at time: CFTimeInterval = -.infinity) {
        guard finished.indices.contains(index), !finished[index] else { return }
        finished[index] = true
        results[index] = answer
        answeredAt[index] = time
        if isDone { resumeNow() }
    }

    @_optimize(size)
    func expire() {
        for index in finished.indices where !finished[index] {
            finished[index] = true
        }
        resumeNow()
    }

    @_optimize(size)
    func resumeNow() {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume()
    }

    /// The answers, with each one read before `staleBefore` dropped (its view covered whole).
    @_optimize(size)
    func answers(staleBefore: CFTimeInterval) -> PintivContentAnswers {
        var answers = PintivContentAnswers()
        for (index, entry) in views.enumerated() {
            guard let view = entry.view else { continue }
            let answer = answeredAt[index] < staleBefore ? nil : results[index]
            answers.set(answer, for: view, at: answeredAt[index])
        }
        return answers
    }
}
