import Combine
@_spi(PintivWrapper) import FeedbackCore
import FeedbackNetwork
import UIKit

/// pintiv's overlay: its own window above the app, excluded from capture, so the app underneath
/// stays exactly as it was.
final class PintivOverlayWindow: UIWindow {
    /// Above the app's alerts: the overlay and the chooser's sheet.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)

    /// Branding's forced style: while it is `.light` or `.dark`, the window keeps it even if
    /// something sets every window's style; `.unspecified` lets the window follow the app.
    var pintivForcedStyle: UIUserInterfaceStyle = .unspecified {
        didSet { super.overrideUserInterfaceStyle = pintivForcedStyle }
    }

    override var overrideUserInterfaceStyle: UIUserInterfaceStyle {
        get { super.overrideUserInterfaceStyle }
        set { super.overrideUserInterfaceStyle = pintivForcedStyle == .unspecified ? newValue : pintivForcedStyle }
    }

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

    /// Every event the overlay delivers runs inside `PintivFailSafe`: an exception raised while
    /// pintiv's screens handle it stays inside pintiv (they close, and feedback is off until the
    /// next launch).
    override func sendEvent(_ event: UIEvent) {
        PintivFailSafe.run(.sheet) { super.sendEvent(event) }
    }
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
    /// The drawing's Done: back to the dock (with the marks, and no pin needed).
    func overlayDidTapDrawingDone()
    /// The app scrolled under pin mode (a drag, VoiceOver's scroll, the stepper or a marker) and
    /// has settled: the session takes a new masked screenshot and gives it back (`refreeze`).
    func overlayDidSettleAppScroll()
    /// The app started to scroll under pin mode: the screenshot on show is no longer the screen,
    /// and one being taken again after an earlier scroll is let go.
    func overlayDidStartAppScroll()
    /// "Comment on the whole screen": the comment field opens (or the open one turns) with no
    /// pin, about the whole screen.
    func overlayDidStartWholeScreen()
}

/// The comment was discarded from the sheet (its swipe down): the session lets it go, its draft too.
@MainActor
protocol OverlayDiscardDelegate: AnyObject {
    func overlayDidDiscardComment()
}

/// Feedback mode and the pin, and the text-only sheet.
///
/// The screenshot canvas, the pin and the buttons are UIKit (precise gestures and hit-testing on
/// iOS 15); the sheet's content is SwiftUI.
final class OverlayViewController: UIViewController, UIGestureRecognizerDelegate {
    enum Mode: Equatable {
        case capturing, screenshot, textOnly
    }

    weak var delegate: OverlayViewControllerDelegate?

    /// A pin's thread opened or closed (the session looks again at a feature turned off while
    /// someone typed).
    var onThreadChanged: (() -> Void)?

    /// The project's Branding on the app's theme; a fresh config's replaces it (`restyle`).
    private(set) var theme: PintivTheme
    /// The config's `display` (tint and border); nil without one (the theme's dim, and the border).
    private(set) var display: DisplayConfig?
    /// The orientation the screenshot was taken in. The overlay doesn't hold it: it turns as the app
    /// does (`appOrientations`).
    let capturedOrientation: UIInterfaceOrientation
    /// The orientations the app's own screen allows now, asked each time UIKit asks the overlay: the
    /// overlay turns with the app, the keyboard with both, and in an app that doesn't turn nothing
    /// turns. Given by the session (`.all` with no app window: UIKit still keeps to the app's Info.plist).
    var appOrientations: () -> UIInterfaceOrientationMask = { .all }

    private(set) var mode: Mode = .capturing
    private(set) var pin = PinModel()
    /// How far the canvas is moved up so the pin stays above the sheet.
    private(set) var sheetShift: CGFloat = 0
    private(set) var isSheetUp = false
    /// A new comment's sheet is being laid out whole below the screen's edge, before it rises
    /// (`setSheet`): its layout keeps it there meanwhile.
    private(set) var isRisePending = false
    /// The keyboard last seen in this launch (any feedback): a new comment's sheet rises onto it.
    static var lastSeenKeyboard: CGFloat = 0
    /// The overlay's size that keyboard was seen at: it is used again only at the same size (a
    /// keyboard turned with the phone, or in another window size, is another height).
    static var lastSeenKeyboardSize: CGSize = .zero
    /// The keyboard seen at each overlay size in this launch (a few sizes at most): a turn lays the
    /// sheet out on the new size's keyboard (`turnWillBegin`).
    static var keyboardBySize: [(size: CGSize, height: CGFloat)] = []
    static let maxKeyboardSizes = 6

    /// The keyboard a turn to `size` expects: the one last seen at it, else the usual share.
    static func expectedKeyboard(for size: CGSize) -> CGFloat {
        if let seen = keyboardBySize.last(where: { $0.size == size })?.height, seen > 0 { return seen }
        return KeyboardOverlap.expected(seen: 0, bounds: CGRect(origin: .zero, size: size), safeAreaTop: 0)
    }

    /// The newest anticipation's number: an older one's end does nothing to it.
    private var anticipationGeneration = 0

    let canvasContainer = UIView()
    let canvas = PinCanvasView()
    let pinView: PinView
    let sheet: SheetContainerView
    let cancelButton = WideTapButton(type: .system)
    /// The pintiv border around the screen while the frozen screenshot shows.
    let borderView: ScreenBorderView
    /// The magnifier while the pin is dragged.
    let magnifier: PinMagnifierView
    /// Down from the first touch on the screenshot to its release: the controls fade meanwhile.
    private let touchDown = UILongPressGestureRecognizer()
    private(set) var areControlsFaded = false
    private let pill = PillView()
    private let canvasAccessibility = CanvasAccessibilityElementView()
    private let tap = UITapGestureRecognizer()
    private let pinPan = UIPanGestureRecognizer()
    private let pinLongPress = UILongPressGestureRecognizer()
    /// Pin mode with no pin waiting: a drag past the touch slop scrolls the app under the finger.
    let scrollPan = UIPanGestureRecognizer()
    /// The app shows live under the tint (the frozen image hidden): from a drag's start, or the
    /// stepper's scroll, until the new screenshot is on show.
    private(set) var isAppLive = false
    /// The scroll settled and the new screenshot is being taken.
    private(set) var isAwaitingRefreeze = false
    /// The scroll view the drag that is starting will move (found when it may begin).
    private weak var pendingScrollView: UIScrollView?
    /// The wrapper's view (a Flutter view) the drag that is starting goes to, with what scrolls it.
    private weak var pendingContentView: UIView?
    private weak var pendingContentScroller: PintivContentScrolling?
    /// The person's drag goes to a wrapper's view (from its start to the finger lifting).
    private var isContentDrag = false
    /// The scroll under way is a wrapper's (`contentScroller`), not a scroll view's.
    private(set) var isContentScroll = false
    /// Scrolls the lists of a wrapper's view (a Flutter view): a drag, or the stepper's scroll.
    private(set) lazy var contentScroller = PinContentScroller { [weak self] in self?.appScrollFrame() }
    /// The axis the current drag moves along (for `pinModeScrolled`); nil: not the person's drag.
    private(set) var scrollAxis: PinScrollAxis?
    /// What a drag's settle calls (one closure for every drag).
    private lazy var onAppScrollSettled: () -> Void = { [weak self] in self?.appScrollSettled() }
    /// Moves the app's scroll views (a drag, its fling, the stepper's scroll).
    private(set) lazy var appScroller = PinAppScroller { [weak self] in self?.appScrollFrame() }
    /// The frozen screenshot set aside while the app shows live.
    private var frozenImage: UIImage?
    /// The sent pins following their content while the app moves.
    private var sentTracks: [SentTrack] = []
    /// A sent pin, where it was, and the scroll view it's in and the one around that (a carousel
    /// inside a feed), with their offsets then.
    private struct SentTrack {
        let view: SentPinView
        let center: CGPoint
        weak var inner: UIScrollView?
        var innerOffset = CGPoint.zero
        weak var outer: UIScrollView?
        var outerOffset = CGPoint.zero
    }
    /// Whether the session lets the app scroll (not with areas hidden on this screenshot for an
    /// earlier comment: they belong to it). Given by the session.
    var appScrollAllowed: () -> Bool = { true }
    /// The scroll was pintiv's nudge to fit the open thread: VoiceOver stays on it when the screen freezes again.
    private var focusesThreadOnRefreeze = false
    private var dragTipOffset: CGPoint = .zero
    private var lastLaidOutSize: CGSize = .zero
    /// Pin mode with pins on: nil with pins off (0.2.0's pin mode, unchanged).
    private(set) var pinsMode: PinsModeController?
    /// Pin mode's drawing tools (`features.drawing`): nil while off (pin mode as before).
    private(set) var drawing: DrawingModeController?
    /// The sandbox samples: nil unless the config asks for them with a sandbox
    /// key (on screen only) and pin mode has nothing else on this screen.
    private(set) var samples: SandboxSamplesController?
    /// The samples' setup while this pin mode may show them (the config asks, with a sandbox key):
    /// they show only while pin mode has nothing else on the screen. Nil: no samples.
    private var samplesContext: SandboxSamplesController.Context?
    /// `sandboxSamplesShown` was counted in this pin mode (once, when they first show).
    private var samplesShownCounted = false
    /// The dock was swiped down (or its handle tapped): the unsent pin is lifted and the next tap
    /// drops it again, the comment kept. Nil otherwise.
    private(set) var pendingRedrop: PinRedropVia?
    /// "Discard your comment?", while it asks (after a swipe down with something in the comment).
    private(set) var discardPrompt: DiscardPromptView?
    /// The keyboard's height when the pin was lifted, so the dock and the screen's shift land in
    /// one motion when it drops again (`anticipatedKeyboard`).
    private var redropKeyboardHeight: CGFloat = 0
    /// The keyboard's height the sheet is laid out on before the keyboard's own notification
    /// comes (a re-drop); 0 otherwise.
    private(set) var anticipatedKeyboard: CGFloat = 0
    /// The last keyboard height seen (above 0), for a re-drop after the keyboard went down.
    private var lastKeyboardOverlap: CGFloat = 0
    /// Drags the dock down to lift the pin (`liftPinForRedrop`).
    let dockSwipe = UIPanGestureRecognizer()
    /// `pinHere`'s prompt, pointing at the app's button.
    let pinHerePrompt = PinHerePromptView()
    /// `pinHere`: the app's button in the overlay's coordinates (nil: none given), while the
    /// spread runs or its prompt shows.
    private(set) var pinHereAnchor: CGRect?
    /// `pinHere`'s state: nil when pin mode opened another way.
    private(set) var pinHereStage: PinHereStage?
    /// Reduce Motion, read when the spread starts. A seam for tests.
    var reduceMotion: () -> Bool = { PintivMotion.reduceMotion }
    /// VoiceOver, read when "Comment on the whole screen" is activated (its `from`). A seam for tests.
    var isVoiceOverRunning: () -> Bool = { UIAccessibility.isVoiceOverRunning }
    /// How What's sent is presented and dismissed. A seam for tests (a hostless test's sheet never
    /// finishes presenting).
    var whatsSentPresentation = WhatsSentPresentation.live

    /// The pins of comments sent in this session (the person's own).
    private(set) var sentPins: [SentPinView] = []
    /// The sent pins' layer: it takes the screenshot's own transform in the same animations, so a
    /// sent pin rides the moving screen in every frame (placed on the unshifted screen). Identity
    /// whenever no comment is open, so its points are the overlay's then.
    let sentPinsHost = UIView()
    /// After Send: "Sent. Tap anywhere for another." with Undo for 5 seconds (offline, the saved line with Undo and ×); also the notices.
    private(set) var undoToast: UndoToastView?
    /// Counts the toasts shown (and hidden): a send's later answer changes the toast only while
    /// it is still the one that send put up.
    private(set) var toastGeneration = 0
    /// "Continue your comment?" while it is offered.
    var draftOffer: DraftOfferCard?
    /// The app's window the screenshot shows, for the element under the pin (its outline, and
    /// VoiceOver's "Move pin"). Nil: none (a kept draft's own screenshot is on show).
    var elementsWindow: (() -> UIWindow?)?
    /// The element under the pin, normalized to the screenshot; nil: no outline.
    private(set) var outlineRect: CGRect?
    private(set) var elementOutline: ElementOutlineView?
    /// "Move pin"'s elements (nearest the pin when it started) and the one it is on.
    private var moveCandidates: [CGRect] = []
    private var moveIndex = -1
    /// Where a drag of the pin started, to count a nudge.
    private var dragStartPosition: CGPoint?
    /// From a pin drag's start to its release, the screen behind never moves back under the
    /// finger: the shift for the sheet may only grow (to reach what the sheet covers), and
    /// settles once the pin is let go.
    private(set) var holdsShift = false
    /// A comment was sent from pin mode: the hint pill doesn't come back.
    private(set) var sentInPinMode = false
    /// "Tap anywhere to leave feedback" has had its turn in this pin mode (a comment, a thread, the
    /// drawing tools…): it doesn't come back after them.
    private(set) var hintSpent = false
    /// The dock's Images switch, given by the session (nil: no images).
    var onPickImages: ((OverlayViewController) -> Void)?

    /// The composer in the sheet (once a pin is placed), and what the overlay follows of it.
    private(set) var composer: ComposerModel?
    private var composerObservers: Set<AnyCancellable> = []
    /// The Updates popover ("Updates go to …") above the dock, while it shows.
    private(set) var updatesPopover: UpdatesPopoverView?
    /// Above the sheet, under the popover while it shows: a tap outside the popover closes it (and
    /// does nothing else, so the pin doesn't move).
    private(set) var updatesPopoverDismiss: UIControl?
    /// A tap anywhere in the sheet but the Updates switch closes the popover too; it never takes
    /// the tap from the sheet's own controls.
    private lazy var sheetTapForPopover: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(sheetTappedForPopover(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = SimultaneousGestureDelegate.shared
        return tap
    }()
    /// The sheet content's natural height, as SwiftUI reports it.
    private(set) var sheetContentHeight: CGFloat = 0
    /// How much of the overlay the keyboard covers.
    private(set) var keyboardOverlap: CGFloat = 0
    private var keyboardObservers: [NSObjectProtocol] = []
    /// The keyboard's last frame (screen coordinates, as its notification gives it; nil: down),
    /// worked out again once a rotation has ended.
    private var lastKeyboardScreenFrame: CGRect?
    /// A rotation is under way: the keyboard's frames are kept, not laid out (the view's own
    /// coordinates aren't final yet), until it ends.
    private(set) var isRotating = false
    /// How many times the keyboard was put down for standing over the sheet. For tests.
    private(set) var sheetClearings = 0
    /// The keyboard frame last put down for standing over the sheet (window coordinates).
    private var lastClearedKeyboard: CGRect?
    private var rotationGeneration = 0
    #if DEBUG
    /// Tests: where the keyboard really is, in place of the keyboard layout guide (nil: can't be read,
    /// empty: none is docked; `settleAfterTurn`). Debug builds only.
    var realKeyboardForTests: (() -> CGRect?)?
    #endif
    private weak var review: ScreenshotReviewViewController?
    /// What's sent, while it shows (the dock's Screenshot switch); let go when it closes.
    private(set) var whatsSent: WhatsSentHostingController?
    /// "Comment on the whole screen" at the bottom of pin mode (the first thing VoiceOver reads).
    let wholeScreenPill = WholeScreenPillView()
    /// While the comment is about the whole screen: the dashed outline and the "Whole screen" chip.
    let wholeScreenOutline: WholeScreenOutlineView
    let wholeScreenChip: WholeScreenChipView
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
        self.wholeScreenOutline = WholeScreenOutlineView(color: theme.primary)
        self.wholeScreenChip = WholeScreenChipView(theme: theme)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: Orientation: the overlay turns with the app.

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        // Asked again while the app answers (an app that asks the key window, pintiv's now, for its
        // own answer): the last answer, never a loop.
        guard !isAskingApp else { return lastAppOrientations }
        isAskingApp = true
        defer { isAskingApp = false }
        let mask = appOrientations()
        lastAppOrientations = mask.isEmpty ? .all : mask
        return lastAppOrientations
    }

    /// The app is being asked for its orientations (`supportedInterfaceOrientations`).
    private var isAskingApp = false
    /// The app's last answer (`.all` before the first).
    private var lastAppOrientations: UIInterfaceOrientationMask = .all

    override var shouldAutorotate: Bool { true }

    /// The orientations the app's window allows: its root view controller's, or a full-screen
    /// controller's it presents (as UIKit asks them). `.all` without one (UIKit still keeps to the
    /// app's Info.plist).
    @_optimize(size)
    static func orientations(of window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let root = window?.rootViewController else { return .all }
        var top = root
        for _ in 0..<ScreenName.maxDepth {
            guard let presented = top.presentedViewController, !presented.isBeingDismissed else { break }
            if presented.modalPresentationStyle == .fullScreen || presented.modalPresentationStyle == .overFullScreen {
                top = presented
            } else {
                break
            }
        }
        let mask = top.supportedInterfaceOrientations
        return mask.isEmpty ? .all : mask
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
        let root = OverlayRootView()
        // VoiceOver reads "Comment on the whole screen" first while it shows.
        root.leadingAccessibilityElement = { [weak self] in self?.wholeScreenPill }
        root.backgroundColor = .clear
        root.clipsToBounds = true
        root.accessibilityViewIsModal = true
        view = root
    }

    @_optimize(size)
    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityExtraLarge

