import FeedbackCore
import FeedbackNetwork
import UIKit

/// The optional floating feedback button (`Pintiv.showsFloatingButton`, off by default): a 56 pt
/// rounded square with the pin mark, draggable, snapping to the nearest edge, hidden on excluded
/// screens and while feedback (or the chooser, or its pin) is open. It lives in its own pass-through window, excluded from capture. Nothing is created
/// until the host turns it on.
@MainActor
final class FloatingButtonController {
    static let shared = FloatingButtonController()

    private(set) var window: PintivPassThroughWindow?
    private var sceneObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?

    /// Whether the button should show now.
    static func shouldShow(_ settings: PintivStore.Settings, sessionOpen: Bool) -> Bool {
        settings.showsFloatingButton && settings.isEnabled && !settings.isCurrentScreenExcluded && !sessionOpen
            && !PintivFailSafe.isTripped
            && !NetworkBridge.network.isRemotelyDisabled && !EntryCoordinator.shared.isActive
    }

    var isVisible: Bool { window.map { !$0.isHidden } ?? false }

    func refresh() {
        let settings = PintivStore.shared.snapshot
        guard settings.showsFloatingButton else {
            tearDown()
            return
        }
        let show = Self.shouldShow(settings, sessionOpen: FeedbackSession.shared.isOpen)
        // The scene the button lived in went away (closed iPad window): build it again.
        if let window, window.windowScene == nil || window.windowScene?.activationState == .unattached {
            tearDown()
        }
        if show, window == nil { install() }
        window?.isHidden = !show
    }

    /// The app's theme with the cached config's branding (before the first open in a launch, the
    /// one kept from the last config): called when `Pintiv.theme` is set and on each open, so the button takes
    /// a new Branding on the next open.
    func applyTheme() {
        guard let window, let controller = window.rootViewController as? FloatingButtonViewController else { return }
        let theme = PintivBranding.current()
        controller.apply(theme: theme)
        window.applyPintivAppearance(theme)
    }

    private func install() {
        guard let scene = PintivCapture.preferredScene() else {
            // No foreground scene yet (for example called before the first scene connected):
            // try again when one becomes active.
            guard sceneObserver == nil else { return }
            sceneObserver = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification,
                                                                   object: nil, queue: .main) { _ in
                PintivFailSafe.onMain(.button) {
                    FloatingButtonController.shared.removeSceneObserver()
                    FloatingButtonController.shared.refresh()
                }
            }
            return
        }
        removeSceneObserver()
        disconnectObserver = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification,
                                                                    object: scene, queue: .main) { _ in
            PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
        }
        let window = PintivPassThroughWindow(windowScene: scene)
        window.pintivPart = .button
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        let theme = PintivBranding.current()
        let controller = FloatingButtonViewController(theme: theme)
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        window.isHidden = true
        self.window = window
    }

    private func removeSceneObserver() {
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
        sceneObserver = nil
    }

    private func tearDown() {
        removeSceneObserver()
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
        disconnectObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }
}

/// A window that only takes touches on its own controls; everything else reaches the app. Every
/// event it delivers runs inside `PintivFailSafe` (as `pintivPart`): an exception raised while
/// pintiv's controls handle it stays inside pintiv.
final class PintivPassThroughWindow: UIWindow {
    /// The SDK part this window shows, for a caught error's report.
    var pintivPart: DiagnosticsPart = .other

    override func sendEvent(_ event: UIEvent) {
        PintivFailSafe.run(pintivPart) { super.sendEvent(event) }
    }

    /// Branding's forced style: while it is `.light` or `.dark`, the window keeps it even if
    /// something sets every window's style; `.unspecified` lets the window follow the app.
    var pintivForcedStyle: UIUserInterfaceStyle = .unspecified {
        didSet { super.overrideUserInterfaceStyle = pintivForcedStyle }
    }

