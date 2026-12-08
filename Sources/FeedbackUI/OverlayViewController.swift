import Combine
import FeedbackCore
import FeedbackNetwork
import UIKit

/// pintiv's overlay: its own window above the app, excluded from capture, so the app underneath
/// stays exactly as it was.
final class PintivOverlayWindow: UIWindow {
    /// Above the app's alerts: the overlay and the chooser's sheet.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)

    init(scene: UIWindowScene?) {
        if let scene {
            super.init(windowScene: scene)
        } else {
            super.init(frame: UIScreen.main.bounds)
        }
        windowLevel = Self.level
        backgroundColor = .clear
        pintivExcludedFromCapture = true
        accessibilityIdentifier = "pintiv.overlay"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
protocol OverlayViewControllerDelegate: AnyObject {
    func overlayDidCancel()
    func overlayDidChooseNoScreenshot()
    func overlayDidPlacePin()
    /// The pin was placed, moved or removed (nil).
    func overlayPinDidChange(_ position: CGPoint?)
    /// A pins call answered `403 feature_off`: pins are off from here.
    func overlayPinsDidTurnOff()
    /// The drawing's Next: the comment sheet opens (with the marks, and no pin needed).
    func overlayDidTapDrawingNext()
    /// A drag (or VoiceOver's "Scroll the app first") left the frozen screen (114:4571): the
    /// overlay closes and "Go to the screen" opens, its pin flying from `origin` (where the finger
    /// lifted, in the screen's coordinate space; nil: it fades in).
    func overlayDidLeaveToScroll(from origin: CGRect?)
}

/// Feedback mode (state 2) and the pin (state 3), and the text-only sheet.
///
/// The screenshot canvas, the pin and the buttons are UIKit (precise gestures and hit-testing on
/// iOS 15); the sheet's content is SwiftUI.
final class OverlayViewController: UIViewController, UIGestureRecognizerDelegate {
    enum Mode: Equatable {
        case capturing, screenshot, textOnly
    }

    weak var delegate: OverlayViewControllerDelegate?

    let theme: PintivTheme
    /// The config's `display` (tint and border); nil without one (the theme's dim, and the border).
    let display: DisplayConfig?
    /// The orientation the screenshot was taken in; the overlay keeps it.
    let capturedOrientation: UIInterfaceOrientation

    private(set) var mode: Mode = .capturing
    private(set) var pin = PinModel()
    /// How far the canvas is moved up so the pin stays above the sheet.
    private(set) var sheetShift: CGFloat = 0
    private(set) var isSheetUp = false

    let canvasContainer = UIView()
    let canvas = PinCanvasView()
    let pinView: PinView
    let sheet: SheetContainerView
    private let cancelButton = WideTapButton(type: .system)
    /// The pintiv border around the screen while the frozen screenshot shows (frame 6b).
    let borderView: ScreenBorderView
    /// The magnifier while the pin is dragged (frame 7).
    let magnifier: PinMagnifierView
    /// Down from the first touch on the screenshot to its release: the controls fade meanwhile.
    private let touchDown = UILongPressGestureRecognizer()
    private(set) var areControlsFaded = false
    private let pill = PillView()
    /// "Tap or drag to move the pin", above the lowered sheet's bar (frame 8).
    let movePinHint = PillView()
    /// Drags the sheet down by its handle to lower it, and the lowered bar up to restore it.
    private let sheetPan = UIPanGestureRecognizer()
    /// How far the sheet follows a drag on its handle (down from where it sits; up a little when
    /// lowered).
    private(set) var sheetDragOffset: CGFloat = 0
    /// "Discard this feedback?" while it is asked.
    private(set) var discardAlert: UIAlertController?
    private let canvasAccessibility = CanvasAccessibilityElementView()
    private let tap = UITapGestureRecognizer()
    private let pinPan = UIPanGestureRecognizer()
    private let pinLongPress = UILongPressGestureRecognizer()
    /// Pin mode before a pin drops: a drag past the touch slop leaves the frozen screen (114:4571).
    let scrollPan = UIPanGestureRecognizer()
    /// The drag that leaves pin mode is under way (the tint and border fading).
    private(set) var isLeavingToScroll = false
    /// The tour's T2 ("Tap the spot your feedback is about…") in the hint pill's place, and T3
    /// ("Drag the pin to move it…") near the pin.
    private(set) var tapTip: TourTipView?
    private(set) var adjustTip: TourTipView?
    /// T2 waits for pinHere's spread to settle (it takes the prompt's place).
    private var wantsTapTip = false
    /// pinHere's button, for T2's pointer (nil: T2 sits in the hint pill's place).
    fileprivate var tapTipAnchor: CGRect?
    private var adjustTipObservers: Set<AnyCancellable> = []
    /// The tour. A seam for tests.
    var tour: @MainActor () -> TourCoordinator = { TourCoordinator.shared }
    private var dragTipOffset: CGPoint = .zero
    private var lastLaidOutSize: CGSize = .zero
    /// Pin mode with pins on: nil with pins off (0.2.0's pin mode, unchanged).
    private(set) var pinsMode: PinsModeController?
    /// Pin mode's drawing tools (`features.drawing`): nil while off (pin mode as before).
    private(set) var drawing: DrawingModeController?
    /// `pinHere`'s prompt, pointing at the app's button (section 112:4369).
    let pinHerePrompt = PinHerePromptView()
    /// `pinHere`: the app's button in the overlay's coordinates (nil: none given), while the
    /// spread runs or its prompt shows.
    private(set) var pinHereAnchor: CGRect?
    /// `pinHere`'s state: nil when pin mode opened another way.
    private(set) var pinHereStage: PinHereStage?
    /// Reduce Motion, read when the spread starts. A seam for tests.
    var reduceMotion: () -> Bool = { PintivMotion.reduceMotion }

    /// The composer in the sheet (from state 3 on), and what the overlay follows of it.
    private(set) var composer: ComposerModel?
    private var composerObservers: Set<AnyCancellable> = []
    /// The sheet content's natural height, as SwiftUI reports it.
    private(set) var sheetContentHeight: CGFloat = 0
    /// How much of the overlay the keyboard covers.
    private(set) var keyboardOverlap: CGFloat = 0
    private var keyboardObservers: [NSObjectProtocol] = []
    private weak var review: ScreenshotReviewViewController?
    private weak var backgroundTap: UITapGestureRecognizer?
    /// Covers the overlay while the scene is leaving the foreground (the app-switcher snapshot).
    let privacyCover: UIView = {
        let cover = UIView()
        cover.backgroundColor = .systemBackground
        cover.isAccessibilityElement = false
        cover.accessibilityIdentifier = "pintiv.privacyCover"
        return cover
    }()

    /// The strip's small text (the stepper, the markers): 13 pt semibold with 12 pt side padding,
    /// its text growing up to xLarge.
    static let compactPadding: CGFloat = 12
    static let compactMaximumSize: UIContentSizeCategory = .extraLarge

    /// `pointSize`: a smaller size (never larger than the text-size setting gives).
    static func compactFont(compatibleWith traits: UITraitCollection?, pointSize: CGFloat? = nil) -> UIFont {
        // Capped at xLarge even when the traits don't carry the view's own cap.
        var category = traits?.preferredContentSizeCategory ?? .large
        if category == .unspecified { category = .large }
        if category > compactMaximumSize { category = compactMaximumSize }
        let full = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .systemFont(ofSize: 13, weight: .semibold),
                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        guard let pointSize, pointSize < full.pointSize else { return full }
        return .systemFont(ofSize: pointSize, weight: .semibold)
    }

    /// The model whose camera cutout and display corners the top strip and the border are laid
    /// out against (`CutoutGeometry`, `DisplayCornerGeometry`). A seam for tests.
    var cutoutModel: String? = CutoutGeometry.currentModel
    /// The top strip as last laid out (× and the filter button). For tests.
    private(set) var topStrip: TopStripGeometry.Layout?

    static func compactTitle(_ title: String, font: UIFont) -> AttributedString {
        var container = AttributeContainer()
        container.font = font
        return AttributedString(title, attributes: container)
    }

    /// The sheet's height before its content reports one.
    static let defaultSheetHeight: CGFloat = 320
    /// The widest the sheet gets (iPad, landscape); it stays centered.
    static let maxSheetWidth: CGFloat = 640
    static let pinMargin: CGFloat = 16

    init(theme: PintivTheme, display: DisplayConfig? = nil, orientation: UIInterfaceOrientation) {
        self.theme = theme
        self.display = display
        self.capturedOrientation = orientation
        self.pinView = PinView(color: theme.primary)
        self.borderView = ScreenBorderView(color: theme.primary)
        self.magnifier = PinMagnifierView(color: theme.primary)
        self.sheet = SheetContainerView(theme: theme)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: Orientation: the overlay keeps the screenshot's orientation.

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        Self.mask(for: capturedOrientation)
    }

    override var shouldAutorotate: Bool { false }

    static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .all
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: Status bar: hidden while the frozen screenshot shows, back on every exit (the window
    // goes, or the screenshot does).

    override var prefersStatusBarHidden: Bool { mode == .screenshot }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    /// The tint over the screenshot: the config's pintiv tint, or the theme's dim when the config
    /// gives no tint.
    var screenshotTint: UIColor {
        if let tint = display?.tint { return theme.primary.withAlphaComponent(CGFloat(tint)) }
        return UIColor.black.withAlphaComponent(theme.clampedDim)
    }

    /// Whether this app lets a view controller hide the status bar
    /// (`UIViewControllerBasedStatusBarAppearance`: true unless the app's Info.plist turns it off,
    /// as many React Native apps do). When it can't, the controls stay below it. Tests
    /// set it.
    var canHideStatusBar: Bool = OverlayViewController.appAllowsStatusBarHiding

    static let appAllowsStatusBarHiding: Bool = allowsStatusBarHiding(
        infoValue: Bundle.main.object(forInfoDictionaryKey: "UIViewControllerBasedStatusBarAppearance"))

    /// Reads the Info.plist value as UIKit does (`boolValue`, so `<string>NO</string>` counts as
    /// NO too); absent means YES.
    static func allowsStatusBarHiding(infoValue: Any?) -> Bool {
        if let number = infoValue as? NSNumber { return number.boolValue }
        if let string = infoValue as? NSString { return string.boolValue }
        return true
    }

    /// Whether × and "No screenshot" go in the status bar's strip: only when it really hides.
    var usesStatusBarStrip: Bool { mode == .screenshot && canHideStatusBar }

    /// Whether the border shows (the config's `display.border`; on without a config).
    var showsBorder: Bool { display?.border ?? true }

    /// Takes the keyboard focus from the app (its keyboard goes down while feedback is open; the
    /// session gives it back on Cancel).
    func takeFirstResponder() {
        _ = becomeFirstResponder()
    }

    // MARK: View

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        root.clipsToBounds = true
        root.accessibilityViewIsModal = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityExtraLarge

        canvasContainer.isHidden = true
        canvasContainer.addSubview(canvas)
        view.addSubview(canvasContainer)
        canvas.onViewportChange = { [weak self] in
            self?.layoutPin()
            self?.pinsMode?.relayout()
            self?.drawing?.viewportChanged()
        }
        canvas.onViewportSettled = { [weak self] in
            self?.updateShift(animated: !UIAccessibility.isReduceMotionEnabled)
        }

        canvasAccessibility.isAccessibilityElement = true
        canvasAccessibility.accessibilityLabel = PintivStrings.canvasLabel
        canvasAccessibility.accessibilityIdentifier = "pintiv.canvas"
        canvasAccessibility.accessibilityTraits = [.image]
        canvasAccessibility.isUserInteractionEnabled = false
        canvasAccessibility.onActivate = { [weak self] in self?.accessibilityPlaceAtCenter() ?? false }
        canvasAccessibility.isHidden = true
        view.addSubview(canvasAccessibility)

        borderView.isHidden = true
        view.addSubview(borderView)

        pinView.isHidden = true
        view.addSubview(pinView)
        view.addSubview(magnifier)

        pill.configure(text: PintivStrings.pill, theme: theme)
        pill.isHidden = true
        view.addSubview(pill)
        movePinHint.configure(text: ComposerSheetStrings.movePinHint, theme: theme)
        movePinHint.accessibilityIdentifier = "pintiv.movePinHint"
        movePinHint.isHidden = true
        view.addSubview(movePinHint)
        pinHerePrompt.configure(theme: theme)
        pinHerePrompt.isHidden = true
        view.addSubview(pinHerePrompt)

        configureButton(cancelButton, title: PintivStrings.cancel, hint: PintivStrings.cancelHint,
                        identifier: "pintiv.cancel", systemImage: "xmark", action: #selector(cancelTapped))
        cancelButton.isHidden = true
        view.addSubview(cancelButton)

        sheet.isHidden = true
        view.addSubview(sheet)
        sheetPan.addTarget(self, action: #selector(sheetPanned(_:)))
        sheetPan.maximumNumberOfTouches = 1
        sheetPan.delegate = self
        sheet.addGestureRecognizer(sheetPan)
        sheet.handle.onLower = { [weak self] in self?.lowerSheet() ?? false }
        sheet.handle.onExpand = { [weak self] in self?.restoreSheet() ?? false }

        tap.addTarget(self, action: #selector(canvasTapped(_:)))
        canvas.addGestureRecognizer(tap)
        pinPan.addTarget(self, action: #selector(pinPanned(_:)))
        pinPan.maximumNumberOfTouches = 1
        pinView.addGestureRecognizer(pinPan)
        pinLongPress.addTarget(self, action: #selector(pinLongPressed(_:)))
        pinLongPress.minimumPressDuration = 0.5
        pinView.addGestureRecognizer(pinLongPress)
        // A one-finger drag on the screenshot before a pin drops leaves pin mode to scroll. The
        // canvas's own pan (a zoomed-in screenshot) waits for it to fail: it fails at once unless
        // the drag can leave (`canLeaveToScroll`).
        scrollPan.addTarget(self, action: #selector(scrollPanned(_:)))
        scrollPan.maximumNumberOfTouches = 1
        scrollPan.delegate = self
        canvas.addGestureRecognizer(scrollPan)
        canvas.panGestureRecognizer.require(toFail: scrollPan)

        // A finger down on the screenshot or the pin (dropping or dragging it) fades the controls
        // until it lifts. It never takes the touch from the canvas or the pin.
        touchDown.minimumPressDuration = 0
        touchDown.cancelsTouchesInView = false
        touchDown.delaysTouchesBegan = false
        touchDown.delaysTouchesEnded = false
        touchDown.delegate = self
        touchDown.addTarget(self, action: #selector(touchDownChanged(_:)))
        view.addGestureRecognizer(touchDown)

        // A tap outside the sheet puts the keyboard away (text-only has no canvas to take it).
        let backgroundTap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        backgroundTap.cancelsTouchesInView = false
        backgroundTap.delegate = self
        view.addGestureRecognizer(backgroundTap)
        self.backgroundTap = backgroundTap

        observeKeyboard()
        updateAccessibility()
    }

    /// With `systemImage`, a 48 pt circular surface button showing only that icon (Cancel);
    /// without, a tonal button with the title (No screenshot): 40 pt tall inside a 48 pt touch
    /// target, wrapping at large text sizes.
    private func configureButton(_ button: UIButton, title: String, hint: String, identifier: String,
                                 systemImage: String? = nil, action: Selector) {
        var configuration = UIButton.Configuration.filled()
        if let systemImage {
            let symbol = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            let image = UIImage(systemName: systemImage, withConfiguration: symbol)
            configuration.image = image
            configuration.cornerStyle = .capsule
            configuration.baseBackgroundColor = theme.surface
            configuration.baseForegroundColor = theme.onSurface
            configuration.contentInsets = .zero
            button.layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
            button.layer.shadowOpacity = 0.2
            button.layer.shadowRadius = 4
            button.layer.shadowOffset = CGSize(width: 0, height: 2)
            // The icon has no text to grow: long-press shows it large at accessibility sizes.
            button.showsLargeContentViewer = true
            button.largeContentTitle = title
            button.largeContentImage = image
            button.scalesLargeContentImage = true
            button.addInteraction(UILargeContentViewerInteraction())
        } else {
            // Compact, to fit beside the Dynamic Island (frame 6b): 13 pt semibold, 12 pt side
            // padding, one line; the visual button is 36 pt tall, its background inset 4 pt top and
            // bottom so the touch target is 44 pt. The text stops growing at Dynamic Type's xLarge;
            // beyond it, a long press shows it in the large content viewer, as tab bars do.
            let touchInset: CGFloat = 4
            configuration.title = title
            configuration.baseBackgroundColor = theme.primaryContainer
            configuration.baseForegroundColor = theme.onPrimaryContainer
            configuration.cornerStyle = .fixed
            configuration.background.cornerRadius = 18
            configuration.background.backgroundInsets = NSDirectionalEdgeInsets(top: touchInset, leading: 0,
                                                                                bottom: touchInset, trailing: 0)
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 10 + touchInset, leading: Self.compactPadding,
                                                                  bottom: 10 + touchInset, trailing: Self.compactPadding)
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.titleAlignment = .center
            // The title's font is set with the title itself (`applyCompactTitle`), so a size
            // change (Dynamic Type, or fitting beside the cutout) always reaches the label.
            configuration.attributedTitle = Self.compactTitle(title, font: Self.compactFont(compatibleWith: nil))
            button.maximumContentSizeCategory = Self.compactMaximumSize
            button.showsLargeContentViewer = true
            button.largeContentTitle = title
            button.addInteraction(UILargeContentViewerInteraction())
        }
        button.configuration = configuration
        button.accessibilityLabel = title
        button.accessibilityHint = hint
        button.accessibilityIdentifier = identifier
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            cancelButton.setNeedsUpdateConfiguration()
            view.setNeedsLayout()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let safe = bounds.inset(by: view.safeAreaInsets)
        let sizeChanged = bounds.size != lastLaidOutSize
        lastLaidOutSize = bounds.size

        canvasContainer.transform = .identity
        canvasContainer.frame = bounds
        canvas.frame = canvasContainer.bounds
        canvasContainer.transform = CGAffineTransform(translationX: 0, y: -sheetShift)
        canvasAccessibility.frame = bounds

        borderView.frame = bounds
        let isPad = traitCollection.userInterfaceIdiom == .pad
        borderView.cornerRadius = ScreenBorderView.screenCornerRadius(model: cutoutModel, bounds: bounds,
                                                                      safeAreaInsets: view.safeAreaInsets, isPad: isPad)

        // The top strip: × and, with pins on, the filter button. In the status bar's strip while
        // it is hidden (feedback mode), beside the camera cutout's widest state; text-only keeps
        // the status bar (and an app that doesn't let view controllers hide it keeps it always),
        // so they go below it.
        let cutout = usesStatusBarStrip
            ? CutoutGeometry.cutout(model: cutoutModel, bounds: bounds, safeAreaTop: view.safeAreaInsets.top, isPad: isPad)
            : nil
        let strip = TopStripGeometry.layout(bounds: bounds, safeAreaInsets: view.safeAreaInsets, cutout: cutout,
                                            inStrip: usesStatusBarStrip, hasFilter: pinsMode != nil && mode == .screenshot)
        topStrip = strip
        cancelButton.frame = strip.close
        #if DEBUG
        layoutDebugIsland(cutout: cutout)
        #endif
        if let pinsMode, mode == .screenshot {
            // In this layout pass: the pins are laid out just below, no new pass needed.
            if sizeChanged { pinsMode.place(inLayoutPass: true) }
            cancelButton.frame = pinsMode.layout(bounds: bounds, safe: safe, strip: strip)
        }
        cancelButton.layer.shadowPath = UIBezierPath(ovalIn: cancelButton.bounds).cgPath
        drawing?.layout(bounds: bounds, safe: safe, obstacles: pinsMode?.obstacleRects ?? [])

        // The hint pill: centered horizontally, its center about two-thirds down the screen, kept
        // inside the safe area and below the buttons.
        let pillCenterFraction: CGFloat = 0.68
        let pillSize = pill.sizeThatFits(CGSize(width: max(0, safe.width - 48), height: .greatestFiniteMagnitude))
        var pillTopLimit = cancelButton.frame.maxY + 16
        if let pinsMode { pillTopLimit = max(cancelButton.frame.maxY, pinsMode.filterButton.frame.maxY) + 16 }
        let pillBottomLimit = safe.maxY - 16 - pillSize.height
        let pillY = max(pillTopLimit, min(pillBottomLimit, (bounds.height * pillCenterFraction - pillSize.height / 2).rounded()))
        pill.frame = CGRect(x: (bounds.midX - pillSize.width / 2).rounded(), y: pillY,
                            width: pillSize.width, height: pillSize.height)

        layoutPinHerePrompt(safe: safe)
        layoutTapTip(safe: safe)
        layoutSheet()
        if sizeChanged, pin.isPlaced {
            // A rotation or resize refits the image: work the shift out again for the new sizes.
            updateShift(animated: false)
        }
        layoutPin()
    }

    private func buttonSize(_ button: UIButton, maxWidth: CGFloat, minHeight: CGFloat = 44) -> CGSize {
        let fitted = button.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: min(maxWidth, max(44, ceil(fitted.width))), height: max(minHeight, ceil(fitted.height)))
    }

    /// The sheet's height: its content's, plus the grabber and the bottom inset, at most what is
    /// left above the keyboard (below the safe area's top); the content scrolls beyond that.
    var sheetHeight: CGFloat {
        let bounds = view.bounds
        let safe = view.safeAreaInsets
        let content = sheetContentHeight > 0 ? sheetContentHeight : Self.defaultSheetHeight
        let wanted = SheetContainerView.grabberArea + content + sheetBottomInset
        // With the keyboard up, a band stays above the sheet: a tap there puts the keyboard away.
        let available = bounds.height - keyboardOverlap - safe.top - (keyboardOverlap > 0 ? 40 : 8)
        return max(0, min(wanted, available)).rounded()
    }

    /// The home indicator's space, or none when the keyboard is up (the sheet sits on it).
    private var sheetBottomInset: CGFloat { keyboardOverlap > 0 ? 0 : view.safeAreaInsets.bottom }

    /// Where the sheet's top is when it is up (overlay coordinates).
    var sheetTop: CGFloat { view.bounds.height - keyboardOverlap - sheetHeight }

    private func layoutSheet() {
        let bounds = view.bounds
        let height = sheetHeight
        let width = min(bounds.width, Self.maxSheetWidth)
        let y = isSheetUp ? bounds.height - keyboardOverlap - height + sheetDragOffset : bounds.height
        sheet.bottomInset = sheetBottomInset
        sheet.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
        layoutMovePinHint()
    }

    /// The hint's room above the lowered bar (its height and the gap under it), kept clear for the
    /// pin; zero while it doesn't show.
    private var movePinHintRoom: CGFloat {
        isSheetLowered ? movePinHint.bounds.height + Self.movePinHintGap : 0
    }

    static let movePinHintGap: CGFloat = 12

    /// "Tap or drag to move the pin", centered just above the lowered bar.
    private func layoutMovePinHint() {
        let bounds = view.bounds
        let safe = bounds.inset(by: view.safeAreaInsets)
        let size = movePinHint.sizeThatFits(CGSize(width: max(0, safe.width - 48), height: .greatestFiniteMagnitude))
        movePinHint.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(),
                                   y: (sheet.frame.minY - Self.movePinHintGap - size.height).rounded(),
                                   width: size.width, height: size.height)
        movePinHint.isHidden = !(isSheetLowered && mode == .screenshot)
        layoutAdjustTip()
    }

    /// The canvas geometry in overlay coordinates, with the sheet shift.
    var geometry: CanvasGeometry {
        var geometry = canvas.geometry
        geometry.sheetShift = sheetShift
        return geometry
    }

    /// State 4: the whole composer is up; the pin shows in its thumbnail and, above the sheet, on
    /// the canvas (§A6).
    var isComposerExpanded: Bool { composer?.isExpanded ?? false }

    /// The sheet is lowered to its bar (frame 8): the pin can be moved again.
    var isSheetLowered: Bool { composer?.isLowered ?? false }

    /// Taps and drags move the pin: before the whole composer is up (state 3), or with the sheet
    /// lowered.
    var canMovePin: Bool { !isComposerExpanded || isSheetLowered }

    private func layoutPin() {
        pinView.isUserInteractionEnabled = canMovePin
        guard let position = pin.position, mode == .screenshot else {
            pinView.isHidden = true
            return
        }
        pinView.isHidden = false
        let tip = geometry.overlayPoint(forNormalized: position)
        pinView.placeTip(at: tip)
        pinView.accessibilityValue = PintivStrings.pinValue(position)
        if !magnifier.isHidden { showMagnifier(tip: tip) }
        layoutAdjustTip()
    }

    /// The magnifier over `tip`: it follows the image (and the sheet's shift) with the pin.
    private func showMagnifier(tip: CGPoint) {
        let imageFrame = canvas.imageView.convert(canvas.imageView.bounds, to: view)
        let area = view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top, left: view.safeAreaInsets.left,
                                                      bottom: 0, right: view.safeAreaInsets.right))
        magnifier.show(image: canvas.imageView.image, imageFrame: imageFrame, tip: tip,
                       center: MagnifierGeometry.center(forTip: tip, in: area))
        view.bringSubviewToFront(magnifier)
    }

    private func hideMagnifier() {
        magnifier.hide()
    }

    // MARK: Controls fade while a finger is down

    @objc private func touchDownChanged(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // A pin may drop (a tap) or a drag start (on the pin): the generator wakes now.
            if recognizer.view.map({ pinView.frame.contains(recognizer.location(in: $0)) }) == true {
                Haptics.prepareForDrag()
            } else {
                Haptics.prepareForPinDrop()
            }
            setControlsFaded(true)
        case .ended, .cancelled, .failed: setControlsFaded(false)
        default: break
        }
    }

    /// Fades ×, the filter button and the hint pill while a finger is down on the screenshot.
    func setControlsFaded(_ faded: Bool) {
        // Leaving to scroll: everything is fading out for good.
        guard !isLeavingToScroll else { return }
        let faded = faded && mode == .screenshot
        guard faded != areControlsFaded else { return }
        areControlsFaded = faded
        let alpha: CGFloat = faded ? 0 : 1
        let changes = {
            self.cancelButton.alpha = alpha
            self.pill.alpha = alpha
            self.pinsMode?.setControlsAlpha(alpha)
            self.drawing?.setControlsAlpha(alpha)
            self.tapTip?.alpha = alpha
        }
        if UIAccessibility.isReduceMotionEnabled {
            changes()
        } else {
            UIView.animate(withDuration: faded ? 0.12 : 0.2, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        }
    }

    // MARK: States

    func showScreenshot(_ image: UIImage, pixelSize: CGSize) {
        loadViewIfNeeded()
        mode = .screenshot
        view.backgroundColor = .black
        canvas.setImage(image, pixelSize: pixelSize, tint: screenshotTint)
        canvasContainer.isHidden = false
        borderView.isHidden = !showsBorder
        canvasAccessibility.isHidden = false
        cancelButton.isHidden = false
        pill.isHidden = false
        pin.remove()
        sheetShift = 0
        setSheet(up: false, animated: false)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        updateAccessibility()
        setNeedsStatusBarAppearanceUpdate()
        UIAccessibility.post(notification: .screenChanged, argument: canvasAccessibility)
    }

    func showTextOnly() {
        loadViewIfNeeded()
        endPinsMode()
        endDrawing()
        endPinHere()
        endTourTips()
        mode = .textOnly
        releaseScreenshot()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        canvasContainer.isHidden = true
        canvasAccessibility.isHidden = true
        pill.isHidden = true
        pinView.isHidden = true
        borderView.isHidden = true
        setControlsFaded(false)
        cancelButton.isHidden = false
        setSheet(up: true, animated: !UIAccessibility.isReduceMotionEnabled)
        view.setNeedsLayout()
        updateAccessibility()
        setNeedsStatusBarAppearanceUpdate()
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
    }

    /// Hides the screenshot (and the pin) while the scene is leaving the foreground, so the system's
    /// app-switcher snapshot never holds it.
    func setScreenshotCovered(_ covered: Bool) {
        guard isViewLoaded else { return }
        // The thumbnail, the review and a restored draft show the screenshot too: an opaque cover
        // goes over the whole overlay window (above any presented review) until the scene is back.
        if covered {
            let host: UIView = view.window ?? view
            privacyCover.frame = host.bounds
            privacyCover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(privacyCover)
            host.bringSubviewToFront(privacyCover)
        } else {
            privacyCover.removeFromSuperview()
        }
        let hidden = covered || mode != .screenshot
        canvasContainer.isHidden = hidden
        borderView.isHidden = hidden || !showsBorder
        if hidden { hideMagnifier() }
        pinView.isHidden = hidden || !pin.isPlaced
        if !hidden { layoutPin() }
    }

    /// Frees the screenshot at once (Cancel, or "No screenshot").
    func releaseScreenshot() {
        canvas.setImage(nil, pixelSize: .zero, tint: .clear)
        hideMagnifier()
        borderView.isHidden = true
        pin.remove()
        sheetShift = 0
        if mode == .screenshot || mode == .capturing {
            pinView.isHidden = true
        }
    }

    /// The overlay is closing: the composer and its sheet go.
    func tearDown() {
        if let alert = discardAlert {
            discardAlert = nil
            if alert.presentingViewController != nil { alert.dismiss(animated: false) }
        }
        endPinsMode()
        endDrawing()
        endPinHere()
        endTourTips()
        isLeavingToScroll = false
        releaseScreenshot()
        review?.dismiss(animated: false)
        composerObservers = []
        composer = nil
        sheet.removeContent()
        stopObservingKeyboard()
    }

    @objc private func backgroundTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, keyboardOverlap > 0 else { return }
        view.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === touchDown {
            // Only a finger on the screenshot or the pin, never on a control or the sheet.
            guard mode == .screenshot, canMovePin, !(touch.view is UIControl) else { return false }
            if isSheetUp, touch.location(in: view).y >= sheetTop { return false }
            return touch.view === pinView || touch.view?.isDescendant(of: canvasContainer) == true
        }
        if gestureRecognizer === sheetPan {
            // The lowered bar drags up anywhere; the full sheet drags down by its handle only (its
            // content scrolls).
            guard canLowerOrRestore else { return false }
            if isSheetLowered { return true }
            return touch.location(in: sheet).y <= SheetContainerView.grabberArea + 8
        }
        guard gestureRecognizer === backgroundTap else { return true }
        // Only touches outside the sheet (the sheet's own controls keep theirs).
        return !(isSheetUp && touch.location(in: view).y >= sheetTop)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === scrollPan { return canLeaveToScroll }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === backgroundTap || gestureRecognizer === touchDown || other === touchDown
    }

    // MARK: Actions

    @objc private func cancelTapped() { requestCancel() }

    /// VoiceOver's escape gesture steps back: with pins on, it closes the filters sheet or the
    /// thread popover first; from sign-in to the composer, after a failure it is Close (the draft
    /// is kept), otherwise Cancel.
    override func accessibilityPerformEscape() -> Bool {
        if let pinsMode, pinsMode.handleEscape() { return true }
        if let drawing, drawing.handleEscape() { return true }
        if isSheetLowered { return restoreSheet() }
        if let composer {
            if composer.screen == .signIn {
                composer.signIn?.notNow()
                return true
            }
            if composer.stage == .failure {
                composer.closeKeepingDraft()
                return true
            }
            if composer.isSending || composer.isFinished { return false }
        }
        requestCancel()
        return true
    }

    @objc private func canvasTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        canvasTap(at: recognizer.location(in: view))
    }

    /// A tap on the screenshot at `point` (overlay coordinates). The tap recognizer's handler, and
    /// a seam for tests.
    func canvasTap(at point: CGPoint) {
        guard mode == .screenshot else { return }
        // A tap on the sheet's area belongs to the sheet.
        if isSheetUp, point.y >= sheetTop { return }
        // pinHere: the prompt hides on the first tap (this tap drops the pin, as any other).
        hidePinHerePrompt()
        // Pins on: a tap outside an open thread closes it (and drops nothing).
        if let pinsMode, pinsMode.handleCanvasTap() { return }
        // State 4: the pin is in the thumbnail; a tap above the sheet only puts the keyboard away.
        // Lowered (frame 8), a tap moves the pin there.
        if !canMovePin {
            view.endEditing(true)
            return
        }
        guard let normalized = geometry.normalizedPoint(forOverlayPoint: point) else { return }
        placeOrMove(to: normalized)
    }

    /// Places the pin (state 3) or moves it there. The entry point of taps and accessibility.
    func placeOrMove(to normalized: CGPoint) {
        guard mode == .screenshot else { return }
        let isNew = pin.place(at: normalized)
        let animate = !UIAccessibility.isReduceMotionEnabled
        delegate?.overlayPinDidChange(pin.position)
        if isNew {
            // pinHere: the prompt goes once a pin drops, whichever way (a tap, VoiceOver).
            hidePinHerePrompt()
            // T2 asked for this tap: done (T3 shows once the comment box opens).
            if tapTip != nil {
                removeTapTip()
                tour().done(.tap)
            }
            // The session puts the composer in the sheet first, so the sheet rises with it.
            delegate?.overlayDidPlacePin()
            layoutPin()
            if animate { pinView.pintivDrop() }
            setSheet(up: true, animated: animate)
            updateShift(animated: animate)
            Haptics.pinDropped()
            UIAccessibility.post(notification: .announcement, argument: PintivStrings.pinPlacedAnnouncement)
        } else {
            updateShift(animated: animate)
            if animate {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.layoutPin()
                }
            } else {
                layoutPin()
            }
            if isSheetLowered {
                // Moved with the sheet lowered: the pin drops again.
                Haptics.pinDropped()
                composer?.pinMovedBeforeSend()
            }
        }
        updateAccessibility()
    }

    /// Removes the pin and lowers the sheet: back to feedback mode (state 2).
    func removePin() {
        // Not while the sheet is lowered: the pin is being moved, and the composer stays.
        guard pin.isPlaced, !isComposerExpanded, !isSheetLowered else { return }
        pin.remove()
        delegate?.overlayPinDidChange(nil)
        view.endEditing(true)
        let animate = !UIAccessibility.isReduceMotionEnabled
        pinView.isHidden = true
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        UIAccessibility.post(notification: .announcement, argument: PintivStrings.pinRemovedAnnouncement)
        updateAccessibility()
    }

    @objc private func pinPanned(_ recognizer: UIPanGestureRecognizer) {
        guard mode == .screenshot, pin.isPlaced else { return }
        let location = recognizer.location(in: view)
        guard canMovePin else {
            // Not movable now (the whole composer is up): a drag does nothing.
            if !magnifier.isHidden { hideMagnifier() }
            return
        }
        switch recognizer.state {
        case .began:
            let tip = geometry.overlayPoint(forNormalized: pin.position ?? .zero)
            dragTipOffset = CGPoint(x: location.x - tip.x, y: location.y - tip.y)
            beginPinDrag()
        case .changed:
            dragPin(toTip: CGPoint(x: location.x - dragTipOffset.x, y: location.y - dragTipOffset.y))
        case .ended, .cancelled, .failed:
            endPinDrag()
        default:
            break
        }
    }

    /// One step of a pin drag: the tip follows the finger. Dragged toward the sheet, the image
    /// moves up (up to the sheet's height) so the pin can reach the part of the image the sheet
    /// covered, and stays above the sheet.
    func dragPin(toTip tip: CGPoint) {
        guard mode == .screenshot, pin.isPlaced,
              let normalized = geometry.clampedNormalizedPoint(forOverlayPoint: tip) else { return }
        pin.move(to: normalized)
        updateShift(animated: false)
    }

    /// A pin drag starts: the magnifier shows over the tip.
    func beginPinDrag() {
        guard mode == .screenshot, let position = pin.position else { return }
        adjustTipStepDone()
        Haptics.dragStarted()
        showMagnifier(tip: geometry.overlayPoint(forNormalized: position))
    }

    /// The pin is released: the magnifier hides and the image settles above the sheet.
    func endPinDrag() {
        hideMagnifier()
        updateShift(animated: !UIAccessibility.isReduceMotionEnabled)
        delegate?.overlayPinDidChange(pin.position)
        if isSheetLowered { composer?.pinMovedBeforeSend() }
        updateAccessibility()
        UIAccessibility.post(notification: .layoutChanged, argument: pinView)
    }

    @objc private func pinLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let removable = pin.isPlaced && !isComposerExpanded && !isSheetLowered
        removePin()
        // The long press's "remove pin" haptic (impact, light).
        if removable { Haptics.pinRemoved() }
    }

