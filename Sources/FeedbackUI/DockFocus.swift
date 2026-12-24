import Foundation

/// When the dock's field takes the keyboard after a request. The first try comes a moment later
/// (50 ms), as it always did; when the field can't take it then (not in its window yet, hidden by
/// the sheet's animation, covered), it is tried again, as the field joins its window or lays out and
/// at a few fixed moments, for `window` after the request, or after the field joined its window when
/// it joined later, never past `maxWait` after the request. Those times count the app's running time
/// only: a main thread that hangs (a busy device) moves them on by `maxGap` at most, since the person
/// couldn't do anything meanwhile either; and a request never lasts past `maxWallWait` on the clock.
/// A request that was cancelled (the keyboard sent down,
/// another field started editing) or met is over: nothing tries again until the next request. Plain
/// values only, so its rules are unit-tested without a window.
struct DockFocusRetry: Equatable {
    /// How long a request is tried for, from the request or from the field joining its window.
    static let window: TimeInterval = 1.0
    /// The most a request is tried for, from the moment it was made (a field that joins its window
    /// later than this never takes the keyboard by itself).
    static let maxWait: TimeInterval = 3.0
    /// The most a request lasts on the clock, hangs included: the field's own last try ends it then.
    static let maxWallWait: TimeInterval = 10.0
    /// The most one gap between two looks counts (the rest was a hung main thread).
    static let maxGap: TimeInterval = 0.25
    /// When the timed tries run, after the request and again after the field joins its window
    /// (the field's own events add tries in between).
    static let tries: [TimeInterval] = [0.05, 0.15, 0.3, 0.5, 0.7, 0.95]
    /// Event tries (the field laid out) wait this long, so the keyboard's work runs as its own
    /// main-thread turn, never in one block with the dock's layout.
    static let eventDelay: TimeInterval = 0.05

    /// What a try does.
    enum Step: Equatable {
        /// Put the keyboard on the field now.
        case focus
        /// Not now (the field isn't ready): a later try may.
        case wait
        /// Nothing pending (none asked, met, cancelled or out of time): do nothing.
        case none
    }

    /// The field's state at a try.
    struct Field: Equatable {
        var inWindow: Bool
        /// The field and every view above it are shown, and it can be edited.
        var visible: Bool
        /// Something is presented over the field's screen (a review, a picker, a sheet).
        var covered: Bool
        var isFocused: Bool
    }

    /// Bumped by every request and every cancel: a scheduled try for an older one does nothing.
    private(set) var generation = 0
    /// Whether a request is pending.
    private(set) var isPending = false
    /// The app's running time since the request, as counted at the last look.
    private(set) var elapsed: TimeInterval = 0
    /// The clock at the last look.
    private var lastLook: TimeInterval = 0
    /// The clock at the request.
    private var requestedAt: TimeInterval = 0
    /// `elapsed` when the field last joined its window while the request was pending.
    private(set) var joinedWindowAt: TimeInterval?
    /// Whether a try has run for the pending request (the first one may run late, on a busy main
    /// thread: it still focuses, as the single try before retries did).
    private(set) var tried = false

    /// Until when (in `elapsed`) tries may focus (nil: none pending).
    var deadline: TimeInterval? {
        guard isPending else { return nil }
        return min((joinedWindowAt ?? 0) + Self.window, Self.maxWait)
    }

    /// A new request: tries start over. Returns its generation, for the tries it schedules.
    @discardableResult
    mutating func request(now: TimeInterval) -> Int {
        generation &+= 1
        isPending = true
        elapsed = 0
        lastLook = now
        requestedAt = now
        joinedWindowAt = nil
        tried = false
        return generation
    }

    /// Counts the running time since the last look (a gap longer than `maxGap` counts as `maxGap`).
    private mutating func look(now: TimeInterval) {
        elapsed += min(max(0, now - lastLook), Self.maxGap)
        lastLook = now
    }

    /// The field joined its window: a pending request gets its tries from now (within `maxWait`).
    /// Returns whether one is pending (and the caller schedules those tries).
    @discardableResult
    mutating func joinedWindow(now: TimeInterval) -> Bool {
        guard isPending else { return false }
        look(now: now)
        guard elapsed <= Self.maxWait, now - requestedAt <= Self.maxWallWait else {
            end()
            return false
        }
        joinedWindowAt = elapsed
        return true
    }

    /// The keyboard was sent down or the person moved on: the pending request is dropped.
    mutating func cancel() {
        guard isPending else { return }
        generation &+= 1
        end()
    }

    /// The field took the keyboard (by a try, or a tap): nothing more to do.
    mutating func focused() { end() }

    private mutating func end() {
        isPending = false
        joinedWindowAt = nil
        tried = false
    }

    /// One try, for the request `generation` scheduled (nil: an event's try, for whichever is pending).
    mutating func step(now: TimeInterval, field: Field, generation scheduled: Int? = nil) -> Step {
        guard isPending else { return .none }
        if let scheduled, scheduled != generation { return .none }
        if field.isFocused {
            focused()
            return .none
        }
        look(now: now)
        let first = !tried
        tried = true
        let inTime = elapsed <= (deadline ?? 0) && now - requestedAt <= Self.maxWallWait
        guard field.inWindow, field.visible, !field.covered else {
            // Out of time with the field still not ready: the request ends here.
            if !inTime { end() }
            return inTime ? .wait : .none
        }
        guard (first && now - requestedAt <= Self.maxWallWait) || inTime else {
            end()
            return .none
        }
        return .focus
    }
}

/// The link between a composer and the dock field showing it: the composer cancels a pending
/// keyboard request through it when the keyboard is sent down. Main thread only.
final class DockFocus {
    /// The newest request the composer took back (`ComposerModel.focusRequest`'s value then): a
    /// field that sees it afterwards doesn't act on it.
    private(set) var cancelledRequest = Int.min
    /// The field showing this composer (weak: the view owns itself).
    weak var field: DockFieldView?

    func cancel(through request: Int) {
        cancelledRequest = request
        field?.cancelPendingFocus()
    }
}
