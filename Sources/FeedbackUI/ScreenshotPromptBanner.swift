import FeedbackCore
import UIKit

// The screenshot prompt's banner: a dark banner at the bottom, above the
// home indicator and the app's tab bar, with a small thumbnail of the captured screen (pintiv's own
// masked capture, in memory only, its top showing), "Something to tell the team?" over "Send this
// screen as feedback.", a "Send" button in the accent (pintiv blue, or Branding's) and a drawn ×,
// 20 pt from the screen's sides. It lives in its own pass-through window, excluded
// from capture (it is never in a screenshot), over the app only: no footer, never with pin mode,
// threads or filters.

/// Shows and hides the banner. The live one uses pintiv's own window; tests give a fake.
@MainActor
protocol ScreenshotPromptPresenting: AnyObject {
    /// Shows the banner; false when it can't (no foreground scene).
    func show(theme: PintivTheme, onAccept: @escaping @MainActor () -> Void,
              onClose: @escaping @MainActor () -> Void) -> Bool
    /// Hides the banner. Not animated: its window is gone when this returns.
    func hide(animated: Bool)
    /// The masked capture's thumbnail, once it's drawn (the banner shows a blank tile until then).
    func setThumbnail(_ image: UIImage)
}

extension ScreenshotPromptPresenting {
    func setThumbnail(_ image: UIImage) {}
}

/// Where the banner sits: above the home indicator and the app's tab bar. A visible
/// `UITabBar` along the bottom of the app's window (UIKit's, and SwiftUI's `TabView`, which uses
/// one) sets the line; without one, the banner clears a standard 49 pt tab bar over the safe area
/// anyway, as apps that draw their own (React Native's bottom tabs) have one that tall. Pure math,
/// unit-tested.
enum ScreenshotPromptPlacement {
    /// The gap above the tab bar (or the line it would have).
    static let gap: CGFloat = 8
    /// A standard tab bar's height over the safe area.
    static let standardTabBarHeight: CGFloat = 49
    /// The most views looked at for a tab bar (a deep hierarchy isn't walked further).
    static let maxViewsVisited = 1500

    /// The banner's distance from the window's bottom edge. `tabBarFrames` are in the window's
    /// coordinates; only bars that are on screen and reach the bottom part count.
    static func bottomInset(windowBounds: CGRect, safeAreaBottom: CGFloat, tabBarFrames: [CGRect]) -> CGFloat {
        let safe = max(0, safeAreaBottom.isFinite ? safeAreaBottom : 0)
        let height = windowBounds.height
        let bars = tabBarFrames.filter { frame in
            frame.width > 0 && frame.height > 0 && frame.isFinite && frame.intersects(windowBounds)
                && frame.maxY >= height - safe - 1 && frame.minY > height / 2
        }
        if let top = bars.map(\.minY).min() {
            return max(safe, height - top) + gap
        }
        return safe + standardTabBarHeight + gap
    }

    /// The frames, in `window`'s coordinates, of the visible tab bars in it (at most
    /// `maxViewsVisited` views looked at, breadth first).
    @MainActor
    static func tabBarFrames(in window: UIWindow) -> [CGRect] {
        var frames: [CGRect] = []
        var queue: [UIView] = [window]
        var index = 0
        while index < queue.count, index < maxViewsVisited {
            let view = queue[index]
            index += 1
            guard !view.isHidden, view.alpha > 0.01 else { continue }
            if view is UITabBar {
                frames.append(view.convert(view.bounds, to: window))
                continue
            }
            queue.append(contentsOf: view.subviews)
        }
        return frames
    }

    /// The app's window the banner sits over: its key window, else its frontmost visible one
    /// (never pintiv's own).
    @MainActor
    static func appWindow(in scene: UIWindowScene) -> UIWindow? {
        let windows = scene.windows.filter { !$0.isHidden && $0.alpha > 0.01 && !$0.pintivExcludedFromCapture }
        return windows.first(where: \.isKeyWindow) ?? windows.last
    }
}

private extension CGRect {
    var isFinite: Bool { origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite }
}