    // MARK: Sheet and shift

    private func setSheet(up: Bool, animated: Bool) {
        let wasUp = isSheetUp
        isSheetUp = up
        if up {
            sheet.isHidden = false
        }
        // Pins on (frame 3): no hint pill; the pins and the stepper take its place. Nor while
        // the drawing tools are open.
        pill.isHidden = mode != .screenshot || up || pinsMode != nil || drawing?.isOpen == true || tapTip != nil
        // While the person's own pin and the composer are up, the other pins hide.
        pinsMode?.setSuppressed(mode != .screenshot || up)
        drawing?.setSheetUp(mode != .screenshot || up)
        guard wasUp != up || sheet.frame.isEmpty else { return }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutSheet()
            } completion: { _ in
                if !self.isSheetUp { self.sheet.isHidden = true }
            }
        } else {
            layoutSheet()
            if !up { sheet.isHidden = true }
        }
    }

    fileprivate func setSheetUpForComposer() {
        setSheet(up: true, animated: !UIAccessibility.isReduceMotionEnabled)
        view.setNeedsLayout()
    }

    /// Moves the canvas up just enough for the pin to stay visible above the sheet (and above the
    /// lowered bar's hint), with the whole composer up too (§A6).
    func updateShift(animated: Bool) {
        guard let position = pin.position, isSheetUp, mode == .screenshot else {
            sheetShift = 0
            applyShift(animated: animated)
            return
        }
        var unshifted = geometry
        unshifted.sheetShift = 0
        let tipY = unshifted.overlayPoint(forNormalized: position).y
        sheetShift = CanvasGeometry.sheetShift(forUnshiftedTipY: tipY, viewportHeight: view.bounds.height,
                                               sheetHeight: view.bounds.height - sheetTop + movePinHintRoom,
                                               margin: Self.pinMargin)
        applyShift(animated: animated)
    }

    private func applyShift(animated: Bool) {
        let changes = {
            self.canvasContainer.transform = CGAffineTransform(translationX: 0, y: -self.sheetShift)
            self.layoutPin()
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        } else {
            changes()
        }
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        canvasAccessibility.isHidden = mode != .screenshot || !canMovePin
        sheet.handle.configure(canLower: canLowerSheet, isLowered: isSheetLowered)
        let hasPin = pin.isPlaced
        canvasAccessibility.accessibilityHint = hasPin ? PintivStrings.canvasHintPinned : PintivStrings.canvasHintNoPin
        canvasAccessibility.accessibilityValue = pin.position.map(PintivStrings.pinValue)
        let actions = accessibilityActions()
        canvasAccessibility.accessibilityCustomActions = actions
        pinView.accessibilityCustomActions = actions
        cancelButton.accessibilityLabel = PintivStrings.cancel
    }

    private func accessibilityActions() -> [UIAccessibilityCustomAction] {
        guard mode == .screenshot, canMovePin else { return [] }
        guard pin.isPlaced else {
            var actions = [UIAccessibilityCustomAction(name: PintivStrings.placePinAtCenter) { [weak self] _ in
                self?.accessibilityPlaceAtCenter() ?? false
            }]
            if canLeaveToScroll {
                actions.append(UIAccessibilityCustomAction(name: PintivStrings.scrollAppFirst) { [weak self] _ in
                    self?.accessibilityLeaveToScroll() ?? false
                })
            }
            return actions
        }
        let step = PinModel.accessibilityStep
        let moves: [(String, CGFloat, CGFloat)] = [
            (PintivStrings.moveUp, 0, -step), (PintivStrings.moveDown, 0, step),
            (PintivStrings.moveLeft, -step, 0), (PintivStrings.moveRight, step, 0),
        ]
        var actions = moves.map { name, dx, dy in
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.accessibilityNudge(dx: dx, dy: dy) ?? false
            }
        }
        if !isSheetLowered {
            actions.append(UIAccessibilityCustomAction(name: PintivStrings.removePin) { [weak self] _ in
                self?.removePin()
                return true
            })
        }
        return actions
    }

    @discardableResult
    func accessibilityPlaceAtCenter() -> Bool {
        guard mode == .screenshot else { return false }
        if !pin.isPlaced {
            placeOrMove(to: CGPoint(x: 0.5, y: 0.5))
        }
        return true
    }

    @discardableResult
    func accessibilityNudge(dx: CGFloat, dy: CGFloat) -> Bool {
        guard mode == .screenshot, let position = pin.position else { return false }
        placeOrMove(to: CGPoint(x: position.x + dx, y: position.y + dy))
        if let value = pin.position.map(PintivStrings.pinValue) {
            UIAccessibility.post(notification: .announcement, argument: value)
        }
        return true
    }
}

