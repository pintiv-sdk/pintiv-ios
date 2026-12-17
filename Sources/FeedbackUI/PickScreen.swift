import Foundation
import UIKit

// "Go to the screen": pintiv's pin waits over the live app, with its own × beside it and a hint
// above it, until the × is tapped. The pure parts live here (the hint's rule, the pin's position
// and layout, the saved position and the events) so they can be tested without windows.

/// The side of the screen the waiting pin sits on.
enum PickScreenSide: String, Equatable, Sendable {
    case left
    case right
}

/// Where the waiting pin sits: a side, and its height as a fraction (0 top, 1 bottom) of the
/// heights its center can take inside the safe area. A fraction keeps the spot across rotation
/// and screen sizes.
struct PickScreenPosition: Equatable, Sendable {
    var side: PickScreenSide
    var heightFraction: CGFloat

    init(side: PickScreenSide, heightFraction: CGFloat) {
        self.side = side
        self.heightFraction = heightFraction.isFinite ? min(1, max(0, heightFraction)) : Self.default.heightFraction
    }

    /// Where the pin first shows: the right side, low (above a tab bar).
    static let `default` = PickScreenPosition(side: .right, heightFraction: 0.82)
}

/// What shows beside the waiting pin.
enum PickScreenHintKind: Equatable, Sendable {
    /// Nothing (after a send, as approved).
    case none
    /// "1. Navigate to the screen you want" / "2. Then tap this icon to drop feedback".
    case navigate
    /// After a drag left pin mode to scroll: "1. Scroll or go to the screen you want" /
    /// "2. Then tap this icon to drop feedback".
    case scroll
    /// The tour's after-send tip, once, after the first send: "Sent! You're still giving
    /// feedback…" with "Got it".
    case afterSend

    /// The bubble's text (nil: none shows).
    var text: String? {
        switch self {
        case .none: return nil
        case .navigate: return PintivStrings.pickScreenHint
        case .scroll: return PintivStrings.pickScreenScrollHint
        case .afterSend: return TourStrings.afterSend
        }
    }
}

/// One opening of "Go to the screen", from the chooser's pick to its ×: what was sent meanwhile
/// and whether the hint shows. The hint shows until the first send, then stays hidden; a new
/// opening (after the × closed the last one) starts again with the hint.
struct PickScreenState: Equatable {
    /// Feedback sent while the state was open.
    private(set) var sent = 0
    /// It opened (or came back) from a drag in pin mode: the hint asks to scroll.
    var leftToScroll = false
    /// The last feedback session opened from the pin was sent (the after-send tip may show
    /// beside the pin).
    private(set) var justSent = false

    /// The hint for the pin's next showing: the hint until the first send (the scroll wording after
    /// a drag left pin mode); after a send, the after-send tip when the tour allows it, else
    /// nothing.
    func hintKind(afterSendTip: Bool) -> PickScreenHintKind {
        if leftToScroll { return .scroll }
        if showsHint { return .navigate }
        return justSent && afterSendTip ? .afterSend : .none
    }

    /// Whether the hint shows beside the pin.
    var showsHint: Bool { sent == 0 }

    /// A feedback session opened from the pin closed (sent, cancelled, or pin mode closed): the
    /// state stays open either way.
    mutating func feedbackClosed(sent wasSent: Bool) {
        if wasSent { sent += 1 }
        justSent = wasSent
        if wasSent { leftToScroll = false }
    }
}

/// The waiting pin's geometry, in the window's points.
enum PickScreenLayout {
    /// The pin (the floating button's look).
    static let pinSize: CGFloat = FloatingButtonGeometry.size
    /// The pin's distance from the safe area's side edge.
    static let edgeInset: CGFloat = 16
    /// The × button: a 32 pt circle, 10 pt from the pin, with a 44 pt touch target.
    static let closeSize: CGFloat = 32
    static let closeGap: CGFloat = 10
    static let closeTouchTarget: CGFloat = 44
    /// The space between the hint's pointer tip and the pin.
    static let hintGap: CGFloat = 4

    /// The range the pin's center can take vertically: the pin stays whole inside `area`.
    private static func verticalRange(in area: CGRect) -> ClosedRange<CGFloat>? {
        guard area.width.isFinite, area.height.isFinite, area.minX.isFinite, area.minY.isFinite,
              area.width > 0, area.height > 0 else { return nil }
        let minY = area.minY + pinSize / 2
        let maxY = max(minY, area.maxY - pinSize / 2)
        return minY...maxY
    }

    /// The pin's center for `position` inside `area` (the window's safe area): 16 pt in from the
    /// side, at the saved height, whole inside the area.
    static func pinCenter(for position: PickScreenPosition, in area: CGRect) -> CGPoint {
        guard let range = verticalRange(in: area) else {
            return CGPoint(x: area.midX.isFinite ? area.midX : 0, y: area.midY.isFinite ? area.midY : 0)
        }
        let half = pinSize / 2
        let leftX = area.minX + edgeInset + half
        let rightX = max(leftX, area.maxX - edgeInset - half)
        let x = position.side == .left ? leftX : rightX
        let y = range.lowerBound + position.heightFraction * (range.upperBound - range.lowerBound)
        return CGPoint(x: x, y: y)
    }

