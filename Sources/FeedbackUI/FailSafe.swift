import FeedbackCoreObjC
import FeedbackNetwork
import UIKit

/// pintiv's own errors stay inside pintiv.
///
/// Every public entry point (`Pintiv`'s members, `Pintiv.tour`, the SwiftUI modifiers), the
/// floating button, the shake and screenshot hooks and every touch delivered to pintiv's own
/// windows run inside `run(_:)`: an error thrown there, or an Objective-C exception raised there
/// (by UIKit, or by pintiv's own code), is caught and never reaches the app. On the first one:
///
/// - feedback turns off until the app is launched again: whatever pintiv shows closes (the
///   composer, the chooser, "Go to the screen", the screenshot banner, a tour tip), the floating
///   button hides, shake and the screenshot banner stop, and `feedback(from:)`, `open()`,
///   `pointOut(from:)` and `pinHere(from:)` do nothing (debug builds log why);
/// - unless the app passed `diagnostics: false`, pintiv is told (`DiagnosticsReporter`): the SDK
///   and iOS versions (under a wrapper SDK, the wrapper's key and version instead of `ios` and this
///   SDK's), the error's type, the SDK part, pintiv's frame where it was caught and `severity`
///   `crash` (feedback is off for the launch: what pintiv was doing failed), once per fingerprint
///   per launch, in the background. Never the error's message or the exception's reason (they can
///   hold the app's or the person's text).
///
/// Settings calls (`configure`, `screen`, `identify`, `reset`, …) keep storing what they are
/// given after that, so `reset()` still forgets the user.
///
/// Swift can't catch a crash (a trap such as an out-of-range index): the SDK has no force unwrap,
/// `try!`, `as!` or `fatalError`. An Objective-C exception that unwinds through Swift frames skips
/// their cleanup, which is why everything stops after one instead of carrying on.
///
/// Thread-safe: its state has its own lock, never held while other code runs.
enum PintivFailSafe {
    /// A test's injected failure: thrown (or raised) at the start of the guarded call whose
    /// function it names. Unit tests only.
    typealias Fault = @Sendable (_ function: String) throws -> Void

    private static let state = State()

    /// Whether an error of pintiv's own was caught in this launch: feedback stays off until the
    /// next one.
    static var isTripped: Bool { state.locked { $0.tripped } }

    // MARK: Running guarded

    /// Runs `body`, keeping anything it throws or raises inside pintiv (see the type's notes).
    /// `part` is the API's `where`; `file`, `function` and `line` name pintiv's frame.
    static func run(_ part: DiagnosticsPart, file: String = #fileID, function: String = #function,
                    line: Int = #line, _ body: () throws -> Void) {
        var thrown: Error?
        var exceptionName: NSString?
        let fault = state.locked { $0.fault }
        let finished = PNTVPerformGuardedNamed({
            do {
                try fault?(function)
                try body()
            } catch {
                thrown = error
            }
        }, &exceptionName)
        if !finished {
            caught(part, kind: (exceptionName as String?) ?? "NSException", file: file, function: function, line: line)
        } else if let thrown {
            caught(part, kind: DiagnosticsReport.kind(of: thrown), file: file, function: function, line: line)
        }
    }

    /// `run(_:)` for a call with a result: `fallback` when it fails.
    static func value<T>(_ part: DiagnosticsPart, fallback: T, file: String = #fileID,
                         function: String = #function, line: Int = #line, _ body: () throws -> T) -> T {
        var result = fallback
        run(part, file: file, function: function, line: line) { result = try body() }
        return result
    }

    /// `run(_:)` on the main thread: at once when already there, otherwise on the main queue's
    /// next turn (as `PintivMain.run`).
    static func onMain(_ part: DiagnosticsPart, file: String = #fileID, function: String = #function,
                       line: Int = #line, _ body: @escaping @MainActor () throws -> Void) {
        PintivMain.run {
            run(part, file: file, function: function, line: line) {
                try MainActor.assumeIsolated { try body() }
            }
        }
    }

    // MARK: A caught error

    /// Every error the fail-safe catches is reported as a `crash`: feedback turns off for the rest
    /// of the launch, so what pintiv was doing failed.
    static let caughtSeverity: DiagnosticsSeverity = .crash

