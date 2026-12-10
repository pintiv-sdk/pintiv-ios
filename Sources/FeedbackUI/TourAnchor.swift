import SwiftUI
import UIKit

// `.pintivTourAnchor()`: SwiftUI's `Pintiv.tour.anchor(_:)`. A transparent, non-interactive UIKit
// marker fills the view's layout frame; while it is in a window it is the tour's anchor (held
// weakly, as `anchor(_:)` holds a view), and it clears itself when it leaves the window or goes.

public extension View {
    /// Makes this view (the app's own Send feedback row or button) the intro tour's anchor: the
    /// first tip spotlights it, from the third visit, the first time it is at least half on screen.
    /// The same as `Pintiv.tour.anchor(_:)` for a UIKit view; the last anchor set wins. Taps and
    /// VoiceOver reach the view as before.
    ///
    /// - Parameter cornerRadius: the view's corner radius, for the spotlight's outline (12 pt when
    ///   nil).
    func pintivTourAnchor(cornerRadius: CGFloat? = nil) -> some View {
        background(PintivTourAnchorMarker(cornerRadius: cornerRadius).allowsHitTesting(false).accessibilityHidden(true))
    }
}

/// The marker behind `.pintivTourAnchor()`.
struct PintivTourAnchorMarker: UIViewRepresentable {
    let cornerRadius: CGFloat?

    func makeUIView(context: Context) -> PintivTourAnchorView {
        let view = PintivTourAnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.spotlightCornerRadius = cornerRadius.map { max(0, $0) }
        return view
    }

    func updateUIView(_ uiView: PintivTourAnchorView, context: Context) {
        uiView.spotlightCornerRadius = cornerRadius.map { max(0, $0) }
    }

    static func dismantleUIView(_ uiView: PintivTourAnchorView, coordinator: ()) {
        uiView.unregister()
    }
}

/// The marker view: the tour's anchor while it is in a window.
final class PintivTourAnchorView: UIView {
    /// `.pintivTourAnchor(cornerRadius:)`'s radius (nil: 12 pt).
    var spotlightCornerRadius: CGFloat?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        PintivFailSafe.run(.other) {
            if window != nil {
                MainActor.assumeIsolated { TourCoordinator.shared.setAnchor(self) }
            } else {
                unregister()
            }
        }
    }

    func unregister() {
        MainActor.assumeIsolated { TourCoordinator.shared.clearAnchor(ifIs: self) }
    }
}