    override var overrideUserInterfaceStyle: UIUserInterfaceStyle {
        get { super.overrideUserInterfaceStyle }
        set { super.overrideUserInterfaceStyle = pintivForcedStyle == .unspecified ? newValue : pintivForcedStyle }
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

class FloatingButtonViewController: UIViewController {
    let button = FloatingFeedbackButton(type: .custom)
    /// The wide shadow behind the button's fill (the button's own layer carries the tight one).
    private let ambientShadow = CALayer()
    /// The white pin mark.
    private let mark = CAShapeLayer()
    private(set) var theme: PintivTheme
    /// The button's center as a fraction of the safe area, so it keeps its edge across rotation.
    private var relativeCenter: CGPoint
    private let allowsDragging: Bool
    private var isDragging = false
    /// The large content viewer: a long press with the largest text sizes shows the button's name.
    let largeContentViewer = UILargeContentViewerInteraction()

    /// `relativeCenter`: where the button starts, as a fraction of the safe area (snapped to the
    /// nearest edge). The pick-a-screen pin reuses this look with its own placement and dragging.
    init(theme: PintivTheme, relativeCenter: CGPoint = CGPoint(x: 1, y: 0.7), allowsDragging: Bool = true) {
        self.theme = theme
        self.relativeCenter = relativeCenter
        self.allowsDragging = allowsDragging
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let size = FloatingButtonGeometry.size
        let radius = FloatingButtonGeometry.cornerRadius
        button.frame = CGRect(x: 0, y: 0, width: size, height: size)
        button.layer.cornerRadius = radius
        button.layer.cornerCurve = .continuous
        // The design's two shadows (Material 3 elevation level 3): a tight one on the button, a wide soft one on a
        // layer behind its fill.
        let shadowPath = UIBezierPath(roundedRect: button.bounds, cornerRadius: radius).cgPath
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.3
        button.layer.shadowRadius = 1.5
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.layer.shadowPath = shadowPath
        ambientShadow.frame = button.bounds
        ambientShadow.cornerRadius = radius
        ambientShadow.cornerCurve = .continuous
        ambientShadow.shadowColor = UIColor.black.cgColor
        ambientShadow.shadowOpacity = 0.15
        ambientShadow.shadowRadius = 4
        ambientShadow.shadowOffset = CGSize(width: 0, height: 4)
        ambientShadow.shadowPath = shadowPath
        button.layer.insertSublayer(ambientShadow, at: 0)
        // The pin mark, white with the bubble cut out (so the fill shows through).
        let markSize = FloatingButtonGeometry.markSize
        let markRect = CGRect(x: (size - markSize.width) / 2, y: (size - markSize.height) / 2,
                              width: markSize.width, height: markSize.height)
        mark.frame = button.bounds
        mark.path = PintivPinPath.path(in: markRect)
        mark.fillRule = .evenOdd
        button.layer.addSublayer(mark)
        button.showsLargeContentViewer = true
        button.largeContentTitle = PintivStrings.floatingButton
        button.addInteraction(largeContentViewer)
        button.accessibilityLabel = PintivStrings.floatingButton
        button.accessibilityHint = PintivStrings.floatingButtonHint
        button.accessibilityIdentifier = "pintiv.floatingButton"
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        if allowsDragging {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
            button.addGestureRecognizer(pan)
        }
        view.addSubview(button)
        apply(theme: theme)
    }

    func apply(theme: PintivTheme) {
        self.theme = theme
        guard isViewLoaded else { return }
        button.backgroundColor = theme.primary
        button.tintColor = theme.onPrimary
        applyLayerColors()
    }

    /// The layers' colors, resolved for the current appearance (layers don't follow dynamic colors).
    private func applyLayerColors() {
        let traits = button.traitCollection
        ambientShadow.backgroundColor = theme.primary.resolvedColor(with: traits).cgColor
        mark.fillColor = theme.onPrimary.resolvedColor(with: traits).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) ?? true {
            applyLayerColors()
        }
    }

    var safeArea: CGRect { view.bounds.inset(by: view.safeAreaInsets) }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutButton(in: safeArea)
    }

    /// Places the button in `area` on every layout pass (the pick-a-screen pin places its own).
    func layoutButton(in area: CGRect) {
        guard !isDragging else { return }
        let point = CGPoint(x: area.minX + relativeCenter.x * area.width, y: area.minY + relativeCenter.y * area.height)
        button.center = FloatingButtonGeometry.snappedCenter(for: point, in: area)
    }

    @objc private func tapped() { PintivFailSafe.run(.button) { didTap() } }

    /// The button was tapped: `Pintiv.open()`, except that the config's `buttons` never ask
    /// first for it: it always points at the screen the person is on (pin mode spreads from it).
    func didTap() {
        let origin = FeedbackOpenRequest.screenFrame(of: button)
        FeedbackSession.shared.open(FeedbackOpenRequest(entry: .open, origin: origin, button: .floatingButton))
    }

    @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
        PintivFailSafe.run(.button) { drag(recognizer) }
    }

    private func drag(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isDragging = true
        case .changed:
            let translation = recognizer.translation(in: view)
            button.center = CGPoint(x: button.center.x + translation.x, y: button.center.y + translation.y)
            recognizer.setTranslation(.zero, in: view)
        case .ended, .cancelled, .failed:
            isDragging = false
            let area = safeArea
            let target = FloatingButtonGeometry.snappedCenter(for: button.center, in: area)
            if area.width > 0, area.height > 0 {
                relativeCenter = CGPoint(x: (target.x - area.minX) / area.width, y: (target.y - area.minY) / area.height)
            }
            if UIAccessibility.isReduceMotionEnabled {
                button.center = target
            } else {
                UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.button.center = target
                }
            }
        default:
            break
        }
    }
}

/// The floating button: dims slightly while pressed (its look is drawn in layers, so UIKit's
/// highlight doesn't show on its own).
final class FloatingFeedbackButton: UIButton {
    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.85 : 1 }
    }
}