@MainActor
final class ScreenshotPromptWindowPresenter: ScreenshotPromptPresenting {
    static let shared = ScreenshotPromptWindowPresenter()

    private(set) var window: PintivPassThroughWindow?

    func show(theme: PintivTheme, onAccept: @escaping @MainActor () -> Void,
              onClose: @escaping @MainActor () -> Void) -> Bool {
        guard let scene = PintivCapture.preferredScene() else { return false }
        hide(animated: false)
        let window = PintivPassThroughWindow(windowScene: scene)
        window.pintivPart = .shortcut
        Self.prepare(window)
        var tabBars: [CGRect] = []
        var safeBottom = window.safeAreaInsets.bottom
        if let app = ScreenshotPromptPlacement.appWindow(in: scene) {
            safeBottom = app.safeAreaInsets.bottom
            tabBars = ScreenshotPromptPlacement.tabBarFrames(in: app).map { app.convert($0, to: window) }
        }
        let inset = ScreenshotPromptPlacement.bottomInset(windowBounds: window.bounds, safeAreaBottom: safeBottom,
                                                           tabBarFrames: tabBars)
        let controller = ScreenshotPromptViewController(theme: theme, bottomInset: inset)
        controller.onAccept = onAccept
        controller.onClose = onClose
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        window.isHidden = false
        self.window = window
        controller.animateIn()
        UIAccessibility.post(notification: .layoutChanged, argument: controller.banner.label)
        return true
    }

    func hide(animated: Bool) {
        guard let window else { return }
        self.window = nil
        let controller = window.rootViewController as? ScreenshotPromptViewController
        controller?.onAccept = nil
        controller?.onClose = nil
        guard animated, let controller, !UIAccessibility.isReduceMotionEnabled else {
            Self.remove(window)
            return
        }
        // The window is kept by the animation alone, for its 0.2 s.
        controller.animateOut { Self.remove(window) }
    }

    func setThumbnail(_ image: UIImage) {
        (window?.rootViewController as? ScreenshotPromptViewController)?.banner.setThumbnail(image)
    }

    /// The banner's window: over the app, clear, touches elsewhere reach the app, and never in a
    /// capture.
    static func prepare(_ window: UIWindow) {
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 1)
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        window.accessibilityIdentifier = "pintiv.screenshotPromptWindow"
    }

    private static func remove(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }
}

final class ScreenshotPromptViewController: UIViewController {
    var onAccept: (@MainActor () -> Void)?
    var onClose: (@MainActor () -> Void)?
    let banner = ScreenshotPromptBannerView()
    private let theme: PintivTheme
    /// The banner's distance from the bottom edge (`ScreenshotPromptPlacement`).
    let bottomInset: CGFloat

    init(theme: PintivTheme, bottomInset: CGFloat = ScreenshotPromptPlacement.standardTabBarHeight
            + ScreenshotPromptPlacement.gap) {
        self.theme = theme
        self.bottomInset = bottomInset
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.maximumContentSizeCategory = .accessibilityExtraLarge
        banner.configure(theme: theme)
        banner.sendButton.addTarget(self, action: #selector(acceptTapped), for: .touchUpInside)
        banner.closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        // The whole banner accepts (the buttons keep their own taps); a swipe down closes it.
        banner.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(acceptTapped)))
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(closeTapped))
        swipe.direction = .down
        banner.addGestureRecognizer(swipe)
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        let guide = view.safeAreaLayoutGuide
        let sides = -2 * ScreenshotPromptBannerView.sideMargin
        let width = banner.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: sides)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            banner.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottomInset),
            banner.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 8),
            banner.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualToConstant: ScreenshotPromptBannerView.maxWidth),
            banner.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: sides),
            width,
        ])
    }

    @objc private func acceptTapped() { onAccept?() }

    @objc private func closeTapped() { onClose?() }

    /// How far the banner slides from below the screen.
    private var offscreenShift: CGFloat { max(0, view.bounds.height - banner.frame.minY) + 8 }

    /// Slides up from the bottom (fades in with Reduce Motion).
    func animateIn() {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        banner.alpha = 0
        if !reduceMotion { banner.transform = CGAffineTransform(translationX: 0, y: offscreenShift) }
        UIView.animate(withDuration: reduceMotion ? 0.2 : 0.3, delay: 0, usingSpringWithDamping: 0.9,
                       initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.banner.alpha = 1
            self.banner.transform = .identity
        }
    }

    func animateOut(completion: @escaping @MainActor () -> Void) {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
            self.banner.alpha = 0
            self.banner.transform = CGAffineTransform(translationX: 0, y: self.offscreenShift)
        } completion: { _ in
            PintivFailSafe.onMain(.shortcut) { completion() }
        }
    }
}