// MARK: Pins on

extension OverlayViewController {
    /// Pin mode shows the pins already left on this screen (feedback mode only).
    func startPinsMode(_ context: PinsModeController.Context) {
        loadViewIfNeeded()
        guard mode == .screenshot, pinsMode == nil else { return }
        let controller = PinsModeController(context: context, overlay: self)
        pinsMode = controller
        // Over the screenshot and its border, under the person's own pin, the controls and the sheet.
        view.insertSubview(controller.layer, belowSubview: pinView)
        pill.isHidden = true
        controller.setSuppressed(isSheetUp)
        controller.setControlsAlpha(areControlsFaded ? 0 : 1)
        controller.reload()
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// Pins go (text-only, or the overlay closes).
    func endPinsMode() {
        pinsMode?.tearDown()
        pinsMode = nil
    }

    /// A pins call answered `403 feature_off`: back to 0.2.0's pin mode, quietly. The pins and
    /// their controls go; the hint pill comes back (unless the sheet is up, as in 0.2.0); the
    /// person's own pin and the composer stay.
    func pinsFeatureTurnedOff() {
        guard pinsMode != nil else { return }
        endPinsMode()
        delegate?.overlayPinsDidTurnOff()
        pill.isHidden = mode != .screenshot || isSheetUp || tapTip != nil
        updateAccessibility()
        view.setNeedsLayout()
    }

    /// The pins' layout moved × (pins win) outside a full layout pass. The drawing's controls
    /// follow the pins too.
    func pinsModeCloseFrameDidChange(_ frame: CGRect) {
        if let drawing, let pinsMode {
            drawing.layout(bounds: view.bounds, safe: view.bounds.inset(by: view.safeAreaInsets),
                           obstacles: pinsMode.obstacleRects)
        }
        guard frame != cancelButton.frame else { return }
        cancelButton.frame = frame
        cancelButton.layer.shadowPath = UIBezierPath(ovalIn: cancelButton.bounds).cgPath
    }
}

// MARK: Drawing (features.drawing)

extension OverlayViewController {
    /// Pin mode shows the drawing tools, folded into the pencil (frame 1a). Feedback mode only.
    func startDrawing() {
        loadViewIfNeeded()
        guard mode == .screenshot, drawing == nil else { return }
        let controller = DrawingModeController(overlay: self)
        drawing = controller
        // The marks over the screenshot, inside its container (they move with the sheet's shift);
        // the controls over the pins, under the sheet.
        canvasContainer.addSubview(controller.canvasView)
        for control in [controller.colors, controller.toolbar, controller.nextButton] as [UIView] {
            view.insertSubview(control, belowSubview: sheet)
        }
        controller.setSheetUp(isSheetUp)
        controller.setControlsAlpha(areControlsFaded ? 0 : 1)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// The drawing goes (text-only, or the overlay closes).
    func endDrawing() {
        drawing?.tearDown()
        drawing = nil
    }

    /// The marks drawn so far (none without the tools).
    var drawingOutput: DrawingOutput { drawing?.output ?? .empty }

    /// The tools opened or folded: the other pins step aside while they are open, and the hint
    /// pill goes.
    func drawingToolsDidToggle(open: Bool) {
        pinsMode?.setSteppedAside(open)
        pill.isHidden = mode != .screenshot || isSheetUp || pinsMode != nil || open || tapTip != nil
        updateAccessibility()
        view.setNeedsLayout()
    }

    /// Next: the session puts the composer (with the marks) in the sheet, then it rises, as after
    /// a pin is dropped.
    func drawingDidTapNext() {
        guard mode == .screenshot, !isSheetUp, !isComposerExpanded else { return }
        delegate?.overlayDidTapDrawingNext()
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: true, animated: animate)
        updateShift(animated: animate)
        updateAccessibility()
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
    }
}

// MARK: The composer (states 3 to 8 and 4b)

extension OverlayViewController {
    /// Puts the composer in the sheet (and keeps the sheet sized to it).
    func showComposer(_ model: ComposerModel) {
        loadViewIfNeeded()
        if composer !== model {
            composerObservers = []
            composer = model
            sheetContentHeight = 0
            model.$isExpanded.dropFirst().removeDuplicates().sink { [weak self] _ in
                // After the change is published (the model's value is set by then).
                DispatchQueue.main.async { self?.composerExpansionChanged() }
            }.store(in: &composerObservers)
            model.$screen.dropFirst().removeDuplicates().sink { [weak self] _ in
                DispatchQueue.main.async { self?.sheetScreenChanged() }
            }.store(in: &composerObservers)
            model.$isLowered.dropFirst().removeDuplicates().sink { [weak self] _ in
                DispatchQueue.main.async { self?.composerLoweringChanged() }
            }.store(in: &composerObservers)
            // What lowering needs (the stage, the screen, the screenshot) can change with any of
            // the model's values: the handle's VoiceOver actions follow.
            model.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshHandle() }
            }.store(in: &composerObservers)
        }
        let root = SheetRootView(model: model, theme: theme, onHeightChange: { [weak self] height in
            self?.sheetContentDidChange(height: height)
        }, onReview: { [weak self] in
            self?.presentReview()
        })
        sheet.show(root, in: self)
        sheet.isHidden = !isSheetUp
        view.setNeedsLayout()
        if isSheetUp, mode == .textOnly || model.isExpanded {
            UIAccessibility.post(notification: .screenChanged, argument: sheet)
        }
    }

    /// Raises the sheet (text-only, or a restored draft).
    func raiseSheet() {
        setSheetUpForComposer()
    }

    private func sheetContentDidChange(height: CGFloat) {
        guard height.isFinite, height > 0, abs(height - sheetContentHeight) > 0.5 else { return }
        sheetContentHeight = height
        let animate = !UIAccessibility.isReduceMotionEnabled
        relayoutSheet(animated: animate)
        if pin.isPlaced { updateShift(animated: animate) }
        refreshHandle()
    }

    private func relayoutSheet(animated: Bool) {
        guard isViewLoaded else { return }
        let changes = {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        if animated, view.window != nil {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        } else {
            changes()
        }
    }

    /// State 3 → 4: the pin shows in the thumbnail too, and stays above the taller sheet (§A6).
    private func composerExpansionChanged() {
        guard isViewLoaded else { return }
        let animate = !UIAccessibility.isReduceMotionEnabled
        updateShift(animated: animate)
        updateAccessibility()
        relayoutSheet(animated: animate)
    }

    private func sheetScreenChanged() {
        guard isViewLoaded else { return }
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
    }

    // MARK: The review (state 5)

    /// Opens the screenshot review from the thumbnail, full screen in the overlay.
    func presentReview() {
        guard let model = composer, let screenshot = model.screenshot, review == nil, presentedViewController == nil,
              !model.isSending, !model.isFinished, !model.isPreparingScreenshot else { return }
        view.endEditing(true)
        model.reviewOpened()
        let controller = ScreenshotReviewViewController(
            theme: theme, image: screenshot.baseImage, pin: model.pin, appMasks: screenshot.appMasks,
            customerMasks: screenshot.customerMasks,
            onAreaHidden: { [weak model] in model?.areaHidden() },
            onDone: { [weak self, weak model] masks in
                model?.applyReview(customerMasks: masks)
                self?.dismissReview()
            },
            onRemove: { [weak self, weak model] in
                self?.dismissReview()
                model?.removeScreenshot()
            },
            onCancel: { [weak self] in self?.dismissReview() })
        controller.modalPresentationStyle = .fullScreen
        if UIAccessibility.isReduceMotionEnabled { controller.modalTransitionStyle = .crossDissolve }
        review = controller
        present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func dismissReview() {
        guard let review else { return }
        review.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] in
            guard let self else { return }
            UIAccessibility.post(notification: .screenChanged, argument: self.sheet)
        }
        self.review = nil
    }

    var isShowingReview: Bool { review != nil }

    // MARK: The keyboard

    func observeKeyboard() {
        guard keyboardObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            keyboardObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo
                let frame = (info?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
                let hiding = note.name == UIResponder.keyboardWillHideNotification
                MainActor.assumeIsolated {
                    self?.keyboardWillChange(to: hiding ? nil : frame, duration: duration)
                }
            })
        }
    }

    func stopObservingKeyboard() {
        keyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyboardObservers = []
    }

    /// The sheet sits on the keyboard (and grows into the room above it).
    func keyboardWillChange(to screenFrame: CGRect?, duration: TimeInterval) {
        guard isViewLoaded, let window = view.window else { return }
        var overlap: CGFloat = 0
        if let screenFrame, !screenFrame.isEmpty {
            let inWindow = window.convert(screenFrame, from: window.screen.coordinateSpace)
            let local = view.convert(inWindow, from: window)
            overlap = max(0, view.bounds.maxY - local.minY)
            if !local.intersects(view.bounds) { overlap = 0 }
        }
        guard abs(overlap - keyboardOverlap) > 0.5 else { return }
        keyboardOverlap = overlap
        let changes = {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled || duration <= 0 {
            changes()
        } else {
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        }
    }
}

