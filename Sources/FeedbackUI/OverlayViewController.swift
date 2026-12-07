import Combine
import FeedbackCore
import FeedbackNetwork
import UIKit

/// pintiv's overlay: its own window above the app, excluded from capture, so the app underneath
/// stays exactly as it was.
final class PintivOverlayWindow: UIWindow {
    init(scene: UIWindowScene?) {
        if let scene {
            super.init(windowScene: scene)
        } else {
            super.init(frame: UIScreen.main.bounds)
        }
        windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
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
    private let noScreenshotButton = WideTapButton(type: .system)
    /// The pintiv border around the screen while the frozen screenshot shows (frame 6b).
    let borderView: ScreenBorderView
    /// The magnifier while the pin is dragged (frame 7).
    let magnifier: PinMagnifierView
    /// Down from the first touch on the screenshot to its release: the controls fade meanwhile.
    private let touchDown = UILongPressGestureRecognizer()
    private(set) var areControlsFaded = false
    private let pill = PillView()
    private let canvasAccessibility = CanvasAccessibilityElementView()
    private let tap = UITapGestureRecognizer()
    private let pinPan = UIPanGestureRecognizer()
    private let pinLongPress = UILongPressGestureRecognizer()
    private var dragTipOffset: CGPoint = .zero
    private var lastLaidOutSize: CGSize = .zero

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

    /// "No screenshot": 13 pt semibold with 12 pt side padding, its text growing up to xLarge.
    static let compactPadding: CGFloat = 12
    static let compactMaximumSize: UIContentSizeCategory = .extraLarge

    /// `pointSize`: a smaller size to fit beside the camera cutout (never larger than the
    /// text-size setting gives).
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

    /// The text size that makes `title` fit `room` (with the 12 pt padding on each side): nil
    /// when the full size fits, or when fitting would take it under 11.5 pt (the button then drops
    /// below the cutout instead).
    static func compactFontSize(fitting room: CGFloat, title: String, traits: UITraitCollection?) -> CGFloat? {
        let full = compactFont(compatibleWith: traits)
        guard compactWidth(title: title, font: full) > room else { return nil }
        // Measured, not scaled: the system font's tracking changes with its size. Step down by
        // 0.1 pt from the full size until the measured width fits.
        var size = (full.pointSize * 10).rounded(.down) / 10
        while size >= TopStripGeometry.minimumCompactFontSize {
            if compactWidth(title: title, font: .systemFont(ofSize: size, weight: .semibold)) <= room { return size }
            size = ((size - 0.1) * 10).rounded() / 10
        }
        return nil
    }

    /// The width "No screenshot" takes at `pointSize` (text and padding).
    static func compactWidth(title: String, font: UIFont) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2 * compactPadding
    }

    /// The size "No screenshot" is shrunk to so it fits beside the cutout; nil at its full size.
    private(set) var noScreenshotFontSize: CGFloat?
    /// False until "No screenshot"'s title is set for the current text size.
    private var hasAppliedCompactTitle = false

    static func compactTitle(_ title: String, font: UIFont) -> AttributedString {
        var container = AttributeContainer()
        container.font = font
        return AttributedString(title, attributes: container)
    }

    /// Sets "No screenshot"'s title at the size the text setting and the cutout allow.
    private func applyCompactTitle() {
        guard var configuration = noScreenshotButton.configuration else { return }
        let font = Self.compactFont(compatibleWith: noScreenshotButton.traitCollection, pointSize: noScreenshotFontSize)
        configuration.attributedTitle = Self.compactTitle(PintivStrings.noScreenshot, font: font)
        noScreenshotButton.configuration = configuration
        noScreenshotButton.updateConfiguration()
        noScreenshotButton.layoutIfNeeded()
    }