    /// An error of pintiv's own was caught: reported (unless off), and feedback turns off for this
    /// launch. Never throws; an error while doing it is dropped.
    static func caught(_ part: DiagnosticsPart, kind: String, file: String, function: String, line: Int) {
        let first: Bool = state.locked { state in
            let first = !state.tripped
            state.tripped = true
            return first
        }
        PintivUILog.debug("pintiv caught its own error (\(DiagnosticsReport.kind(kind)) in \(part.rawValue)): "
            + "feedback is off until the app is launched again")
        // Every error is recorded (the reporter keeps one per fingerprint), whichever thread it
        // was caught on.
        _ = PNTVPerformGuarded {
            let report = DiagnosticsReport(kind: kind, part: part,
                                           frame: DiagnosticsFrame(function: function, file: file, line: line),
                                           severity: Self.caughtSeverity)
            reporter()?.record(report)
        }
        // The first one shuts pintiv's UI down, once: an error inside the shutdown only adds a
        // report (each step is guarded on its own).
        if first { PintivMain.run { shutDown() } }
    }

    /// Closes everything pintiv shows and stops what could open it (main thread). Each step on its
    /// own, so one that fails doesn't keep the others from running.
    @MainActor
    static func shutDown() {
        let steps: [@MainActor () -> Void] = [
            { EntryCoordinator.shared.tearDown() },
            { FeedbackSession.shared.close(.dropped) },
            { FeedbackTriggers.shared.refresh() },
            { FloatingButtonController.shared.refresh() },
            { TourCoordinator.shared.failSafeTripped() },
            { OutboxPillPresenter.shared.hide() },
            { SendToastWindow.shared.hide() },
            { StuckSignalsCoordinator.shared.stop(dropping: false) },
            // "Is this fixed for you?": the card and a held ask go.
            { FixAskCoordinator.shared.forget() },
        ]
        for step in steps {
            _ = PNTVPerformGuarded { MainActor.assumeIsolated { step() } }
        }
    }

    // MARK: Reports

    /// `configure`'s `diagnostics`: whether caught errors are reported (on by default).
    static func setDiagnostics(_ on: Bool) {
        let reporter = state.locked { state -> DiagnosticsReporter? in
            state.diagnostics = on
            return state.reporter
        }
        reporter?.setEnabled(on)
    }

    static var isDiagnosticsOn: Bool { state.locked { $0.diagnostics } }

    /// The reporter, made on the first report (none in a unit test process unless a test sets one).
    static func reporter() -> DiagnosticsReporter? {
        state.locked { state -> DiagnosticsReporter? in
            if let made = state.reporter { return made }
            guard state.diagnostics, !state.reporterTried, !NetworkBridge.isUnitTestProcess else { return nil }
            state.reporterTried = true
            let reporter = DiagnosticsReporter(
                transport: { NetworkBridge.network.transport },
                target: {
                    // Read when the error is recorded. The network isn't made for it: before the
                    // first open, its base is the configured host's.
                    let settings = PintivStore.shared.snapshot
                    guard let key = settings.projectKey, !key.isEmpty else { return nil }
                    return (key, NetworkBridge.loadedBase ?? settings.apiHost.base)
                },
                // Nothing goes while the app has pintiv turned off (`isEnabled`), checked right
                // before each send.
                allowed: { PintivStore.shared.read(\.isEnabled) })
            state.reporter = reporter
            return reporter
        }
    }

    // MARK: Tests

    /// Back to a fresh launch: not tripped, diagnostics on, the given reporter, no fault.
    static func resetForTests(reporter: DiagnosticsReporter? = nil) {
        state.locked { state in
            state.tripped = false
            state.diagnostics = true
            state.reporter = reporter
            state.reporterTried = reporter != nil
            state.fault = nil
        }
    }

    /// Makes the guarded calls fail as `fault` says (nil: none).
    static func setFaultForTests(_ fault: Fault?) {
        state.locked { $0.fault = fault }
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        /// Guarded by `lock`, as is everything below.
        var tripped = false
        var diagnostics = true
        var reporter: DiagnosticsReporter?
        var reporterTried = false
        var fault: Fault?

        func locked<T>(_ body: (State) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }
    }
}