// MARK: Lowering the sheet (frame 8) and the discard question

/// What a drag on the sheet's handle (or the lowered bar) does when it ends.
enum SheetDragRule {
    enum Outcome: Equatable { case lower, restore, none }

    /// Down far enough (or flicked down) lowers the full sheet; up (or flicked up) restores the
    /// lowered one. Anything else springs back.
    static func outcome(isLowered: Bool, translation: CGFloat, velocity: CGFloat) -> Outcome {
        guard translation.isFinite, velocity.isFinite else { return .none }
        if isLowered {
            return translation < -24 || (translation < -4 && velocity < -400) ? .restore : .none
        }
        return translation > 64 || (translation > 12 && velocity > 600) ? .lower : .none
    }

    /// How far the sheet follows the finger: freely down from the full sheet, a little (with
    /// resistance) up from the lowered bar.
    static func followOffset(isLowered: Bool, translation: CGFloat) -> CGFloat {
        guard translation.isFinite else { return 0 }
        if isLowered { return max(-24, min(0, translation / 3)) }
        return max(0, translation)
    }
}

extension OverlayViewController {
    /// The full sheet can be lowered now: the frozen screen shows (not text-only) and the
    /// composer is still being written.
    var canLowerSheet: Bool {
        guard mode == .screenshot, let composer, !composer.isLowered, review == nil else { return false }
        return composer.canLower
    }