    /// Where a pin dropped with its center at `center` snaps: the nearer side edge, at the height
    /// it was dropped, clamped inside the safe area.
    static func snapped(_ center: CGPoint, in area: CGRect) -> PickScreenPosition {
        guard let range = verticalRange(in: area), center.x.isFinite, center.y.isFinite else {
            return .default
        }
        let side: PickScreenSide = center.x < area.midX ? .left : .right
        let span = range.upperBound - range.lowerBound
        let y = min(range.upperBound, max(range.lowerBound, center.y))
        let fraction = span > 0 ? (y - range.lowerBound) / span : 0
        return PickScreenPosition(side: side, heightFraction: fraction)
    }

    /// The × button's center: beside the pin on the side facing the screen, centered on it
    /// vertically, 10 pt apart.
    static func closeCenter(pinFrame: CGRect, side: PickScreenSide) -> CGPoint {
        let offset = closeGap + closeSize / 2
        let x = side == .right ? pinFrame.minX - offset : pinFrame.maxX + offset
        return CGPoint(x: x, y: pinFrame.midY)
    }

    /// Where the hint goes.
    struct HintPlacement: Equatable {
        /// The hint's frame, its pointer included.
        var frame: CGRect
        /// The pointer's center, in the hint's own x.
        var pointerX: CGFloat
        /// The hint sits under the pin (no room above it), pointing up.
        var pointsUp: Bool
    }

    /// The hint's frame for a bubble of `bubbleSize`: above the pin with its pointer, aligned to
    /// the pin's side (its right edge with the pin's on the right, its left edge on the left),
    /// inside `area` (the safe area less the side margins). Under the pin when it can't fit above.
    static func hintPlacement(bubbleSize: CGSize, pointerHeight: CGFloat, pinFrame: CGRect, side: PickScreenSide,
                              area: CGRect) -> HintPlacement {
        let width = min(bubbleSize.width, max(0, area.width))
        let height = bubbleSize.height + pointerHeight
        var x: CGFloat
        switch side {
        case .right:
            x = min(pinFrame.maxX, area.maxX) - width
        case .left:
            x = max(pinFrame.minX, area.minX)
        }
        x = max(area.minX, min(x, area.maxX - width))
        let above = pinFrame.minY - hintGap - height
        let pointsUp = above < area.minY
        let y = pointsUp ? pinFrame.maxY + hintGap : above
        return HintPlacement(frame: CGRect(x: x, y: y, width: width, height: height),
                             pointerX: pinFrame.midX - x, pointsUp: pointsUp)
    }
}

/// Keeps the waiting pin's side and height for the next time the state opens.
@MainActor
protocol PickScreenPositionStoring: AnyObject {
    func load() -> PickScreenPosition?
    func save(_ position: PickScreenPosition)
}

/// The app's user defaults (pintiv's own key, like the install ID), with a memory copy. Read when
/// the state first opens (never at launch); written off the main thread when the pin is moved.
@MainActor
final class PickScreenPositionStore: PickScreenPositionStoring {
    static let shared = PickScreenPositionStore()
    nonisolated static let sideKey = "dev.pintiv.pickScreen.side"
    nonisolated static let heightKey = "dev.pintiv.pickScreen.height"

    private var cached: PickScreenPosition?
    private var loaded = false
    /// The suite's name; nil: the app's standard defaults (tests use their own suite).
    private let suiteName: String?

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private nonisolated static func defaults(_ suiteName: String?) -> UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func load() -> PickScreenPosition? {
        if loaded { return cached }
        loaded = true
        let defaults = Self.defaults(suiteName)
        guard let side = defaults.string(forKey: Self.sideKey).flatMap(PickScreenSide.init(rawValue:)),
              let height = defaults.object(forKey: Self.heightKey) as? Double, height.isFinite else { return nil }
        cached = PickScreenPosition(side: side, heightFraction: CGFloat(height))
        return cached
    }

    func save(_ position: PickScreenPosition) {
        cached = position
        loaded = true
        let side = position.side.rawValue, height = Double(position.heightFraction), suiteName = suiteName
        DispatchQueue.global(qos: .utility).async {
            let defaults = Self.defaults(suiteName)
            defaults.set(side, forKey: Self.sideKey)
            defaults.set(height, forKey: Self.heightKey)
        }
    }
}

/// "Go to the screen"'s events, counts only.
enum PickScreenUIEvent: Equatable {
    /// The state opened, from `entry` (`open` through the chooser, or `point_out`).
    case shown(FeedbackEntry)
    case hintShown
    /// The × ended it, after `sent` sends.
    case closed(sent: Int)
    case moved(PickScreenSide)
}

