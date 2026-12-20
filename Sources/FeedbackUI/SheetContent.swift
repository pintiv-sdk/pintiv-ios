import SwiftUI
import UIKit

/// The bottom container's SwiftUI content: the dock, or sign-in while the person signs in for
/// updates. It reports its natural height so the overlay sizes the container to it.
struct SheetRootView: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme
    /// The content's natural height, in points (without the bottom inset).
    let onHeightChange: (CGFloat) -> Void
    /// The screenshot chip was tapped: the overlay opens the review.
    let onReview: () -> Void
    /// The dock's Images switch (nil: not offered).
    var onImages: (() -> Void)? = nil
    /// The dock's Draw switch (nil: drawing is off).
    var onDraw: (() -> Void)? = nil
    /// The height of the band on top of the dock ("Sounds like…"; 0: none): the grab handle goes
    /// under it.
    var onTopBand: (CGFloat) -> Void = { _ in }

    var body: some View {
        if model.screen == .signIn, let signIn = model.signIn {
            SignInContainerView(model: signIn, theme: theme, onHeightChange: onHeightChange)
        } else {
            ComposerDockView(model: model, theme: theme, onScreenshot: onReview, onImages: onImages, onDraw: onDraw)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: SheetHeightKey.self, value: geometry.size.height)
                })
                .frame(maxHeight: .infinity, alignment: .top)
                .onPreferenceChange(SheetHeightKey.self) { onHeightChange($0) }
                .onPreferenceChange(DockTopBandHeightKey.self) { onTopBand($0) }
                .foregroundColor(Color(theme.onSurface))
                .ignoresSafeArea()
        }
    }
}

/// The natural height of what the bottom container shows (the dock or sign-in).
struct SheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The height of the band on top of the dock ("Sounds like…"); 0 without one.
struct DockTopBandHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The filled primary button, with Material 3's disabled look.
struct FilledButton: View {
    let title: String
    let theme: PintivTheme
    let enabled: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundColor(enabled ? Color(theme.onPrimary) : Color(theme.onSurface).opacity(0.38))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Capsule().fill(enabled ? Color(theme.primary) : Color(theme.onSurface).opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }
}

/// Dims a little while pressed (no animation needed for Reduce Motion: it is an opacity change).
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: The bottom container

/// The bottom container on the keyboard: a surface with square corners and a light shadow,
/// hosting `SheetRootView`. The overlay sizes it to its content and lifts it with the keyboard.
final class SheetContainerView: UIView {
    private(set) var host: UIHostingController<SheetRootView>?
    /// The grab handle on top of the dock (pin mode only: the overlay shows it and takes its tap).
    let handle = DockHandleButton()
    /// Space kept free at the bottom of the content (the home indicator, when no keyboard).
    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { setNeedsLayout() } }
    }
    /// Where the grab handle's top is: under the band on top of the dock ("Sounds like…"), if any.
    var handleTop: CGFloat = 0 {
        didSet { if handleTop != oldValue { setNeedsLayout() } }
    }

    init(theme: PintivTheme) {
        super.init(frame: .zero)
        backgroundColor = theme.surface
        layer.cornerRadius = 0
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: -2)
        accessibilityViewIsModal = false
        accessibilityIdentifier = "pintiv.sheet"
        handle.isHidden = true
        addSubview(handle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var hasContent: Bool { host != nil }

    /// Shows `content`, as a child of `parent` (so SwiftUI gets its environment and traits).
    func show(_ content: SheetRootView, in parent: UIViewController) {
        if let host {
            host.rootView = content
            return
        }
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .clear
        parent.addChild(controller)
        insertSubview(controller.view, belowSubview: handle)
        controller.didMove(toParent: parent)
        host = controller
        setNeedsLayout()
    }

    /// Removes the hosted content (when the overlay closes).
    func removeContent() {
        guard let host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host?.view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - bottomInset))
        handle.frame = CGRect(x: (bounds.width - DockHandleButton.size.width) / 2, y: max(0, handleTop),
                              width: DockHandleButton.size.width, height: DockHandleButton.size.height)
    }
}

/// The grab handle on top of the dock: a 36 × 5 pt capsule 5 pt from the top, in a 64 × 16 pt
/// target that stays clear of the switches' capsules. A tap does what swiping the dock down does.
final class DockHandleButton: UIControl {
    static let size = CGSize(width: 64, height: 16)
    private let capsule = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.backgroundColor = PintivTheme.dynamic(light: 0xC8CBD6, dark: 0x5A5F78)
        capsule.layer.cornerRadius = 2.5
        capsule.isUserInteractionEnabled = false
        addSubview(capsule)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = DockStrings.handle
        accessibilityHint = DockStrings.handleHint
        accessibilityIdentifier = "pintiv.dock.handle"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        capsule.frame = CGRect(x: (bounds.width - 36) / 2, y: 5, width: 36, height: 5)
    }
}
