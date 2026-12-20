import UIKit

/// The feedback a haptic moment plays. One value per kind of UIKit feedback generator.
enum HapticFeedback: Equatable {
    /// `UIImpactFeedbackGenerator`; `intensity` nil plays the style's default.
    case impact(UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat? = nil)
    /// `UISelectionFeedbackGenerator`.
    case selection
    /// `UINotificationFeedbackGenerator`.
    case notification(UINotificationFeedbackGenerator.FeedbackType)
}

/// Plays haptic feedback. The live one wraps UIKit's feedback generators; tests give a fake.
@MainActor
protocol HapticPlaying: AnyObject {
    /// Wakes the generator for `feedback`, so it plays without delay (on touch-down).
    func prepare(_ feedback: HapticFeedback)
    func play(_ feedback: HapticFeedback)
}

/// pintiv's haptic moments, one method per moment, so each plays the same feedback everywhere.
/// A few deliberate moments that make pintiv feel physical, never noise: nothing on typing,
/// scrolling, drawing strokes, the magnifier's movement, a shake (felt already) or the screenshot
/// prompt, and at most one per action.
///
/// UIKit's generators follow the system's haptics setting (Settings › Sounds & Haptics) by
/// themselves, and do nothing on devices without a Taptic Engine. `Pintiv.configure(…, haptics:
/// false)` turns every moment off. Main thread only; nothing is made until a moment first plays.
@MainActor
enum Haptics {
    /// The generators. Tests give a fake.
    static var player: HapticPlaying = UIKitHapticPlayer()
    /// Whether the app lets pintiv play haptics (`configure`'s `haptics`, true by default).
    static var isEnabled: Bool { PintivStore.shared.read(\.haptics) }

    // MARK: The moments

    /// A pin drops: a tap in pin mode, or the pin moved with the sheet lowered. A light tap.
    static func pinDropped() { play(.impact(.light)) }
    /// A drag starts on a pin (the person's own) or on the pintiv pin.
    static func dragStarted() { play(.impact(.light)) }
    /// The pintiv pin snaps to its side on release.
    static func pinSnapped() { play(.impact(.rigid, intensity: 0.7)) }
    /// The pintiv pin lands after its flight.
    static func pinLanded() { play(.impact(.soft)) }
    /// `pinHere`'s spread settles and pin mode is ready.
    static func pinModeReady() { play(.impact(.soft)) }
    /// ‹ › stepped to another pin, or an edge marker was tapped.
    static func pinStepped() { play(.selection) }
    /// Feedback was sent (the server took it).
    static func feedbackSent() { play(.notification(.success)) }
    /// Sending failed.
    static func sendFailed() { play(.notification(.error)) }
    /// A drawing tool was chosen.
    static func toolChosen() { play(.selection) }
    /// The last drawing mark was undone: nothing plays (no haptic on Undo).
    static func undone() {}
    /// A similar item was upvoted.
    static func similarUpvoted() { play(.impact(.light)) }
    /// A long press removed the pin.
    static func pinRemoved() { play(.impact(.light)) }
    /// A drag in pin mode left the frozen screen to scroll.
    static func leftToScroll() { play(.selection) }

    // MARK: Preparing

    /// A finger came down where a pin may drop (pin mode's screenshot, or the lowered sheet's).
    static func prepareForPinDrop() { prepare(.impact(.light)) }
    /// A finger came down on a pin or on the pintiv pin: a drag may start.
    static func prepareForDrag() { prepare(.impact(.light)) }
    /// A selection may follow (‹ ›, an edge marker, a drawing tool).
    static func prepareForSelection() { prepare(.selection) }
    /// The pintiv pin is being dragged: the snap on release follows.
    static func prepareForSnap() { prepare(.impact(.rigid)) }
    /// A finger came down on Undo: nothing to wake (Undo plays nothing).
    static func prepareForUndo() {}

    // MARK: Playing

    private static func play(_ feedback: HapticFeedback) {
        guard isEnabled else { return }
        player.play(feedback)
    }

    private static func prepare(_ feedback: HapticFeedback) {
        guard isEnabled else { return }
        player.prepare(feedback)
    }

    /// Back to the live generators. For tests.
    static func resetForTests() {
        player = UIKitHapticPlayer()
    }
}

/// UIKit's feedback generators, made on first use and kept (one per impact style, one selection
/// and one notification generator), so `prepare()` before a moment reaches the generator that
/// plays it. Works on every iOS version the SDK supports.
@MainActor
final class UIKitHapticPlayer: HapticPlaying {
    private var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private var selection: UISelectionFeedbackGenerator?
    private var notification: UINotificationFeedbackGenerator?

    func prepare(_ feedback: HapticFeedback) {
        generator(for: feedback).prepare()
    }

    func play(_ feedback: HapticFeedback) {
        switch feedback {
        case let .impact(style, intensity):
            let generator = impactGenerator(style)
            if let intensity {
                generator.impactOccurred(intensity: min(1, max(0, intensity)))
            } else {
                generator.impactOccurred()
            }
        case .selection:
            selectionGenerator().selectionChanged()
        case let .notification(type):
            notificationGenerator().notificationOccurred(type)
        }
    }

    private func generator(for feedback: HapticFeedback) -> UIFeedbackGenerator {
        switch feedback {
        case let .impact(style, _): return impactGenerator(style)
        case .selection: return selectionGenerator()
        case .notification: return notificationGenerator()
        }
    }

    private func impactGenerator(_ style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        if let generator = impacts[style] { return generator }
        let generator = UIImpactFeedbackGenerator(style: style)
        impacts[style] = generator
        return generator
    }

    private func selectionGenerator() -> UISelectionFeedbackGenerator {
        if let selection { return selection }
        let generator = UISelectionFeedbackGenerator()
        selection = generator
        return generator
    }

    private func notificationGenerator() -> UINotificationFeedbackGenerator {
        if let notification { return notification }
        let generator = UINotificationFeedbackGenerator()
        notification = generator
        return generator
    }
}
