import UIKit

/// The remove-screenshot question, asked before the screenshot is dropped: a card over a dim,
/// with the title, the message and three stacked buttons ("Remove anyway" as red text, "Hide part"
/// tonal, "Keep it" filled brand, the default). UIKit only; Dynamic Type (the card scrolls when
/// the text is too tall for the screen); Dark Mode through the theme. Made by
/// `RemoveScreenshotConfirm.make`.
@MainActor
final class RemoveScreenshotConfirmViewController: UIViewController {
    enum Answer: Equatable {
        case remove, hidePart, keep
    }

    private let theme: PintivTheme
    private let onAnswer: (Answer) -> Void
    /// Set once answered, so a double tap answers once.
    private(set) var answered = false

    let titleLabel = UILabel()
    let messageLabel = UILabel()
    let removeButton = UIButton(type: .system)
    let hidePartButton = UIButton(type: .system)
    let keepButton = UIButton(type: .system)
    let card = UIView()
    let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    /// The card's widest (iPad, landscape).
    static let maxCardWidth: CGFloat = 400
    static let cardCornerRadius: CGFloat = 16
    static let buttonCornerRadius: CGFloat = 12
    static let minButtonHeight: CGFloat = 44
    /// "Remove anyway": the design's red, lighter in Dark Mode to stay readable on the card.
    static let destructiveColor = PintivTheme.dynamic(light: 0xB42318, dark: 0xFFB4AB)
    /// The dim behind the card: the design's navy at 30%, black at 50% in Dark Mode.
    static let dimColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.5)
            : PintivTheme.rgb(0x040838).withAlphaComponent(0.3)
    }

    init(theme: PintivTheme, onAnswer: @escaping (Answer) -> Void) {
        self.theme = theme
        self.onAnswer = onAnswer
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.dimColor
        view.accessibilityIdentifier = RemoveScreenshotConfirm.accessibilityIdentifier
        view.accessibilityViewIsModal = true

        card.backgroundColor = theme.surface
        card.layer.cornerRadius = Self.cardCornerRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.shadowOffset = CGSize(width: 0, height: 10)
        card.layer.shadowRadius = 15
        card.layer.shadowOpacity = 1
        card.translatesAutoresizingMaskIntoConstraints = false
        updateLayerColors()

        scrollView.layer.cornerRadius = Self.cardCornerRadius
        scrollView.layer.cornerCurve = .continuous
        scrollView.clipsToBounds = true
        scrollView.alwaysBounceVertical = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = RemoveConfirmStrings.title
        titleLabel.font = Self.font(size: 16, weight: .semibold, style: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = theme.onSurface
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header

        messageLabel.text = RemoveConfirmStrings.message
        messageLabel.font = Self.font(size: 14, weight: .regular, style: .subheadline)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = theme.onSurfaceVariant
        messageLabel.numberOfLines = 0

        configure(removeButton, title: RemoveConfirmStrings.remove, weight: .medium, foreground: Self.destructiveColor,
                  background: nil, identifier: "pintiv.removeConfirm.remove", action: #selector(removeTapped))
        configure(hidePartButton, title: RemoveConfirmStrings.hidePart, weight: .medium, foreground: theme.onSurface,
                  background: theme.surfaceContainer, identifier: "pintiv.removeConfirm.hidePart",
                  action: #selector(hidePartTapped))
        configure(keepButton, title: RemoveConfirmStrings.keep, weight: .semibold, foreground: theme.onPrimary,
                  background: theme.primary, edged: true, identifier: "pintiv.removeConfirm.keep",
                  action: #selector(keepTapped))

        let actions = UIStackView(arrangedSubviews: [removeButton, hidePartButton, keepButton])
        actions.axis = .vertical
        actions.alignment = .fill
        actions.spacing = 8

        for view in [titleLabel, messageLabel, actions] { contentStack.addArrangedSubview(view) }
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 10
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 18, bottom: 14, trailing: 18)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        scrollView.addSubview(contentStack)
        card.addSubview(scrollView)
        view.addSubview(card)

        let safe = view.safeAreaLayoutGuide
        // As wide as the screen allows, less 24 pt a side, up to `maxCardWidth`.
        let fullWidth = card.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -48)
        fullWidth.priority = .defaultHigh
        // As tall as the content until the screen runs out; then the content scrolls (below the
        // text's compression resistance, so the text is never squeezed).
        let fitHeight = scrollView.heightAnchor.constraint(equalTo: contentStack.heightAnchor)
        fitHeight.priority = UILayoutPriority(500)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxCardWidth),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 16),
            card.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 24),
            fullWidth,

            scrollView.topAnchor.constraint(equalTo: card.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            fitHeight,

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])

        view.accessibilityElements = [titleLabel, messageLabel, removeButton, hidePartButton, keepButton]
    }

    private func configure(_ button: UIButton, title: String, weight: UIFont.Weight, foreground: UIColor,
                           background: UIColor?, edged: Bool = false, identifier: String, action: Selector) {
        var configuration = background == nil ? UIButton.Configuration.plain() : UIButton.Configuration.filled()
        configuration.title = title
        configuration.baseForegroundColor = foreground
        if let background { configuration.baseBackgroundColor = background }
        if let background, edged {
            // Keep it, filled with the accent on the card: the ink edge where it has under 3:1 there.
            configuration.background.strokeColor = AccentButtonEdge.color(fill: background, surface: theme.surface)
            configuration.background.strokeWidth = AccentButtonEdge.width
        }
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = Self.buttonCornerRadius
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        configuration.titleAlignment = .center
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = Self.font(size: 16, weight: weight, style: .body)
            return updated
        }
        button.configuration = configuration
        button.accessibilityIdentifier = identifier
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minButtonHeight).isActive = true
    }

    /// The design's `size` and `weight`, scaled with Dynamic Type like `style`.
    nonisolated static func font(size: CGFloat, weight: UIFont.Weight, style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont.systemFont(ofSize: size, weight: weight))
    }

    private func updateLayerColors() {
        card.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        card.layer.shadowColor = UIColor(red: 0.02, green: 0.03, blue: 0.22, alpha: 0.2).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateLayerColors()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Return and Escape (hardware keyboards) need a first responder in this chain.
        becomeFirstResponder()
        // VoiceOver starts on the title.
        UIAccessibility.post(notification: .screenChanged, argument: titleLabel)
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(keepTapped)),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(keepTapped))]
    }

    /// VoiceOver's escape (two-finger Z) keeps the screenshot.
    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            answer(.keep)
            return true
        }
    }

    @objc private func removeTapped() { answer(.remove) }
    @objc private func hidePartTapped() { answer(.hidePart) }
    @objc private func keepTapped() { answer(.keep) }

    /// Answers once: dismisses itself when presented, then calls back.
    func answer(_ answer: Answer) {
        guard !answered else { return }
        answered = true
        let onAnswer = onAnswer
        if presentingViewController != nil {
            dismiss(animated: true) { onAnswer(answer) }
        } else {
            onAnswer(answer)
        }
    }
}