@MainActor
enum PickScreenEvents {
    static func emit(_ event: PickScreenUIEvent) {
        let (name, properties) = mapped(event)
        PintivStore.shared.emit(name, properties: properties)
    }

    nonisolated static func mapped(_ event: PickScreenUIEvent) -> (PintivEvent, PintivEventProperties) {
        switch event {
        case let .shown(entry):
            return (.pickScreenShown, PintivEventProperties(entry: entry.rawValue, placementNamed: entry == .placement))
        case .hintShown: return (.pickScreenHintShown, .none)
        case let .closed(sent): return (.pickScreenCancelled, PintivEventProperties(sent: max(0, sent)))
        case let .moved(side): return (.launcherMoved, PintivEventProperties(side: side.rawValue))
        }
    }
}

/// How the waiting pin comes on screen.
enum PickScreenEntrance: Equatable {
    /// At once, where it was (it comes back after a send or a cancel: it's already there).
    case none
    /// Fades in at its spot (no starting point, or Reduce Motion).
    case fadeIn
    /// Flies from `from` (a frame in the screen's coordinate space: the chooser row's pin icon, or
    /// the app's button) to its spot, on a slight arc, growing to its own size.
    case flight(from: CGRect)
}

/// The waiting pin's flight to its spot: pure geometry.
enum PickScreenFlight {
    /// About 350 ms, on a decelerating spring with no bounce.
    static let duration: TimeInterval = 0.35
    /// The hint grows out of the pin as it lands.
    static let hintDuration: TimeInterval = 0.2
    /// How far the arc bows out, as a fraction of the distance flown.
    static let arcBow: CGFloat = 0.18
    /// The flight's keyframes along the arc.
    static let keyframes = 24
    /// The spring's stiffness over the flight (critically damped: it settles within the duration).
    private static let springRate: Double = 7

    /// A critically damped spring's progress (0…1) at `time` (0…1 of the flight): fast at first,
    /// decelerating, never past 1 (no bounce); exactly 0 and 1 at the ends.
    static func springProgress(at time: Double) -> CGFloat {
        let x = min(1, max(0, time))
        let raw: (Double) -> Double = { 1 - (1 + springRate * $0) * exp(-springRate * $0) }
        return CGFloat(raw(x) / raw(1))
    }

    /// The arc's control point (a quadratic curve from `start` to `end`): off the straight line's
    /// middle by `arcBow` of its length, on the side facing `center` (the window's middle), so a
    /// flight from a sheet row to a bottom corner arcs up, and one from a top button down the same
    /// side bows toward the screen.
    static func control(from start: CGPoint, to end: CGPoint, center: CGPoint) -> CGPoint {
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length.isFinite, length > 1 else { return mid }
        var normal = CGPoint(x: dy / length, y: -dx / length)
        let toCenter = CGPoint(x: center.x - mid.x, y: center.y - mid.y)
        if normal.x * toCenter.x + normal.y * toCenter.y < 0 { normal = CGPoint(x: -normal.x, y: -normal.y) }
        let bow = length * arcBow
        return CGPoint(x: mid.x + normal.x * bow, y: mid.y + normal.y * bow)
    }

    /// The point at `t` (0…1) on the quadratic curve.
    static func point(at t: CGFloat, start: CGPoint, control: CGPoint, end: CGPoint) -> CGPoint {
        let t = min(1, max(0, t)), u = 1 - t
        return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                       y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
    }

    /// The pin's scale at the start: the starting frame's size (its shorter side) over the pin's,
    /// kept between 0.2 and 2 so a tiny or huge view still reads as the pin.
    static func startScale(from frame: CGRect, pinSize: CGFloat = PickScreenLayout.pinSize) -> CGFloat {
        let side = min(frame.width, frame.height)
        guard side.isFinite, side > 0, pinSize > 0 else { return 1 }
        return min(2, max(0.2, side / pinSize))
    }

    /// Whether a starting frame can be flown from: finite and non-empty.
    static func isUsable(_ frame: CGRect) -> Bool {
        frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite && frame.height.isFinite
            && frame.width > 0 && frame.height > 0
    }

    /// The transform that shows a view grown from `corner` (in the view's own bounds) at `scale`:
    /// scaled about that corner instead of its center.
    static func grow(from corner: CGPoint, bounds: CGRect, scale: CGFloat) -> CGAffineTransform {
        let dx = corner.x - bounds.midX, dy = corner.y - bounds.midY
        return CGAffineTransform(translationX: dx * (1 - scale), y: dy * (1 - scale)).scaledBy(x: scale, y: scale)
    }
}

/// The waiting pin's window level: above pintiv's overlay windows (the chooser's sheet, sliding
/// away) while it flies or fades in, then just under them once it lands (feedback opened from it
/// covers it).
enum PickScreenWindowLevel {
    static let resting = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
    static let arriving = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 2)

    static func initial(for entrance: PickScreenEntrance) -> UIWindow.Level {
        entrance == .none ? resting : arriving
    }
}