/// The banner: the screen's thumbnail, the two lines, "Send" and ×, on the inverse surface
/// (always its Light Mode, dark, value). At accessibility text sizes "Send" moves under the two
/// lines, so they keep room to wrap; the banner grows with its text.
final class ScreenshotPromptBannerView: UIView {
    static let maxWidth: CGFloat = 420
    /// The banner's distance from the screen's (safe area's) sides.
    static let sideMargin: CGFloat = 20
    /// Around the content, inside the banner.
    static let padding: CGFloat = 12
    /// Between the thumbnail, the two lines, "Send" and ×.
    static let spacing: CGFloat = 12
    static let thumbnailSize = CGSize(width: 52, height: 72)
    /// The × glyph's side: two crossing strokes.
    static let closeGlyphSize: CGFloat = 14
    /// The least gap between Send and the ×'s touch area.
    static let closeTouchGap: CGFloat = 2
    /// The ×'s touch area past its glyph: 44 pt each way, reaching toward Send only up to
    /// `closeTouchGap` from it, the rest to the right (past the banner's edge).
    static let closeTouchInsets: UIEdgeInsets = {
        let toSend = spacing - closeTouchGap
        let vertical = (44 - closeGlyphSize) / 2
        return UIEdgeInsets(top: -vertical, left: -toSend, bottom: -vertical, right: -(44 - closeGlyphSize - toSend))
    }()
    /// The secondary line and the × on a dark surface.
    static let secondaryOnDark: UInt32 = 0xC9CBE6
    /// The thumbnail tile's border.
    static let thumbnailBorder: UInt32 = 0xE4E5F0

    /// "Something to tell the team?" (the banner's announced element).
    let label = UILabel()
    let subtitleLabel = UILabel()
    let thumbnail = UIImageView()
    let sendButton = PaddedTitleButton(padding: UIEdgeInsets(top: 9, left: 14, bottom: 9, right: 14))
    let closeButton = ScreenshotPromptCloseButton(touchInsets: ScreenshotPromptBannerView.closeTouchInsets)
    private let texts = UIStackView()
    private var theme = PintivTheme.default
    /// "Send" beside the two lines (the default).
    private var besideConstraints: [NSLayoutConstraint] = []
    /// "Send" under the two lines (accessibility text sizes).
    private var underConstraints: [NSLayoutConstraint] = []
    /// Whether "Send" sits under the two lines; nil before the first arrangement.
    private(set) var sendIsUnderText: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        accessibilityIdentifier = "pintiv.screenshotPrompt"
        // The banner is dark in Light and Dark Mode alike: the theme's inverse colors (which
        // flip to light in Dark Mode) are always resolved as in Light Mode, whatever Branding's theme;
        // Send takes the accent (Branding's light-theme accent, or pintiv blue).
        overrideUserInterfaceStyle = .light