    /// The point size "No screenshot"'s title is drawn at. For tests.
    var noScreenshotTitlePointSize: CGFloat? { noScreenshotButton.titleLabel?.font.pointSize }
    /// Whether "No screenshot"'s title shows whole (not cut with an ellipsis). For tests.
    var isNoScreenshotTitleWhole: Bool {
        guard let label = noScreenshotButton.titleLabel else { return false }
        return label.intrinsicContentSize.width <= label.bounds.width + 0.5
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
        canvas.onViewportChange = { [weak self] in self?.layoutPin() }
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

        configureButton(cancelButton, title: PintivStrings.cancel, hint: PintivStrings.cancelHint,
                        identifier: "pintiv.cancel", systemImage: "xmark", action: #selector(cancelTapped))
        configureButton(noScreenshotButton, title: PintivStrings.noScreenshot, hint: PintivStrings.noScreenshotHint,
                        identifier: "pintiv.noScreenshot", action: #selector(noScreenshotTapped))
        cancelButton.isHidden = true
        noScreenshotButton.isHidden = true
        view.addSubview(cancelButton)
        view.addSubview(noScreenshotButton)

        sheet.isHidden = true
        view.addSubview(sheet)

        tap.addTarget(self, action: #selector(canvasTapped(_:)))
        canvas.addGestureRecognizer(tap)
        pinPan.addTarget(self, action: #selector(pinPanned(_:)))
        pinPan.maximumNumberOfTouches = 1
        pinView.addGestureRecognizer(pinPan)
        pinLongPress.addTarget(self, action: #selector(pinLongPressed(_:)))
        pinLongPress.minimumPressDuration = 0.5
        pinView.addGestureRecognizer(pinLongPress)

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
            hasAppliedCompactTitle = false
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
        borderView.cornerRadius = ScreenBorderView.screenCornerRadius(safeAreaInsets: view.safeAreaInsets,
                                                                      isPad: traitCollection.userInterfaceIdiom == .pad)

        // × and "No screenshot" in the status bar's strip (hidden in feedback mode), or just below
        // the camera cutout when it leaves too little room. Text-only keeps the status bar (and an
        // app that doesn't let view controllers hide it keeps it always), so they go below it.
        let cancelSide = TopStripGeometry.closeSide
        // Beside a camera cutout, "No screenshot" shrinks a little (to 11.5 pt at least) to fit.
        var fittedSize: CGFloat?
        if usesStatusBarStrip, let room = TopStripGeometry.roomRightOfCutout(bounds: bounds, safeAreaInsets: view.safeAreaInsets) {
            fittedSize = Self.compactFontSize(fitting: room, title: PintivStrings.noScreenshot,
                                              traits: noScreenshotButton.traitCollection)
        }
        if fittedSize != noScreenshotFontSize || !hasAppliedCompactTitle {
            noScreenshotFontSize = fittedSize
            hasAppliedCompactTitle = true
            // Applied now, so the title is measured with the new size below.
            applyCompactTitle()
        }
        let maxButtonWidth = max(44, safe.width - 16 - cancelSide - 12 - 16)
        var noShotSize = buttonSize(noScreenshotButton, maxWidth: maxButtonWidth, minHeight: 44)
        if let fittedSize {
            // Shrunk to fit beside the cutout: exactly its text and padding.
            let font = Self.compactFont(compatibleWith: noScreenshotButton.traitCollection, pointSize: fittedSize)
            noShotSize.width = min(noShotSize.width, Self.compactWidth(title: PintivStrings.noScreenshot, font: font))
        }
        if usesStatusBarStrip {
            let strip = TopStripGeometry.frames(bounds: bounds, safeAreaInsets: view.safeAreaInsets,
                                                noScreenshotWidth: noShotSize.width)
            cancelButton.frame = strip.close
            // The visual button is 36 pt inside a 44 pt touch target (taller at large text sizes).
            let extra = max(0, noShotSize.height - TopStripGeometry.controlHeight)
            noScreenshotButton.frame = CGRect(x: strip.noScreenshot.minX, y: strip.noScreenshot.minY - min(4, extra / 2),
                                              width: noShotSize.width, height: noShotSize.height)
        } else {
            cancelButton.frame = CGRect(x: safe.minX + 16, y: safe.minY + 8, width: cancelSide, height: cancelSide)
            noScreenshotButton.frame = CGRect(x: safe.maxX - 16 - noShotSize.width, y: safe.minY + 4,
                                              width: noShotSize.width, height: noShotSize.height)
        }
        cancelButton.layer.shadowPath = UIBezierPath(ovalIn: cancelButton.bounds).cgPath

        // The hint pill: centered horizontally, its center about two-thirds down the screen, kept
        // inside the safe area and below the buttons.
        let pillCenterFraction: CGFloat = 0.68
        let pillSize = pill.sizeThatFits(CGSize(width: max(0, safe.width - 48), height: .greatestFiniteMagnitude))
        let pillTopLimit = max(cancelButton.frame.maxY, noScreenshotButton.frame.maxY) + 16
        let pillBottomLimit = safe.maxY - 16 - pillSize.height
        let pillY = max(pillTopLimit, min(pillBottomLimit, (bounds.height * pillCenterFraction - pillSize.height / 2).rounded()))
        pill.frame = CGRect(x: (bounds.midX - pillSize.width / 2).rounded(), y: pillY,
                            width: pillSize.width, height: pillSize.height)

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
        let y = isSheetUp ? bounds.height - keyboardOverlap - height : bounds.height
        sheet.bottomInset = sheetBottomInset
        sheet.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
    }

    /// The canvas geometry in overlay coordinates, with the sheet shift.
    var geometry: CanvasGeometry {
        var geometry = canvas.geometry
        geometry.sheetShift = sheetShift
        return geometry
    }

    /// State 4: the whole composer is up, the pin shows in its thumbnail instead of the canvas.
    var isComposerExpanded: Bool { composer?.isExpanded ?? false }

    private func layoutPin() {
        guard let position = pin.position, mode == .screenshot, !isComposerExpanded else {
            pinView.isHidden = true
            return
        }
        pinView.isHidden = false
        let tip = geometry.overlayPoint(forNormalized: position)
        pinView.placeTip(at: tip)
        pinView.accessibilityValue = PintivStrings.pinValue(position)
        if !magnifier.isHidden { showMagnifier(tip: tip) }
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
        case .began: setControlsFaded(true)
        case .ended, .cancelled, .failed: setControlsFaded(false)
        default: break
        }
    }

    /// Fades × , "No screenshot" and the hint pill while a finger is down on the screenshot.
    func setControlsFaded(_ faded: Bool) {
        let faded = faded && mode == .screenshot
        guard faded != areControlsFaded else { return }
        areControlsFaded = faded
        let alpha: CGFloat = faded ? 0 : 1
        let changes = {
            self.cancelButton.alpha = alpha
            self.noScreenshotButton.alpha = alpha
            self.pill.alpha = alpha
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
        noScreenshotButton.isHidden = false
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
        mode = .textOnly
        releaseScreenshot()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        canvasContainer.isHidden = true
        canvasAccessibility.isHidden = true
        noScreenshotButton.isHidden = true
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
            guard mode == .screenshot, !isComposerExpanded, !(touch.view is UIControl) else { return false }
            if isSheetUp, touch.location(in: view).y >= sheetTop { return false }
            return touch.view === pinView || touch.view?.isDescendant(of: canvasContainer) == true
        }
        guard gestureRecognizer === backgroundTap else { return true }
        // Only touches outside the sheet (the sheet's own controls keep theirs).
        return !(isSheetUp && touch.location(in: view).y >= sheetTop)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === backgroundTap || gestureRecognizer === touchDown || other === touchDown
    }

    // MARK: Actions

    @objc private func cancelTapped() { delegate?.overlayDidCancel() }

    @objc private func noScreenshotTapped() { delegate?.overlayDidChooseNoScreenshot() }

    /// VoiceOver's escape gesture steps back: from sign-in to the composer, after a failure it is
    /// Close (the draft is kept), otherwise Cancel.
    override func accessibilityPerformEscape() -> Bool {
        if let composer {
            if composer.screen == .signIn {
                composer.signIn?.notNow()
                return true
            }
            if composer.stage == .failure {
                composer.closeKeepingDraft()
                return true
            }
            if composer.isSending || composer.stage == .success { return false }
        }
        delegate?.overlayDidCancel()
        return true
    }

    @objc private func canvasTapped(_ recognizer: UITapGestureRecognizer) {
        guard mode == .screenshot, recognizer.state == .ended else { return }
        let point = recognizer.location(in: view)
        // A tap on the sheet's area belongs to the sheet.
        if isSheetUp, point.y >= sheetTop { return }
        // State 4: the pin is in the thumbnail; a tap above the sheet only puts the keyboard away.
        if isComposerExpanded {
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
            // The session puts the composer in the sheet first, so the sheet rises with it.
            delegate?.overlayDidPlacePin()
            layoutPin()
            if animate { pinView.pintivDrop() }
            setSheet(up: true, animated: animate)
            updateShift(animated: animate)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
        }
        updateAccessibility()
    }

    /// Removes the pin and lowers the sheet: back to feedback mode (state 2).
    func removePin() {
        guard pin.isPlaced, !isComposerExpanded else { return }
        pin.remove()
        delegate?.overlayPinDidChange(nil)
        view.endEditing(true)
        let animate = !UIAccessibility.isReduceMotionEnabled
        pinView.isHidden = true
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: PintivStrings.pinRemovedAnnouncement)
        updateAccessibility()
    }

    @objc private func pinPanned(_ recognizer: UIPanGestureRecognizer) {
        guard mode == .screenshot, pin.isPlaced else { return }
        let location = recognizer.location(in: view)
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
        showMagnifier(tip: geometry.overlayPoint(forNormalized: position))
    }

    /// The pin is released: the magnifier hides and the image settles above the sheet.
    func endPinDrag() {
        hideMagnifier()
        updateShift(animated: !UIAccessibility.isReduceMotionEnabled)
        delegate?.overlayPinDidChange(pin.position)
        updateAccessibility()
        UIAccessibility.post(notification: .layoutChanged, argument: pinView)
    }

    @objc private func pinLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        removePin()
    }

    // MARK: Sheet and shift

    private func setSheet(up: Bool, animated: Bool) {
        let wasUp = isSheetUp
        isSheetUp = up
        if up {
            sheet.isHidden = false
        }
        pill.isHidden = mode != .screenshot || up
        // With the sheet up (frames 3, 4 and 8) only Cancel stays; the review has "Remove screenshot".
        noScreenshotButton.isHidden = mode != .screenshot || up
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

    /// Moves the canvas up just enough for the pin to stay visible above the sheet.
    func updateShift(animated: Bool) {
        guard let position = pin.position, isSheetUp, !isComposerExpanded else {
            sheetShift = 0
            applyShift(animated: animated)
            return
        }
        var unshifted = geometry
        unshifted.sheetShift = 0
        let tipY = unshifted.overlayPoint(forNormalized: position).y
        sheetShift = CanvasGeometry.sheetShift(forUnshiftedTipY: tipY, viewportHeight: view.bounds.height,
                                               sheetHeight: view.bounds.height - sheetTop, margin: Self.pinMargin)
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
        canvasAccessibility.isHidden = mode != .screenshot || isComposerExpanded
        let hasPin = pin.isPlaced
        canvasAccessibility.accessibilityHint = hasPin ? PintivStrings.canvasHintPinned : PintivStrings.canvasHintNoPin
        canvasAccessibility.accessibilityValue = pin.position.map(PintivStrings.pinValue)
        let actions = accessibilityActions()
        canvasAccessibility.accessibilityCustomActions = actions
        pinView.accessibilityCustomActions = actions
        cancelButton.accessibilityLabel = PintivStrings.cancel
        noScreenshotButton.accessibilityLabel = PintivStrings.noScreenshot
    }

    private func accessibilityActions() -> [UIAccessibilityCustomAction] {
        guard mode == .screenshot else { return [] }
        guard pin.isPlaced else {
            return [UIAccessibilityCustomAction(name: PintivStrings.placePinAtCenter) { [weak self] _ in
                self?.accessibilityPlaceAtCenter() ?? false
            }]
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
        actions.append(UIAccessibilityCustomAction(name: PintivStrings.removePin) { [weak self] _ in
            self?.removePin()
            return true
        })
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

    /// State 3 → 4: the pin moves into the thumbnail, the canvas stays still behind the scrim.
    private func composerExpansionChanged() {
        guard isViewLoaded else { return }
        let animate = !UIAccessibility.isReduceMotionEnabled
        if isComposerExpanded {
            pinView.isHidden = true
            updateShift(animated: animate)
        } else {
            layoutPin()
        }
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
              !model.isSending, model.stage != .success, !model.isPreparingScreenshot else { return }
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
