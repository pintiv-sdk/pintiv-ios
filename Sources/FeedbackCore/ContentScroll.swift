import UIKit

// Scrolling a wrapper's view in pin mode: a view a framework draws every pixel of itself (Flutter's)
// has lists that aren't `UIScrollView`s, so pin mode can't move them itself. A content provider
// (`PintivContentProvider`) that also adopts `PintivContentScrolling` moves them for it: pin mode hands
// it the person's drag (where it began, how far the finger went, how fast it lifted) and the stepper's
// "bring this pin to the middle", and the provider scrolls whatever is under the finger with the
// app's own physics, then says when it has come to rest. Wrappers only: SPI (`@_spi(PintivWrapper)`).
//
// Every callback is called on the main thread, at most once (later calls are ignored). Pin mode never
// waits on one: a `began` that doesn't come in `PintivContentScroll.beginTimeout` counts as nothing to
// scroll, and a `settled` that doesn't come in `PintivContentScroll.settleTimeout` counts as settled.

/// Moves the lists inside a wrapper's view. Main thread.
@_spi(PintivWrapper)
@MainActor
public protocol PintivContentScrolling: AnyObject {
    /// A drag passed the touch slop at `point` (the view's points), mostly across when `across`.
    /// `began` gets the axis of what the drag moves from now on (true: across, false: up and down),
    /// or nil when nothing under it scrolls (the drag does nothing).
    func pintivBeginScroll(in view: UIView, at point: CGPoint, across: Bool,
                           began: @escaping @MainActor (_ across: Bool?) -> Void)

    /// The finger is `translation` (points) from where the drag began.
    func pintivScroll(in view: UIView, by translation: CGPoint)

    /// The finger lifted at `velocity` (points per second): the list coasts, snaps or springs back as
    /// the app's own physics say, then `settled` gets how far its content moved in all, on each axis
    /// (points, never negative).
    func pintivEndScroll(in view: UIView, velocity: CGPoint, settled: @escaping @MainActor (CGPoint) -> Void)

    /// Stops any drag, coast or scroll to the middle where it is, without its `settled` (pin mode
    /// closing, a new drag, or a drag whose `began` came too late).
    func pintivStopScroll(in view: UIView)

    /// Scrolls the lists around `point` (the view's points, possibly off screen) so it comes to the
    /// middle of what shows, or to `toward` (the view's points) when given, smoothly unless `animated`
    /// is false. `settled` gets how far the content moved (zero: nothing could scroll there).
    func pintivScrollToMiddle(in view: UIView, point: CGPoint, toward: CGPoint?, animated: Bool,
                              settled: @escaping @MainActor (CGPoint) -> Void)
}

/// The bounds pin mode keeps on a wrapper's scroll.
@_spi(PintivWrapper)
public enum PintivContentScroll {
    /// How long a drag waits to hear whether anything under it scrolls.
    public nonisolated static let beginTimeout: TimeInterval = 0.5
    /// The longest pin mode waits for a scroll to come to rest after the finger lifts (a fling
    /// coasts 3 seconds at most), or for the stepper's scroll.
    public nonisolated static let settleTimeout: TimeInterval = 4

    /// The provider that scrolls `view`'s content, when its view has one that can.
    @MainActor
    package static func scroller(for view: UIView) -> PintivContentScrolling? {
        PintivContentHook.provider(for: view) as? PintivContentScrolling
    }

    /// The nearest view from `view` up (at most `maxDepth` steps, stopping at a window) whose provider
    /// scrolls its content, with that provider.
    @MainActor
    package static func host(from view: UIView?, maxDepth: Int = 200) -> (UIView, PintivContentScrolling)? {
        PintivContentHook.refreshFinders()
        var current = view
        var steps = 0
        while let candidate = current, !(candidate is UIWindow), steps < maxDepth {
            if let scroller = scroller(for: candidate) { return (candidate, scroller) }
            current = candidate.superview
            steps += 1
        }
        return nil
    }
}

/// Calls `body` once: the first of its callers, or its time limit, wins. Held by its timer until the
/// time limit, so the fallback always comes. Main thread.
@MainActor
package final class PintivOnce<Value> {
    private var body: ((Value) -> Void)?

    /// `body` runs with the first value given, or with `fallback` after `timeout` seconds.
    package init(timeout: TimeInterval, fallback: Value, _ body: @escaping (Value) -> Void) {
        self.body = body
        let fallbackBox = UncheckedValue(fallback)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, timeout)) { [self] in
            MainActor.assumeIsolated { self.call(fallbackBox.value) }
        }
    }

    package func call(_ value: Value) {
        guard let body else { return }
        self.body = nil
        body(value)
    }

    /// Drops the body without calling it.
    package func cancel() { body = nil }
}

/// Carries a value to the main thread's next turn.
private final class UncheckedValue<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