        canvasContainer.isHidden = true
        canvasContainer.addSubview(canvas)
        view.addSubview(canvasContainer)
        sentPinsHost.isUserInteractionEnabled = false
        view.addSubview(sentPinsHost)
        canvas.onViewportChange = { [weak self] in
            guard let self else { return }
            self.layoutPin()
            self.pinsMode?.relayout()
            self.drawing?.viewportChanged()
            // The sandbox samples' pins follow the screenshot too (a resize or rotation refits it
            // after this view's own layout; a zoom or pan moves it): with the old fit they'd mark
            // the wrong spot. Only the pins (and an open card) move: this runs on every frame.
            if let samples = self.samples, self.mode == .screenshot {
                let geometry = self.geometry
                samples.follow { geometry.overlayPoint(forNormalized: $0) }
            }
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
        canvasAccessibility.onScroll = { [weak self] direction in self?.accessibilityScrollApp(direction) ?? false }
        canvasAccessibility.isHidden = true
        view.addSubview(canvasAccessibility)

        borderView.isHidden = true
        view.addSubview(borderView)
        wholeScreenOutline.isHidden = true
        view.addSubview(wholeScreenOutline)

        pinView.isHidden = true
        view.addSubview(pinView)
        view.addSubview(magnifier)

        pill.configure(text: PintivStrings.pill, theme: theme)
        pill.isHidden = true
        view.addSubview(pill)
        pinHerePrompt.configure(theme: theme)
        pinHerePrompt.isHidden = true
        view.addSubview(pinHerePrompt)
        // Over the pins' layer (inserted under the person's pin), under the sheet.
        wholeScreenPill.isHidden = true
        wholeScreenPill.onActivate = { [weak self] in self?.startWholeScreen() }
        view.addSubview(wholeScreenPill)

        configureButton(cancelButton, title: PintivStrings.cancel, hint: PintivStrings.cancelHint,
                        identifier: "pintiv.cancel", systemImage: "xmark", action: #selector(cancelTapped))
        cancelButton.isHidden = true
        view.addSubview(cancelButton)
        wholeScreenChip.isHidden = true
        view.addSubview(wholeScreenChip)

        sheet.isHidden = true
        view.addSubview(sheet)
        sheet.handle.addTarget(self, action: #selector(dockHandleTapped), for: .touchUpInside)
        // A mostly-vertical drag down on the dock lifts the pin (never the field's own scrolling
        // or the switches' sideways scroll: `gestureRecognizerShouldBegin`).
        dockSwipe.addTarget(self, action: #selector(dockSwiped(_:)))
        dockSwipe.maximumNumberOfTouches = 1
        dockSwipe.delegate = self
        sheet.addGestureRecognizer(dockSwipe)

        tap.addTarget(self, action: #selector(canvasTapped(_:)))
        canvas.addGestureRecognizer(tap)
        pinPan.addTarget(self, action: #selector(pinPanned(_:)))
        pinPan.maximumNumberOfTouches = 1
        pinView.addGestureRecognizer(pinPan)
        pinLongPress.addTarget(self, action: #selector(pinLongPressed(_:)))
        pinLongPress.minimumPressDuration = 0.5
        pinView.addGestureRecognizer(pinLongPress)
        // A one-finger drag on the screenshot scrolls the app under it while no pin waits. The
        // canvas's own pan (a zoomed-in screenshot) waits for it to fail: it fails at once unless
        // the app can scroll there (`canScrollApp`).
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
            Self.applyCancelColors(&configuration, theme: theme)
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
            // Compact, to fit beside the Dynamic Island: 13 pt semibold, 12 pt side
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

    /// A turn (or, on an iPad, a new window size) lays the overlay out again in the system's own
    /// animation, also one that keeps its size (a half turn, landscape left to right): the border's
    /// corners follow the interface's orientation, and a screen's corners can differ (iPhone19,4's
    /// outer screen). The picture, the sheet, the buttons and the keyboard turn together.
    /// With a comment being written (or a thread, the drawing tools, a sent pin on show) the
    /// picture stays the one that was taken, fitted into the new size; in pin mode with nothing open,
    /// the app shows live through the turn and a new picture is taken once it has ended, as after a
    /// scroll (`retakesAfterTurn`). The keyboard's overlap is worked out again once the turn has
    /// ended, in the new coordinates: a frame read during it could leave the dock off the screen.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // A half turn (landscape left to right) keeps the size but not the app's layout.
        let retakes = turnWillBegin(to: size, rotates: !coordinator.targetTransform.isIdentity)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            PintivFailSafe.onMain(.sheet) {
                self?.view.setNeedsLayout()
                self?.view.layoutIfNeeded()
            }
        }, completion: { [weak self] _ in
            PintivFailSafe.onMain(.sheet) { self?.turnDidEnd(retakes: retakes) }
        })
    }

    /// A turn or a new size begins: the keyboard's frames wait for its end, and in pin mode with
    /// nothing open the app shows live through it. Returns whether a new picture is taken at its end.
    @discardableResult
    func turnWillBegin(to size: CGSize, rotates: Bool) -> Bool {
        let retakes = isViewLoaded && (size != view.bounds.size || rotates) && retakesAfterTurn
        rotationWillBegin()
        // With the keyboard up, the sheet turns onto the keyboard the new size will have (the last
        // seen at that size, else the usual one), so it never waits behind the turned keyboard
        // until the turn's end, which reads the real one.
        if isViewLoaded, keyboardOverlap > 0, size != view.bounds.size || rotates {
            keyboardOverlap = Self.expectedKeyboard(for: size)
        }
        if retakes {
            enterAppLive(tracksSentPins: false)
            // The tint covers the whole live app through the turn (the picture's own tint is its
            // old size's), so no frame shows the app without it.
            canvas.tintView.isHidden = true
            view.backgroundColor = screenshotTint
        }
        return retakes
    }

    /// The turn has ended: laid out in the final size, the keyboard read again, the new picture taken.
    func turnDidEnd(retakes: Bool) {
        rotationDidEnd()
        view.setNeedsLayout()
        if retakes { retakeAfterTurn() }
    }

    /// Whether a turn takes a new picture of the app once it has ended: pin mode with nothing open on
    /// the picture (no comment, thread, drawing tools, pin waiting to drop again or `pinHere` prompt),
    /// and the app may move under it (`appScrollAllowed`). "Continue your comment?" stays through it
    /// (Continue brings back the draft's own picture).
    /// Nor with the pins of comments sent in this pin mode on show: they stay on what they point at
    /// on the picture taken (they can't be found again on a new one).
    var retakesAfterTurn: Bool {
        guard mode == .screenshot, composer == nil, !isSheetUp, pendingRedrop == nil,
              !sentPins.contains(where: { !$0.isHidden || $0.isScrolledAway }),
              pinsMode?.isThreadOpen != true, drawing?.isOpen != true, pinHereStage == nil,
              discardPrompt == nil, presentedViewController == nil else { return false }
        return appScrollAllowed()
    }

    /// The turn has ended with the app live under pin mode: the new picture is taken (once the app
    /// has laid itself out: a scroll still coasting takes it at its own end).
    func retakeAfterTurn() {
        guard isAppLive, !isAwaitingRefreeze, mode == .screenshot else { return }
        if appScroller.isMoving || contentScroller.isActive { return }
        appScrollSettled()
    }

    /// The phone turned to `orientation`: when the app allows it and the interface isn't in it yet,
    /// a turn is coming, and the keyboard's frames are held from now (its transition follows; with
    /// none, `rotationWillBegin`'s own wait lets them go).
    func deviceTurned(_ orientation: UIDeviceOrientation) {
        guard isViewLoaded, !isRotating, keyboardOverlap > 0 else { return }
        let target: UIInterfaceOrientation
        switch orientation {
        case .portrait: target = .portrait
        case .portraitUpsideDown: target = .portraitUpsideDown
        case .landscapeLeft: target = .landscapeRight
        case .landscapeRight: target = .landscapeLeft
        default: return
        }
        guard let current = view.window?.windowScene?.interfaceOrientation, current != target,
              supportedInterfaceOrientations.contains(UIInterfaceOrientationMask(rawValue: 1 << UInt(target.rawValue)))
        else { return }
        rotationWillBegin()
    }

    func rotationWillBegin() {
        isRotating = true
        keyboardFrameGeneration &+= 1
        rotationGeneration &+= 1
        let generation = rotationGeneration
        // A turn whose end never comes (the view left its window meanwhile) doesn't keep the
        // keyboard's frames from counting for long.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            PintivFailSafe.run(.sheet) {
                guard let self, self.rotationGeneration == generation else { return }
                self.rotationDidEnd()
            }
        }
    }

    /// The turn has ended: the keyboard's last frame is read again in the view's final coordinates
    /// (and the sheet checked against it, `keepSheetClearOfKeyboard`).
    func rotationDidEnd() {
        guard isRotating else { return }
        isRotating = false
        lastClearedKeyboard = nil
        guard isViewLoaded, !keyboardObservers.isEmpty else { return }
        // The keyboard went down during the turn (or its last frame is the old size's) and the field
        // still has the focus: its frame for the new size comes just after the turn's end. The sheet
        // stays on the keyboard expected until it does (`keyboardAfterTurnWait` at most), never down behind it
        // and up again, and a stale frame is never taken for a keyboard over the sheet.
        if keyboardOverlap > 0, !isLastKeyboardDocked, isEditingInOverlay {
            relayoutAfterKeyboard(duration: 0)
            settleAfterTurn(3)
            return
        }
        keyboardWillChange(to: lastKeyboardScreenFrame, duration: 0.25, force: true)
    }

    /// No keyboard frame for the new size came in the wait: the last one is the old size's (or none)
    /// and is never taken for the keyboard's place (read in the new size it ends mid-view, and the
    /// sheet would go down behind a keyboard that is up). Where the keyboard really is decides, at
    /// the wait's end and then every 0.6 s until about 3 s after the turn (`checksLeft`), unless the
    /// keyboard's own notice comes first: a docked keyboard takes the sheet onto it; none (a hardware
    /// keyboard) lets it down at the last check; one that can't be read leaves the sheet on the
    /// keyboard expected at this size.
    @_optimize(size)
    func settleAfterTurn(_ checksLeft: Int) {
        let generation = keyboardFrameGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + (checksLeft == 3 ? Self.keyboardAfterTurnWait : 0.6)) { [weak self] in
            PintivFailSafe.run(.sheet) {
                // Not after a keyboard notice, a newer turn or the overlay's end (each bumps the generation).
                guard let self, !self.isRotating, self.keyboardFrameGeneration == generation,
                      let view = self.viewIfLoaded, let window = view.window
                else { return }
                // Where the keyboard really is, from the keyboard layout guide (unless a test says): nil
                // when it can't be read, empty when none is docked (the guide stands on the safe area's bottom).
                let guide = view.keyboardLayoutGuide.layoutFrame
                var real: CGRect? = guide.height <= view.safeAreaInsets.bottom + 1 ? .zero : guide
                #if DEBUG
                if let realKeyboardForTests = self.realKeyboardForTests { real = realKeyboardForTests() }
                #endif
                if let frame = real, KeyboardOverlap.isDocked(keyboard: frame, bounds: view.bounds) {
                    self.keyboardWillChange(to: view.convert(frame, to: window.screen.coordinateSpace), duration: 0.25, force: true)
                } else if real == .zero, checksLeft == 0 {
                    self.keyboardWillChange(to: nil, duration: 0.25, force: true)
                }
                // The field kept the focus but no keyboard came back (a turn begun while it was still
                // rising): it is asked for again, once.
                if checksLeft == 3, self.lastKeyboardScreenFrame == nil, let field = self.editingViewInOverlay {
                    PintivUILog.debug("no keyboard after the turn: asked again")
                    field.reloadInputViews()
                }
                if checksLeft > 0 { self.settleAfterTurn(checksLeft - 1) }
            }
        }
    }

    /// The keyboard's last frame is docked in the view as it is now (nil, or a frame from before
    /// the turn, isn't: the keyboard's own frame for the new size is still to come).
    private var isLastKeyboardDocked: Bool {
        guard let frame = lastKeyboardScreenFrame, let window = view.window else { return false }
        let local = view.convert(window.convert(frame, from: window.screen.coordinateSpace), from: window)
        // This size's own: as wide as the view and ending on its bottom edge (a bigger window's
        // frame reaches past a smaller one's edge and would read as a sliver of keyboard).
        let bounds = view.bounds
        return KeyboardOverlap.isDocked(keyboard: local, bounds: bounds) && abs(local.maxY - bounds.maxY) <= 1
            && abs(local.width - bounds.width) <= 1
    }

    /// How long after a turn's end the keyboard's own frame is waited for (the simulator's comes up
    /// to 0.8 s after).
    static let keyboardAfterTurnWait: TimeInterval = 1.2
    /// How long the sheet waits before following a keyboard that goes down while the field keeps
    /// the focus (a turn starting).
    static let keyboardDownWait: TimeInterval = 0.3
    /// How long a keyboard over the sheet is given before it's put down (`keepSheetClearOfKeyboard`).
    static let keyboardConfirmWait: TimeInterval = 0.35

    /// Bumped by each keyboard notification (`keyboardWillChange`), each turn's start and the
    /// keyboard's observers going: a wait or a check begun before it does nothing.
    private var keyboardFrameGeneration = 0

    /// Something in the overlay has the keyboard focus (the comment field, a reply).
    /// Looked for in the overlay's own views (a bounded walk: it runs once at a turn's end).
    private var isEditingInOverlay: Bool { editingViewInOverlay != nil }

    private var editingViewInOverlay: UIView? {
        var stack: [UIView] = [view]
        var seen = 0
        while let next = stack.popLast(), seen < 4000 {
            seen += 1
            if next.isFirstResponder { return next }
            stack.append(contentsOf: next.subviews)
        }
        return nil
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
        // A new size refits the picture now, so the shift below (and the pins) use its new place,
        // in the same pass (never a jump once the turn has ended).
        if sizeChanged { canvas.layoutIfNeeded() }
        canvasContainer.transform = CGAffineTransform(translationX: 0, y: -sheetShift)
        sentPinsHost.transform = .identity
        sentPinsHost.frame = bounds
        sentPinsHost.transform = canvasContainer.transform
        canvasAccessibility.frame = bounds

        borderView.frame = bounds
        let isPad = traitCollection.userInterfaceIdiom == .pad
        borderView.cornerRadii = ScreenBorderView.screenCornerRadii(
            model: cutoutModel, bounds: bounds, safeAreaInsets: view.safeAreaInsets, isPad: isPad,
            orientation: view.window?.windowScene?.interfaceOrientation ?? .unknown)

        // The top strip: × and, with pins on, the filter button. In the status bar's strip while
        // it is hidden (feedback mode), beside the camera cutout's widest state; text-only keeps
        // the status bar (and an app that doesn't let view controllers hide it keeps it always),
        // so they go below it.
        let cutout = usesStatusBarStrip
            ? CutoutGeometry.cutout(model: cutoutModel, bounds: bounds, safeAreaTop: view.safeAreaInsets.top, isPad: isPad)
            : nil
        // Sideways, × and the filter go in the side margins beside the cutout when there's room.
        var sideCutoutLength: CGFloat?
        if !isPad, bounds.width > bounds.height {
            let upright = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            let side = max(view.safeAreaInsets.left, view.safeAreaInsets.right)
            sideCutoutLength = CutoutGeometry.cutout(model: cutoutModel, bounds: upright, safeAreaTop: side, isPad: false)
                .map { TopStripGeometry.widestCutout($0, in: upright).width }
        }
        let strip = TopStripGeometry.layout(bounds: bounds, safeAreaInsets: view.safeAreaInsets, cutout: cutout,
                                            inStrip: usesStatusBarStrip, hasFilter: pinsMode?.showsNumberedPins == true && mode == .screenshot,
                                            cornerRadius: isPad ? 0 : borderView.cornerRadii.largest,
                                            sideCutoutLength: sideCutoutLength)
        topStrip = strip
        cancelButton.frame = strip.close
        #if DEBUG
        layoutDebugIsland(cutout: cutout)
        #endif
        // The sent pins first: the pins' controls keep clear of them where they are now.
        layoutSentPins()
        if let pinsMode, mode == .screenshot {
            // In this layout pass: the pins are laid out just below, no new pass needed.
            if sizeChanged { pinsMode.place(inLayoutPass: true) }
            cancelButton.frame = pinsMode.layout(bounds: bounds, safe: safe, strip: strip)
        }
        cancelButton.layer.shadowPath = UIBezierPath(ovalIn: cancelButton.bounds).cgPath
        drawing?.layout(bounds: bounds, safe: safe, obstacles: pinsMode?.obstacleRects ?? [])

        // The hint pill: centered horizontally, its center about two-thirds down the screen, kept
        // inside the safe area and below the buttons.
        // Waiting for the re-drop (after the sheet's ×, its grabber or a swipe down), near the
        // bottom, on the safe area's edge, as the comment sheet's approved design draws it.
        let pillSize = pill.sizeThatFits(CGSize(width: max(0, safe.width - 48), height: .greatestFiniteMagnitude))
        var pillTopLimit = cancelButton.frame.maxY + 16
        if let pinsMode { pillTopLimit = max(cancelButton.frame.maxY, pinsMode.filterButton.frame.maxY) + 16 }
        let pillBottomLimit = pendingRedrop == nil ? safe.maxY - 16 - pillSize.height
            : min(safe.maxY, bounds.maxY - 16) - pillSize.height
        let pillWanted = pendingRedrop == nil ? (bounds.height * 0.68 - pillSize.height / 2).rounded() : pillBottomLimit
        let pillY = max(pillTopLimit, min(pillBottomLimit, pillWanted))
        pill.frame = CGRect(x: (bounds.midX - pillSize.width / 2).rounded(), y: pillY,
                            width: pillSize.width, height: pillSize.height)

        layoutPinHerePrompt(safe: safe)
        layoutSentChrome(safe: safe)
        layoutDraftOffer(safe: safe)
        layoutSamples(bounds: bounds, safe: safe)
        layoutWholeScreen(bounds: bounds, safe: safe, strip: strip)
        layoutSheet()
        if sizeChanged, pin.isPlaced {
            // A rotation or resize refits the image: work the shift out again for the new sizes.
            updateShift(animated: false)
        }
        layoutPin()
        keepSentNoticeOffSentPins(safe: safe)
        // "Discard your comment?" stays over everything (a toast or card raised above meanwhile too).
        if let discardPrompt { view.bringSubviewToFront(discardPrompt) }
    }

    private func buttonSize(_ button: UIButton, maxWidth: CGFloat, minHeight: CGFloat = 44) -> CGSize {
        let fitted = button.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: min(maxWidth, max(44, ceil(fitted.width))), height: max(minHeight, ceil(fitted.height)))
    }

    /// The sheet's height: its content's, plus the bottom inset, at most what is left above the
    /// keyboard (below the safe area's top); the content scrolls beyond that.
    var sheetHeight: CGFloat {
        let content = sheetContentHeight > 0 ? sheetContentHeight : Self.defaultSheetHeight
        let wanted = content + sheetBottomInset
        return max(0, min(wanted, sheetRoomAvailable)).rounded()
    }

    /// The most the sheet can be: what is left above the keyboard (below the safe area's top). With
    /// the keyboard up, a band of the screenshot stays above the sheet: a tap there moves the pin,
    /// and the keyboard stays up (text-only, with no screenshot, a tap outside the sheet puts it away).
    private var sheetRoomAvailable: CGFloat {
        let keyboard = sheetKeyboard
        return view.bounds.height - keyboard - view.safeAreaInsets.top - (keyboard > 0 ? 40 : 8)
    }

    /// The keyboard the sheet sits on: the keyboard's, or the one a re-drop expects.
    /// Limited to what the view's current size allows: mid-turn, an overlap from the other
    /// orientation never puts the dock off the top.
    private var sheetKeyboard: CGFloat {
        min(max(keyboardOverlap, anticipatedKeyboard),
            KeyboardOverlap.maximum(bounds: view.bounds, safeAreaTop: view.safeAreaInsets.top))
    }

    /// The home indicator's space, or none when the keyboard is up (the sheet sits on it).
    private var sheetBottomInset: CGFloat { sheetKeyboard > 0 ? 0 : view.safeAreaInsets.bottom }

    /// Where the sheet's top is when it is up (overlay coordinates).
    var sheetTop: CGFloat { view.bounds.height - sheetKeyboard - sheetHeight }

    private func layoutSheet() {
        let bounds = view.bounds
        let height = sheetHeight
        // The room the sheet's content has above the keyboard: on a short screen the thumbnails,
        // then "Sounds like", give way (published only when it changes).
        let room = max(0, sheetRoomAvailable - sheetBottomInset).rounded()
        if let composer, abs(composer.sheetRoom - room) > 0.5 { composer.sheetRoom = room }
        let width = min(bounds.width, Self.maxSheetWidth)
        let y = isSheetUp && !isRisePending ? bounds.height - sheetKeyboard - height : bounds.height
        sheet.bottomInset = sheetBottomInset
        sheet.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
        // The sheet's surface reaches on down to the bottom edge, behind the keyboard.
        sheet.reachBelow = max(0, bounds.height - (y + height))
        sheet.reachSideways = max(0, (bounds.width - width) / 2)
        layoutUpdatesPopover()
    }

