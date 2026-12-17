import CoreGraphics
import Foundation

/// One tap the app's window received, as "Where people get stuck" sees it: when, where (in the
/// window's points, for the 40 pt rule only: never kept or sent), the screen it was on and the
/// element it hit (an ID from `StuckSignalRules.elementID`, or nil).
package struct StuckTap: Sendable {
    package var time: TimeInterval
    package var location: CGPoint
    package var screen: String
    package var element: String?

    package init(time: TimeInterval, location: CGPoint, screen: String, element: String?) {
        self.time = time
        self.location = location
        self.screen = screen
        self.element = element
    }
}

/// What the detector found, to add to the day's counts.
package enum StuckSignal: Sendable, Equatable {
    /// A new session (the day's `sessions`).
    case session
    /// A screen showed for the first time in this session (its `sessions`).
    case screenSession(screen: String)
    /// A rage tap: 3 or more taps within a second within 40 pt of each other, once per burst.
    case rageTap(screen: String, element: String?)
    /// A tap on something that looks tappable where nothing changed within 600 ms.
    case deadTap(screen: String, element: String?)
    /// The same two screens 3 or more times within 60 s (counted on the screen the moves began on).
    case backAndForth(screen: String)
}

/// The three detectors' rules, as pure logic on times (seconds on a monotonic clock) and screen
/// names: no UIKit, no clock of its own, no disk. Held and called by one owner at a time (the
/// coordinator, on the main thread); everything it keeps is bounded.
///
/// - **Rage taps:** a sliding window: a tap joins the taps of the last `rageWindow` (1 s) on the
///   same screen that are within `rageDistance` (40 pt) of it and of each other. When that group
///   reaches 3, one rage tap is counted; taps that join a group already counted add nothing.
///   A tap that joined any group (a double tap too) is never checked as a tap that did nothing.
/// - **Back and forth:** each move between two screens is kept with its time (at most
///   `maxMoves`). When the moves between the same two screens within `backAndForthWindow` (60 s)
///   reach `backAndForthMoves` (3), one is counted, on the screen the first of them left, and
///   those moves are forgotten (3 more count again).
/// - **Sessions:** a session starts at the first activity, and again after the app was in the
///   background `sessionGap` (30 minutes) or more. The day's `sessions` counts each session once
///   per UTC day it was active in; a screen's, each session that showed it, once per day.
package struct StuckSignalsDetector: Sendable {
    package static let rageWindow: TimeInterval = 1
    package static let rageDistance: CGFloat = 40
    package static let rageTaps = 3
    package static let backAndForthWindow: TimeInterval = 60
    package static let backAndForthMoves = 3
    package static let maxMoves = 16
    package static let sessionGap: TimeInterval = 30 * 60
    /// The most screens remembered as seen in one session and day (past it, a screen's sessions
    /// are no longer counted for the rest of that session).
    package static let maxSessionScreens = 200

    private struct RecentTap {
        var tap: StuckTap
        /// Part of a counted rage tap.
        var counted: Bool
        /// Joined a group of two or more taps.
        var grouped: Bool
    }

    /// The most recent taps kept (a second's worth, at most).
    static let maxRecentTaps = 12

    private struct Move {
        var from: String
        var to: String
        var time: TimeInterval
    }

    private var recent: [RecentTap] = []
    private var moves: [Move] = []
    private var currentScreen: String?
    /// The session in progress, if any: which days it counted, and which screens each day.
    private var sessionActive = false
    private var sessionDays: Set<String> = []
    private var sessionScreens: Set<String> = []
    /// When the app went to the background (nil while in front).
    private var backgroundedAt: TimeInterval?

    package init() {}

    // MARK: Sessions

    /// The app went to the background at `time`.
    package mutating func enteredBackground(at time: TimeInterval) {
        backgroundedAt = time
        // A tap burst or a back and forth never spans a trip to the background.
        recent = []
        moves = []
    }

    /// The app came to the front at `time`: after `sessionGap` or more in the background, the next
    /// activity starts a new session.
    package mutating func becameActive(at time: TimeInterval) {
        defer { backgroundedAt = nil }
        guard let backgroundedAt, time - backgroundedAt >= Self.sessionGap || time < backgroundedAt else { return }
        endSession()
    }

    /// Ends the session (the next activity starts another): counting turned off, or a new day's
    /// counts after a drop.
    package mutating func endSession() {
        sessionActive = false
        sessionDays = []
        sessionScreens = []
        currentScreen = nil
        moves = []
        recent = []
    }

    /// The session's signals for activity on `day`: a new session, or this session's first
    /// activity on another day.
    private mutating func touchSession(day: String) -> [StuckSignal] {
        if !sessionActive {
            sessionActive = true
            sessionDays = []
            sessionScreens = []
        }
        guard !sessionDays.contains(day) else { return [] }
        sessionDays.insert(day)
        return [.session]
    }

    // MARK: Screens

    /// The screen on show is `screen` (seen at a tap, a check, or the app naming it), at `time`
    /// on UTC day `day`. Returns its session signals, and a back and forth when this move makes
    /// three between the same two screens within 60 s.
    package mutating func screenShown(_ screen: String, at time: TimeInterval, day: String) -> [StuckSignal] {
        var signals = touchSession(day: day)
        let key = day + "\u{1F}" + screen
        if !sessionScreens.contains(key), sessionScreens.count < Self.maxSessionScreens {
            sessionScreens.insert(key)
            signals.append(.screenSession(screen: screen))
        }
        defer { currentScreen = screen }
        guard let previous = currentScreen, previous != screen else { return signals }
        moves.append(Move(from: previous, to: screen, time: time))
        moves.removeAll { time - $0.time > Self.backAndForthWindow || $0.time > time }
        if moves.count > Self.maxMoves { moves.removeFirst(moves.count - Self.maxMoves) }
        // A move's two screens always differ: the same pair either way round.
        func isBetween(_ move: Move) -> Bool {
            (move.from == previous && move.to == screen) || (move.from == screen && move.to == previous)
        }
        var between = 0
        var firstFrom: String?
        for move in moves where isBetween(move) {
            between += 1
            if firstFrom == nil { firstFrom = move.from }
        }
        if between >= Self.backAndForthMoves, let firstFrom {
            signals.append(.backAndForth(screen: firstFrom))
            moves.removeAll(where: isBetween)
        }
        return signals
    }

    // MARK: Taps

    /// A tap. Returns its signals (the screen's, and a rage tap when its group reaches 3), and
    /// whether it joined a group of two or more taps (the caller then checks no dead tap for it).
    package mutating func tap(_ tap: StuckTap, day: String) -> (signals: [StuckSignal], inBurst: Bool) {
        var signals = screenShown(tap.screen, at: tap.time, day: day)
        recent.removeAll { $0.tap.screen != tap.screen || tap.time - $0.tap.time > Self.rageWindow || $0.tap.time > tap.time }
        // The earlier taps within 40 pt of this one: a group (a double tap at least).
        let near = recent.indices.filter { Self.distance(recent[$0].tap.location, tap.location) <= Self.rageDistance }
        var entry = RecentTap(tap: tap, counted: false, grouped: !near.isEmpty)
        for index in near { recent[index].grouped = true }
        if near.contains(where: { recent[$0].counted }) {
            // More taps of a burst already counted.
            entry.counted = true
        } else if let (a, b) = closePair(near) {
            // Two of them within 40 pt of each other too: 3 taps, each within 40 pt of the others.
            let pair = (recent[a].tap, recent[b].tap)
            for index in near where recent[index].tap.time == pair.0.time || recent[index].tap.time == pair.1.time {
                recent[index].counted = true
            }
            entry.counted = true
            let first = pair.0.time <= pair.1.time ? pair.0 : pair.1
            signals.append(.rageTap(screen: first.screen, element: first.element))
        }
        recent.append(entry)
        if recent.count > Self.maxRecentTaps { recent.removeFirst(recent.count - Self.maxRecentTaps) }
        return (signals, entry.grouped)
    }

    /// Two of the recent taps at `indices` within 40 pt of each other (the earliest such pair by
    /// time), as their indices in `recent`, or nil.
    private func closePair(_ indices: [Int]) -> (Int, Int)? {
        let byTime = StuckSignalRules.sortedIndices(indices.count) {
            recent[indices[$0]].tap.time < recent[indices[$1]].tap.time
        }.map { indices[$0] }
        for i in byTime.indices {
            for j in byTime.indices where j > i
                && Self.distance(recent[byTime[i]].tap.location, recent[byTime[j]].tap.location) <= Self.rageDistance {
                return (byTime[i], byTime[j])
            }
        }
        return nil
    }

    /// Whether the tap made at `time` has joined a group of two or more taps since (its pending
    /// dead-tap check is dropped then). Taps older than a second are forgotten: by the 600 ms
    /// check, a tap is still kept unless another screen or the background came between.
    package func isBurst(since time: TimeInterval) -> Bool {
        recent.first { $0.tap.time == time }?.grouped ?? false
    }

    package static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