    fileprivate var canLowerOrRestore: Bool { canLowerSheet || isSheetLowered }

    /// Lowers the sheet to its bar (the handle dragged down, or VoiceOver's "Lower").
    @discardableResult
    func lowerSheet() -> Bool {
        guard canLowerSheet, let composer else { return false }
        // The keyboard closes first, so the bar sits on the home indicator.
        view.endEditing(true)
        return composer.lower()
    }

    /// Back to the full sheet (Continue, a tap on the bar, a drag up, or VoiceOver's "Expand").
    @discardableResult
    func restoreSheet() -> Bool {
        composer?.restore() ?? false
    }

    @objc fileprivate func sheetPanned(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: view).y
        let lowered = isSheetLowered
        switch recognizer.state {
        case .began, .changed:
            sheetDragOffset = SheetDragRule.followOffset(isLowered: lowered, translation: translation)
            layoutSheetForDrag(animated: false)
        case .ended:
            let outcome = SheetDragRule.outcome(isLowered: lowered, translation: translation,
                                                velocity: recognizer.velocity(in: view).y)
            sheetDragOffset = 0
            switch outcome {
            case .lower: lowerSheet()
            case .restore: restoreSheet()
            case .none: break
            }
            layoutSheetForDrag(animated: !UIAccessibility.isReduceMotionEnabled)
        default:
            sheetDragOffset = 0
            layoutSheetForDrag(animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private func layoutSheetForDrag(animated: Bool) {
        let changes = {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        } else {
            changes()
        }
    }

    /// The composer was lowered or restored: the pin, the hint and the canvas follow.
    fileprivate func composerLoweringChanged() {
        guard isViewLoaded else { return }
        let animate = !UIAccessibility.isReduceMotionEnabled
        if isSheetLowered {
            view.endEditing(true)
            adjustTipStepDone()
        }
        layoutPin()
        updateAccessibility()
        relayoutSheetAndShift(animated: animate)
        if isSheetLowered {
            PintivAccessibility.announce(ComposerSheetStrings.loweredAnnouncement)
        } else {
            UIAccessibility.post(notification: .screenChanged, argument: sheet)
        }
    }

    fileprivate func relayoutSheetAndShift(animated: Bool) {
        let changes = {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        if animated, view.window != nil {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        } else {
            changes()
        }
        updateShift(animated: animated)
    }

    /// The handle's VoiceOver actions follow what the sheet can do now.
    fileprivate func refreshHandle() {
        guard isViewLoaded else { return }
        sheet.handle.configure(canLower: canLowerSheet, isLowered: isSheetLowered)
    }

    /// The strip's ×: with something typed, "Discard this feedback?" first; otherwise it closes
    /// as before.
    func requestCancel() {
        guard let composer, DiscardRule.asksFirst(comment: composer.comment, isSending: composer.isSending,
                                                  isFinished: composer.isFinished,
                                                  isUpvoting: composer.upvotingId != nil) else {
            delegate?.overlayDidCancel()
            return
        }
        if let alert = discardAlert {
            // Already asking. One that never showed (presenting failed) is dropped and asked again,
            // so × never goes dead.
            guard alert.presentingViewController == nil, !alert.isBeingPresented else { return }
            discardAlert = nil
        }
        view.endEditing(true)
        ComposerSheetEvents.emit(.discardAsked)
        let alert = UIAlertController(title: ComposerSheetStrings.discardTitle, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: ComposerSheetStrings.keepEditing, style: .cancel) { [weak self] _ in
            self?.resolveDiscard(false)
        })
        alert.addAction(UIAlertAction(title: ComposerSheetStrings.discard, style: .destructive) { [weak self] _ in
            self?.resolveDiscard(true)
        })
        alert.view.accessibilityIdentifier = "pintiv.discard"
        discardAlert = alert
        guard view.window != nil else { return }
        // Over anything the overlay already shows, so the question is never left unseen.
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// The answer to "Discard this feedback?": Discard closes (the draft dropped, as Cancel does);
    /// Keep editing goes back to the feedback as it was.
    func resolveDiscard(_ discard: Bool) {
        guard let alert = discardAlert else { return }
        discardAlert = nil
        if alert.presentingViewController != nil, !alert.isBeingDismissed { alert.dismiss(animated: false) }
        guard discard else { return }
        // Sent or upvoted while the question was up: nothing to discard; the sheet closes as it would.
        if let composer, !DiscardRule.canDiscard(isSending: composer.isSending, isFinished: composer.isFinished,
                                                 isUpvoting: composer.upvotingId != nil) { return }
        ComposerSheetEvents.emit(.discarded)
        delegate?.overlayDidCancel()
    }
}

/// The canvas's accessibility element: VoiceOver reads the screenshot as one image, and
/// double-tapping it places the pin in the center.
final class CanvasAccessibilityElementView: UIView {
    var onActivate: (() -> Bool)?

    override func accessibilityActivate() -> Bool { onActivate?() ?? false }
}

/// "Tap anywhere to leave feedback". Not interactive: taps go through to the screenshot.
final class PillView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.numberOfLines = 0
        label.textAlignment = .center
        label.lineBreakMode = .byWordWrapping
        label.adjustsFontForContentSizeCategory = true
        label.font = Self.mediumFont(.subheadline)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityIdentifier = "pintiv.pill"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(text: String, theme: PintivTheme) {
        label.text = text
        label.textColor = theme.onInverseSurface
        backgroundColor = theme.inverseSurface
        accessibilityLabel = text
    }

    /// The system font, medium, at the text style's Dynamic Type size (the design's pill label).
    private static func mediumFont(_ style: UIFont.TextStyle) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont.systemFont(ofSize: base.pointSize, weight: .medium))
    }