    // MARK: The Updates popover

    /// Shows, updates or removes the popover as the composer says.
    func refreshUpdatesPopover() {
        guard isViewLoaded, let model = composer, model.showsUpdatesPopover, model.appUpdates != nil else {
            removeUpdatesPopover()
            return
        }
        let popover: UpdatesPopoverView
        if let updatesPopover {
            popover = updatesPopover
        } else {
            popover = UpdatesPopoverView(theme: theme)
            popover.onTap = { [weak self] in self?.composer?.updatesPopoverTapped() }
            let dismiss = UIControl()
            dismiss.backgroundColor = .clear
            dismiss.isAccessibilityElement = false
            dismiss.accessibilityIdentifier = "pintiv.updatesPopover.outside"
            dismiss.addAction(UIAction { [weak self] _ in self?.composer?.hideUpdatesPopover() }, for: .touchUpInside)
            view.addSubview(dismiss)
            view.addSubview(popover)
            if sheetTapForPopover.view == nil { sheet.addGestureRecognizer(sheetTapForPopover) }
            updatesPopover = popover
            updatesPopoverDismiss = dismiss
        }
        if let dismiss = updatesPopoverDismiss { view.bringSubviewToFront(dismiss) }
        popover.configure(title: model.updatesPopoverTitle, detail: model.updatesPopoverDetail)
        view.bringSubviewToFront(popover)
        view.setNeedsLayout()
    }

    @objc private func sheetTappedForPopover(_ tap: UITapGestureRecognizer) {
        composer?.sheetTapped(at: tap.location(in: nil))
    }

    private func removeUpdatesPopover() {
        updatesPopover?.removeFromSuperview()
        updatesPopover = nil
        updatesPopoverDismiss?.removeFromSuperview()
        updatesPopoverDismiss = nil
    }

