import FeedbackNetwork
import UIKit

/// How feedback was opened: the `entry` property of `opened` and `pickScreenShown`. Counts only.
enum FeedbackEntry: String, Equatable, Sendable, CaseIterable {
    /// `Pintiv.open()`, `Pintiv.feedback(from:placement:)` without a (valid) name, or the
    /// floating button.
    case open
    /// `Pintiv.feedback(from:placement:)` with a valid name (never the name itself).
    case placement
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
    /// Where the open comes from, for the config's `buttons`: an app's Send feedback button
    /// (`feedback(from:placement:)`, `open()`), the floating button or shake. Nil: an entry with a
    /// fixed behavior (`pinHere(from:)`, `pointOut(from:)`, the screenshot banner).
    var button: ButtonsConfig.Source?

    init(entry: FeedbackEntry, origin: CGRect?, button: ButtonsConfig.Source? = nil) {
        self.entry = entry
        self.origin = origin
        self.button = button
    }

    static let open = FeedbackOpenRequest.feedback(placement: nil, origin: nil)

    /// `Pintiv.feedback(from:placement:)`: `placement` as the app gave it. A name the server would
    /// refuse is dropped here (the button follows the default, and the header isn't sent).
    static func feedback(placement: String?, origin: CGRect?) -> FeedbackOpenRequest {
        let name = ButtonPlacement.validName(placement)
        return FeedbackOpenRequest(entry: name == nil ? .open : .placement, origin: origin,
                                   button: .button(placement: name))
    }

    /// The named button's placement, when there is one (for `X-Pintiv-Placement`).
    var placement: String? {
        guard case .button(let placement)? = button else { return nil }
        return placement
    }

    /// `placement_named` on the open's events: whether a valid placement name was given.
    var placementNamed: Bool { placement != nil }

    /// `view`'s frame in its screen's coordinate space, or nil when it isn't in a window (or its
    /// frame isn't usable).
    @MainActor
    static func screenFrame(of view: UIView?) -> CGRect? {
        guard let view, let window = view.window else { return nil }
        let frame = view.convert(view.bounds, to: window.screen.coordinateSpace)
        return PickScreenFlight.isUsable(frame) ? frame : nil
    }
}

/// What a Send feedback button does, from the config's `buttons` (`ButtonsConfig.resolve`), as
/// one of today's flows. Pure, so every case is tested without windows.
enum ButtonAction: Equatable {
    /// No `buttons` (an older server, or not valid), or an entry with a fixed behavior: as before
    /// (`open()`'s own flow follows `entry`; `pinHere`, `pointOut` and the banner do what they did).
    case asBefore
    /// `here`: today's `pinHere` flow (pin mode on the screen on show, at once).
    case here
    /// `out`: today's `pointOut` flow ("Go to the screen", pintiv's pin follows the person).
    case out
    /// Ask first: today's sheet, whose capture option (the dashboard's "Point at the app") follows `where`.
    case askFirst(ButtonsConfig.Where)

    /// What `request` does under `buttons` (nil: the config has none).
    static func resolve(_ request: FeedbackOpenRequest, buttons: ButtonsConfig?) -> ButtonAction {
        guard let source = request.button, let buttons else { return .asBefore }
        let settings = buttons.resolve(source)
        if settings.askFirst { return .askFirst(settings.where) }
        return settings.where == .here ? .here : .out
    }

    /// The fixed entry whose routing this action takes (`EntryRouting`): `pinHere` for `here`,
    /// `pointOut` for `out`; the request's own otherwise.
    func routingEntry(_ request: FeedbackOpenRequest) -> FeedbackEntry {
        switch self {
        case .here: return .pinHere
        case .out: return .pointOut
        case .asBefore, .askFirst: return request.entry
        }
    }

    /// Ask first's sheet as the chooser shows it: its capture option (following `where`), then
    /// the ideas board when the config has a link. The SDK's own wording (no server text).
    static func askFirstEntry(_ where: ButtonsConfig.Where, boardURL: URL?) -> EntryConfig {
        var options = [EntryConfig.Option(kind: .capture(`where` == .out ? .pickScreen : .thisScreen))]
        if let boardURL { options.append(EntryConfig.Option(kind: .link(boardURL, icon: .ideas))) }
        return EntryConfig(mode: .choose, options: options)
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
        case .open, .placement, .shake, .screenshotPrompt:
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
