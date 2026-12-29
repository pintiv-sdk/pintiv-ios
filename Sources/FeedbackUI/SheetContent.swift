import SwiftUI
import UIKit

/// The bottom container's SwiftUI content: the dock, or sign-in while the person signs in for
/// updates. It reports its natural height so the overlay sizes the container to it.
struct SheetRootView: View {
    @ObservedObject var model: ComposerModel
    /// Set again when a fresh config changes the Branding while the sheet shows.
    var theme: PintivTheme
    /// The content's natural height, in points (without the bottom inset).
    let onHeightChange: (CGFloat) -> Void
    /// The screenshot chip was tapped: the overlay opens the review.
    let onReview: () -> Void
    /// The dock's Images switch (nil: not offered).
    var onImages: (() -> Void)? = nil
    /// The dock's Draw switch (nil: drawing is off).
    var onDraw: (() -> Void)? = nil
    /// The sheet's × (nil: none).
    var onClose: (() -> Void)? = nil
    /// The height of the band on top of the dock ("Sounds like…"; 0: none): the grab handle goes
    /// under it.
    var onTopBand: (CGFloat) -> Void = { _ in }

    var body: some View {
        if model.screen == .signIn, let signIn = model.signIn {
            SignInContainerView(model: signIn, theme: theme, onHeightChange: onHeightChange)
        } else {
            ComposerDockView(model: model, theme: theme, onScreenshot: onReview, onImages: onImages, onDraw: onDraw,
                             onClose: onClose)
                // Its own height, never squeezed (the room's limit is the overlay's: see below).
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: SheetHeightKey.self, value: geometry.size.height)
                })
                // Taller than the room above the keyboard (a phone in landscape, the largest text):
                // the field and the buttons stay in sight on the keyboard and the top gives way.
                // When it fits, the sheet is the content's height and nothing moves.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
                .onPreferenceChange(SheetHeightKey.self) { onHeightChange($0) }
                .onPreferenceChange(DockTopBandHeightKey.self) { onTopBand($0) }
                .foregroundColor(Color(theme.onSurface))
                .ignoresSafeArea()
                // Each comment gets a dock of its own, its height reporting with it: in the kept
                // hosting controller, the next comment would start with the last one's measurements
                // (its field's height after a long comment was sent, the Updates chip's frame) and
                // report none of its own. Not the model's object identity: a freed comment's can
                // come back for the next one.
                .id(model.sheetIdentity)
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
    /// The surface the button sits on (the theme's by default): a fill with under 3:1 on it gets
    /// the ink edge (`AccentButtonEdge`).
    var surface: UIColor? = nil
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
                .modifier(AccentEdge(shape: Capsule(), fill: theme.primary, surface: surface ?? theme.surface,
                                     shown: enabled))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }

}

/// A button filled with the accent: its 1.5 pt ink edge where the fill has under 3:1 on the
/// surface it sits on, none elsewhere (`AccentButtonEdge`), drawn inside the shape's edge.
struct AccentEdge<S: InsettableShape>: ViewModifier {
    let shape: S
    let fill: UIColor
    let surface: UIColor
    var shown = true

    func body(content: Content) -> some View {
        content.overlay(shape.strokeBorder(shown ? Color(AccentButtonEdge.color(fill: fill, surface: surface)) : .clear,
                                           lineWidth: AccentButtonEdge.width))
    }
}

/// Dims a little while pressed (no animation needed for Reduce Motion: it is an opacity change).
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: The bottom container