    /// Above the sheet, its pointer over the Updates switch; hidden while the sheet is down.
    private func layoutUpdatesPopover() {
        guard let popover = updatesPopover else { return }
        popover.isHidden = !isSheetUp || sheet.isHidden
        let bounds = view.bounds
        let safe = bounds.inset(by: view.safeAreaInsets)
        let size = popover.sizeThatFits(CGSize(width: max(0, safe.width - UpdatesPopoverView.margin * 2),
                                               height: .greatestFiniteMagnitude))
        let chipMidX = composer?.updatesChipFrame.map { view.convert($0, from: nil).midX }
        let placement = UpdatesPopoverLayout.placement(chipMidX: chipMidX, size: size, bounds: bounds, safe: safe,
                                                       sheetTop: sheet.frame.minY)
        popover.frame = placement.frame
        popover.pointerCenterX = placement.pointerX
        // Everything above the sheet; a tap in the sheet closes it too (`sheetTapForPopover`).
        updatesPopoverDismiss?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, sheet.frame.minY))
        updatesPopoverDismiss?.isHidden = popover.isHidden
    }

    /// The canvas geometry in overlay coordinates, with the sheet shift.
    var geometry: CanvasGeometry {
        var geometry = canvas.geometry
        geometry.sheetShift = sheetShift
        return geometry
    }

    /// Taps and drags move the pin: always on the screenshot, also while the dock is open (not in
    /// text-only, which has no pin).
    var canMovePin: Bool { mode != .textOnly }

    private func layoutPin() {
        layoutSentPins()
        pinView.isUserInteractionEnabled = canMovePin
        guard let position = pin.position, mode == .screenshot else {
            pinView.isHidden = true
            elementOutline?.isHidden = true
            samples?.ownPinMoved(tip: nil)
            return
        }
        pinView.isHidden = false
        layoutElementOutline()
        let tip = geometry.overlayPoint(forNormalized: position)
        pinView.placeTip(at: tip)
        // A sample pin over the person's own pin steps aside while the comment is written.
        samples?.ownPinMoved(tip: tip)
        pinView.accessibilityValue = PintivStrings.pinValue(position)
        if !magnifier.isHidden { showMagnifier(tip: tip) }
    }

    /// The dashed outline around the element under the pin, with the image (and the sheet's shift).
    @_optimize(size)
    private func layoutElementOutline() {
        guard let rect = outlineRect, pin.isPlaced, mode == .screenshot else {
            elementOutline?.isHidden = true
            return
        }
        // In the layer that takes the screenshot's own transform (placed on the unshifted screen),
        // so it moves with the screen in every frame of the sheet's shift, never ahead of it.
        let outline = elementOutline ?? {
            let outline = ElementOutlineView(color: theme.primary)
            sentPinsHost.insertSubview(outline, at: 0)
            elementOutline = outline
            return outline
        }()
        let topLeft = unshiftedPoint(forNormalized: CGPoint(x: rect.minX, y: rect.minY))
        let bottomRight = unshiftedPoint(forNormalized: CGPoint(x: rect.maxX, y: rect.maxY))
        outline.frame = CGRect(x: topLeft.x, y: topLeft.y, width: max(0, bottomRight.x - topLeft.x),
                               height: max(0, bottomRight.y - topLeft.y))
            .insetBy(dx: -ElementOutlineView.outset, dy: -ElementOutlineView.outset)
        outline.isHidden = false
    }

    /// Tests: the outline around `rect` (0 to 1 of the screenshot), as if found under the pin.
    func showOutlineForTests(_ rect: CGRect) {
        outlineRect = rect
        layoutElementOutline()
    }

    /// Finds the element under the pin again (the outline follows it). Main thread, bounded.
    func refreshElementOutline() {
        guard mode == .screenshot, let position = pin.position, let window = elementsWindow?() else {
            outlineRect = nil
            elementOutline?.isHidden = true
            return
        }
        outlineRect = PinElements.frame(atNormalized: position, in: window)
        layoutElementOutline()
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
        // While the app scrolls, the controls (the stepper and markers count live) stay; the hint
        // hides (`updatePillVisibility`).
        let faded = faded && mode == .screenshot && !isAppLive
        guard faded != areControlsFaded else { return }
        areControlsFaded = faded
        let alpha: CGFloat = faded ? 0 : 1
        let changes = {
            self.cancelButton.alpha = alpha
            self.pill.alpha = alpha
            self.wholeScreenPill.alpha = alpha
            self.pinsMode?.setControlsAlpha(alpha)
            self.drawing?.setControlsAlpha(alpha)
            self.samples?.setControlsAlpha(alpha)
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
        magnifier.prime(canvas.imageView.image)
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
        // VoiceOver starts on "Comment on the whole screen" (its way in), else on the screenshot.
        updateWholeScreenChrome()
        UIAccessibility.post(notification: .screenChanged,
                             argument: wholeScreenPill.isHidden ? canvasAccessibility : wholeScreenPill)
    }

    func showTextOnly() {
        loadViewIfNeeded()
        hideDraftOffer()
        endPinsMode()
        endSandboxSamples()
        endDrawing()
        endPinHere()
        endRedrop()
        endAppLive()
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
        setSheet(up: true, animated: !reduceMotion())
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
        if hidden {
            magnifier.clear()
        } else {
            magnifier.prime(canvas.imageView.image)
        }
        pinView.isHidden = hidden || !pin.isPlaced
        if !hidden { layoutPin() }
    }

    /// Frees the screenshot at once (Cancel, or "No screenshot").
    func releaseScreenshot() {
        canvas.setImage(nil, pixelSize: .zero, tint: .clear)
        magnifier.clear()
        borderView.isHidden = true
        pin.remove()
        sheetShift = 0
        if mode == .screenshot || mode == .capturing {
            pinView.isHidden = true
        }
    }

    /// The overlay is closing: the composer and its sheet go.
    func tearDown() {
        // The keyboard goes first, with nobody listening: no relayout of an overlay that's going
        // (each keyboard notification would lay the whole overlay out, animated).
        stopObservingKeyboard()
        composer?.cancelFocus()
        if isViewLoaded { UIView.performWithoutAnimation { view.endEditing(true) } }
        endPinsMode()
        endSandboxSamples()
        endDrawing()
        endPinHere()
        endRedrop()
        endAppLive()
        releaseScreenshot()
        review?.dismiss(animated: false)
        whatsSent?.dismiss(animated: false)
        whatsSent = nil
        composerObservers = []
        composer = nil
        removeUpdatesPopover()
        sheet.removeContent()
        sentPins.forEach { $0.removeFromSuperview() }
        sentPins = []
        sentInPinMode = false
        hintSpent = false
        undoToast?.removeFromSuperview()
        undoToast = nil
        stopObservingKeyboard()
    }

    @objc private func backgroundTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, keyboardOverlap > 0 else { return }
        // The dock: a tap on the screenshot moves the pin and the keyboard stays.
        if composer != nil, mode == .screenshot { return }
        dropKeyboard()
    }

    /// Whether `point` (overlay coordinates) is on × or the filter button, with an 8 pt margin.
    func isOnTopControls(_ point: CGPoint) -> Bool {
        topButtonFrames().contains { $0.insetBy(dx: -8, dy: -8).contains(point) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // "Discard your comment?" takes every touch until it is answered.
        if let prompt = discardPrompt, touch.view?.isDescendant(of: prompt) == true { return false }
        if gestureRecognizer === touchDown {
            // Only a finger on the screenshot or the pin, never on a control or the sheet.
            guard mode == .screenshot, !(touch.view is UIControl) else { return false }
            if isSheetUp, touch.location(in: view).y >= sheetTop { return false }
            return touch.view === pinView || touch.view?.isDescendant(of: canvasContainer) == true
        }
        guard gestureRecognizer === backgroundTap else { return true }
        // Only touches outside the sheet (the sheet's own controls keep theirs).
        return !(isSheetUp && touch.location(in: view).y >= sheetTop)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === scrollPan { return scrollPanShouldBegin() }
        if gestureRecognizer === dockSwipe { return dockSwipeShouldBegin() }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === backgroundTap || gestureRecognizer === touchDown || other === touchDown
    }

    // MARK: Actions

    @objc private func cancelTapped() { requestCancel() }

    /// VoiceOver's escape gesture steps back: with pins on, it closes the filters sheet or the
    /// thread popover first; from sign-in to the composer, otherwise Cancel.
    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            // "Discard your comment?": escape keeps it.
            if discardPrompt != nil {
                discardPromptAnswered(keep: true)
                return true
            }
            if let pinsMode, pinsMode.handleEscape() { return true }
            if let drawing, drawing.handleEscape() { return true }
            if let composer, composer.screen == .signIn {
                composer.signIn?.notNow()
                return true
            }
            requestCancel()
            return true
        }
    }

    @objc private func canvasTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        canvasTap(at: recognizer.location(in: view))
    }

    /// A tap on the screenshot at `point` (overlay coordinates). The tap recognizer's handler, and
    /// a seam for tests.
    func canvasTap(at point: CGPoint) {
        guard mode == .screenshot, discardPrompt == nil else { return }
        // The app is scrolling (or the screen freezing again): no pin drops on a screen that isn't
        // the one its screenshot will show.
        if isAppLive { return }
        // The top buttons (× and the filter button) are never a place to drop or move a pin.
        if isOnTopControls(point) { return }
        // A tap on the sheet's area belongs to the sheet.
        if isSheetUp, point.y >= sheetTop { return }
        // pinHere: the prompt hides on the first tap (this tap drops the pin, as any other).
        hidePinHerePrompt()
        // A pin sent in this pin mode: its thread opens (or closes), as any of your pins.
        if let sent = sentPinView(at: point), sentPinTapped(sent) { return }
        // Pins on: a tap outside an open thread closes it (and drops nothing).
        if let pinsMode, pinsMode.handleCanvasTap() { return }
        // The sandbox samples: a tap outside an open sample card closes it (and drops nothing).
        if let samples, samples.handleCanvasTap() { return }
        guard let normalized = geometry.normalizedPoint(forOverlayPoint: point) else { return }
        placeOrMove(to: normalized)
    }

    /// Places the pin or moves it there. The entry point of taps and accessibility.
    func placeOrMove(to normalized: CGPoint) {
        guard mode == .screenshot else { return }
        moveCandidates = []
        moveIndex = -1
        let wasSheetDown = !isSheetUp
        let isNew = pin.place(at: normalized)
        let animate = !reduceMotion()
        delegate?.overlayPinDidChange(pin.position)
        if isNew {
            // pinHere: the prompt goes once a pin drops, whichever way (a tap, VoiceOver).
            hidePinHerePrompt()
            // The session puts the composer in the sheet first, so the sheet rises with it (a
            // re-drop: the same composer, read from `pendingRedrop` before it's cleared).
            delegate?.overlayDidPlacePin()
            if pendingRedrop != nil {
                // The dock lands where it will sit on the keyboard, and the screen slides up with
                // it, in one motion (the keyboard's own notification then changes nothing).
                anticipatedKeyboard = redropKeyboardHeight
                endRedrop()
                composer?.requestFocus()
                scheduleAnticipationEnd()
            } else if wasSheetDown {
                // The dock rises for a comment kept open (its pin was removed, then dropped again):
                // the keyboard comes with it, as with a new comment's.
                composer?.requestFocus()
            }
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
        }
        refreshElementOutline()
        updateAccessibility()
    }

    /// Removes the pin and lowers the sheet: back to feedback mode.
    func removePin() {
        guard pin.isPlaced, canMovePin else { return }
        pin.remove()
        delegate?.overlayPinDidChange(nil)
        dropKeyboard()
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
        refreshElementOutline()
    }

    /// A pin drag starts: the magnifier shows over the tip.
    func beginPinDrag() {
        guard mode == .screenshot, let position = pin.position else { return }
        dragStartPosition = position
        holdsShift = true
        Haptics.dragStarted()
        showMagnifier(tip: geometry.overlayPoint(forNormalized: position))
    }

    /// The pin is released: the magnifier hides and the image settles above the sheet.
    func endPinDrag() {
        hideMagnifier()
        // Moved while a comment is open (before Send): a nudge, counted (never where).
        if let start = dragStartPosition, let end = pin.position, start != end, composer != nil {
            PintivStore.shared.emit(.pinNudged)
        }
        dragStartPosition = nil
        holdsShift = false
        moveCandidates = []
        moveIndex = -1
        updateShift(animated: !reduceMotion())
        delegate?.overlayPinDidChange(pin.position)
        updateAccessibility()
        UIAccessibility.post(notification: .layoutChanged, argument: pinView)
    }

    @objc private func pinLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let removable = pin.isPlaced && canMovePin
        removePin()
        // The long press's "remove pin" haptic (impact, light).
        if removable { Haptics.pinRemoved() }
    }

    // MARK: Sheet and shift

    @_optimize(size)
    private func setSheet(up: Bool, animated: Bool) {
        let wasUp = isSheetUp
        // Closing, animated: the markers wait for the sheet to be down.
        if wasUp, !up, animated { pinsMode?.holdMarkers() }
        if up { pinsMode?.releaseMarkers(animated: false) }
        isSheetUp = up
        if up {
            sheet.isHidden = false
        }
        updateDockHandle()
        updatePillVisibility()
        // Text-only: the pins hide. While the person's own pin and the composer are up, or the pin
        // is lifted to drop again, the other pins stay in sight but take no taps: a tap drops the pin
        // rather than opening a thread.
        pinsMode?.setSuppressed(mode != .screenshot)
        pinsMode?.setComposing(isComposingComment)
        // The sandbox samples stay, as the design draws them, while a comment is written or its pin
        // waits to drop again, but take no part in it: no taps, the label behind the dock.
        samples?.setSuppressed(mode != .screenshot)
        samples?.setComposing(isComposingComment)
        drawing?.setSheetUp(mode != .screenshot || up)
        if !up { isRisePending = false }
        guard wasUp != up || sheet.frame.isEmpty else { return }
        if up, !wasUp, animated || reduceMotion(), composer != nil, sheetKeyboard == 0 {
            // A new comment's field asks for the keyboard. The sheet is laid out whole first (below
            // the edge), then rises at once with the screen's shift, in the keyboard's own curve, to
            // where the keyboard will be (the last one seen, else the usual one); the keyboard's
            // notification then finds it there. Never waiting on the keyboard: the system can take a
            // long moment to show its first one. No keyboard after all: `scheduleAnticipationEnd`.
            isRisePending = true
            UIView.performWithoutAnimation {
                layoutSheet()
                sheet.layoutIfNeeded()
            }
            isRisePending = false
            let seen = Self.lastSeenKeyboardSize == view.bounds.size ? Self.lastSeenKeyboard : 0
            anticipatedKeyboard = KeyboardOverlap.expected(seen: seen, bounds: view.bounds,
                                                           safeAreaTop: view.safeAreaInsets.top)
            scheduleAnticipationEnd()
            let changes = {
                self.layoutSheet()
                self.sheet.layoutIfNeeded()
                if self.pin.isPlaced { self.updateShift(animated: false) }
            }
            if reduceMotion() {
                fadeInSheet(after: changes)
            } else if view.window != nil {
                UIView.animate(withDuration: KeyboardOverlap.riseDuration, delay: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction,
                                         Self.animationOptions(curve: KeyboardOverlap.riseCurve)],
                               animations: changes)
            } else {
                changes()
            }
            return
        }
        if up, !wasUp, !animated, reduceMotion(), view.window != nil {
            // Reduce Motion: the sheet fades in where it sits.
            layoutSheet()
            sheet.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.sheet.alpha = 1
            }
            return
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutSheet()
            } completion: { _ in
                if !self.isSheetUp {
                    self.sheet.isHidden = true
                    self.pinsMode?.releaseMarkers(animated: true)
                }
            }
        } else {
            layoutSheet()
            if !up {
                sheet.isHidden = true
                pinsMode?.releaseMarkers(animated: false)
            }
        }
    }

    /// Reduce Motion's rise: the sheet (and the screen's shift) take their places unseen, then the
    /// sheet fades in; nothing moves on screen.
    @_optimize(size)
    private func fadeInSheet(after changes: () -> Void) {
        sheet.alpha = 0
        changes()
        guard view.window != nil else {
            sheet.alpha = 1
            return
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.sheet.alpha = 1
        }
    }

    /// A comment is open: the dock is up, the pin is lifted to drop again, or the dock's Draw has
    /// the drawing tools open for it. The other pins take no taps and the filter button waits.
    var isComposingComment: Bool {
        isSheetUp || pendingRedrop != nil || discardPrompt != nil || (drawing?.isOpen == true && composer != nil)
    }

    fileprivate func setSheetUpForComposer() {
        setSheet(up: true, animated: !reduceMotion())
        view.setNeedsLayout()
    }

    /// Moves the canvas up just enough for the pin to stay visible above the sheet.
    func updateShift(animated: Bool) {
        guard let position = pin.position, isSheetUp, mode == .screenshot else {
            holdsShift = false
            sheetShift = 0
            applyShift(animated: animated)
            return
        }
        var unshifted = geometry
        unshifted.sheetShift = 0
        let tip = unshifted.overlayPoint(forNormalized: position)
        let wanted = CanvasGeometry.sheetShift(forUnshiftedTipY: tip.y, viewportHeight: view.bounds.height,
                                               sheetHeight: view.bounds.height - sheetTop,
                                               margin: Self.pinMargin, pinHeight: Self.pinReachAboveTip,
                                               topLimit: pinTopLimit(tipX: tip.x))
        sheetShift = CanvasGeometry.heldShift(current: sheetShift, wanted: wanted, holding: holdsShift)
        applyShift(animated: animated)
    }

    /// How far the drawn pin reaches above its tip: its body and the edge around it.
    static let pinReachAboveTip: CGFloat = PinView.bodyHeight + PinView.edgeWidth

    /// The room kept between the pin's top and what is above it (the screen's top, × or the filter
    /// button) when the screen moves up for the sheet.
    static let pinTopGap: CGFloat = 4

    /// The highest the pin's top may go when the screen moves up for the sheet: below the safe
    /// area's top, and below × and the filter button when the pin is under one of them.
    @_optimize(size)
    private func pinTopLimit(tipX: CGFloat) -> CGFloat {
        PinTopLimit.limit(tipX: tipX, safeTop: view.safeAreaInsets.top, buttons: topButtonFrames(),
                          halfWidth: PinView.bodyWidth / 2 + PinView.edgeWidth, gap: Self.pinTopGap,
                          pinHeight: Self.pinReachAboveTip, sheetTop: sheetTop)
    }

    /// × and the filter button as they show (overlay coordinates).
    private func topButtonFrames() -> [CGRect] {
        var frames: [CGRect] = []
        if !cancelButton.isHidden { frames.append(cancelButton.frame) }
        if let filter = pinsMode?.filterButton, !filter.isHidden, let parent = filter.superview {
            frames.append(parent.convert(filter.frame, to: view))
        }
        return frames
    }

    /// The screenshot, the person's pin and the other pins (in their own layer, outside the
    /// canvas's container) move together, in one animation.
    private func applyShift(animated: Bool) {
        let changes = {
            self.canvasContainer.transform = CGAffineTransform(translationX: 0, y: -self.sheetShift)
            self.sentPinsHost.transform = self.canvasContainer.transform
            self.layoutPin()
            // Feedback mode only, as in the layout pass (text-only lays × out without the pins).
            if self.mode == .screenshot { self.pinsMode?.relayout() }
            // The sample pins stay while a comment is written: they move with the shift too.
            if let samples = self.samples, self.mode == .screenshot {
                let geometry = self.geometry
                samples.follow { geometry.overlayPoint(forNormalized: $0) }
            }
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
        canvasAccessibility.isHidden = mode != .screenshot
        let hasPin = pin.isPlaced
        canvasAccessibility.accessibilityHint = hasPin ? PintivStrings.canvasHintPinned : PintivStrings.canvasHintNoPin
        canvasAccessibility.accessibilityValue = pin.position.map(PintivStrings.pinValue)
        let actions = accessibilityActions()
        canvasAccessibility.accessibilityCustomActions = actions
        pinView.accessibilityCustomActions = actions
        cancelButton.accessibilityLabel = PintivStrings.cancel
    }

    private func accessibilityActions() -> [UIAccessibilityCustomAction] {
        guard mode == .screenshot else { return [] }
        guard pin.isPlaced else {
            let actions = [UIAccessibilityCustomAction(name: PintivStrings.placePinAtCenter) { [weak self] _ in
                PintivFailSafe.value(.sheet, fallback: false) { self?.accessibilityPlaceAtCenter() ?? false }
            }]
            return actions
        }
        let step = PinModel.accessibilityStep
        let moves: [(String, CGFloat, CGFloat)] = [
            (PintivStrings.moveUp, 0, -step), (PintivStrings.moveDown, 0, step),
            (PintivStrings.moveLeft, -step, 0), (PintivStrings.moveRight, step, 0),
        ]
        var actions = moves.map { name, dx, dy in
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                PintivFailSafe.value(.sheet, fallback: false) { self?.accessibilityNudge(dx: dx, dy: dy) ?? false }
            }
        }
        if elementsWindow?() != nil {
            actions.append(UIAccessibilityCustomAction(name: PinNudgeStrings.movePin) { [weak self] _ in
                PintivFailSafe.value(.sheet, fallback: false) { self?.accessibilityMovePin() ?? false }
            })
        }
        actions.append(UIAccessibilityCustomAction(name: PintivStrings.removePin) { [weak self] _ in
            PintivFailSafe.run(.sheet) { self?.removePin() }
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

    /// VoiceOver's "Move pin": the pin steps to the next element nearest where it was when the
    /// steps started (then around again); the outline follows. False when there's none.
    @discardableResult
    @_optimize(size)
    func accessibilityMovePin() -> Bool {
        guard mode == .screenshot, let position = pin.position, let window = elementsWindow?() else { return false }
        if moveCandidates.isEmpty {
            moveCandidates = PinElements.nearby(position, in: window)
            moveIndex = -1
        }
        guard !moveCandidates.isEmpty else { return false }
        let candidates = moveCandidates
        let index = (moveIndex + 1) % candidates.count
        let target = candidates[index]
        placeOrMove(to: CGPoint(x: target.midX, y: target.midY))
        // `placeOrMove` starts the steps over (a tap, a new pin): these steps go on.
        moveCandidates = candidates
        moveIndex = index
        if composer != nil { PintivStore.shared.emit(.pinNudged) }
        if let value = pin.position.map(PintivStrings.pinValue) {
            UIAccessibility.post(notification: .announcement, argument: value)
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
        controller.sentPinFrame = { [weak self] key in self?.sentPinFrame(key) }
        pinsMode = controller
        // Over the screenshot and its border, under the person's own pin, the controls and the sheet.
        view.insertSubview(controller.layer, belowSubview: samples?.layer ?? pinView)
        // The hint pill under the pins: a pin in its band stays in sight (pins win).
        view.insertSubview(pill, belowSubview: controller.layer)
        updatePillVisibility()
        controller.setComposing(isComposingComment)
        controller.setControlsAlpha(areControlsFaded ? 0 : 1)
        controller.reload()
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// Pins go (text-only, or the overlay closes).
    func endPinsMode() {
        pinsMode?.tearDown()
        pinsMode = nil
        // Pin mode ended inside feedback (text only, pins turned off): a not-sent notice's Open that
        // only pin mode could follow goes, once whatever replaces it is in place.
        DispatchQueue.main.async { PintivFailSafe.run(.other) { ThreadUnsent.refreshNoticeOpen() } }
    }

    /// A pins call answered `403 feature_off`: back to 0.2.0's pin mode, quietly. The pins and
    /// their controls go; the hint pill comes back (unless the sheet is up, as in 0.2.0); the
    /// person's own pin and the composer stay.
    func pinsFeatureTurnedOff() {
        guard let old = pinsMode else { return }
        endPinsMode()
        delegate?.overlayPinsDidTurnOff()
        // Another pin mode from here on: its hint shows once, as when pin mode opens.
        hintSpent = false
        updatePillVisibility()
        // App Review is its own feature: its layer comes back alone (no numbered pins).
        if old.context.review != nil, old.showsNumberedPins {
            var context = old.context
            context.numberedPins = false
            startPinsMode(context)
        }
        // The numbered pins went: the samples may show now (or once App Review's layer is known).
        updateSandboxSamples()
        updateAccessibility()
        view.setNeedsLayout()
    }

    /// App Review's thread or tip came or went: the hint pill makes way for it, and comes back.
    func pinsModeReviewLayerChanged() {
        updatePillVisibility()
        view.setNeedsLayout()
    }

    /// "Tap anywhere to leave feedback" shows in pin mode, with pins on too,
    /// until a pin drops: not while the dock is up, the drawing tools are open, a tour tip or
    /// pinHere's prompt has its place, a pin's thread (or App Review's tip) is open, a bubble of pins is spread out,
    /// or after a Send (the toast says a
    /// tap comments again), nor over the report toast. While the pin waits to drop again it reads
    /// "Your comment is kept. Tap where to pin it.". With pins on it sits under their layer, so a pin is never hidden by it.
    @_optimize(size)
    func updatePillVisibility() {
        // Once a comment, a thread, the drawing tools or a sample's card took the screen in this pin
        // mode, the hint has done its job: shown once per pin mode.
        // A card held in sight between two threads counts as one open.
        let cardShown = pinsMode?.isThreadOpen == true || pinsMode?.heldCard != nil
        if mode == .screenshot, isSheetUp || sentInPinMode || cardShown || drawing?.isOpen == true
            || samples?.isCardOpen == true {
            hintSpent = true
        }
        let hidden = !showsRedropPill && (mode != .screenshot || isSheetUp || discardPrompt != nil || drawing?.isOpen == true
            || sentInPinMode || hintSpent || cardShown || pinsMode?.reportToast != nil
            || pinsMode?.askCard != nil || draftOffer != nil || pinsMode?.clusters.isSpread == true
            || !pinHerePrompt.isHidden || pinHereStage == .spreading || samples?.isCardOpen == true || isAppLive)
        setPillHidden(hidden)
        updateWholeScreenChrome()
    }

    /// The pill comes and goes with a short fade, in place (no movement, so Reduce Motion too).
    @_optimize(size)
    private func setPillHidden(_ hidden: Bool) {
        guard pill.isHidden != hidden else { return }
        guard view.window != nil, mode == .screenshot else {
            pill.isHidden = hidden
            return
        }
        UIView.transition(with: pill, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction,
                                                              .beginFromCurrentState]) {
            self.pill.isHidden = hidden
        }
    }

    /// A pin's thread or the report toast came or went: the pill makes way for it, and comes back
    /// after.
    func pinsThreadDidChange() {
        updatePillVisibility()
        view.setNeedsLayout()
        onThreadChanged?()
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

// MARK: The sandbox samples

extension OverlayViewController {
    /// Pin mode may show the sandbox samples (feedback mode only). They show only while pin mode
    /// has nothing else on this screen: no numbered pins, no review pins, none of the
    /// person's own pins and no open-a-screen tip, and only once the screen's pins are known.
    func startSandboxSamples(_ context: SandboxSamplesController.Context) {
        loadViewIfNeeded()
        guard mode == .screenshot, samples == nil, samplesContext == nil else { return }
        samplesContext = context
        samplesShownCounted = false
        updateSandboxSamples()
    }

    /// Pin mode's pins, review pins or tip changed, or their fetch ended.
    func pinsModeScreenContentChanged() {
        updateSandboxSamples()
    }

    /// Shows or hides the samples for what pin mode has on this screen now. Anything of pin
    /// mode's own takes the screen at once (the samples go, their card too); the samples show only
    /// once every fetch ended with nothing, and not beside a comment already sent in this pin mode.
    func updateSandboxSamples() {
        guard let context = samplesContext, mode == .screenshot else { return }
        if let pinsMode, pinsMode.hasScreenContent {
            hideSandboxSamples()
            return
        }
        guard samples == nil, pinsMode?.isLoadingScreenContent != true, sentPins.isEmpty else { return }
        showSandboxSamples(context)
    }

    /// The samples' views, over the pins, under the person's own pin, the controls and the sheet.
    private func showSandboxSamples(_ context: SandboxSamplesController.Context) {
        let controller = SandboxSamplesController(context: context, overlay: self, theme: theme,
                                                  countsShown: !samplesShownCounted)
        samplesShownCounted = true
        samples = controller
        view.insertSubview(controller.layer, belowSubview: pinView)
        controller.setComposing(isComposingComment)
        controller.setSteppedAside(drawing?.isOpen == true)
        controller.setControlsAlpha(areControlsFaded ? 0 : 1)
        updatePillVisibility()
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// The samples' views go (pin mode has something else on this screen); they may come back.
    private func hideSandboxSamples() {
        guard let controller = samples else { return }
        controller.tearDown()
        samples = nil
        updatePillVisibility()
        view.setNeedsLayout()
    }

    /// A sample card opened or closed: the hint pill hides while one is open (as the preview's).
    func sampleCardDidToggle() {
        updatePillVisibility()
    }

    /// The samples go for good (text-only, or the overlay closes).
    func endSandboxSamples() {
        samplesContext = nil
        samples?.tearDown()
        samples = nil
    }

    /// The samples' pins, label and card: the label above the app's tab bar and above the bottom
    /// chrome (the sent bar, the toast, the pins' stepper); the card between the top strip and them.
    fileprivate func layoutSamples(bounds: CGRect, safe: CGRect) {
        guard let samples, mode == .screenshot else { return }
        var bottom = safe.maxY - 8
        var chrome: [UIView] = [undoToast].compactMap { $0 }
        if let stepper = pinsMode?.stepper { chrome.append(stepper) }
        for item in chrome where !item.isHidden && item.superview != nil && !item.frame.isEmpty {
            bottom = min(bottom, item.convert(item.bounds, to: view).minY - 8)
        }
        var top = max(safe.minY, cancelButton.frame.maxY) + 8
        if let pinsMode { top = max(top, pinsMode.filterButton.frame.maxY + 8) }
        let geometry = geometry
        samples.layout(bounds: bounds, safe: safe, topLimit: top, bottomLimit: bottom) { geometry.overlayPoint(forNormalized: $0) }
    }
}

// MARK: Drawing (features.drawing)

extension OverlayViewController {
    /// Pin mode gets the drawing tools, closed until the dock's Draw opens them. Feedback mode only.
    func startDrawing() {
        loadViewIfNeeded()
        guard mode == .screenshot, drawing == nil else { return }
        let controller = DrawingModeController(overlay: self)
        drawing = controller
        // The marks over the screenshot, inside its container (they move with the sheet's shift);
        // the controls over the pins, under the sheet.
        canvasContainer.addSubview(controller.canvasView)
        for control in [controller.colorMenu, controller.toolbar, controller.doneButton] as [UIView] {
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
    /// pill goes. Opened for a comment (the dock's Draw), the filter button keeps waiting.
    func drawingToolsDidToggle(open: Bool) {
        // The tools take the bottom of the screen: "Continue your comment?" goes (kept for later).
        if open { hideDraftOffer() }
        pinsMode?.setSteppedAside(open)
        samples?.setSteppedAside(open)
        pinsMode?.setComposing(isComposingComment)
        samples?.setSuppressed(mode != .screenshot)
        samples?.setComposing(isComposingComment)
        updatePillVisibility()
        updateAccessibility()
        view.setNeedsLayout()
    }

    /// Done: the session hands the composer the marks (or makes one, with no pin), then the dock
    /// rises with the keyboard, as after a pin is dropped.
    func drawingDidTapDone() {
        guard mode == .screenshot, !isSheetUp else { return }
        delegate?.overlayDidTapDrawingDone()
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: true, animated: animate)
        updateShift(animated: animate)
        updateAccessibility()
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
        composer?.requestFocus()
    }
}

// MARK: The composer and sign-in

extension OverlayViewController {
    /// iOS's color picker for the drawing's "Custom color…", over the overlay.
    func presentColorPicker(_ picker: UIColorPickerViewController) {
        guard isViewLoaded, view.window != nil, presentedViewController == nil else { return }
        present(picker, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// The color picker goes with the drawing tools.
    func dismissColorPicker() {
        guard let picker = presentedViewController as? UIColorPickerViewController, !picker.isBeingDismissed else { return }
        picker.dismiss(animated: false)
    }
}

// MARK: Swiping the dock down: the pin lifts and drops again

/// How the comment sheet closed, for `pinRedropped`'s and `commentSheetClosed`'s `via`, as on
/// Android: `swipe_down` (the swipe, the grabber and VoiceOver's action) or `close_button` (its ×).
enum PinRedropVia: String, Equatable, Sendable {
    case swipeDown = "swipe_down"
    case close = "close_button"
}

extension OverlayViewController {
    /// How far (or how fast) a drag down on the dock has to go to lift the pin.
    static let dockSwipeDistance: CGFloat = 60
    static let dockSwipeVelocity: CGFloat = 600

    /// Whether the dock can be swiped down now: pin mode with the dock up on the comment (not
    /// sign-in), no review or alert over it, the tools closed.
    var canLiftForRedrop: Bool {
        guard mode == .screenshot, isSheetUp, pendingRedrop == nil, let composer, composer.screen == .composer,
              review == nil, presentedViewController == nil, drawing?.isOpen != true
        else { return false }
        return true
    }

    /// The pill reads "Your comment is kept. Tap where to pin it." while the pin waits to drop again
    /// (with pins on too).
    var showsRedropPill: Bool { pendingRedrop != nil && mode == .screenshot && !isSheetUp }

    /// The dock goes down with the keyboard, the unsent pin lifts off and pin mode shows again;
    /// the comment (text, images, drawing) stays for the next tap (`placeOrMove`). False when it
    /// can't (`canLiftForRedrop`).
    @discardableResult
    func liftPinForRedrop(via: PinRedropVia) -> Bool {
        guard canLiftForRedrop else { return false }
        performLift(via: via)
        return true
    }

    /// `liftPinForRedrop`'s work, also after "Discard your comment?" (the sheet is down already).
    private func performLift(via: PinRedropVia) {
        pendingRedrop = via
        redropKeyboardHeight = keyboardOverlap > 0 ? keyboardOverlap : lastKeyboardOverlap
        anticipatedKeyboard = 0
        composer?.hideUpdatesPopover()
        removeUpdatesPopover()
        let animate = !UIAccessibility.isReduceMotionEnabled
        if pin.isPlaced {
            pin.remove()
            delegate?.overlayPinDidChange(nil)
            pinView.isHidden = true
        }
        dropKeyboard()
        pill.configure(text: PintivStrings.redropPill, theme: theme, style: .redrop)
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        view.setNeedsLayout()
        updateAccessibility()
        PintivAccessibility.announce(PintivStrings.redropPill)
    }

    /// The re-drop is over (the pin dropped, or the overlay changed): the pill's words go back.
    func endRedrop() {
        guard pendingRedrop != nil else { return }
        pendingRedrop = nil
        pill.configure(text: PintivStrings.pill, theme: theme)
        pinsMode?.setComposing(isComposingComment)
        samples?.setSuppressed(mode != .screenshot)
        samples?.setComposing(isComposingComment)
        view.setNeedsLayout()
    }

    /// The keyboard didn't come (a hardware keyboard): after a moment the dock sits on what is
    /// really there.
    @_optimize(size)
    fileprivate func scheduleAnticipationEnd(waited: TimeInterval = 0) {
        if waited == 0 { anticipationGeneration &+= 1 }
        let generation = anticipationGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            PintivFailSafe.onMain(.sheet) {
                guard let self, self.anticipationGeneration == generation, self.anticipatedKeyboard > 0 else { return }
                // A keyboard on its way (a busy or slow phone can take seconds): the sheet stays up
                // for it, rather than going down and up again, up to 4 s.
                let field = self.composer?.dockFocus.field
                if waited < 3, field?.isFirstResponder == true || field?.isFocusPending == true {
                    self.scheduleAnticipationEnd(waited: waited + 1)
                    return
                }
                self.anticipatedKeyboard = 0
                self.relayoutAfterKeyboard(duration: 0.25)
            }
        }
    }

    @objc fileprivate func dockHandleTapped() {
        PintivFailSafe.run(.sheet) { sheetSwipedDown() }
    }

    /// Whether the comment holds something a discard would lose: text, an image or a drawn mark.
    var commentHasContent: Bool {
        guard let composer else { return false }
        return !composer.trimmedComment.isEmpty || !composer.images.isEmpty || drawing?.model.hasMarks == true
    }

    /// The sheet swiped down (or its grabber tapped, or VoiceOver's action). With something in the
    /// comment, the sheet and the keyboard go down, the pin stays, and "Discard your comment?"
    /// asks: Keep it lifts the pin as × does, Discard drops the pin and the comment. With nothing
    /// in it, both go at once and pin mode is as it opens. False when the sheet can't close now.
    @discardableResult
    func sheetSwipedDown() -> Bool {
        guard canLiftForRedrop else { return false }
        guard commentHasContent else {
            CommentEvents.commentSheetClosed(via: .swipeDown, kept: false, pinModeOn: true)
            discardComment()
            return true
        }
        showDiscardPrompt()
        return true
    }

    @_optimize(size)
    private func showDiscardPrompt() {
        guard discardPrompt == nil else { return }
        composer?.hideUpdatesPopover()
        removeUpdatesPopover()
        dropKeyboard()
        let prompt = DiscardPromptView(theme: theme, comment: composer?.trimmedComment ?? "")
        prompt.onKeep = { [weak self] in PintivFailSafe.run(.sheet) { self?.discardPromptAnswered(keep: true) } }
        prompt.onDiscard = { [weak self] in PintivFailSafe.run(.sheet) { self?.discardPromptAnswered(keep: false) } }
        prompt.frame = view.bounds
        prompt.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Set first: while it asks, a comment is still open (no hint, no whole-screen pill, the pins
        // and their controls aside).
        discardPrompt = prompt
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        view.addSubview(prompt)
        CommentEvents.discardPromptShown()
        updateAccessibility()
        // VoiceOver: the prompt as an alert, its focus on Keep it.
        UIAccessibility.post(notification: .screenChanged, argument: prompt.keepButton)
    }

    /// "Discard your comment?" answered: Keep it lifts the pin (the comment waits for the next
    /// tap, as after ×); Discard drops the pin and the comment.
    func discardPromptAnswered(keep: Bool) {
        guard let prompt = discardPrompt else { return }
        prompt.removeFromSuperview()
        discardPrompt = nil
        updatePillVisibility()
        CommentEvents.discardPromptAnswered(keep: keep)
        CommentEvents.commentSheetClosed(via: .swipeDown, kept: keep, pinModeOn: true)
        if keep {
            performLift(via: .swipeDown)
        } else {
            discardComment()
        }
    }

    /// The comment and its pin go (its draft too); pin mode is as it opens: "Tap anywhere to leave
    /// feedback", the pins' controls, × and the filter button.
    private func discardComment() {
        let animate = !UIAccessibility.isReduceMotionEnabled
        removeUpdatesPopover()
        dropKeyboard()
        if pin.isPlaced {
            pin.remove()
            delegate?.overlayPinDidChange(nil)
        }
        pinView.isHidden = true
        (delegate as? OverlayDiscardDelegate)?.overlayDidDiscardComment()
        composerObservers = []
        composer = nil
        // The next comment starts with no marks.
        if drawing != nil {
            endDrawing()
            startDrawing()
        }
        pendingRedrop = nil
        // Pin mode as it opens: its hint shows again, also after an earlier Send (its toast is gone).
        sentInPinMode = false
        pill.configure(text: PintivStrings.pill, theme: theme)
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        pinsMode?.setComposing(isComposingComment)
        samples?.setSuppressed(mode != .screenshot)
        samples?.setComposing(isComposingComment)
        updateWholeScreenChrome()
        updatePillVisibility()
        view.setNeedsLayout()
        updateAccessibility()
        PintivAccessibility.announce(PintivStrings.pill)
    }

    /// The sheet's ×: in pin mode, the sheet and the keyboard go down, pin mode stays on, the
    /// unsent pin lifts and the comment waits as a draft for the next tap (as the grabber does).
    /// Text only (no pin mode to stay in), feedback closes as its × does: the comment is kept and
    /// offered back the next time. False when neither can happen now.
    @discardableResult
    func closeTappedInSheet() -> Bool {
        if mode == .screenshot {
            // Counted at the tap, so a × followed by leaving pin mode is counted too; `kept` as on
            // Android: something written, drawn or attached.
            let kept = commentHasContent
            guard canLiftForRedrop else { return false }
            CommentEvents.commentSheetClosed(via: .close, kept: kept, pinModeOn: true)
            if kept {
                performLift(via: .close)
            } else {
                // Nothing written, drawn or attached: the pin lifts as for a new one, with pin mode's
                // own hint, and the next tap is a plain `pinPlaced` (as on Android).
                discardComment()
            }
            return true
        }
        guard isSheetUp, let composer, composer.screen == .composer else { return false }
        // Before the close, while feedback (and its flow) is still open. A comment with text is
        // kept for the next time, as the top × keeps it; an empty one goes (`close(.cancelled)`).
        CommentEvents.commentSheetClosed(via: .close, kept: !composer.trimmedComment.isEmpty, pinModeOn: false)
        requestCancel()
        return true
    }

    /// Whether a drag on the dock starts the swipe: mostly downward (its velocity, or where it has
    /// gone when it has none yet), and never over a field the drag would scroll instead.
    static func dockSwipeShouldBegin(translation: CGPoint, velocity: CGPoint, overScrolledField: Bool) -> Bool {
        guard !overScrolledField else { return false }
        let down = velocity.y != 0 || velocity.x != 0 ? velocity : translation
        return down.y > 0 && down.y > abs(down.x) * 1.5
    }

    /// A field a drag down would scroll: it scrolls, has more than it shows, and its text is
    /// scrolled down from the top.
    static func isScrolledFromTop(_ scroll: UIScrollView) -> Bool {
        scroll.isScrollEnabled && scroll.contentSize.height > scroll.bounds.height + 0.5
            && scroll.contentOffset.y > -scroll.adjustedContentInset.top + 0.5
    }

    /// Where the finger let go: far or fast enough lifts the pin; otherwise the dock springs back.
    static func dockSwipeLifts(distance: CGFloat, velocity: CGFloat) -> Bool {
        distance > dockSwipeDistance || velocity > dockSwipeVelocity
    }

    /// Only a drag that is mostly downward, and never one the field would scroll (its text
    /// scrolled down from the top).
    fileprivate func dockSwipeShouldBegin() -> Bool {
        guard canLiftForRedrop else { return false }
        var overScrolledField = false
        var touched = sheet.hitTest(dockSwipe.location(in: sheet), with: nil)
        while let view = touched, view !== sheet {
            if let scroll = view as? UIScrollView, Self.isScrolledFromTop(scroll) {
                overScrolledField = true
                break
            }
            touched = view.superview
        }
        return Self.dockSwipeShouldBegin(translation: dockSwipe.translation(in: sheet), velocity: dockSwipe.velocity(in: sheet),
                                         overScrolledField: overScrolledField)
    }

    @objc fileprivate func dockSwiped(_ recognizer: UIPanGestureRecognizer) {
        PintivFailSafe.run(.sheet) {
            let distance = max(0, recognizer.translation(in: view).y)
            switch recognizer.state {
            case .changed:
                sheet.transform = CGAffineTransform(translationX: 0, y: distance)
            case .ended:
                dockSwipeEnded(distance: distance, velocity: recognizer.velocity(in: view).y)
            case .cancelled, .failed:
                let lifted = sheet.transform.ty
                sheet.transform = .identity
                springDockBack(from: lifted)
            default:
                break
            }
        }
    }

    /// The finger let go of the dock, `distance` down and moving at `velocity` (points a second,
    /// down): the pin lifts, the dock going on down from where the finger left it; or, under the
    /// threshold or when the pin can't lift any more (something came up during the drag), the
    /// dock springs back from there.
    func dockSwipeEnded(distance: CGFloat, velocity: CGFloat) {
        let lifted = sheet.transform.ty
        sheet.transform = .identity
        guard Self.dockSwipeLifts(distance: distance, velocity: velocity), canLiftForRedrop else {
            springDockBack(from: lifted)
            return
        }
        // From where the finger left it, on down.
        sheet.frame.origin.y += lifted
        if !sheetSwipedDown() {
            sheet.frame.origin.y -= lifted
            springDockBack(from: lifted)
        }
    }

    /// Under the threshold: the dock springs back onto the keyboard.
    private func springDockBack(from offset: CGFloat) {
        guard offset != 0 else { return }
        sheet.transform = CGAffineTransform(translationX: 0, y: offset)
        let back = { self.sheet.transform = .identity }
        if UIAccessibility.isReduceMotionEnabled {
            back()
        } else {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: back)
        }
    }

    /// The dock's handle and its VoiceOver action, shown on the comment in pin mode only.
    fileprivate func updateDockHandle() {
        let shows = mode == .screenshot && composer?.screen == .composer
        sheet.handle.isHidden = !shows
        sheet.accessibilityCustomActions = shows ? [
            UIAccessibilityCustomAction(name: DockStrings.handle) { [weak self] _ in
                PintivFailSafe.value(.sheet, fallback: false) { self?.sheetSwipedDown() ?? false }
            },
        ] : nil
    }
}

// MARK: The composer and sign-in (continued)

extension OverlayViewController {
    /// Puts the composer in the sheet (and keeps the sheet sized to it).
    func showComposer(_ model: ComposerModel) {
        loadViewIfNeeded()
        if composer !== model {
            composerObservers = []
            composer = model
            // The height stays the last content's until the new content reports its own (at once,
            // as the sheet shows it): set back to 0, the sheet fell back to `defaultSheetHeight`
            // whenever the new content reported nothing.
            model.$screen.dropFirst().removeDuplicates().sink { [weak self] _ in
                // After the change is published (the model's value is set by then).
                DispatchQueue.main.async { self?.sheetScreenChanged() }
            }.store(in: &composerObservers)
            // The Updates popover follows the model (after each change is published).
            Publishers.CombineLatest3(model.$showsUpdatesPopover, model.$appUpdatesOn, model.$appUpdates)
                .sink { [weak self] _, _, _ in
                    DispatchQueue.main.async { PintivFailSafe.onMain(.sheet) { self?.refreshUpdatesPopover() } }
                }.store(in: &composerObservers)
            model.onUpdatesChipMoved = { [weak self] in self?.view.setNeedsLayout() }
            // The whole screen's outline and chip follow the comment (a pin dropped ends it).
            model.$wholeScreen.dropFirst().removeDuplicates().sink { [weak self] _ in
                DispatchQueue.main.async { PintivFailSafe.onMain(.sheet) { self?.updateWholeScreenChrome() } }
            }.store(in: &composerObservers)
        }
        updateWholeScreenChrome()
        let root = SheetRootView(model: model, theme: theme, onHeightChange: { [weak self] height in
            self?.sheetContentDidChange(height: height)
        }, onReview: { [weak self] in
            // The Screenshot switch opens What's sent; its image opens the review.
            self?.presentWhatsSent()
        }, onImages: onPickImages == nil ? nil : { [weak self] in
            guard let self else { return }
            self.onPickImages?(self)
        }, onDraw: drawing == nil || mode != .screenshot ? nil : { [weak self] in
            self?.drawFromDock()
        }, onClose: { [weak self] in
            PintivFailSafe.run(.sheet) { self?.closeTappedInSheet() }
        }, onTopBand: { [weak self] height in
            guard let self, height.isFinite else { return }
            self.sheet.handleTop = height.rounded()
        })
        sheet.measureWidth = min(view.bounds.width, Self.maxSheetWidth)
        sheet.show(root, in: self)
        updateDockHandle()
        sheet.isHidden = !isSheetUp
        view.setNeedsLayout()
        if isSheetUp, mode == .textOnly {
            UIAccessibility.post(notification: .screenChanged, argument: sheet)
        }
    }

    /// Raises the sheet (text-only, or a restored draft).
    func raiseSheet() {
        setSheetUpForComposer()
    }

    func sheetContentDidChange(height: CGFloat) {
        guard height.isFinite, height > 0, abs(height - sheetContentHeight) > 0.5 else { return }
        sheetContentHeight = height
        // On the keyboard, the dock takes its new height at once: animated, its frame would trail
        // the content (already laid out at the new height) and the field would dip under the
        // keyboard for the animation's length.
        // Nor a sheet that isn't showing yet (it is measured before its first frame): laid out at
        // once, it rises whole.
        let animate = !reduceMotion() && sheetKeyboard == 0 && isSheetUp && !isRisePending && !sheet.isHidden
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

    private func sheetScreenChanged() {
        guard isViewLoaded else { return }
        updateDockHandle()
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
    }

    // MARK: The review

    /// Opens the screenshot review from the thumbnail, full screen in the overlay.
    @_optimize(size)
    func presentReview() {
        guard let model = composer, let screenshot = model.screenshot, review == nil, presentedViewController == nil,
              !model.isPreparingScreenshot else { return }
        dropKeyboard()
        model.reviewOpened()
        CommentEvents.screenshotReviewed()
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
            onCancel: { [weak self] in self?.dismissReview() },
            // The dock's Screenshot switch: Hide, Draw, Remove. Draw keeps the areas hidden
            // so far, then opens the drawing tools.
            onDraw: drawing != nil && mode == .screenshot ? { [weak self, weak model] masks in
                model?.applyReview(customerMasks: masks)
                guard let self else { return }
                self.dismissReview()
                self.drawFromDock()
            } : nil)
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
            // Not when the review's Draw opened the drawing tools: the keyboard stays down.
            if self.drawing?.isOpen != true { self.composer?.requestFocus() }
        }
        self.review = nil
    }

    var isShowingReview: Bool { review != nil }
    /// The screenshot review on show (for tests).
    var reviewForTests: ScreenshotReviewViewController? { review }

    // MARK: What's sent

    /// The dock's Screenshot switch: What's sent, the exact image the comment uploads (the draft's
    /// masked JPEG), the pin on it, the switch to send text only, and Done.
    @_optimize(size)
    func presentWhatsSent() {
        guard let model = composer, model.canPreviewScreenshot, review == nil, whatsSent == nil,
              presentedViewController == nil, let jpeg = model.sentScreenshotData() else { return }
        dropKeyboard()
        model.hideUpdatesPopover()
        AnswersEvents.screenshotPreviewOpened()
        let sheetModel = WhatsSentModel(
            jpeg: jpeg, pin: model.wholeScreen ? nil : model.pin, isOn: !model.isScreenshotOff,
            onToggle: { [weak model] on in model?.setScreenshotSent(on) ?? false },
            onDone: { [weak self] in self?.dismissWhatsSent() },
            onOpenReview: { [weak self] in self?.reviewFromWhatsSent() },
            hiding: model.sentScreenshotHiding(), sendsPinTarget: model.sendsPinTarget,
            sendsContext: !Pintiv.context.isEmpty)
        let host = WhatsSentHostingController(model: sheetModel, theme: theme)
        host.onClosed = { [weak self] in self?.whatsSentClosed() }
        whatsSent = host
        whatsSentPresentation.present(self, host)
    }

    /// Done (or escape): the sheet goes, the keyboard comes back on the field.
    func dismissWhatsSent(then next: (() -> Void)? = nil) {
        guard let host = whatsSent else { return }
        whatsSent = nil
        whatsSentPresentation.dismiss(host) { [weak self] in
            PintivFailSafe.onMain(.sheet) {
                guard let self else { return }
                if let next {
                    next()
                } else {
                    self.whatsSentClosed()
                }
            }
        }
    }

    /// The sheet went (Done, escape or a swipe down): back to the comment.
    private func whatsSentClosed() {
        whatsSent = nil
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
        composer?.requestFocus()
    }

    /// What's sent's image: the review (hide part, draw, remove), as the Screenshot switch opened
    /// it before.
    private func reviewFromWhatsSent() {
        dismissWhatsSent { [weak self] in self?.presentReview() }
    }

    // MARK: The keyboard

    /// The keyboard goes down, and a keyboard request still waiting for the dock's field goes with it
    /// (it never comes back up by itself after this).
    func dropKeyboard() {
        composer?.cancelFocus()
        view.endEditing(true)
    }

    func observeKeyboard() {
        guard keyboardObservers.isEmpty else { return }
        // The keyboard layout guide, live from now, for the checks after a turn (`settleAfterTurn`).
        _ = view.keyboardLayoutGuide
        let center = NotificationCenter.default
        // The system puts the keyboard down as a turn starts, before the overlay hears of the turn:
        // the phone turning to an orientation the app allows holds the keyboard's frames from then
        // (`deviceTurned`), so the sheet doesn't go down behind the keyboard first.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        keyboardObservers.append(center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil,
                                                    queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.sheet) { self?.deviceTurned(UIDevice.current.orientation) }
        })
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            keyboardObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo
                let frame = (info?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
                let curve = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue
                let hiding = note.name == UIResponder.keyboardWillHideNotification
                PintivFailSafe.onMain(.sheet) {
                    self?.keyboardWillChange(to: hiding ? nil : frame, duration: duration, curve: curve)
                }
            })
        }
    }

    func stopObservingKeyboard() {
        keyboardFrameGeneration &+= 1
        if !keyboardObservers.isEmpty { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        keyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyboardObservers = []
        lastKeyboardScreenFrame = nil
    }

    /// The sheet sits on the keyboard (and grows into the room above it).
    /// `curve`: the keyboard's own animation curve (its notification's raw value; nil: ease in and out).
    /// The frame is converted into the view's own coordinates; a keyboard that isn't docked at the
    /// view's bottom covers nothing, and the overlap is limited so the field, × and the buttons keep
    /// room above it (`KeyboardOverlap`). During a rotation the frame is only kept, for its end.
    /// `force`: lays the sheet out again even when the overlap is the same (a turn's end: the view's
    /// size changed under it).
    func keyboardWillChange(to screenFrame: CGRect?, duration: TimeInterval, curve: UInt? = nil, force: Bool = false) {
        lastKeyboardScreenFrame = screenFrame.flatMap { $0.isEmpty ? nil : $0 }
        keyboardFrameGeneration &+= 1
        guard !isRotating, isViewLoaded, let window = view.window else { return }
        var local: CGRect?
        var inWindow: CGRect?
        if let screenFrame, !screenFrame.isEmpty {
            let converted = window.convert(screenFrame, from: window.screen.coordinateSpace)
            inWindow = converted
            local = view.convert(converted, from: window)
        }
        // The keyboard going down while the field keeps the focus: the system does that as a turn
        // starts, before the overlay hears of the turn. The sheet waits a moment (a turn holds it
        // up, onto the turned keyboard) before it goes down.
        let goingDown = local.map { $0.height < 1 || $0.minY >= view.bounds.maxY - 1 } ?? true
        if goingDown, !force, keyboardOverlap > 0, isEditingInOverlay {
            let generation = keyboardFrameGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyboardDownWait) { [weak self] in
                PintivFailSafe.run(.sheet) {
                    guard let self, !self.isRotating, self.keyboardFrameGeneration == generation else { return }
                    self.keyboardWillChange(to: self.lastKeyboardScreenFrame, duration: duration, curve: curve, force: true)
                }
            }
            return
        }
        defer { keepSheetClearOfKeyboard(inWindow, window: window, duration: duration) }
        let overlap = KeyboardOverlap.overlap(keyboard: local, bounds: view.bounds, safeAreaTop: view.safeAreaInsets.top)
        if overlap > 0 {
            lastKeyboardOverlap = overlap
            Self.lastSeenKeyboard = overlap
            Self.lastSeenKeyboardSize = view.bounds.size
            let size = view.bounds.size
            Self.keyboardBySize.removeAll { $0.size == size }
            Self.keyboardBySize.append((size, overlap))
            if Self.keyboardBySize.count > Self.maxKeyboardSizes { Self.keyboardBySize.removeFirst() }
        }
        // A re-drop laid the dock out on the keyboard it expected: from now on, the real one.
        let anticipated = anticipatedKeyboard
        anticipatedKeyboard = 0
        guard force || abs(overlap - keyboardOverlap) > 0.5 || abs(overlap - anticipated) > 0.5 && anticipated > 0 else {
            keyboardOverlap = overlap
            return
        }
        keyboardOverlap = overlap
        relayoutAfterKeyboard(duration: duration, curve: curve)
    }

    /// The one check, after each turn and each keyboard frame: the sheet (its field, × and Send)
    /// is in sight above the keyboard, the keyboard under it in the same direction (both frames in
    /// the window's coordinates, `KeyboardOverlap.isSheetClear`). When it isn't, whatever the
    /// cause (a keyboard turned another way than the overlay, a frame no layout can clear), the
    /// keyboard goes down and the sheet is laid out again on the bottom edge: never a sheet behind
    /// a keyboard. A tap on the field brings the keyboard back.
    @_optimize(size)
    /// `confirmed`: checked again a moment later. Right after a turn, the keyboard's frame read in
    /// the window's coordinates can still be half the old orientation's (the simulator gave a turned
    /// keyboard the upright width): only a keyboard still over the sheet a moment later, with no
    /// newer frame since, is put down.
    func keepSheetClearOfKeyboard(_ keyboard: CGRect?, window: UIWindow, duration: TimeInterval, confirmed: Bool = false) {
        guard isSheetUp, !isRisePending, !sheet.isHidden, !isRotating, let keyboard else { return }
        let sheetFrame = view.convert(sheet.frame, to: window)
        guard !KeyboardOverlap.isSheetClear(keyboard: keyboard, sheet: sheetFrame, window: window.bounds) else { return }
        guard confirmed else {
            let generation = keyboardFrameGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyboardConfirmWait) { [weak self] in
                PintivFailSafe.run(.sheet) {
                    guard let self, self.keyboardFrameGeneration == generation, let window = self.view.window,
                          let frame = self.lastKeyboardScreenFrame else { return }
                    let again = window.convert(frame, from: window.screen.coordinateSpace)
                    self.keepSheetClearOfKeyboard(again, window: window, duration: duration, confirmed: true)
                }
            }
            return
        }
        // The same keyboard back where it was just put down (the person tapped the field again, an
        // iPad's undocked keyboard they placed there): it stays, never down and up in a loop.
        if let cleared = lastClearedKeyboard, abs(cleared.minX - keyboard.minX) < 1, abs(cleared.minY - keyboard.minY) < 1,
           abs(cleared.width - keyboard.width) < 1, abs(cleared.height - keyboard.height) < 1 {
            return
        }
        // A keyboard docked the same way, only taller than the room the sheet keeps above it
        // (`KeyboardOverlap.maximum`), stays: put down, it would come back with the next tap on the
        // field and go again.
        let local = view.convert(keyboard, from: window)
        if KeyboardOverlap.isDocked(keyboard: local, bounds: view.bounds),
           keyboardOverlap >= KeyboardOverlap.maximum(bounds: view.bounds, safeAreaTop: view.safeAreaInsets.top) - 0.5 {
            return
        }
        PintivUILog.debug("the keyboard stood over the sheet: put down, the sheet laid out again (keyboard \(keyboard), sheet \(sheetFrame), window \(window.bounds), rotating \(isRotating))")
        sheetClearings &+= 1
        lastClearedKeyboard = keyboard
        lastKeyboardScreenFrame = nil
        keyboardOverlap = 0
        anticipatedKeyboard = 0
        view.endEditing(true)
        relayoutAfterKeyboard(duration: duration)
    }

    /// The dock, the sent chrome and the screen's shift follow the keyboard (in its animation).
    fileprivate func relayoutAfterKeyboard(duration: TimeInterval, curve: UInt? = nil) {
        // The dock only moves with the keyboard: its container and the canvas's shift are laid
        // out, not the whole overlay (pins, tools, hint, toast), which cost a long main-thread
        // block each time the keyboard came up. An open thread (its reply field) still gets the
        // whole pass, as its card stays above the keyboard.
        let targeted = composer != nil && pinsMode?.isThreadOpen != true
        let changes = {
            if targeted {
                self.layoutSheet()
                self.sheet.layoutIfNeeded()
                let safe = self.view.bounds.inset(by: self.view.safeAreaInsets)
                self.layoutSentChrome(safe: safe)
                if self.pin.isPlaced { self.updateShift(animated: false) }
                self.keepSentNoticeOffSentPins(safe: safe)
            } else {
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            }
        }
        if reduceMotion() || duration <= 0 {
            changes()
        } else {
            // In the keyboard's own curve, so the sheet moves with it.
            UIView.animate(withDuration: duration, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, Self.animationOptions(curve: curve)],
                           animations: changes)
        }
    }

    /// The keyboard's curve (its notification's raw value) as animation options; nil: ease in and out.
    static func animationOptions(curve: UInt?) -> UIView.AnimationOptions {
        guard let curve else { return .curveEaseInOut }
        return UIView.AnimationOptions(rawValue: curve << 16)
    }
}

