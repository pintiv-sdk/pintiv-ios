@_spi(PintivWrapper) import FeedbackCore
import UIKit

// MARK: Scrolling a wrapper's view under pin mode
//
// A Flutter view's lists aren't `UIScrollView`s: pin mode hands the drag to the view's content provider
// (`PintivContentScrolling`), which scrolls what is under the finger with the app's own physics. The
// pins follow the live layout as with a native list: while the content moves, the provider is asked
// for its layout again (one question at a time, each answer replacing the last for placing pins), and
// the pins are placed from each answer. Everything is bounded: a provider that doesn't say whether
// anything scrolls counts as nothing, and one that doesn't say when the scroll settled counts as
// settled (`PintivContentScroll`'s time limits).

/// One wrapper scroll at a time: a drag (then its coast) or the stepper's scroll. Main thread.
@MainActor
final class PinContentScroller {
    private weak var view: UIView?
    private weak var scroller: PintivContentScrolling?
    private let frames = PinScrollFrames()
    private var began: PintivOnce<Bool?>?
    private var settling: PintivOnce<CGPoint>?
    /// A layout question is out: the next frame doesn't ask again.
    private var asking = false
    /// Counts the scrolls, so an answer for an earlier one is dropped.
    private var generation = 0
    private let onFrame: () -> Void

    /// How far the content moved in the scroll (points, each axis): the provider's count once it
    /// settled; until then, the finger's travel along the axis of the list it moves.
    private(set) var travel: CGPoint = .zero
    /// The axis of the list the drag moves (true: across), once the provider said.
    private var dragAxis: Bool?
    /// Whether a scroll is under way: between its start and its settle (or a stop).
    private(set) var isActive = false
    /// A scroll was started with the provider and not yet ended or stopped there: a stop sends it the
    /// stop, even when its `began` came too late to count (its drag must not be left running).
    private var started = false
    /// Whether the content is moving on its own: after the finger lifted, or the stepper's scroll.
    var isMoving: Bool { settling != nil }

    init(onFrame: @escaping () -> Void) {
        self.onFrame = onFrame
    }

    /// A drag passed the touch slop at `point` (the view's points): `found` says whether anything
    /// under it scrolls (false after `PintivContentScroll.beginTimeout` with no answer: the provider is
    /// told to stop, so a drag it began late isn't left running). The pins follow the content from then on.
    func beginDrag(in view: UIView, scroller: PintivContentScrolling, at point: CGPoint, across: Bool,
                   found: @escaping (Bool) -> Void) {
        stop()
        start(view, scroller)
        let generation = self.generation
        let once = PintivOnce<Bool?>(timeout: PintivContentScroll.beginTimeout, fallback: nil) { [weak self] axis in
            guard let self, self.generation == generation else { return }
            self.began = nil
            if let axis {
                self.dragAxis = axis
                self.follow()
                found(true)
            } else {
                self.stop()
                found(false)
            }
        }
        began = once
        PintivFailSafe.run(.pins) {
            scroller.pintivBeginScroll(in: view, at: point, across: across) { once.call($0) }
        }
    }

    /// The finger is `translation` (overlay points, which are the app window's) from where it began.
    func drag(by translation: CGPoint) {
        guard isActive, let view, let scroller, translation.x.isFinite, translation.y.isFinite else { return }
        if let across = dragAxis {
            travel = across ? CGPoint(x: max(travel.x, abs(translation.x)), y: 0)
                : CGPoint(x: 0, y: max(travel.y, abs(translation.y)))
        }
        PintivFailSafe.run(.pins) { scroller.pintivScroll(in: view, by: translation) }
    }

    /// The finger lifted: `settled` runs once the content is at rest (or the time limit passed).
    func release(velocity: CGPoint, settled: @escaping () -> Void) {
        guard isActive, let view, let scroller else { return settled() }
        let speed = CGPoint(x: velocity.x.isFinite ? velocity.x : 0, y: velocity.y.isFinite ? velocity.y : 0)
        awaitSettle(settled)
        let once = settling
        PintivFailSafe.run(.pins) {
            scroller.pintivEndScroll(in: view, velocity: speed) { once?.call($0) }
        }
    }

    /// The stepper or a marker: the content scrolls so `point` (the view's points) comes to the middle,
    /// or to `toward`; `settled` runs once it is at rest.
    func scrollToMiddle(in view: UIView, scroller: PintivContentScrolling, point: CGPoint, toward: CGPoint?,
                        animated: Bool, settled: @escaping () -> Void) {
        stop()
        start(view, scroller)
        follow()
        awaitSettle(settled)
        let once = settling
        PintivFailSafe.run(.pins) {
            scroller.pintivScrollToMiddle(in: view, point: point, toward: toward, animated: animated) { once?.call($0) }
        }
    }

    /// Stops where the content is, without the settled callback (a new scroll, or pin mode closing).
    func stop() {
        let wasStarted = started
        started = false
        generation &+= 1
        began?.cancel()
        began = nil
        settling?.cancel()
        settling = nil
        frames.stop()
        asking = false
        isActive = false
        if wasStarted, let view, let scroller {
            PintivFailSafe.run(.pins) { scroller.pintivStopScroll(in: view) }
        }
    }

    private func start(_ view: UIView, _ scroller: PintivContentScrolling) {
        self.view = view
        self.scroller = scroller
        travel = .zero
        dragAxis = nil
        isActive = true
        started = true
    }

    private func awaitSettle(_ settled: @escaping () -> Void) {
        let generation = self.generation
        // No answer in time: how far the content moved isn't known, so the finger's travel stands.
        settling = PintivOnce<CGPoint>(timeout: PintivContentScroll.settleTimeout, fallback: Self.unknownTravel) { [weak self] moved in
            guard let self, self.generation == generation else { return }
            self.settling = nil
            // How far the content itself moved (none: not counted as a scroll).
            if moved != Self.unknownTravel {
                self.travel = moved.x.isFinite && moved.y.isFinite ? CGPoint(x: abs(moved.x), y: abs(moved.y)) : .zero
            }
            self.frames.stop()
            self.isActive = false
            self.started = false
            // The last layout first, so the pins sit where the content came to rest (and the thread
            // the stepper opens finds its pin there): not waited for past `finalAnswerTimeout`.
            let once = PintivOnce<Bool>(timeout: Self.finalAnswerTimeout, fallback: false) { [weak self] _ in
                guard let self, self.generation == generation else { return }
                settled()
            }
            self.refresh(force: true) { once.call(true) }
        }
    }

    /// The settle's stand-in for a travel the provider never gave.
    static let unknownTravel = CGPoint(x: -1, y: -1)

    /// The longest the settle waits for the provider's last layout.
    static let finalAnswerTimeout: TimeInterval = 0.3

    /// Every frame of the scroll: the provider's layout, asked again when no question is out.
    private func follow() {
        frames.start { [weak self] _ in self?.refresh(force: false) }
    }

    /// Asks the provider for its layout now and places the pins from it, then calls `done` (not when
    /// the scroll was stopped meanwhile, or nothing could be asked: then at once).
    private func refresh(force: Bool, done: (() -> Void)? = nil) {
        guard !asking || force, let view, let provider = PintivContentHook.provider(for: view) else {
            done?()
            return
        }
        asking = true
        let generation = self.generation
        PintivFailSafe.run(.pins) {
            provider.pintivContent(of: view, reason: .pins) { [weak self, weak view] answer in
                guard let self, self.generation == generation else { return }
                self.asking = false
                if let view, PintivContentHook.rememberLive(answer, for: view) { self.onFrame() }
                done?()
            }
        }
    }
}
