import FeedbackCore
import UIKit

// The screenshot prompt's banner: a dark banner at the bottom, above the
// home indicator and the app's tab bar, with a small thumbnail of the captured screen (pintiv's own
// masked capture, in memory only), "Something to tell the team?" over "Send this screen as
// feedback.", a "Send" pill in the accent (pintiv blue, or Branding's) and ×. It lives in its own pass-through window, excluded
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
        let width = banner.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -24)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            banner.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottomInset),
            banner.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 8),
            banner.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualToConstant: ScreenshotPromptBannerView.maxWidth),
            banner.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -24),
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
/// (always its Light Mode, dark, value).
final class ScreenshotPromptBannerView: UIView {
    static let maxWidth: CGFloat = 420
    static let thumbnailSize = CGSize(width: 34, height: 60)
    /// Between Send and ×: more than the 8 pt the ×'s touch area reaches past it.
    static let closeGap: CGFloat = 10

    /// "Something to tell the team?" (the banner's announced element).
    let label = UILabel()
    let subtitleLabel = UILabel()
    let thumbnail = UIImageView()
    let sendButton = PaddedTitleButton(padding: UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16))
    let closeButton = WideTapButton(type: .custom)
    private var theme = PintivTheme.default

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
        accessibilityIdentifier = "pintiv.screenshotPrompt"
        // The banner is dark in Light and Dark Mode alike: the theme's inverse colors (which
        // flip to light in Dark Mode) are always resolved as in Light Mode, whatever Branding's theme;
        // Send takes the accent (Branding's light-theme accent, or pintiv blue).
        overrideUserInterfaceStyle = .light

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 6
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.layer.borderWidth = 1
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
        subtitleLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13))
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.isAccessibilityElement = false
        subtitleLabel.accessibilityIdentifier = "pintiv.screenshotPrompt.subtitle"
        let texts = UIStackView(arrangedSubviews: [label, subtitleLabel])
        texts.axis = .vertical
        texts.spacing = 2
        texts.translatesAutoresizingMaskIntoConstraints = false
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(texts)

        sendButton.setTitle(ScreenshotPromptStrings.send, for: .normal)
        sendButton.titleLabel?.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        sendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        sendButton.titleLabel?.textAlignment = .center
        sendButton.layer.cornerRadius = 18
        sendButton.layer.cornerCurve = .continuous
        sendButton.accessibilityHint = ScreenshotPromptStrings.sendHint
        sendButton.accessibilityIdentifier = "pintiv.screenshotPrompt.send"
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(sendButton)

        closeButton.setTitle("✕", for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        closeButton.layer.cornerRadius = 14
        closeButton.accessibilityLabel = ScreenshotPromptStrings.close
        closeButton.accessibilityHint = ScreenshotPromptStrings.closeHint
        closeButton.accessibilityIdentifier = "pintiv.screenshotPrompt.close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        // Only the bottom is pinned and the parts sit inside ≥/≤ margins, so the height is pulled
        // down to the least the content allows: the banner hugs its content (76 pt, more with
        // larger text), never stretched up the screen.
        let hugging = heightAnchor.constraint(equalToConstant: 0)
        hugging.priority = .defaultLow
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: Self.thumbnailSize.width),
            thumbnail.heightAnchor.constraint(equalToConstant: Self.thumbnailSize.height),
            thumbnail.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            texts.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 12),
            texts.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 12),
            texts.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
            texts.centerYAnchor.constraint(equalTo: centerYAnchor),
            sendButton.leadingAnchor.constraint(equalTo: texts.trailingAnchor, constant: 10),
            sendButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            sendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            sendButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            sendButton.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            // 10 pt: the ×'s 44 pt touch area (8 pt past its 28 pt each side) stays off Send.
            closeButton.leadingAnchor.constraint(equalTo: sendButton.trailingAnchor, constant: Self.closeGap),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 76),
            hugging,
        ])
        accessibilityElements = [label, sendButton, closeButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    /// The masked capture's thumbnail (memory only).
    func setThumbnail(_ image: UIImage) {
        thumbnail.image = image
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    private func applyColors() {
        backgroundColor = theme.inverseSurface
        label.textColor = theme.onInverseSurface
        subtitleLabel.textColor = theme.onInverseSurface.withAlphaComponent(0.72)
        thumbnail.backgroundColor = theme.onInverseSurface.withAlphaComponent(0.12)
        // Layers don't follow dynamic colors: resolved for the current appearance.
        thumbnail.layer.borderColor = theme.onInverseSurface.withAlphaComponent(0.24).resolvedColor(with: traitCollection).cgColor
        sendButton.backgroundColor = theme.primary
        // The accent on the banner: the ink edge where it has under 3:1 there.
        AccentButtonEdge.attach(to: sendButton, fill: theme.primary, surface: theme.inverseSurface)
        sendButton.setTitleColor(theme.onPrimary, for: .normal)
        sendButton.setTitleColor(theme.onPrimary.withAlphaComponent(0.7), for: .highlighted)
        closeButton.setTitleColor(theme.onInverseSurface, for: .normal)
        closeButton.backgroundColor = theme.onInverseSurface.withAlphaComponent(0.16)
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