// MARK: The discard question

extension OverlayViewController {
    /// × (or Esc): closes. A comment written and not sent is kept for 24 hours (on disk too) and
    /// offered back the next time pin mode opens ("Continue your comment?"), so
    /// nothing is asked here: Discard is on that card.
    func requestCancel() {
        delegate?.overlayDidCancel()
    }
}

/// The canvas's accessibility element: VoiceOver reads the screenshot as one image, and
/// double-tapping it places the pin in the center.
final class CanvasAccessibilityElementView: UIView {
    var onActivate: (() -> Bool)?
    /// VoiceOver's three-finger scroll: the app scrolls under pin mode.
    var onScroll: ((UIAccessibilityScrollDirection) -> Bool)?

    override func accessibilityActivate() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) { onActivate?() ?? false }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) { onScroll?(direction) ?? false }
    }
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

    enum Style: Equatable {
        /// Pin mode's hint ("Tap anywhere to leave feedback").
        case hint
        /// While the pin waits to drop again ("Your comment is kept. Tap where to pin it."): 14 pt
        /// medium in a 38 pt pill, padded 10/16, as the comment sheet's approved design draws it.
        case redrop
    }

    private(set) var style: Style = .hint

    func configure(text: String, theme: PintivTheme, style: Style = .hint) {
        label.text = text
        self.style = style
        if style == .redrop {
            label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
            // #1C1C1E at 92% in light, as drawn; the theme's inverse surface in dark.
            let inverse = theme.inverseSurface, onInverse = theme.onInverseSurface
            backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark ? inverse.resolvedColor(with: traits)
                    : UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 0.92)
            }
            label.textColor = UIColor { traits in
                traits.userInterfaceStyle == .dark ? onInverse.resolvedColor(with: traits) : .white
            }
        } else {
            label.font = Self.mediumFont(.subheadline)
            label.textColor = theme.onInverseSurface
            backgroundColor = theme.inverseSurface
        }
        accessibilityLabel = text
        setNeedsLayout()
    }

    /// A fresh config's Branding: the same text in the new colors, in the pill's style.
    func apply(theme: PintivTheme) {
        configure(text: label.text ?? "", theme: theme, style: style)
    }

    /// The system font, medium, at the text style's Dynamic Type size (the design's pill label).
    private static func mediumFont(_ style: UIFont.TextStyle) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont.systemFont(ofSize: base.pointSize, weight: .medium))
    }

    private var padding: UIEdgeInsets {
        style == .redrop ? UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16) : UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
    }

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
        layer.cornerRadius = min(bounds.height / 2, style == .redrop ? 20 : 24)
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