/// The bottom container on the keyboard: the comment sheet, its top corners
/// rounded (24 pt) with a soft shadow above, hosting `SheetRootView`. The overlay sizes it to its
/// content and lifts it with the keyboard; its background reaches on down to the overlay's bottom
/// edge (`reachBelow`), so the keyboard's material shows the sheet behind it, never the app.
final class SheetContainerView: UIView {
    private(set) var host: UIHostingController<SheetRootView>?
    /// The grab handle on top of the dock (pin mode only: the overlay shows it and takes its tap).
    let handle = DockHandleButton()
    /// The sheet's surface and shadow, from the top of the container to `reachBelow` under it. It
    /// resizes with the container on its own (autoresizing), so it never lags a new height.
    let backdrop = SheetBackdropView()
    /// How far the surface reaches below the container (to the overlay's bottom edge, behind the
    /// keyboard). Drawn only: touches there aren't the sheet's.
    var reachBelow: CGFloat = 0 {
        didSet { if reachBelow != oldValue { layoutBackdrop() } }
    }
    /// How far the overlay reaches past each side of the container (the sheet is at most
    /// `maxSheetWidth` wide, centered): below the sheet, the surface spans the overlay's whole width,
    /// so on an iPad or a wide phone in landscape the keyboard shows no app beside the sheet either.
    var reachSideways: CGFloat = 0 {
        didSet { if reachSideways != oldValue { layoutBackdrop() } }
    }
    /// The surface below the sheet, the overlay's whole width (`reachSideways`), down to `reachBelow`.
    let skirt = UIView()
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
        let palette = DockPalette(theme: theme)
        backgroundColor = .clear
        backdrop.backgroundColor = palette.sheet
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        skirt.backgroundColor = palette.sheet
        skirt.isUserInteractionEnabled = false
        // It keeps to the container's bottom edge as the container resizes.
        skirt.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
        addSubview(skirt)
        addSubview(backdrop)
        updateShadow()
        accessibilityViewIsModal = false
        accessibilityIdentifier = "pintiv.sheet"
        handle.isHidden = true
        handle.capsuleColor = palette.grabber
        addSubview(handle)
    }

    /// Figma's blur 24 is a 12 pt shadow radius; 10% black in light, 45% in dark.
    private func updateShadow() {
        backdrop.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark
            ? DockPalette.shadowOpacityDark : DockPalette.shadowOpacityLight
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle { updateShadow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var hasContent: Bool { host != nil }

    /// A fresh config's Branding: the sheet's surface (behind the keyboard too) and grabber, and the
    /// content shown (if any) drawn again with it.
    func apply(theme: PintivTheme) {
        let palette = DockPalette(theme: theme)
        backdrop.backgroundColor = palette.sheet
        skirt.backgroundColor = palette.sheet
        handle.capsuleColor = palette.grabber
        guard let host else { return }
        var content = host.rootView
        content.theme = theme
        host.rootView = content
    }

    /// Shows `content`, as a child of `parent` (so SwiftUI gets its environment and traits).
    func show(_ content: SheetRootView, in parent: UIViewController) {
        if let host {
            host.rootView = content
            measure(host)
            return
        }
        let controller = UIHostingController(rootView: content)
        // The overlay places the sheet on the keyboard itself: the content never moves inside it
        // for the keyboard (it would slide out over the sheet's top while the sheet rises).
        if #available(iOS 16.4, *) { controller.safeAreaRegions.remove(.keyboard) }
        controller.view.backgroundColor = .clear
        // What doesn't fit gives way inside the sheet, never over the screen above it.
        controller.view.clipsToBounds = true
        parent.addChild(controller)
        insertSubview(controller.view, aboveSubview: backdrop)
        controller.didMove(toParent: parent)
        host = controller
        measure(controller)
        setNeedsLayout()
    }

    /// The width the content is measured at: the one the overlay will give the sheet (its own may
    /// still be the last layout's, before a rotation is laid out). 0: the container's own.
    var measureWidth: CGFloat = 0

    /// Lays the content out now, at the sheet's width, so it reports its height before the sheet
    /// is drawn (never a frame at a guessed height). The dock keeps its own height whatever room it
    /// is given, and the container's next layout gives the content its real frame.
    /// Laid out at its own height, never inside a 1 pt frame (its bottom-aligned content would get
    /// its first frames far above the sheet, and slide down into place later), and outside any
    /// animation, so no part of it moves on its own. A kept draft's field is measured in the same
    /// pass (it reports its lines on the next turn otherwise, after a first frame one line tall).
    private func measure(_ controller: UIHostingController<SheetRootView>) {
        let width = measureWidth > 0 ? measureWidth : bounds.width
        guard width > 0, width.isFinite, let view = controller.view else { return }
        UIView.performWithoutAnimation {
            layOut(view, width: width, controller: controller)
            if controller.rootView.model.dockFocus.field?.measureNow() == true {
                layOut(view, width: width, controller: controller)
            }
        }
    }

    private func layOut(_ view: UIView, width: CGFloat, controller: UIHostingController<SheetRootView>) {
        let fitted = controller.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
        let height = SheetMeasure.height(fitted: fitted, current: view.bounds.height)
        if view.bounds.width != width || abs(view.bounds.height - height) > 0.5 {
            view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// Removes the hosted content (when the overlay closes).
    func removeContent() {
        guard let host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
    }

    private func layoutBackdrop() {
        let below = max(0, reachBelow), sideways = max(0, reachSideways)
        backdrop.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height + below)
        skirt.frame = CGRect(x: -sideways, y: bounds.height, width: bounds.width + 2 * sideways, height: below)
        skirt.isHidden = below == 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The content takes its frame at once, even inside the sheet's own animation: the sheet
        // moves it as one piece, and its parts never animate their own layout (a field wiping in, a
        // button row sliding in from above the sheet).
        if let hosted = host?.view {
            let frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - bottomInset))
            if hosted.frame != frame {
                UIView.performWithoutAnimation {
                    hosted.frame = frame
                    hosted.layoutIfNeeded()
                }
            }
        }
        layoutBackdrop()
        handle.frame = CGRect(x: (bounds.width - DockHandleButton.size.width) / 2, y: max(0, handleTop),
                              width: DockHandleButton.size.width, height: DockHandleButton.size.height)
    }
}

/// The height the sheet's content is first laid out at: its own fitted height; the frame it has
/// when that can't be read (never less than 1 pt).
enum SheetMeasure {
    static func height(fitted: CGFloat, current: CGFloat) -> CGFloat {
        if fitted.isFinite, fitted > 0, fitted < 10_000 { return fitted.rounded(.up) }
        return max(current.isFinite ? current : 0, 1)
    }
}

/// The comment sheet's surface: its top corners rounded, square at the bottom, with the soft
/// shadow above it (its path follows the size).
final class SheetBackdropView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = DockMetrics.sheetCorner
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = DockPalette.shadowRadius
        layer.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = DockMetrics.sheetCorner
        layer.shadowPath = UIBezierPath(roundedRect: bounds, byRoundingCorners: [.topLeft, .topRight],
                                        cornerRadii: CGSize(width: radius, height: radius)).cgPath
    }
}

/// The sheet's grabber: a 36 × 5 pt capsule 8 pt from the top, in a 64 × 22 pt target that stays
/// clear of the field under it. A tap does what swiping the sheet down does.
final class DockHandleButton: UIControl {
    static let size = CGSize(width: 64, height: 22)
    private let capsule = UIView()
    var capsuleColor: UIColor? {
        get { capsule.backgroundColor }
        set { capsule.backgroundColor = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.backgroundColor = PintivTheme.dynamic(light: 0xD0D3DC, dark: 0x48484A)
        capsule.layer.cornerRadius = DockMetrics.grabber.height / 2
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
        let size = DockMetrics.grabber
        capsule.frame = CGRect(x: (bounds.width - size.width) / 2, y: DockMetrics.topPadding, width: size.width,
                               height: size.height)
    }
}