    private let padding = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let available = CGSize(width: max(0, size.width - padding.left - padding.right), height: size.height)
        let text = label.sizeThatFits(available)
        return CGSize(width: min(size.width, ceil(text.width) + padding.left + padding.right),
                      height: ceil(text.height) + padding.top + padding.bottom)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        superview?.setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height / 2, 24)
        label.frame = bounds.inset(by: padding)
    }
}

extension UIFont {
    /// The system font, semibold, at the text style's Dynamic Type size (so labels with
    /// `adjustsFontForContentSizeCategory` follow the setting).
    static func pintivSemibold(_ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        pintivSemiboldFont(style, compatibleWith: traits)
    }

    static func pintivSemiboldFont(_ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection?) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: traits)
    }
}

extension UIView {
    /// The pin's drop: a short fall and settle. Not called with Reduce Motion on.
    func pintivDrop() {
        let final = transform
        alpha = 0
        transform = final.translatedBy(x: 0, y: -24).scaledBy(x: 0.7, y: 0.7)
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.4,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 1
            self.transform = final
        }
    }
}

// MARK: pinHere's entry (section 112:4369)

/// Where `pinHere` is: its tint and border spreading from the button, then pin mode ready with
/// the prompt until the first tap.
enum PinHereStage: Equatable {
    case spreading
    case ready
}