// MARK: pinHere's entry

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
            let samplesLayer = samples?.layer
            tint.alpha = 0
            border.alpha = 0
            pins?.alpha = 0
            samplesLayer?.alpha = 0
            UIView.animate(withDuration: PinHereSpread.fadeDuration, delay: 0, options: [.curveEaseOut]) {
                tint.alpha = 1
                border.alpha = 1
                pins?.alpha = 1
                samplesLayer?.alpha = 1
            } completion: { _ in finish() }
            return
        }
        let bounds = view.bounds
        let center = pinHereAnchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let endRadius = PinHereSpread.endRadius(center: center, bounds: bounds)
        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        // The pins already left on this screen spread in with the tint.
        for target in [tint, border] + [pinsMode?.layer, samples?.layer].compactMap({ $0 }) {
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
        samples?.layer.layer.mask = nil
        canvas.tintView.alpha = 1
        borderView.alpha = 1
        pinsMode?.layer.alpha = 1
        samples?.layer.alpha = 1
        let fade = { self.setPinHereControlsAlpha(1) }
        if reduceMotion() {
            fade()
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: fade)
        }
        guard !byTap else { return }
        Haptics.pinModeReady()
        guard mode == .screenshot, !pin.isPlaced, !isSheetUp else { return }
        // VoiceOver starts on "Comment on the whole screen", its way in (the prompt follows it).
        let voiceOverStart: UIView? = UIAccessibility.isVoiceOverRunning && !wholeScreenPill.isHidden ? wholeScreenPill : nil
        if pinHereAnchor != nil {
            pinHerePrompt.isHidden = false
            view.setNeedsLayout()
            view.layoutIfNeeded()
            UIAccessibility.post(notification: .screenChanged, argument: voiceOverStart ?? pinHerePrompt)
        } else {
            // The pill's one rule (it steps aside for App Review's tip, among others).
            updatePillVisibility()
            if let voiceOverStart {
                UIAccessibility.post(notification: .screenChanged, argument: voiceOverStart)
            } else if !pill.isHidden {
                UIAccessibility.post(notification: .screenChanged, argument: pill)
            }
        }
    }

    private func setPinHereControlsAlpha(_ alpha: CGFloat) {
        cancelButton.alpha = alpha
        wholeScreenPill.alpha = alpha
        pinsMode?.setControlsAlpha(alpha)
        drawing?.setControlsAlpha(alpha)
    }

    /// The first tap: the prompt (or the pill standing in for it) goes for good.
    func hidePinHerePrompt() {
        guard pinHereStage != nil else { return }
        pinHerePrompt.isHidden = true
        pinHereAnchor = nil
        updatePillVisibility()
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
        samples?.layer.layer.mask = nil
        canvas.tintView.alpha = 1
        borderView.alpha = 1
        pinsMode?.layer.alpha = 1
        samples?.layer.alpha = 1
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


// MARK: Scrolling the app in pin mode

extension OverlayViewController {
    /// The app can scroll under pin mode now: the frozen screen with no pin waiting (no comment
    /// sheet up, no pin lifted to drop again, no question asked), the drawing tools closed with
    /// nothing drawn or hidden on the screenshot, the screenshot not zoomed in, nothing presented,
    /// and not while the screen freezes again.
    var canScrollApp: Bool {
        guard mode == .screenshot, !pin.isPlaced, !isComposingComment, !isSheetUp, discardPrompt == nil,
              presentedViewController == nil, drawing?.isOpen != true,
              drawing?.model.hasMarks != true, appScrollAllowed(), elementsWindow?() != nil else { return false }
        return canvas.zoomScale <= canvas.minimumZoomScale + 0.01
    }

    /// `point` (overlay coordinates) in the app's window, and the app's view under it.
    @_optimize(size)
    func appSpot(under point: CGPoint) -> (CGPoint, UIView?)? {
        guard let (window, inWindow) = appWindowPoint(point) else { return nil }
        return (inWindow, PinViewTree.deepestView(at: inWindow, in: window))
    }

    /// The app's window under the overlay and `point` (overlay coordinates) in it.
    private func appWindowPoint(_ point: CGPoint) -> (UIWindow, CGPoint)? {
        guard let window = elementsWindow?(), let own = view.window else { return nil }
        return (window, window.convert(view.convert(point, to: own), from: own))
    }

    /// The drag may begin only over something of the app's that scrolls (found where the finger
    /// went down): elsewhere it does nothing (and drops no pin).
    @_optimize(size)
    func scrollPanShouldBegin() -> Bool {
        pendingScrollView = nil
        pendingContentView = nil
        pendingContentScroller = nil
        guard canScrollApp else { return false }
        let translation = scrollPan.translation(in: view)
        let location = scrollPan.location(in: view)
        let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        guard let (window, point) = appWindowPoint(start) else { return false }
        // Inside a wrapper's view that scrolls its own lists (a Flutter view): the drag goes to it, and
        // it says whether anything there scrolls.
        if let (host, scroller) = PintivContentScroll.host(from: PinViewTree.deepestView(at: point, in: window)) {
            pendingContentView = host
            pendingContentScroller = scroller
            return true
        }
        guard let target = PinScrollTarget.scrollView(at: point, in: window, axis: PinScrollMath.axis(of: translation))
        else { return false }
        pendingScrollView = target
        return true
    }

    @_optimize(size)
    @objc fileprivate func scrollPanned(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            let translation = recognizer.translation(in: view)
            if let host = pendingContentView, let scroller = pendingContentScroller {
                let location = recognizer.location(in: view)
                let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                guard let (window, point) = appWindowPoint(start) else { return }
                beginContentDrag(in: host, scroller: scroller, at: host.convert(point, from: window),
                                 translation: translation)
                return
            }
            guard let target = pendingScrollView else { return }
            beginAppDrag(on: target, translation: translation)
        case .changed:
            dragApp(by: recognizer.translation(in: view))
        case .ended:
            endAppDrag(velocity: recognizer.velocity(in: view))
        case .cancelled, .failed:
            endAppDrag(velocity: .zero)
        default:
            break
        }
    }

    /// A drag passed the touch slop over `scrollView`: the app shows live and that scroll view
    /// follows the finger. A seam for tests (with the translation so far).
    @_optimize(size)
    func beginAppDrag(on scrollView: UIScrollView, translation: CGPoint = .zero) {
        guard isAppLive || canScrollApp else { return }
        // A finger down on a fling still coasting: it stops there, and this drag goes on from it.
        // The stepper counts from what shows once it settles, not from a pin opened before.
        pinsMode?.clearSelection()
        enterAppLive()
        scrollAxis = PinScrollMath.axis(of: translation)
        appScroller.beginDrag(scrollView)
        if translation != .zero { appScroller.drag(by: translation) }
    }

    /// The finger moved `translation` (overlay points) since the drag began. A seam for tests.
    @_optimize(size)
    func dragApp(by translation: CGPoint) {
        if isContentDrag { return contentScroller.drag(by: translation) }
        guard isAppLive, scrollAxis != nil else { return }
        appScroller.drag(by: translation)
    }

    /// The finger lifted: the content coasts and settles, then the screen freezes again. A seam
    /// for tests.
    @_optimize(size)
    func endAppDrag(velocity: CGPoint) {
        if isContentDrag {
            isContentDrag = false
            // Settled: the screen freezes again (only when this drag made the app live).
            return contentScroller.release(velocity: velocity) { [weak self] in self?.appScrollSettled() }
        }
        guard isAppLive, scrollAxis != nil else { return }
        appScroller.release(velocity: velocity, reduceMotion: reduceMotion(), settled: onAppScrollSettled)
    }

    /// A drag passed the touch slop over a wrapper's view (a Flutter view) at `point` (its points): the
    /// drag goes to it at once, and once it says something there scrolls, the app shows live and
    /// that list follows the finger. When nothing there scrolls, the drag does nothing (and drops no
    /// pin). A seam for tests.
    @_optimize(size)
    func beginContentDrag(in host: UIView, scroller: PintivContentScrolling, at point: CGPoint,
                          translation: CGPoint = .zero) {
        guard isAppLive || canScrollApp else { return }
        pinsMode?.clearSelection()
        // A finger down on a scroll still coasting: it stops there, and this drag goes on from it.
        if isAppLive { enterAppLive() }
        let axis = PinScrollMath.axis(of: translation)
        isContentDrag = true
        contentScroller.beginDrag(in: host, scroller: scroller, at: point, across: axis == .x) { [weak self] found in
            guard let self else { return }
            // Pin mode moved on meanwhile (text only, a pin waiting, closing): the drag is let go.
            guard self.isAppLive || self.canScrollApp else {
                self.contentScroller.stop()
                self.isContentDrag = false
                return
            }
            guard found else {
                // A coast this drag stopped: the screen freezes where it is.
                if self.isAppLive { self.appScrollSettled() }
                return
            }
            if !self.isAppLive { self.enterAppLive() }
            self.isContentScroll = true
            self.scrollAxis = axis
        }
        if translation != .zero { contentScroller.drag(by: translation) }
    }

    /// The frozen image steps aside: the live app shows under the tint, the pins (placed from it
    /// on every frame) and the controls; the hint hides until the screen freezes again.
    /// `keepsThread`: the open thread stays and follows its pin (pintiv's nudge to fit it).
    @_optimize(size)
    /// `tracksSentPins`: the sent pins follow their content (a scroll); a turn has none on show.
    func enterAppLive(keepsThread: Bool = false, tracksSentPins: Bool = true) {
        // A new scroll while the last one's screenshot is being taken: that one is let go (the
        // session uses only the latest), and the screen freezes once this one settles.
        isAwaitingRefreeze = false
        delegate?.overlayDidStartAppScroll()
        if !keepsThread {
            pinsMode?.closeThread()
            _ = pinsMode?.collapseSpread()
        }
        // "Continue your comment?" is about the screenshot as it was: it goes (the draft stays kept).
        // A turn keeps it: the app is the same screen, turned.
        if tracksSentPins { hideDraftOffer() }
        if isAppLive {
            // The person's drag still coasting is counted before this scroll takes over.
            countPersonScroll()
            appScroller.stop()
            contentScroller.stop()
            isContentScroll = false
            return
        }
        isAppLive = true
        endPinHere()
        hideMagnifier()
        samples?.closeCard()
        // The pins of comments sent here (Undo and Delete still work) follow their content.
        if tracksSentPins { trackSentPins() } else { sentTracks = [] }
        frozenImage = canvas.imageView.image ?? frozenImage
        canvas.imageView.image = nil
        view.backgroundColor = .clear
        // The sandbox samples sit at fixed spots of the screenshot: they wait for the new one.
        samples?.layer.isHidden = true
        setControlsFaded(false)
        updatePillVisibility()
    }

    /// Every frame of a scroll: the pins follow the live layout.
    @_optimize(size)
    func appScrollFrame() {
        guard isAppLive else { return }
        // Several scroll views moving at once (the stepper's nested scroll): every frame placed in full.
        // The sent pins first: a thread kept open on one follows it in the pins' layout.
        for track in sentTracks {
            let a = track.inner?.pintivContentShift(since: track.innerOffset) ?? .zero
            let b = track.outer?.pintivContentShift(since: track.outerOffset) ?? .zero
            track.view.center = CGPoint(x: track.center.x + a.x + b.x, y: track.center.y + a.y + b.y)
            if track.view.isScrolledAway { track.view.isHidden = false }
        }
        // A wrapper's content: placed in full from each of its answers.
        pinsMode?.followLiveLayout(driving: !isContentScroll && appScroller.movesOneView ? appScroller.target : nil)
    }

    /// Each sent pin's scroll view (the one under it in the app) and where both were as the app
    /// started to move.
    @_optimize(size)
    private func trackSentPins() {
        sentTracks = []
        guard let window = elementsWindow?(), let own = view.window else { return }
        // Those scrolled off the screen too: a scroll may bring them back.
        for sent in sentPins where !sent.isHidden || sent.isScrolledAway {
            let center = sent.awayCenter ?? sent.center
            var point = window.convert(view.convert(center, to: own), from: own)
            // Off the screen: the scroll views at the nearest spot on it (the ones that took it away).
            let edge = window.bounds.insetBy(dx: 1, dy: 1)
            point = CGPoint(x: min(max(point.x, edge.minX), edge.maxX), y: min(max(point.y, edge.minY), edge.maxY))
            // The scroll view it's in and the one around that (a carousel inside a feed: both move it).
            var track = SentTrack(view: sent, center: center)
            track.inner = PinViewTree.deepestView(at: point, in: window).flatMap(PinViewTree.nearestScrollView(from:))
            track.innerOffset = track.inner?.contentOffset ?? .zero
            track.outer = track.inner?.superview.flatMap(PinViewTree.nearestScrollView(from:))
            track.outerOffset = track.outer?.contentOffset ?? .zero
            sentTracks.append(track)
        }
    }

    /// The screen froze again: each sent pin takes its new spot on the new screenshot (hidden while
    /// it's off it).
    @_optimize(size)
    private func settleSentPins() {
        let frame = geometry.imageFrame
        defer { sentTracks = [] }
        guard frame.width > 0, frame.height > 0 else { return }
        for track in sentTracks where track.inner != nil {
            let center = track.view.center
            let x = (center.x - frame.minX) / frame.width
            let y = (center.y - frame.minY) / frame.height
            track.view.awayCenter = x >= 0 && x <= 1 && y >= 0 && y <= 1 ? nil : center
            track.view.position = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        }
    }

    /// Counts the person's scroll that is ending (once, with its axis, when it moved the content).
    @_optimize(size)
    private func countPersonScroll() {
        defer { scrollAxis = nil }
        guard scrollAxis != nil else { return }
        let travel = isContentScroll ? contentScroller.travel : appScroller.travel
        guard travel.x > 0.5 || travel.y > 0.5 else { return }
        // The axis it moved along most (a list dragged sideways still scrolled up and down).
        PintivStore.shared.emit(.pinModeScrolled, properties: PintivEventProperties(axis: travel.x > travel.y ? "x" : "y"))
    }

    /// The scroll came to rest. The person's own drag is counted (once, with its axis, when it
    /// moved the content); the session takes the new screenshot.
    @_optimize(size)
    func appScrollSettled() {
        guard isAppLive, !isAwaitingRefreeze else { return }
        countPersonScroll()
        pinsMode?.followLiveLayout()
        isAwaitingRefreeze = true
        delegate?.overlayDidSettleAppScroll()
    }

    /// The new masked screenshot, taken where the app settled: the screen freezes again on it, the
    /// pins on screen show, the hint comes back and the stepper counts what's there.
    @_optimize(size)
    func refreeze(_ image: UIImage, pixelSize: CGSize) {
        // Only for the scroll that settled last: another one started meanwhile waits for its own.
        guard isAppLive, isAwaitingRefreeze, mode == .screenshot else { return }
        frozenImage = nil
        canvas.setImage(image, pixelSize: pixelSize, tint: screenshotTint)
        magnifier.prime(canvas.imageView.image)
        endAppLive()
    }

    /// No new screenshot could be taken: the session goes on without one (text only).
    @_optimize(size)
    func refreezeFailed() {
        guard isAwaitingRefreeze else { return }
        endAppLive()
    }

    /// Back to the frozen screen (a new screenshot on show, or the overlay closing).
    @_optimize(size)
    func endAppLive() {
        // A wrapper's drag still waiting to hear whether anything scrolls goes too.
        if isContentDrag || contentScroller.isActive, !isAppLive, !isAwaitingRefreeze {
            contentScroller.stop()
            isContentDrag = false
        }
        guard isAppLive || isAwaitingRefreeze else { return }
        appScroller.stop()
        contentScroller.stop()
        isContentScroll = false
        isContentDrag = false
        isAppLive = false
        isAwaitingRefreeze = false
        scrollAxis = nil
        if canvas.imageView.image == nil, let frozenImage { canvas.imageView.image = frozenImage }
        frozenImage = nil
        if mode != .screenshot { sentTracks = [] }
        canvas.tintView.isHidden = false
        if mode == .screenshot {
            settleSentPins()
            view.backgroundColor = .black
            samples?.layer.isHidden = false
            pinsMode?.place()
            updatePillVisibility()
            updateAccessibility()
            view.setNeedsLayout()
            // VoiceOver stays on the thread kept open through pintiv's own nudge (else where it was).
            UIAccessibility.post(notification: .layoutChanged, argument: focusesThreadOnRefreeze ? pinsMode?.threadCard : nil)
            focusesThreadOnRefreeze = false
        }
    }

    /// The stepper or a marker: scrolls the app so the pin at `point` (window points, found by
    /// `source`) sits near the middle of the screen, smoothly (at once with Reduce Motion), then
    /// calls `then`. With nothing to scroll (or no way to), `then` runs at once.
    @_optimize(size)
    @_semantics("optimize.sil.specialize.generic.never") @inline(never)
    /// `towardY`: the window's y the pin should go to instead (where its thread's whole card fits
    /// beside it), in one scroll; the pin stays where it is when that's where it already sits.
    func bringToMiddle(point: CGPoint?, source: UIView?, towardY: CGFloat? = nil, then: @escaping () -> Void) {
        guard let point, let window = elementsWindow?(), mode == .screenshot,
              !pin.isPlaced, !isComposingComment, presentedViewController == nil, drawing?.model.hasMarks != true,
              appScrollAllowed(),
              drawing?.isOpen != true, canvas.zoomScale <= canvas.minimumZoomScale + 0.01 else {
            then()
            return
        }
        // A pin in a wrapper's view (a Flutter view): its own lists bring it to the middle.
        let goal = towardY.flatMap { $0.isFinite ? CGPoint(x: point.x, y: $0) : nil }
        if let goal, abs(goal.y - point.y) <= 0.5 {
            then()
            return
        }
        if scrollContent(toMiddleOf: point, source: source, toward: goal, in: window, keepsThread: false,
                         settled: { [weak self] in
                             guard let self else { return }
                             self.pinsMode?.followLiveLayout()
                             then()
                             self.appScrollSettled()
                         }) { return }
        // A pin already in full view stays where it is: the app doesn't move for it.
        let targets = PinCentering.targets(for: point, from: source, in: window, toward: goal, keepsInView: goal == nil)
        guard !targets.isEmpty else {
            then()
            return
        }
        enterAppLive()
        scrollAxis = nil
        appScroller.animate(targets, duration: reduceMotion() ? 0 : PinAppScroller.centeringDuration) { [weak self] in
            guard let self else { return }
            // The pins sit where the app settled: the thread opens now, on the pin.
            self.pinsMode?.followLiveLayout()
            then()
            self.appScrollSettled()
        }
    }

    /// The thread the stepper opened doesn't fit where the pin sits: the app scrolls a little so the
    /// pin at `point` (window points, found by `source`) goes to `y`, the thread staying open and
    /// following it. Nothing when the app can't scroll there. True when it scrolls.
    @discardableResult
    @_optimize(size)
    func nudgeApp(point: CGPoint, source: UIView?, toY y: CGFloat) -> Bool {
        guard let window = elementsWindow?(), mode == .screenshot, !pin.isPlaced, !isComposingComment,
              presentedViewController == nil, drawing?.model.hasMarks != true, drawing?.isOpen != true,
              appScrollAllowed(), canvas.zoomScale <= canvas.minimumZoomScale + 0.01, !appScroller.isMoving,
              !contentScroller.isMoving, y.isFinite else { return false }
        if scrollContent(toMiddleOf: point, source: source, toward: CGPoint(x: point.x, y: y), in: window,
                         keepsThread: true, settled: { [weak self] in
                             guard let self else { return }
                             self.pinsMode?.followLiveLayout()
                             self.appScrollSettled()
                         }) {
            focusesThreadOnRefreeze = true
            return true
        }
        let targets = PinCentering.targets(for: point, from: source, in: window, toward: CGPoint(x: point.x, y: y))
        guard !targets.isEmpty else { return false }
        enterAppLive(keepsThread: true)
        focusesThreadOnRefreeze = true
        scrollAxis = nil
        appScroller.animate(targets, duration: reduceMotion() ? 0 : PinAppScroller.centeringDuration) { [weak self] in
            guard let self else { return }
            self.pinsMode?.followLiveLayout()
            self.appScrollSettled()
        }
        return true
    }

    /// The stepper, a marker or the thread's nudge, for a pin in a wrapper's view (a Flutter view, found
    /// from `source`, else under `point`, window points): the app shows live and the wrapper scrolls
    /// its lists so the pin comes to the middle (or to `toward`), then `settled` runs. False when the
    /// pin isn't in such a view (nothing done).
    @_optimize(size)
    private func scrollContent(toMiddleOf point: CGPoint, source: UIView?, toward: CGPoint?, in window: UIWindow,
                               keepsThread: Bool, settled: @escaping () -> Void) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        // A pin off the screen: the view at the nearest spot on it.
        let edge = window.bounds.insetBy(dx: 1, dy: 1)
        let onScreen = CGPoint(x: min(max(point.x, edge.minX), edge.maxX), y: min(max(point.y, edge.minY), edge.maxY))
        let from = source ?? PinViewTree.deepestView(at: onScreen, in: window)
        guard let (host, scroller) = PintivContentScroll.host(from: from) else { return false }
        enterAppLive(keepsThread: keepsThread)
        scrollAxis = nil
        isContentScroll = true
        contentScroller.scrollToMiddle(in: host, scroller: scroller, point: host.convert(point, from: window),
                                       toward: toward.map { host.convert($0, from: window) },
                                       animated: !reduceMotion(), settled: settled)
        return true
    }

    /// VoiceOver's three-finger scroll on the screen: the app's scroll view in the middle of the
    /// screen moves a page that way, pin mode staying on.
    @_optimize(size)
    func accessibilityScrollApp(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard canScrollApp, let (window, point) = appWindowPoint(CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        else { return false }
        let axis: PinScrollAxis = direction == .left || direction == .right ? .x : .y
        guard let target = PinScrollTarget.scrollView(at: point, in: window, axis: axis) else { return false }
        // A drag of 0.8 of a page, as a finger would make it (its end springs back inside the content).
        let page = target.bounds.size
        let shift: CGPoint
        switch direction {
        case .up: shift = CGPoint(x: 0, y: page.height * 0.8)
        case .down: shift = CGPoint(x: 0, y: -page.height * 0.8)
        case .left: shift = CGPoint(x: page.width * 0.8, y: 0)
        case .right: shift = CGPoint(x: -page.width * 0.8, y: 0)
        default: return false
        }
        pinsMode?.clearSelection()
        beginAppDrag(on: target, translation: shift)
        endAppDrag(velocity: .zero)
        return true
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

// MARK: After Send

/// Main actor, as OverlayViewControllerDelegate: the overlay calls it from its toast and bar, and
/// FeedbackSession (main actor) conforms. Unmarked, the conformance crossed into main-actor code
/// (a warning, and an error in Swift 6), which the package check stops on.
@MainActor
protocol OverlaySentDelegate: AnyObject {
    /// The toast's Undo.
    func overlayDidTapUndo()
    /// The toast's ×: Undo goes, the comment sends now.
    func overlayDidDismissToast()
    /// Delete on a just-sent pin's thread, before it landed: Undo during the hold, else withdrawn.
    func overlayDeleteSent(_ sent: SentPin) -> Result<Void, APIFailure>
}

extension OverlayViewController {
    private var sentDelegate: OverlaySentDelegate? { delegate as? OverlaySentDelegate }

    /// Send: the keyboard drops, the pin becomes the person's own, the toast shows (with Undo), and
    /// with a screenshot pin mode stays on (× closes it).
    /// Returns whether a "your comment" pin was added, and the drawing's marks as they were (for
    /// Undo).
    @discardableResult
    /// `leavesPin` false: the comment wasn't sent (an upvote took its place), so no "your
    /// comment" pin is left on the screen.
    func commentSent(toast text: String, style: UndoToastView.Style = .sent,
                     leavesPin: Bool = true, record: SentPin? = nil) -> (addedPin: Bool, drawing: DrawingModel?) {
        loadViewIfNeeded()
        // The Undo toast comes up where a pill may be: the pill goes, never over it.
        OutboxPillPresenter.shared.chromeChanged()
        dropKeyboard()
        var addedPin = false
        // The comment, for the sandbox samples' "Your feedback" card only (on screen, never kept).
        let sentComment = composer?.comment ?? ""
        var sentPin: SentPinView?
        if leavesPin, mode == .screenshot, let position = pin.position {
            let sent = SentPinView(position: position, theme: theme)
            attach(record, to: sent)
            // Under the pins' layer (and the samples'), so an open thread card is never covered by it.
            if let layer = pinsMode?.layer, layer.superview === view {
                view.insertSubview(sentPinsHost, belowSubview: layer)
            } else if let layer = samples?.layer, layer.superview === view {
                view.insertSubview(sentPinsHost, belowSubview: layer)
            } else {
                view.insertSubview(sentPinsHost, belowSubview: pinView)
            }
            // On the screen as it is now (still shifted for the sheet): the host's transform then
            // carries it down with the screen, never ahead of it.
            UIView.performWithoutAnimation {
                sent.center = unshiftedPoint(forNormalized: position)
                sentPinsHost.addSubview(sent)
            }
            sentPins.append(sent)
            sentPin = sent
            addedPin = true
        }
        let savedDrawing = drawing?.model
        pin.remove()
        pinView.isHidden = true
        composerObservers = []
        composer = nil
        removeUpdatesPopover()
        // The next comment starts with no marks.
        if drawing != nil {
            endDrawing()
            startDrawing()
        }
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: false, animated: animate)
        sheetShift = 0
        applyShift(animated: animate)
        showUndoToast(text, style: style)
        // Pin mode stays on; the toast says a tap comments again, so the hint pill stays hidden.
        if mode == .screenshot {
            sentInPinMode = true
            pill.isHidden = true
        }
        // The sandbox samples: a 🔥 and a sample reply land on it (on screen only).
        if let sentPin { samples?.commentSent(pin: sentPin, comment: sentComment) }
        // Landed: the samples' "Your feedback" box steps aside for its real thread.
        if let sentPin { watchLanding(sentPin) }
        view.setNeedsLayout()
        updateAccessibility()
        PintivAccessibility.announce(text)
        return (addedPin, savedDrawing)
    }

    /// Undo: the comment comes back as it was, its pin where it was, with the keyboard.
    func commentUndone(_ model: ComposerModel, pin position: CGPoint?, addedPin: Bool, drawing saved: DrawingModel?) {
        hideUndoToast()
        // Only a comment whose sending left its pin (not one given up for an upvote).
        if addedPin { samples?.commentUndone() }
        // Its pin comes back where its content is now (the app may have scrolled since).
        // (Scrolled off the screen: it comes back with no pin, to drop where they want.)
        let position = addedPin ? (sentPins.last.map { $0.isScrolledAway ? nil : $0.position } ?? position) : position
        if addedPin, let last = sentPins.last {
            last.record?.markDeleted()
            last.removeFromSuperview()
            sentPins.removeLast()
        }
        // No sent pin left on the screen: the samples may show again (in sight but taking no taps
        // while the comment is written).
        updateSandboxSamples()
        // Its marks (and the areas it hid) come back, so drawing again keeps them.
        if let saved { drawing?.restore(saved) }
        if let position, mode == .screenshot {
            _ = pin.place(at: position)
        }
        refreshElementOutline()
        showComposer(model)
        setSheet(up: true, animated: !UIAccessibility.isReduceMotionEnabled)
        updateShift(animated: !UIAccessibility.isReduceMotionEnabled)
        layoutPin()
        model.requestFocus()
        updateAccessibility()
        PintivAccessibility.announce(DockStrings.undone)
    }

    func showUndoToast(_ text: String, style: UndoToastView.Style = .sent) {
        // A toast of another style is made again (the styles differ in more than their text).
        if let toast = undoToast, toast.style != style {
            toast.removeFromSuperview()
            undoToast = nil
        }
        let toast = undoToast ?? {
            let toast = UndoToastView(theme: theme, style: style)
            toast.onUndo = { [weak self] in self?.sentDelegate?.overlayDidTapUndo() }
            toast.onDismiss = { [weak self] in self?.sentDelegate?.overlayDidDismissToast() }
            view.addSubview(toast)
            undoToast = toast
            return toast
        }()
        defer { placeNow() }
        toastGeneration &+= 1
        toast.configure(text: text)
        toast.undoButton.isHidden = false
        // Every toast has its × but "Upvoted instead" (its caller hides it after) and the online
        // send toast (its style has none).
        toast.showsClose = style == .sent
        toast.isHidden = false
        view.bringSubviewToFront(toast)
        if let discardPrompt { view.bringSubviewToFront(discardPrompt) }
        view.setNeedsLayout()
    }

    /// Hides the toast `generation` put up, if it is still on show.
    @_optimize(size)
    func hideSendToast(generation: Int) {
        guard undoToast != nil, toastGeneration == generation else { return }
        hideUndoToast()
    }

    /// Whether the toast on show is the send toast of a send other than `generation`'s (a newer
    /// comment's "Sent", which a late notice never takes the place of).
    @_optimize(size)
    func showsOtherSendToast(than generation: Int?) -> Bool {
        guard let toast = undoToast, toast.style == .flow else { return false }
        return toastGeneration != generation
    }

    /// A toast without Undo (a send that failed after the time ran out).
    func showNoticeToast(_ text: String) {
        // A newer comment's Undo is on show: the notice is only announced.
        if let toast = undoToast, !toast.undoButton.isHidden {
            PintivAccessibility.announce(text)
            return
        }
        showUndoToast(text)
        undoToast?.undoButton.isHidden = true
        PintivAccessibility.announce(text)
    }

    func hideUndoToast() {
        if undoToast != nil { toastGeneration &+= 1 }
        undoToast?.removeFromSuperview()
        undoToast = nil
        view.setNeedsLayout()
    }

    var isShowingUndoToast: Bool { undoToast != nil }
    /// A toast with its Undo on show (a newer comment's): a later notice is only announced.
    var showsUndoChip: Bool { undoToast.map { !$0.isHidden && !$0.undoButton.isHidden } ?? false }

    /// The toast above the home indicator (and the pins' stepper), centered.
    fileprivate func layoutSentChrome(safe: CGRect) {
        let bounds = view.bounds
        var bottom = safe.maxY - 12
        // Above the pins' stepper (‹ n of N ›), which keeps the bottom of the screen.
        if let stepper = pinsMode?.stepper, !stepper.isHidden, stepper.superview != nil, !stepper.frame.isEmpty {
            let frame = stepper.convert(stepper.bounds, to: view)
            bottom = min(bottom, frame.minY - 8)
        }
        if let toast = undoToast {
            if isSheetUp { bottom = min(bottom, sheetTop - 12) }
            let size = toast.sizeThatFits(CGSize(width: max(0, safe.width - 32), height: .greatestFiniteMagnitude))
            toast.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bottom - size.height).rounded(),
                                 width: size.width, height: size.height)
            view.bringSubviewToFront(toast)
        }
        // "↓ n below" keeps 8 pt above the toast and the saved pill (in its own window), never on top.
        var notes: [CGRect] = []
        if let toast = undoToast, !toast.isHidden { notes.append(toast.frame) }
        if let pill = OutboxPillPresenter.shared.pillFrame, let window = view.window {
            notes.append(window.convert(pill, to: view))
        }
        pinsMode?.keepMarkerClear(of: notes)
    }

    /// The person's own pins just sent, as they show (overlay coordinates).
    func shownSentPinFrames() -> [CGRect] {
        sentPins.filter { !$0.isHidden && $0.superview != nil }.map { $0.convert($0.bounds, to: view) }
    }

    /// "Sent. Tap anywhere for another." slides sideways off a pin just sent under it (where there is
    /// room beside it, as with the phone sideways), never onto "Comment on the whole screen".
    @_optimize(size)
    fileprivate func keepSentNoticeOffSentPins(safe: CGRect) {
        guard let toast = undoToast, !toast.isHidden, let parent = toast.superview else { return }
        let sent = shownSentPinFrames()
        guard !sent.isEmpty else { return }
        var avoid = sent
        if !wholeScreenPill.isHidden { avoid.append(wholeScreenPill.frame) }
        let band = CGRect(x: safe.minX + 8, y: view.bounds.minY, width: max(0, safe.width - 16), height: view.bounds.height)
        let frame = parent.convert(toast.frame, to: view)
        guard let placed = PinsWin.place([frame], avoiding: avoid, within: band, axis: .horizontal).first,
              placed != frame else { return }
        toast.frame = parent.convert(placed, from: view)
    }

    fileprivate func layoutSentPins() {
        let hidden = mode != .screenshot || canvasContainer.isHidden
        // A reload that brought the server's copy of a sent pin: that one shows, not both.
        let shown = pinsMode?.pins ?? []
        for sent in sentPins {
            // While the app moves, a tracked pin follows its content (`appScrollFrame`).
            if sentTracks.contains(where: { $0.view === sent }) { continue }
            let id = sent.record?.serverId
            sent.isHidden = hidden || sent.isScrolledAway || (id != nil && shown.contains { $0.id == id })
            guard !sent.isHidden else { continue }
            sent.center = unshiftedPoint(forNormalized: sent.position)
        }
    }

    /// A screenshot point in the sent pins' layer: the overlay's point with no shift for the sheet
    /// (the layer's own transform adds it).
    @_optimize(size)
    func unshiftedPoint(forNormalized normalized: CGPoint) -> CGPoint {
        var unshifted = geometry
        unshifted.sheetShift = 0
        return unshifted.overlayPoint(forNormalized: normalized)
    }

    /// `sent`'s record, and VoiceOver's activate opening its thread.
    @inline(never)
    private func attach(_ record: SentPin?, to sent: SentPinView) {
        sent.record = record
        sent.onActivate = { [weak self, weak sent] in
            guard let self, let sent else { return false }
            return self.sentPinTapped(sent)
        }
    }

    /// Once `sent` lands, the samples' "Your feedback" box steps aside for its real thread.
    @inline(never)
    private func watchLanding(_ sent: SentPinView) {
        sent.record?.onLanded = { [weak self, weak sent] in
            guard let self, let sent else { return }
            self.samples?.ownPinLanded(sent)
            self.view.setNeedsLayout()
        }
    }

    /// The sent pin under `point` (its 44 pt target), while no comment is being written.
    func sentPinView(at point: CGPoint) -> SentPinView? {
        guard mode == .screenshot, !isComposingComment else { return nil }
        return sentPins.last { sent in
            guard !sent.isHidden, sent.record?.opens == true else { return false }
            let half = NumberedPinView.touchSide / 2
            return abs(sent.center.x - point.x) <= half && abs(sent.center.y - point.y) <= half
        }
    }

    /// A tap on a sent pin: the samples' "Your feedback" box until it lands (with Sample feedback
    /// on), else its thread, as any of your pins. False: nothing opens (pins off), the tap goes on.
    @discardableResult
    func sentPinTapped(_ view: SentPinView) -> Bool {
        guard let record = view.record, record.opens, !isComposingComment else { return false }
        if let samples, samples.showsOwnBox(for: view), record.landedId == nil {
            samples.toggleOwnBox()
            return true
        }
        guard let pinsMode, let delegate = sentDelegate else { return false }
        samples?.closeCard()
        pinsMode.openSentThread(record, onDelete: { [weak delegate] sent in
            delegate?.overlayDeleteSent(sent) ?? .failure(.cancelled)
        }, onGone: { [weak self] sent in self?.removeSentPin(sent) })
        return true
    }

    /// A sent pin deleted: it goes from the screen.
    func removeSentPin(_ record: SentPin) {
        guard let index = sentPins.firstIndex(where: { $0.record === record }) else { return }
        let view = sentPins.remove(at: index)
        samples?.ownPinGone(view)
        view.removeFromSuperview()
        updateAccessibility()
    }

    /// A sent pin's frame (by its local pin ID), in pin mode's layer (which fills the overlay's view).
    func sentPinFrame(_ id: String) -> CGRect? {
        sentPins.first { !$0.isHidden && $0.record?.localId == id }.map { sentPinsHost.convert($0.frame, to: view) }
    }

    /// The dock's Draw: the keyboard and the dock go down, the drawing tools open; Done brings the
    /// dock back with the marks and the keyboard.
    func drawFromDock() {
        guard let drawing, mode == .screenshot, pendingRedrop == nil else { return }
        dropKeyboard()
        setSheet(up: false, animated: !UIAccessibility.isReduceMotionEnabled)
        drawing.open()
    }
}