        // A white tile with a thin border; the screen fills its width, its top showing.
        thumbnail.contentMode = .scaleToFill
        thumbnail.clipsToBounds = true
        thumbnail.backgroundColor = .white
        thumbnail.layer.cornerRadius = 8
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.layer.borderWidth = 1
        thumbnail.layer.borderColor = PintivTheme.rgb(Self.thumbnailBorder).cgColor
        thumbnail.isAccessibilityElement = false
        thumbnail.accessibilityIdentifier = "pintiv.screenshotPrompt.thumbnail"
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnail)

        label.text = ScreenshotPromptStrings.title
        label.numberOfLines = 0
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityIdentifier = "pintiv.screenshotPrompt.title"
        label.accessibilityLabel = "\(ScreenshotPromptStrings.title) \(ScreenshotPromptStrings.subtitle)"
        subtitleLabel.text = ScreenshotPromptStrings.subtitle
        subtitleLabel.numberOfLines = 0
        subtitleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14))
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.isAccessibilityElement = false
        subtitleLabel.accessibilityIdentifier = "pintiv.screenshotPrompt.subtitle"
        texts.addArrangedSubview(label)
        texts.addArrangedSubview(subtitleLabel)
        texts.axis = .vertical
        texts.spacing = 2
        texts.translatesAutoresizingMaskIntoConstraints = false
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(texts)

        sendButton.setTitle(ScreenshotPromptStrings.send, for: .normal)
        sendButton.titleLabel?.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        sendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        sendButton.titleLabel?.textAlignment = .center
        sendButton.layer.cornerRadius = 10
        sendButton.layer.cornerCurve = .continuous
        sendButton.accessibilityHint = ScreenshotPromptStrings.sendHint
        sendButton.accessibilityIdentifier = "pintiv.screenshotPrompt.send"
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(sendButton)

        closeButton.accessibilityLabel = ScreenshotPromptStrings.close
        closeButton.accessibilityHint = ScreenshotPromptStrings.closeHint
        closeButton.accessibilityIdentifier = "pintiv.screenshotPrompt.close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        // Only the bottom is pinned and the parts sit inside ≥/≤ margins, so the height is pulled
        // down to the least the content allows: the banner hugs its content (96 pt, more with
        // larger text), never stretched up the screen.
        let hugging = heightAnchor.constraint(equalToConstant: 0)
        hugging.priority = .defaultLow
        let pad = Self.padding, gap = Self.spacing
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: Self.thumbnailSize.width),
            thumbnail.heightAnchor.constraint(equalToConstant: Self.thumbnailSize.height),
            thumbnail.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: pad),
            texts.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: gap),
            texts.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: pad),
            sendButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: pad),
            sendButton.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -pad),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: Self.closeGlyphSize),
            closeButton.heightAnchor.constraint(equalToConstant: Self.closeGlyphSize),
            hugging,
        ])
        besideConstraints = [
            texts.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -pad),
            texts.centerYAnchor.constraint(equalTo: centerYAnchor),
            sendButton.leadingAnchor.constraint(equalTo: texts.trailingAnchor, constant: gap),
            sendButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: sendButton.trailingAnchor, constant: gap),
        ]
        underConstraints = [
            texts.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            texts.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -gap),
            sendButton.leadingAnchor.constraint(equalTo: texts.leadingAnchor),
            sendButton.topAnchor.constraint(equalTo: texts.bottomAnchor, constant: 8),
            sendButton.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -gap),
        ]
        updateArrangement()
        accessibilityElements = [label, sendButton, closeButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    /// The masked capture's thumbnail (memory only), cropped from the top of the screen.
    func setThumbnail(_ image: UIImage) {
        thumbnail.image = image
        thumbnail.layer.contentsRect = Self.thumbnailCrop(imageSize: image.size, tileSize: Self.thumbnailSize)
    }

    /// The part of an image (in unit coordinates, for `contentsRect`) the tile shows: the image
    /// fills the tile without stretching, its top edge kept (a tall screen loses its bottom; a wide
    /// one its sides, evenly). The whole image for a size that can't be drawn.
    static func thumbnailCrop(imageSize: CGSize, tileSize: CGSize) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let sizes = [imageSize.width, imageSize.height, tileSize.width, tileSize.height]
        guard sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else { return whole }
        let imageAspect = imageSize.width / imageSize.height
        let tileAspect = tileSize.width / tileSize.height
        if imageAspect > tileAspect {
            let width = tileAspect / imageAspect
            return CGRect(x: (1 - width) / 2, y: 0, width: width, height: 1)
        }
        return CGRect(x: 0, y: 0, width: 1, height: imageAspect / tileAspect)
    }

    /// Whether "Send" goes under the two lines at `category`.
    static func putsSendUnderText(_ category: UIContentSizeCategory) -> Bool {
        category.isAccessibilityCategory
    }

    /// The ×'s touch area reaches past the banner's edge: a touch there is the banner's.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return !closeButton.isHidden && closeButton.point(inside: convert(point, to: closeButton), with: event)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateArrangement()
        applyColors()
    }

    private func updateArrangement() {
        let under = Self.putsSendUnderText(traitCollection.preferredContentSizeCategory)
        guard under != sendIsUnderText else { return }
        sendIsUnderText = under
        NSLayoutConstraint.deactivate(under ? besideConstraints : underConstraints)
        NSLayoutConstraint.activate(under ? underConstraints : besideConstraints)
    }

    /// The secondary line's and the ×'s color: the design's soft lilac on a dark surface with
    /// light text (pintiv's own colors, and most brands'), else the text color, softened.
    private func secondaryColor() -> UIColor {
        let surface = theme.inverseSurface.resolvedColor(with: traitCollection)
        let text = theme.onInverseSurface.resolvedColor(with: traitCollection)
        if Self.luminance(surface) < 0.2, Self.luminance(text) > 0.8 {
            return PintivTheme.rgb(Self.secondaryOnDark)
        }
        return text.withAlphaComponent(0.8)
    }

    private static func luminance(_ color: UIColor) -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 0 }
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    private func applyColors() {
        backgroundColor = theme.inverseSurface
        label.textColor = theme.onInverseSurface
        let secondary = secondaryColor()
        subtitleLabel.textColor = secondary
        sendButton.backgroundColor = theme.primary
        // The accent on the banner: the ink edge where it has under 3:1 there.
        AccentButtonEdge.attach(to: sendButton, fill: theme.primary, surface: theme.inverseSurface)
        sendButton.setTitleColor(theme.onPrimary, for: .normal)
        sendButton.setTitleColor(theme.onPrimary.withAlphaComponent(0.7), for: .highlighted)
        closeButton.glyphColor = secondary
    }
}