extension OverlayViewController {
    /// `pinHere`: the frozen screen shows as it was, then pin mode's tint and border grow out of
    /// `origin`'s center (the app's button, in the screen's coordinate space; nil: the window's
    /// middle) as a circle clipped to the window, about 300 ms, decelerating, until they frame
    /// the whole screen; the strip's × (and pins' controls) fade in as it settles. With Reduce
    /// Motion, pin mode fades in instead. Then "Tap anywhere to leave feedback" points at the
    /// button (or sits in its usual place without one) until the first tap.
    func startPinHere(origin: CGRect?) {
        loadViewIfNeeded()
        guard mode == .screenshot else { return }
        view.layoutIfNeeded()
        pinHereStage = .spreading
        if let origin, let screen = view.window?.screen {
            let anchor = view.convert(origin, from: screen.coordinateSpace)
            pinHereAnchor = PickScreenFlight.isUsable(anchor) ? anchor : nil
        } else {
            pinHereAnchor = nil
        }
        pill.isHidden = true
        setPinHereControlsAlpha(0)
        let tint = canvas.tintView
        let border = borderView
        let finish: () -> Void = { [weak self] in self?.pinHereSettled(byTap: false) }
        if reduceMotion() {
            let pins = pinsMode?.layer
            tint.alpha = 0
            border.alpha = 0
            pins?.alpha = 0
            UIView.animate(withDuration: PinHereSpread.fadeDuration, delay: 0, options: [.curveEaseOut]) {
                tint.alpha = 1
                border.alpha = 1
                pins?.alpha = 1
            } completion: { _ in finish() }
            return
        }
        let bounds = view.bounds
        let center = pinHereAnchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let endRadius = PinHereSpread.endRadius(center: center, bounds: bounds)
        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        // The pins already left on this screen spread in with the tint.
        for target in [tint, border] + [pinsMode?.layer].compactMap({ $0 }) {
            let local = target.convert(center, from: view)
            let mask = CAShapeLayer()
            mask.frame = target.bounds
            let from = PinHereSpread.circle(center: local, radius: 0.5)
            let to = PinHereSpread.circle(center: local, radius: endRadius)
            mask.path = to
            let animation = CABasicAnimation(keyPath: "path")
            animation.fromValue = from
            animation.toValue = to
            animation.duration = PinHereSpread.duration * PintivMotion.slowdown
            animation.timingFunction = PinHereSpread.timing
            mask.add(animation, forKey: "spread")
            target.layer.mask = mask
        }
        CATransaction.commit()
    }

    /// The spread settled: masks off, the × fades in, the haptic plays, and the prompt shows.
    /// `byTap`: a tap cut the spread short (that tap drops the pin and plays its own haptic): it
    /// only finishes, with no haptic, prompt or announcement.
    private func pinHereSettled(byTap: Bool) {
        guard pinHereStage == .spreading else { return }
        pinHereStage = .ready
        canvas.tintView.layer.mask = nil
        borderView.layer.mask = nil
        pinsMode?.layer.layer.mask = nil
        canvas.tintView.alpha = 1
        borderView.alpha = 1
        pinsMode?.layer.alpha = 1
        let fade = { self.setPinHereControlsAlpha(1) }
        if reduceMotion() {
            fade()
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: fade)
        }
        guard !byTap else {
            wantsTapTip = false
            return
        }
        Haptics.pinModeReady()
        guard mode == .screenshot, !pin.isPlaced, !isSheetUp, !isLeavingToScroll else { return }
        if wantsTapTip {
            // T2 takes the prompt's place (pointing at the button, when there is one).
            wantsTapTip = false
            showTapTip()
            return
        }
        if pinHereAnchor != nil {
            pinHerePrompt.isHidden = false
            view.setNeedsLayout()
            view.layoutIfNeeded()
            UIAccessibility.post(notification: .screenChanged, argument: pinHerePrompt)
        } else {
            pill.isHidden = false
            UIAccessibility.post(notification: .screenChanged, argument: pill)
        }
    }

    private func setPinHereControlsAlpha(_ alpha: CGFloat) {
        cancelButton.alpha = alpha
        pinsMode?.setControlsAlpha(alpha)
        drawing?.setControlsAlpha(alpha)
    }

    /// The first tap: the prompt (or the pill standing in for it) goes for good.
    func hidePinHerePrompt() {
        guard pinHereStage != nil else { return }
        pinHerePrompt.isHidden = true
        pinHereAnchor = nil
        if pinsMode != nil { pill.isHidden = true }
        if pinHereStage == .spreading {
            // The tap came before the spread settled: it finishes now, quietly.
            pinHereSettled(byTap: true)
        }
        pinHereStage = nil
    }

    /// The overlay goes, or text-only takes over: everything of pinHere goes at once.
    func endPinHere() {
        guard pinHereStage != nil || !pinHerePrompt.isHidden else { return }
        pinHereStage = nil
        pinHereAnchor = nil
        pinHerePrompt.isHidden = true
        canvas.tintView.layer.mask = nil
        borderView.layer.mask = nil
        pinsMode?.layer.layer.mask = nil
        canvas.tintView.alpha = 1
        borderView.alpha = 1
        pinsMode?.layer.alpha = 1
        setPinHereControlsAlpha(areControlsFaded ? 0 : 1)
    }

    fileprivate func layoutPinHerePrompt(safe: CGRect) {
        guard let anchor = pinHereAnchor, !pinHerePrompt.isHidden else { return }
        let area = safe.insetBy(dx: PinHerePromptLayout.margin, dy: 0)
        let bubble = pinHerePrompt.bubbleSize(maxWidth: max(0, area.width))
        var stripBottom = cancelButton.frame.maxY
        if let pinsMode { stripBottom = max(stripBottom, pinsMode.filterButton.frame.maxY) }
        let placement = PinHerePromptLayout.placement(bubbleSize: bubble, pointerHeight: PinHerePromptView.pointerHeight,
                                                      anchor: anchor, bounds: view.bounds, safe: safe,
                                                      stripBottom: stripBottom)
        pinHerePrompt.pointsUp = placement.pointsUp
        pinHerePrompt.frame = placement.frame
        pinHerePrompt.pointerCenterX = placement.pointerX
    }
}

/// `pinHere`'s spread: pure geometry and timing.
enum PinHereSpread {
    /// About 300 ms, decelerating.
    static let duration: CFTimeInterval = 0.3
    /// Reduce Motion: pin mode fades in.
    static let fadeDuration: TimeInterval = 0.25
    static let timing = CAMediaTimingFunction(controlPoints: 0.0, 0.0, 0.2, 1.0)

    /// The radius that covers `bounds` from `center`: the distance to its farthest corner.
    static func endRadius(center: CGPoint, bounds: CGRect) -> CGFloat {
        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                       CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
        let distances = corners.map { corner -> CGFloat in
            let dx = corner.x - center.x, dy = corner.y - center.y
            return (dx * dx + dy * dy).squareRoot()
        }
        let radius = distances.max() ?? 0
        return radius.isFinite ? ceil(radius) + 1 : 0
    }

    static func circle(center: CGPoint, radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius),
               transform: nil)
    }
}

/// Where `pinHere`'s prompt goes: pure, so the rule is tested without windows.
enum PinHerePromptLayout {
    /// The space between the pointer's tip and the button, and between the prompt and the strip.
    static let gap: CGFloat = 6
    /// The space kept from each side of the safe area.
    static let margin: CGFloat = 16

    struct Placement: Equatable {
        /// The prompt's frame, its pointer included.
        var frame: CGRect
        /// The pointer's center, in the prompt's own x (at the button's center).
        var pointerX: CGFloat
        /// Under the button (its center in the window's top half), pointing up.
        var pointsUp: Bool
    }

    /// Under the button when its center is in the window's top half, above it in the bottom half;
    /// aligned to the button's side (its right edge with the button's on the right half, its left
    /// edge on the left), inside the safe area less the margins, and clear of the strip.
    static func placement(bubbleSize: CGSize, pointerHeight: CGFloat, anchor: CGRect, bounds: CGRect, safe: CGRect,
                          stripBottom: CGFloat) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, min(bubbleSize.width, area.width))
        let height = bubbleSize.height + pointerHeight
        let below = anchor.midY < bounds.midY
        var x = anchor.midX >= bounds.midX ? min(anchor.maxX, area.maxX) - width : max(anchor.minX, area.minX)
        x = max(area.minX, min(x, area.maxX - width))
        let top = max(safe.minY, stripBottom + gap)
        let bottom = safe.maxY - height
        var y = below ? anchor.maxY + gap : anchor.minY - gap - height
        y = max(top, min(y, max(top, bottom)))
        return Placement(frame: CGRect(x: x, y: y, width: width, height: height),
                         pointerX: anchor.midX - x, pointsUp: below)
    }
}

/// "Tap anywhere to leave feedback", pointing at the app's button. It takes no touches: a tap on
/// it reaches the screenshot and drops the pin there.
final class PinHerePromptView: UIView {
    static let pointerHeight: CGFloat = 8
    private static let pointerHalfWidth: CGFloat = 7
    private static let cornerRadius: CGFloat = 12