// MARK: The overlay

extension OverlayViewController {
    /// Shows "Continue your comment?" at the bottom of pin mode (in place of the hint pill).
    @_optimize(size)
    func showDraftOffer(comment: String, onDiscard: @escaping () -> Void, onContinue: @escaping () -> Void) {
        loadViewIfNeeded()
        guard mode == .screenshot else { return }
        let card = draftOffer ?? DraftOfferCard(theme: theme)
        card.configure(comment: comment)
        card.onDiscard = onDiscard
        card.onContinue = onContinue
        let isNew = card.superview == nil
        if isNew { view.addSubview(card) }
        draftOffer = card
        updatePillVisibility()
        view.bringSubviewToFront(card)
        // In its place before its first frame (pin mode opens inside animations, which would carry
        // it there from the corner), then it fades in.
        placeNow()
        if isNew, view.window != nil {
            card.alpha = 0
            UIView.animate(withDuration: 0.2) { card.alpha = 1 }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: card.titleLabel)
    }

    /// A view just added is laid out where it belongs now, outside any animation running, so its
    /// first frame is its place (never carried there from the corner).
    @_optimize(size)
    func placeNow() {
        UIView.performWithoutAnimation {
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
    }

    /// The card goes (answered, a pin dropped, the overlay changed). The pill comes back unless a
    /// toast took its place.
    @_optimize(size)
    func hideDraftOffer() {
        guard let card = draftOffer else { return }
        card.removeFromSuperview()
        draftOffer = nil
        updatePillVisibility()
        view.setNeedsLayout()
    }

    var isShowingDraftOffer: Bool { draftOffer != nil }

    /// The card above the home indicator (and the pins' stepper), 16 points from the sides (at most
    /// the sheet's width).
    @_optimize(size)
    func layoutDraftOffer(safe: CGRect) {
        guard let card = draftOffer else { return }
        let width = min(safe.width - 32, Self.maxSheetWidth - 32)
        let size = card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        var bottom = safe.maxY - 12
        // Above the pins' stepper (‹ n of N ›), which keeps the bottom of the screen.
        if let stepper = pinsMode?.stepper, !stepper.isHidden, stepper.superview != nil, !stepper.frame.isEmpty {
            bottom = min(bottom, stepper.convert(stepper.bounds, to: view).minY - 8)
        }
        // Above "Reported. You won’t see it again." while it shows, so its Undo stays in sight and
        // a tap on it never lands on Continue (the toast keeps its place above the stepper).
        if let toast = pinsMode?.reportToast, !toast.isHidden, toast.superview != nil, !toast.frame.isEmpty {
            bottom = min(bottom, toast.convert(toast.bounds, to: view).minY - 8)
        }
        card.frame = CGRect(x: (view.bounds.width - width) / 2, y: bottom - size.height, width: width,
                            height: size.height)
        view.bringSubviewToFront(card)
    }

    /// A kept draft's marks, put back on the drawing tools (none: nothing changes).
    @_optimize(size)
    func restoreDrawing(annotations: [DrawAnnotation]) {
        guard let drawing, !annotations.isEmpty else { return }
        drawing.restore(DrawingModel(annotations: annotations))
    }

    /// Continue: the kept comment comes back on its screenshot (shown already), its pin where it
    /// was, the dock up with the keyboard. No pin (a drawing only): the dock alone.
    @_optimize(size)
    func restoreComment(_ model: ComposerModel, pin position: CGPoint?) {
        guard mode == .screenshot else { return }
        hideDraftOffer()
        hidePinHerePrompt()
        if let position { _ = pin.place(at: position) }
        refreshElementOutline()
        showComposer(model)
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: true, animated: animate)
        updateShift(animated: animate)
        layoutPin()
        model.requestFocus()
        updateAccessibility()
    }
}

