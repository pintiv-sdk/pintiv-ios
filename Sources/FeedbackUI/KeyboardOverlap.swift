import CoreGraphics
import Foundation

/// How much of the overlay the keyboard covers, from the keyboard's frame in the overlay view's own
/// coordinates. Pure layout math (no UIKit state), so it can be checked for each screen size and
/// orientation.
///
/// A keyboard only counts when it is docked: it crosses the view and reaches its bottom edge (an
/// iPad's floating or undocked keyboard, or a frame left over from before a rotation that lands in
/// the middle of the view, covers nothing the dock must clear). The result is limited so the top
/// strip (× and the filter button) and the comment field always keep room above the keyboard, even
/// for a stale or wrong frame.
enum KeyboardOverlap {
    /// The room always left above the keyboard, below the safe area's top: the top strip's buttons
    /// and the dock's field with its row of buttons.
    static let minimumRoomAbove: CGFloat = 140

    /// The overlap in points (0: no docked keyboard). `keyboard`: the keyboard's frame in the view's
    /// coordinates (nil or empty: no keyboard).
    static func overlap(keyboard: CGRect?, bounds: CGRect, safeAreaTop: CGFloat) -> CGFloat {
        guard let keyboard, !keyboard.isEmpty, !keyboard.isNull, !keyboard.isInfinite, keyboard.minY.isFinite,
              keyboard.maxY.isFinite, bounds.height.isFinite, bounds.height > 0, keyboard.intersects(bounds)
        else { return 0 }
        // Docked: it reaches the view's bottom edge (a point of rounding allowed), and isn't turned
        // against the overlay (`isSideways`).
        guard keyboard.maxY >= bounds.maxY - 1, !isSideways(keyboard: keyboard, bounds: bounds) else { return 0 }
        let raw = max(0, bounds.maxY - keyboard.minY)
        let safeTop = safeAreaTop.isFinite ? max(0, safeAreaTop) : 0
        return min(raw, maximum(bounds: bounds, safeAreaTop: safeTop))
    }

    /// A keyboard turned with the phone while the overlay keeps the screenshot's orientation: in
    /// the overlay's coordinates it is a strip down one side, taller than half the view and
    /// narrower than it. It covers nothing the dock can sit on (the overlay puts it down).
    static func isSideways(keyboard: CGRect, bounds: CGRect) -> Bool {
        keyboard.width < bounds.width * 0.9 && keyboard.height > bounds.height * 0.5
    }

    /// The most the keyboard may take: the view's height less the safe area's top and the room kept
    /// above it (never below 0).
    static func maximum(bounds: CGRect, safeAreaTop: CGFloat) -> CGFloat {
        max(0, bounds.height - safeAreaTop - minimumRoomAbove)
    }

    /// The keyboard a new comment's sheet rises onto before the keyboard's own notification says:
    /// the last one seen in this launch (`seen`, above 0), else the system keyboard's usual share of
    /// a phone's screen (its letters and its suggestions bar: 336 of 874 points upright, about half
    /// the height turned). Within `maximum`.
    static func expected(seen: CGFloat, bounds: CGRect, safeAreaTop: CGFloat) -> CGFloat {
        let limit = maximum(bounds: bounds, safeAreaTop: safeAreaTop)
        if seen.isFinite, seen > 0 { return min(seen, limit).rounded() }
        guard bounds.height.isFinite, bounds.height > 0 else { return 0 }
        // A little under the system keyboard's usual share, so the real one only ever lifts the
        // sheet the rest of the way (never down again).
        let share: CGFloat = bounds.height >= bounds.width ? 0.36 : 0.47
        return min((bounds.height * share).rounded(), limit)
    }

    /// The system keyboard's own rise: its length and its curve (the notification's raw value).
    static let riseDuration: TimeInterval = 0.35
    static let riseCurve: UInt = 7
}
