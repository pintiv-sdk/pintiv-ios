import SwiftUI
import UIKit

public extension View {
    /// Makes this view a Send feedback button: a tap calls
    /// `Pintiv.feedback(from:placement:)`, with this view as `from` (the pin's flight, or pin
    /// mode's tint, starts from it), so pintiv's dashboard decides what it does.
    ///
    /// ```swift
    /// Label("Send feedback", systemImage: "bubble.left")
    ///     .pintivFeedbackButton(placement: "settings")
    /// ```
    ///
    /// Put it on the button's label (a `Label`, `Text` or row), not on a SwiftUI `Button`, whose
    /// own action would take the tap. It adds the button trait for VoiceOver. `placement` follows
    /// `feedback(from:placement:)`'s rules (nil: the default).
    func pintivFeedbackButton(placement: String? = nil) -> some View {
        modifier(PintivFeedbackButtonModifier(placement: placement))
    }
}

/// `.pintivFeedbackButton(placement:)`: a tap gesture, and an empty UIKit view behind the content
/// that gives `feedback(from:)` the button's frame. Nothing runs until the tap.
struct PintivFeedbackButtonModifier: ViewModifier {
    let placement: String?
    @State private var anchor = FeedbackButtonAnchor()

    func body(content: Content) -> some View {
        content
            .background(FeedbackButtonAnchorView(anchor: anchor))
            .contentShape(Rectangle())
            .onTapGesture { [anchor, placement] in Self.tapped(anchor: anchor, placement: placement) }
            .accessibilityAddTraits(.isButton)
    }

    /// The tap: `feedback(from:placement:)` from the anchor view.
    static func tapped(anchor: FeedbackButtonAnchor, placement: String?) {
        PintivFailSafe.run(.button) { Pintiv.feedback(from: anchor.view, placement: placement) }
    }
}

/// Holds the anchor view weakly (SwiftUI owns it).
final class FeedbackButtonAnchor {
    weak var view: UIView?
}

/// An empty view the size of the content, that never takes touches.
struct FeedbackButtonAnchorView: UIViewRepresentable {
    let anchor: FeedbackButtonAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        anchor.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        anchor.view = uiView
    }
}