// MARK: Comments on the whole screen

extension OverlayViewController {
    /// "Comment on the whole screen": counted (`from` `voiceover` with VoiceOver on, else `pill`),
    /// then the comment field opens with no pin, about the whole screen (a pin waiting to drop
    /// again is let go, its comment kept). The outline and the chip follow the composer.
    func startWholeScreen() {
        // Not while the app scrolls or the screen freezes again: the comment's screenshot is the next one.
        guard mode == .screenshot, !isSheetUp, drawing?.isOpen != true, !isAppLive,
              presentedViewController == nil else { return }
        AnswersEvents.wholeScreenStarted(from: isVoiceOverRunning() ? .voiceover : .pill)
        hidePinHerePrompt()
        hideMagnifier()
        if pin.isPlaced {
            pin.remove()
            delegate?.overlayPinDidChange(nil)
        }
        pinView.isHidden = true
        outlineRect = nil
        elementOutline?.isHidden = true
        let wasRedrop = pendingRedrop != nil
        delegate?.overlayDidStartWholeScreen()
        guard composer != nil else { return }
        if wasRedrop {
            // The dock lands on the keyboard it left, in one motion.
            anticipatedKeyboard = redropKeyboardHeight
            endRedrop()
            scheduleAnticipationEnd()
        }
        let animate = !UIAccessibility.isReduceMotionEnabled
        setSheet(up: true, animated: animate)
        updateShift(animated: animate)
        updateWholeScreenChrome()
        updateAccessibility()
        view.setNeedsLayout()
        UIAccessibility.post(notification: .screenChanged, argument: sheet)
        composer?.requestFocus()
    }

    /// The pill shows in pin mode while no comment is open (also while a lifted pin waits to drop
    /// again: it can become a whole-screen comment), and steps aside for a thread, the drawing
    /// tools, "Continue your comment?" and a sample's card. The outline and the chip show while the
    /// open comment is about the whole screen.
    func updateWholeScreenChrome() {
        guard isViewLoaded else { return }
        let pillHidden = mode != .screenshot || isSheetUp || discardPrompt != nil || drawing?.isOpen == true
            || pinsMode?.isThreadOpen == true || draftOffer != nil || samples?.isCardOpen == true || isAppLive
        let whole = mode == .screenshot && composer?.wholeScreen == true
        guard pillHidden != wholeScreenPill.isHidden || whole == wholeScreenOutline.isHidden
                || whole == wholeScreenChip.isHidden else { return }
        wholeScreenPill.isHidden = pillHidden
        wholeScreenOutline.isHidden = !whole
        wholeScreenChip.isHidden = !whole
        view.setNeedsLayout()
    }

    /// The pill at the bottom center, above the home indicator and above the other bottom chrome
    /// (the pins' stepper and edge marker, App Review's tip, the toasts, the sandbox samples'
    /// label), sliding sideways off a pin under it (pins win). The hint pill stays above it. The
    /// outline around the screen; the chip at the top center, clear of ×, the filter button and
    /// the camera cutout.
    fileprivate func layoutWholeScreen(bounds: CGRect, safe: CGRect, strip: TopStripGeometry.Layout) {
        wholeScreenOutline.frame = bounds
        wholeScreenOutline.cornerRadii = borderView.cornerRadii
        let chipSize = wholeScreenChip.sizeThatFits(CGSize(width: max(0, safe.width - 2 * 64), height: 40))
        let filter = pinsMode?.filterButton.isHidden == false ? pinsMode?.filterButton.frame : nil
        wholeScreenChip.frame = WholeScreenLayout.chipFrame(size: chipSize, bounds: bounds, close: cancelButton.frame,
                                                            filter: filter, keepOut: strip.keepOut)
        guard !wholeScreenPill.isHidden else { return }
        let size = wholeScreenPill.sizeThatFits(CGSize(width: max(0, safe.width - 32), height: .greatestFiniteMagnitude))
        // Not the Sent notice: the pill keeps its place when the notice goes (the notice makes way).
        var chrome: [UIView] = ([pinsMode?.reportToast, pinsMode?.askCard] as [UIView?]).compactMap { $0 }
        if let pinsMode { chrome += [pinsMode.stepper, pinsMode.markerBelow] }
        // The sandbox samples' label keeps its place (laid out just before): the pill goes above it.
        if let samples, !samples.layer.isHidden { chrome.append(samples.label) }
        let frames = chrome.filter { !$0.isHidden && $0.superview != nil }.map { $0.convert($0.bounds, to: view) }
        var frame = WholeScreenLayout.pillFrame(size: size, bounds: bounds, safe: safe, chrome: frames)
        // The person's own pins just sent count as pins too: the pill never sits on one.
        let sent = shownSentPinFrames()
        if pinsMode != nil || !sent.isEmpty {
            let band = CGRect(x: safe.minX + 8, y: bounds.minY, width: max(0, safe.width - 16), height: bounds.height)
            frame = PinsWin.place([frame], avoiding: (pinsMode?.obstacleRects ?? []) + sent, within: band,
                                  axis: .horizontal).first ?? frame
        }
        wholeScreenPill.frame = frame
        // The Sent notice goes above the pill when they'd meet (8 pt apart).
        if let toast = undoToast, !toast.isHidden, let parent = toast.superview {
            let local = parent.convert(frame, from: view)
            if toast.frame.maxY > local.minY - 8, toast.frame.maxX > local.minX, toast.frame.minX < local.maxX {
                toast.frame.origin.y = (local.minY - 8 - toast.frame.height).rounded()
            }
        }
        // The hint pill ("Tap anywhere…") stays above it on a short screen.
        if !pill.isHidden, pill.frame.maxY > frame.minY - 12 {
            pill.frame.origin.y = max(safe.minY, frame.minY - 12 - pill.frame.height)
        }
    }
}

/// The overlay's root view: while "Comment on the whole screen" shows, VoiceOver reads it first,
/// then the rest top to bottom.
final class OverlayRootView: UIView {
    var leadingAccessibilityElement: (() -> UIView?)?

    override var accessibilityElements: [Any]? {
        get {
            guard let lead = leadingAccessibilityElement?(), lead.superview === self, !lead.isHidden, lead.alpha > 0.01
            else { return super.accessibilityElements }
            let rest = subviews.filter { $0 !== lead && !$0.isHidden && $0.alpha > 0.01 }
            // Top to bottom, then leading to trailing, as VoiceOver orders them by default; a tie
            // keeps the views' order.
            let sorted = rest.enumerated().sorted { a, b in
                let fa = a.element.frame, fb = b.element.frame
                if abs(fa.minY - fb.minY) > 1 { return fa.minY < fb.minY }
                if abs(fa.minX - fb.minX) > 1 { return fa.minX < fb.minX }
                return a.offset < b.offset
            }.map(\.element)
            return [lead] + sorted
        }
        set { super.accessibilityElements = newValue }
    }
}

// MARK: A fresh config, while the overlay shows

extension OverlayViewController {
    /// Cancel's colors: the theme's surface.
    fileprivate static func applyCancelColors(_ configuration: inout UIButton.Configuration, theme: PintivTheme) {
        configuration.baseBackgroundColor = theme.surface
        configuration.baseForegroundColor = theme.onSurface
    }

    /// A config fetched while the overlay shows changed its Branding or `display`: everything on
    /// screen takes the new colors now (the window's style, the person's pin, the border, the
    /// tint, the pill, ×, the sheet and what it shows, pin mode's controls, pins and thread), in a
    /// 0.2 s crossfade (none with Reduce Motion). What shows later is made with them too.
    @_optimize(size)
    func restyle(theme: PintivTheme, display: DisplayConfig?, animated: Bool) {
        guard isViewLoaded else {
            self.theme = theme
            self.display = display
            return
        }
        let change = { [self] in
            self.theme = theme
            self.display = display
            view.window?.applyPintivAppearance(theme)
            pinView.setColor(theme.primary)
            borderView.setColor(theme.primary)
            magnifier.setColor(theme.primary)
            wholeScreenOutline.setColor(theme.primary)
            elementOutline?.setColor(theme.primary)
            sentPins.forEach { $0.apply(theme: theme) }
            wholeScreenChip.apply(theme: theme)
            pill.apply(theme: theme)
            pinHerePrompt.configure(theme: theme)
            if var configuration = cancelButton.configuration {
                Self.applyCancelColors(&configuration, theme: theme)
                cancelButton.configuration = configuration
            }
            canvas.tintView.backgroundColor = screenshotTint
            // `display.border` may have changed too.
            borderView.isHidden = canvasContainer.isHidden || mode != .screenshot || !showsBorder
            sheet.apply(theme: theme)
            discardPrompt?.apply(theme: theme)
            pinsMode?.apply(theme: theme)
            // The sample pins, the review screenshot's pin and What's sent's pin, like every other pin.
            samples?.apply(theme: theme)
            review?.apply(theme: theme)
            whatsSent?.apply(theme: theme)
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            change()
            return
        }
        UIView.transition(with: view, duration: LiveConfig.crossfade,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                          animations: { PintivFailSafe.run(.sheet) { change() } })
    }
}
