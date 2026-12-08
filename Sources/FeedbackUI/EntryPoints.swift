import UIKit

/// How feedback was opened: the `entry` property of `opened` and `pickScreenShown`. Counts only.
enum FeedbackEntry: String, Equatable, Sendable, CaseIterable {
    /// `Pintiv.open()` (or the floating button).
    case open
    /// `Pintiv.pointOut(from:)`.
    case pointOut = "point_out"
    /// `Pintiv.pinHere(from:)`.
    case pinHere = "pin_here"
    /// Shaking the device.
    case shake
    /// The banner offered after a system screenshot.
    case screenshotPrompt = "screenshot_prompt"
}

/// One call into feedback: which entry, and the app's button it came from (its frame in the
/// screen's coordinate space, read on the main thread when the call is made; nil without one).
struct FeedbackOpenRequest: Equatable {
    var entry: FeedbackEntry
    var origin: CGRect?

    static let open = FeedbackOpenRequest(entry: .open, origin: nil)

    /// `view`'s frame in its screen's coordinate space, or nil when it isn't in a window (or its
    /// frame isn't usable).
    @MainActor
    static func screenFrame(of view: UIView?) -> CGRect? {
        guard let view, let window = view.window else { return nil }
        let frame = view.convert(view.bounds, to: window.screen.coordinateSpace)
        return PickScreenFlight.isUsable(frame) ? frame : nil
    }
}

/// What a call (`open()`, `pointOut(from:)` or `pinHere(from:)`) does once the project's settings
/// allow feedback to open. Pure, so every case is tested without windows.
enum EntryRouting {
    enum Route: Equatable {
        /// Nothing (pointOut while "Go to the screen" is open).
        case nothing
        /// A tap on the waiting pin.
        case tapWaitingPin
        /// `open()`'s own flow: the chooser in `choose` mode, otherwise capture on this screen.
        case asOpen
        /// "Go to the screen" straight away (no sheet).
        case pointOut
        /// Pin mode on this screen straight away (no sheet, no pintiv pin).
        case pinHere
    }

    /// - Parameters:
    ///   - pinWaiting: "Go to the screen"'s pin waits over the app.
    ///   - pinsOn: the project's pins are on for this install (the `pins` feature level).
    ///   - screenExcluded: the screen on show is excluded from screenshots.
    static func route(_ entry: FeedbackEntry, pinWaiting: Bool, pinsOn: Bool, screenExcluded: Bool) -> Route {
        switch entry {
        case .pointOut:
            if pinWaiting { return .nothing }
            return pinsOn ? .pointOut : .asOpen
        case .pinHere:
            if pinWaiting { return .tapWaitingPin }
            return pinsOn && !screenExcluded ? .pinHere : .asOpen
        case .open, .shake, .screenshotPrompt:
            return pinWaiting ? .tapWaitingPin : .asOpen
        }
    }
}

/// The motion of the entrances (the pin's flight, pinHere's spread) and Reduce Motion, read where
/// they start. Debug builds take two launch arguments for UI tests and screenshots, never read in
/// release builds: `-pintivDebugSlowMotion <1…20>` stretches the flight and the spread (not the
/// Reduce Motion fades), and `-pintivDebugReduceMotion YES` acts as if Reduce Motion were on.
enum PintivMotion {
    /// How many times slower the entrances run (1 in release builds).
    static var slowdown: Double {
        #if DEBUG
        let value = UserDefaults.standard.double(forKey: "pintivDebugSlowMotion")
        return value.isFinite && value > 1 ? min(20, value) : 1
        #else
        return 1
        #endif
    }

    /// Whether Reduce Motion is on.
    @MainActor
    static var reduceMotion: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "pintivDebugReduceMotion") { return true }
        #endif
        return UIAccessibility.isReduceMotionEnabled
    }
}