/// The banner's ×: two crossing 2 pt strokes with round ends, no background, its touch area
/// `touchInsets` past its bounds.
final class ScreenshotPromptCloseButton: UIButton {
    /// Negative insets: how far the touch area reaches past the bounds on each side.
    let touchInsets: UIEdgeInsets
    private let glyph = CAShapeLayer()

    var glyphColor: UIColor = .white {
        didSet { updateGlyphColor() }
    }

    init(touchInsets: UIEdgeInsets) {
        self.touchInsets = touchInsets
        super.init(frame: .zero)
        glyph.fillColor = nil
        glyph.lineWidth = 2
        glyph.lineCap = .round
        layer.addSublayer(glyph)
        updateGlyphColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The touch area, in the button's coordinates.
    var touchArea: CGRect { bounds.inset(by: touchInsets) }

    override var isHighlighted: Bool {
        didSet { glyph.opacity = isHighlighted ? 0.5 : 1 }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        touchArea.contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glyph.frame = bounds
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
        path.move(to: CGPoint(x: bounds.width, y: 0))
        path.addLine(to: CGPoint(x: 0, y: bounds.height))
        glyph.path = path.cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateGlyphColor()
    }

    private func updateGlyphColor() {
        // Layers don't follow dynamic colors: resolved for the current appearance.
        glyph.strokeColor = glyphColor.resolvedColor(with: traitCollection).cgColor
    }
}

/// A button whose size is its title's plus `padding` (`contentEdgeInsets` is deprecated since
/// iOS 15, and a `UIButton.Configuration` would restyle the title).
final class PaddedTitleButton: UIButton {
    let padding: UIEdgeInsets

    init(padding: UIEdgeInsets) {
        self.padding = padding
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
        let title = titleLabel?.intrinsicContentSize ?? .zero
        return CGSize(width: ceil(title.width) + padding.left + padding.right,
                      height: ceil(title.height) + padding.top + padding.bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        titleLabel?.frame = bounds.inset(by: padding)
    }
}