    let label = UILabel()
    private let bubble = UIView()
    private let pointer = CAShapeLayer()
    private var theme = PintivTheme.default
    private let padding = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
    var pointerCenterX: CGFloat = 0 { didSet { setNeedsLayout() } }
    var pointsUp = true { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        bubble.layer.cornerRadius = Self.cornerRadius
        bubble.layer.cornerCurve = .continuous
        bubble.isUserInteractionEnabled = false
        addSubview(bubble)
        layer.addSublayer(pointer)
        label.text = PintivStrings.pill
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
        bubble.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = PintivStrings.pill
        accessibilityIdentifier = "pintiv.pinHerePrompt"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    /// Never takes touches: a tap on it drops the pin under it.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    /// The bubble's size (the pointer not included), at most `maxWidth` wide.
    func bubbleSize(maxWidth: CGFloat) -> CGSize {
        let available = CGSize(width: max(0, maxWidth - padding.left - padding.right), height: .greatestFiniteMagnitude)
        let text = label.sizeThatFits(available)
        return CGSize(width: min(maxWidth, ceil(text.width) + padding.left + padding.right),
                      height: max(44, ceil(text.height) + padding.top + padding.bottom))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pointer = Self.pointerHeight
        bubble.frame = CGRect(x: 0, y: pointsUp ? pointer : 0, width: bounds.width, height: max(0, bounds.height - pointer))
        label.frame = bubble.bounds.inset(by: padding)
        let inset = Self.cornerRadius + Self.pointerHalfWidth
        let x = bounds.width > 2 * inset ? min(max(pointerCenterX, inset), bounds.width - inset) : bounds.midX
        let path = CGMutablePath()
        if pointsUp {
            path.move(to: CGPoint(x: x - Self.pointerHalfWidth, y: pointer))
            path.addLine(to: CGPoint(x: x + Self.pointerHalfWidth, y: pointer))
            path.addLine(to: CGPoint(x: x, y: 0))
        } else {
            let top = bounds.height - pointer
            path.move(to: CGPoint(x: x - Self.pointerHalfWidth, y: top))
            path.addLine(to: CGPoint(x: x + Self.pointerHalfWidth, y: top))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        path.closeSubpath()
        self.pointer.path = path
    }

    /// The pointer tip's x, in the prompt's own coordinates. For tests.
    var pointerTipX: CGFloat {
        let inset = Self.cornerRadius + Self.pointerHalfWidth
        return bounds.width > 2 * inset ? min(max(pointerCenterX, inset), bounds.width - inset) : bounds.midX
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
        superview?.setNeedsLayout()
    }

    private func applyColors() {
        bubble.backgroundColor = theme.inverseSurface
        label.textColor = theme.onInverseSurface
        pointer.fillColor = theme.inverseSurface.resolvedColor(with: traitCollection).cgColor
    }
}


// MARK: Drag to scroll (114:4571)

extension OverlayViewController {
    /// A drag can leave pin mode now: the frozen screen with no pin yet, the sheet down, the
    /// drawing tools closed, the screenshot not zoomed in, no thread open, nothing presented.
    var canLeaveToScroll: Bool {
        guard mode == .screenshot, !pin.isPlaced, !isSheetUp, composer == nil, !isLeavingToScroll,
              drawing?.isOpen != true, pinsMode?.isThreadOpen != true, presentedViewController == nil else { return false }
        return canvas.zoomScale <= canvas.minimumZoomScale + 0.01
    }

    @objc fileprivate func scrollPanned(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            beginLeavingToScroll()
        case .ended, .cancelled, .failed:
            finishLeavingToScroll(liftPoint: recognizer.location(in: view))
        default:
            break
        }
    }

    /// The drag passed the touch slop: the switch happens (the selection haptic plays), and the
    /// tint, the border and pin mode's controls fade while the finger is still down. The overlay
    /// keeps the touch, so this first drag never scrolls the app.
    func beginLeavingToScroll() {
        guard canLeaveToScroll else { return }
        isLeavingToScroll = true
        Haptics.leftToScroll()
        endPinHere()
        removeTapTip()
        hideMagnifier()
        let fade = {
            self.canvas.tintView.alpha = 0
            self.borderView.alpha = 0
            self.cancelButton.alpha = 0
            self.pill.alpha = 0
            self.pinsMode?.layer.alpha = 0
            self.pinsMode?.setControlsAlpha(0)
            self.drawing?.setControlsAlpha(0)
            self.drawing?.canvasView.alpha = 0
        }
        if reduceMotion() {
            fade()
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: fade)
        }
    }

    /// The finger lifted (or the drag was cancelled): the overlay hands the screen back, and the
    /// pin flies from `liftPoint` (overlay coordinates; nil: it fades in).
    func finishLeavingToScroll(liftPoint: CGPoint?) {
        guard isLeavingToScroll else { return }
        var origin: CGRect?
        if let liftPoint, liftPoint.x.isFinite, liftPoint.y.isFinite, let window = view.window {
            let size = PickScreenLayout.pinSize
            let local = CGRect(x: liftPoint.x - size / 2, y: liftPoint.y - size / 2, width: size, height: size)
            origin = view.convert(local, to: window.screen.coordinateSpace)
        }
        delegate?.overlayDidLeaveToScroll(from: origin)
    }

    /// VoiceOver's "Scroll the app first": the same switch, the pin fading in at its spot.
    @discardableResult
    func accessibilityLeaveToScroll() -> Bool {
        guard canLeaveToScroll else { return false }
        beginLeavingToScroll()
        finishLeavingToScroll(liftPoint: nil)
        return true
    }
}

// MARK: The tour's T2 and T3 (99:3591)

extension OverlayViewController {
    /// T2 in place of "Tap anywhere to leave feedback" (or of pinHere's prompt, once its spread
    /// settles), when the tour allows it. Called as pin mode opens.
    func offerTapTip() {
        guard mode == .screenshot, !pin.isPlaced, tapTip == nil, tour().shouldShow(.tap) else { return }
        if pinHereStage == .spreading {
            wantsTapTip = true
            return
        }
        showTapTip()
    }

    fileprivate func showTapTip() {
        guard mode == .screenshot, !pin.isPlaced, !isSheetUp, tapTip == nil, !isLeavingToScroll else { return }
        let tip = TourTipView(tip: .tap, message: TourStrings.tap, button: TourStrings.skipTips, theme: theme)
        tip.onButton = { [weak self] in self?.skipTips(from: .tap) }
        tapTipAnchor = pinHereAnchor
        view.insertSubview(tip, belowSubview: sheet)
        tapTip = tip
        pill.isHidden = true
        pinHerePrompt.isHidden = true
        tip.alpha = areControlsFaded ? 0 : 1
        tour().markShown(.tap)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        tip.announce()
    }

    fileprivate func layoutTapTip(safe: CGRect) {
        guard let tapTip else { return }
        let bounds = view.bounds
        let size = tapTip.bubbleSize(maxWidth: TourTipLayout.maxWidth(bounds: bounds, safe: safe))
        var stripBottom = cancelButton.frame.maxY
        if let pinsMode { stripBottom = max(stripBottom, pinsMode.filterButton.frame.maxY) }
        let placement: TourTipLayout.Placement
        if let anchor = tapTipAnchor {
            placement = TourTipLayout.pointing(at: anchor, bubbleSize: size, bounds: bounds, safe: safe,
                                               topLimit: stripBottom)
        } else {
            placement = TourTipLayout.centered(on: CGPoint(x: pill.frame.midX, y: pill.frame.midY), bubbleSize: size,
                                               bounds: bounds, safe: safe, topLimit: stripBottom + 16)
        }
        tapTip.pointerDirection = placement.pointer
        tapTip.frame = placement.frame
        tapTip.pointerCenterX = placement.pointerX
    }

    /// T2 goes (its tap came, a drag left pin mode, or the overlay closes).
    fileprivate func removeTapTip() {
        wantsTapTip = false
        guard let tip = tapTip else { return }
        tapTip = nil
        tapTipAnchor = nil
        tip.removeFromSuperview()
    }

    /// T3 near the pin when the comment box first opens (after a pin drops), when the tour allows
    /// it. Typing, dragging the pin or lowering the sheet closes it.
    func offerAdjustTip() {
        guard mode == .screenshot, pin.isPlaced, adjustTip == nil, let composer, tour().shouldShow(.adjust) else { return }
        let tip = TourTipView(tip: .adjust, message: TourStrings.adjust, button: TourStrings.skipTips, theme: theme)
        tip.onButton = { [weak self] in self?.skipTips(from: .adjust) }
        view.insertSubview(tip, belowSubview: sheet)
        adjustTip = tip
        composer.$comment.dropFirst().sink { [weak self] text in
            guard !text.isEmpty else { return }
            DispatchQueue.main.async { self?.adjustTipStepDone() }
        }.store(in: &adjustTipObservers)
        tour().markShown(.adjust)
        layoutAdjustTip()
        tip.announce()
    }

    /// T3 sits right above the comment sheet, pointing down at its handle (frame 99:3760).
    fileprivate func layoutAdjustTip() {
        guard let adjustTip else { return }
        guard mode == .screenshot, pin.isPlaced, isSheetUp else {
            adjustTip.isHidden = true
            return
        }
        adjustTip.isHidden = false
        let bounds = view.bounds
        let safe = bounds.inset(by: view.safeAreaInsets)
        let size = adjustTip.bubbleSize(maxWidth: TourTipLayout.maxWidth(bounds: bounds, safe: safe))
        let placement = TourTipLayout.aboveSheet(sheetTop: sheetTop + sheetDragOffset, handleX: bounds.midX,
                                                 bubbleSize: size, bounds: bounds, safe: safe,
                                                 topLimit: cancelButton.frame.maxY + 8)
        adjustTip.pointerDirection = placement.pointer
        adjustTip.frame = placement.frame
        adjustTip.pointerCenterX = placement.pointerX
    }

    /// The person did what T3 asks (typed, dragged the pin, lowered the sheet): it closes, done.
    func adjustTipStepDone() {
        guard adjustTip != nil else { return }
        removeAdjustTip()
        tour().done(.adjust)
    }

    fileprivate func removeAdjustTip() {
        adjustTipObservers = []
        guard let tip = adjustTip else { return }
        adjustTip = nil
        tip.removeFromSuperview()
    }

    /// "Skip tips": T2 to T4 end for good.
    func skipTips(from tip: TourTip) {
        switch tip {
        case .tap: removeTapTip()
        case .adjust: removeAdjustTip()
        default: break
        }
        tour().skip(from: tip)
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    /// Every tip goes at once, silently (text-only, or the overlay closes).
    func endTourTips() {
        removeTapTip()
        removeAdjustTip()
    }
}

#if DEBUG
// MARK: Debug: a simulated 250 pt island

extension OverlayViewController {
    /// Debug builds only: with the launch argument `-pintivDebugIsland250 YES`, feedback mode
    /// draws a black 250 pt island (the Dynamic Island's widest state, as with screen recording or
    /// a Live Activity) over the real one, to show the strip clears it. Never in release builds.
    static var simulatesWidestIsland: Bool { UserDefaults.standard.bool(forKey: "pintivDebugIsland250") }

    private static let debugIslandTag = 0x9_1514

    func layoutDebugIsland(cutout: CGRect?) {
        let existing = view.viewWithTag(Self.debugIslandTag)
        guard Self.simulatesWidestIsland, mode == .screenshot, let cutout,
              TopStripGeometry.isIsland(cutout, in: view.bounds) else {
            existing?.isHidden = true
            return
        }
        let island = existing ?? {
            let island = UIView()
            island.tag = Self.debugIslandTag
            island.backgroundColor = .black
            island.isUserInteractionEnabled = false
            island.isAccessibilityElement = false
            island.accessibilityIdentifier = "pintiv.debug.island250"
            view.addSubview(island)
            return island
        }()
        island.isHidden = false
        island.frame = TopStripGeometry.widestCutout(cutout, in: view.bounds)
        island.layer.cornerRadius = island.frame.height / 2
        view.bringSubviewToFront(island)
    }
}
#endif
