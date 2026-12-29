import FeedbackCore
import FeedbackNetwork
import UIKit

// The question after a release: "Your feedback" with the person's own comment, their
// screenshot's thumbnail and when they sent it, "The team changed this in 3.2.2. Does it work for
// you?", and "Yes, it works" and "Not yet"; "Not yet" turns it into a short reply, with the exact,
// masked image that will be sent under "Attach this screen" and "Hide something" to cover more of it.
// It rises from the bottom over a dimmed app, in a window of its own that's never in a capture; ✕ or
// a tap outside it puts it off for now. UIKit, as the SDK's other cards (the
// screenshot banner): VoiceOver labels, Dynamic Type at every size (the card scrolls when it
// doesn't fit), and it sits above the keyboard.

/// The card's state. Main thread. A change the card shows calls `onChange`.
@MainActor
final class FixAskModel {
    enum Stage: Equatable {
        case ask
        case reply
    }

    let ask: FixAsk
    /// The version the app runs ("Attach this screen (3.2.2)").
    let appVersion: String?
    var stage: Stage = .ask { didSet { onChange?() } }
    /// The reply's text (the field writes it).
    var text = ""
    var attachScreen = true { didSet { previewMayShow(); onChange?() } }
    /// Whether this screen can be attached (not an excluded screen, and the capture worked).
    var canAttach = true { didSet { onChange?() } }
    var thumbnail: UIImage? { didSet { onChange?() } }
    var sentAt: Date? { didSet { onChange?() } }
    /// The app version and the screen the report came from (the ask's own, when it has them).
    var reportedVersion: String? { didSet { onChange?() } }
    var screenName: String? { didSet { onChange?() } }
    var sending = false { didSet { onChange?() } }
    /// The masked screenshot taken when the reply opened (memory only).
    var screenshot: Data?

    /// The preview of the attached screen: the exact image that will be sent (masked, with every box
    /// the person drew burned in), made small off the main thread. Nil until it's ready.
    var preview: UIImage? { didSet { previewMayShow(); onChange?() } }
    /// The preview showed once on this card (`onPreviewShown` ran).
    private(set) var previewCounted = false
    /// The preview showed for the first time on this card.
    var onPreviewShown: (() -> Void)?

    @_optimize(size) private func previewMayShow() {
        guard showsPreview, !previewCounted else { return }
        previewCounted = true
        onPreviewShown?()
    }
    /// "Hide something" is painting the boxes into the image: Send waits for it.
    var hiding = false { didSet { onChange?() } }

    var onFixed: () -> Void = {}
    var onStillHappening: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onSend: () -> Void = {}
    /// "Hide something": the image opens large in the hide tool.
    var onHideSomething: () -> Void = {}
    /// Whether the preview shows: the switch on, the screen attachable, and its image ready.
    var showsPreview: Bool { canAttach && attachScreen && preview != nil }
    /// The card redraws.
    var onChange: (() -> Void)?

    @_optimize(size) init(ask: FixAsk, appVersion: String?) {
        self.ask = ask
        self.appVersion = appVersion
    }

    /// "Dec 14" in the person's own locale.
    var sentDate: String? {
        guard let sentAt else { return nil }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: sentAt)
    }
}

/// Shows and hides the card. The live one uses a window of its own; tests give a fake.
@MainActor
protocol FixAskPresenting: AnyObject {
    /// Shows the card; false when it can't (no foreground scene).
    func show(model: FixAskModel, theme: PintivTheme) -> Bool
    func hide(animated: Bool)
    /// Shows `controller` full screen over the card ("Hide something"'s hide tool); false when the
    /// card isn't on show.
    func present(_ controller: UIViewController) -> Bool
    /// Closes what `present` showed, if it still shows.
    func dismissPresented()
}

extension FixAskPresenting {
    @_optimize(size) func present(_ controller: UIViewController) -> Bool { false }
    func dismissPresented() {}
}

/// The card's window: over the app (and under pintiv's own overlay), never in a capture, every
/// event it delivers inside `PintivFailSafe`. Unlike the pass-through windows it takes every touch:
/// a tap outside the card is its Not now.
final class FixAskWindow: UIWindow {
    @_optimize(size) override func sendEvent(_ event: UIEvent) {
        PintivFailSafe.run(.sheet) { super.sendEvent(event) }
    }
}

@MainActor
final class FixAskWindowPresenter: FixAskPresenting {
    static let shared = FixAskWindowPresenter()
    /// Above the floating button and the screenshot banner (alert - 1), below pintiv's feedback
    /// overlay (alert + 1) and its pills (alert + 3).
    static let level = UIWindow.Level.alert

    private(set) var window: FixAskWindow?
    private var previousKeyWindow: UIWindow?

    @_optimize(size) func show(model: FixAskModel, theme: PintivTheme) -> Bool {
        guard let scene = PintivCapture.preferredScene(), scene.activationState == .foregroundActive else { return false }
        hide(animated: false)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = FixAskWindow(windowScene: scene)
        Self.prepare(window)
        window.rootViewController = FixAskViewController(model: model, theme: theme)
        window.applyPintivAppearance(theme)
        // Key, so the reply's field gets the keyboard; the app's key window comes back after.
        window.makeKeyAndVisible()
        self.window = window
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        return true
    }

    /// The card's window: its level, clear, and never in a capture (the "Still happening"
    /// screenshot is the app behind it).
    @_optimize(size) static func prepare(_ window: UIWindow) {
        window.windowLevel = level
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        window.accessibilityIdentifier = "pintiv.fixAskWindow"
    }

    @_optimize(size) func present(_ controller: UIViewController) -> Bool {
        guard let root = window?.rootViewController, root.presentedViewController == nil, root.view.window != nil else {
            return false
        }
        controller.modalPresentationStyle = .fullScreen
        if UIAccessibility.isReduceMotionEnabled { controller.modalTransitionStyle = .crossDissolve }
        root.present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
        return true
    }

    @_optimize(size) func dismissPresented() {
        guard let root = window?.rootViewController, let shown = root.presentedViewController, !shown.isBeingDismissed else {
            return
        }
        shown.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) {
            PintivFailSafe.onMain(.sheet) { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        }
    }

    @_optimize(size) func hide(animated: Bool) {
        guard let window else { return }
        // The hide tool, if it's up, goes with the card.
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        self.window = nil
        window.endEditing(true)
        let restore = previousKeyWindow
        previousKeyWindow = nil
        let remove = {
            window.isHidden = true
            window.rootViewController = nil
            if let restore, !restore.isHidden { restore.makeKey() }
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            remove()
            return
        }
        UIView.animate(withDuration: 0.2, animations: { window.alpha = 0 }, completion: { _ in
            PintivFailSafe.onMain(.sheet) { remove() }
        })
    }
}

/// The dimmed app and the card at the bottom, above the keyboard.
final class FixAskViewController: UIViewController, UITextFieldDelegate {
    static let maxWidth: CGFloat = 440
    /// The design's measures: the card 16 pt in from the screen's sides and 24 pt above its bottom
    /// (12 pt above the keyboard), its content 16 pt from the top and 18 pt from the other sides,
    /// 14 pt between its parts (8 pt between the ask's two buttons).
    static let sideMargin: CGFloat = 16
    static let bottomMargin: CGFloat = 24
    static let insets = NSDirectionalEdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18)
    static let spacing: CGFloat = 14
    static let buttonGap: CGFloat = 8
    /// The preview of the attached screen: an 82 pt row, the picture 66 pt square, 10 pt in.
    static let previewHeight: CGFloat = 82
    static let previewSide: CGFloat = 66

    let model: FixAskModel
    private let theme: PintivTheme
    private let card = UIView()
    /// The card's colors: the theme's in light, the approved dark design's values when the
    /// interface style is dark. Live: they follow a change of style while the card is open.
    private lazy var ink = FixAskInk(theme: theme)
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    /// The reply's field, kept across redraws (it keeps the keyboard and the text).
    let field = UITextField()
    private var shownStage: FixAskModel.Stage?
    @_optimize(size) init(model: FixAskModel, theme: PintivTheme) {
        self.model = model
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @_optimize(size) override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ink.dim
        let outside = UITapGestureRecognizer(target: self, action: #selector(outsideTapped(_:)))
        // Taps on the card's own controls go to them: this only looks at where a tap landed.
        outside.cancelsTouchesInView = false
        view.addGestureRecognizer(outside)

        card.backgroundColor = ink.card
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        applyLayerColors()
        card.accessibilityViewIsModal = true
        card.accessibilityIdentifier = "pintiv.fixAsk.card"
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        // The safe area (the home indicator) is outside the card: none of it goes inside.
        scroll.contentInsetAdjustmentBehavior = .never
        card.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = Self.spacing
        stack.isLayoutMarginsRelativeArrangement = true
        stack.insetsLayoutMarginsFromSafeArea = false
        // Never the safe area's (the card rises from below the screen, through the home indicator's area).
        stack.directionalLayoutMargins = Self.insets
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        field.delegate = self
        field.font = Self.font(15, .regular, .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = ink.text
        field.tintColor = ink.text
        field.returnKeyType = .done
        field.accessibilityLabel = FixAskStrings.whatsWrong
        field.accessibilityHint = FixAskStrings.textHint
        field.accessibilityIdentifier = "pintiv.fixAsk.text"
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)

        let guide = view.safeAreaLayoutGuide
        let width = card.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -2 * Self.sideMargin)
        width.priority = .defaultHigh
        // The card hugs its content, up to the space above the keyboard (then it scrolls). Under the
        // labels' resistance to squashing (750), so a short screen (landscape, larger text) scrolls the
        // card rather than squashing a line of it to nothing.
        let hug = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        hug.priority = .init(740)
        // 24 pt above the screen's bottom, as the design has it (over the home indicator's area), or
        // 12 pt above the keyboard when it's up: the keyboard guide alone would add the safe area.
        if #available(iOS 17.0, *) { view.keyboardLayoutGuide.usesBottomSafeArea = false }
        let atBottom = card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.bottomMargin)
        atBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
            card.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -2 * Self.sideMargin),
            width,
            card.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            card.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -Self.bottomMargin),
            atBottom,
            card.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 8),
            scroll.topAnchor.constraint(equalTo: card.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            hug,
        ])
        model.onChange = { [weak self] in self?.render() }
        render()
        // Rises from the bottom (fades in with Reduce Motion).
        if !UIAccessibility.isReduceMotionEnabled { card.transform = CGAffineTransform(translationX: 0, y: 600) }
        card.alpha = 0
    }

    @_optimize(size) override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.allowUserInteraction]) {
            self.card.alpha = 1
            self.card.transform = .identity
        }
    }

    /// The layers' colors (a layer doesn't follow a dynamic color by itself): the card's edge and
    /// shadow, the approved dark design's in dark.
    @_optimize(size) private func applyLayerColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        card.layer.borderWidth = 1
        card.layer.borderColor = ink.edge.resolvedColor(with: traitCollection).cgColor
        // Light: the ink at 16%, 8 pt down, a 24 pt blur. Dark: black 60%, 4 pt up, a 24 pt blur.
        // (A layer's radius is half Figma's blur.)
        card.layer.shadowColor = dark ? UIColor.black.cgColor : PintivTheme.rgb(0x040838).cgColor
        card.layer.shadowOpacity = dark ? 0.6 : 0.16
        card.layer.shadowRadius = 12
        card.layer.shadowOffset = CGSize(width: 0, height: dark ? -4 : 8)
    }

    /// Light ↔ dark while the card is open: its layers, and its controls drawn again (the field
    /// keeps its text and keyboard).
    @_optimize(size) override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle, isViewLoaded else { return }
        applyLayerColors()
        // Drawn again (the field keeps its text and keyboard), without moving VoiceOver.
        restyling = true
        shownStage = nil
        render()
        restyling = false
    }

    private var restyling = false

    // MARK: Drawing

    @_optimize(size) static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    private func label(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle,
                       muted: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = Self.font(size, weight, style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = muted ? ink.muted : ink.text
        return label
    }

    /// The card's two button looks: filled in the accent, and outlined. A control with its title in
    /// a label pinned inside, so a title that wraps (larger text) makes it taller. 15 pt semibold,
    /// 13 × 16 pt in, 12 pt corners.
    @_optimize(size)
    private func button(_ title: String, _ id: String, filled: Bool = false, action: Selector) -> UIControl {
        let text = label(title, 15, .semibold, .body)
        text.textAlignment = .center
        text.textColor = filled ? theme.onPrimary : ink.text
        let button = control(text, id: id, action: action, minHeight: 47,
                             insets: UIEdgeInsets(top: 13, left: 16, bottom: 13, right: 16),
                             fill: filled ? theme.primary : ink.card, border: filled ? nil : ink.outline,
                             label: title)
        // Filled with the accent on the card: the ink edge where it has under 3:1 there.
        if filled { AccentButtonEdge.attach(to: button, fill: theme.primary, surface: ink.card) }
        return button
    }

    /// A tappable control around `content` (pinned inside `insets`), read by VoiceOver as one button.
    @_optimize(size)
    private func control(_ content: UIView, id: String, action: Selector, minHeight: CGFloat, insets: UIEdgeInsets,
                         fill: UIColor? = nil, border: UIColor? = nil, label: String) -> UIControl {
        let control = FixAskControl()
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: control.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -insets.bottom),
            content.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -insets.right),
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
        ])
        control.backgroundColor = fill
        control.layer.cornerRadius = 12
        control.layer.cornerCurve = .continuous
        if let border {
            control.layer.borderWidth = 1
            control.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
        }
        control.isAccessibilityElement = true
        control.accessibilityLabel = label
        control.accessibilityTraits = .button
        control.accessibilityIdentifier = id
        control.addTarget(self, action: action, for: .touchUpInside)
        return control
    }

    /// The header: pintiv's mark (22 pt), the title and ✕.
    @_optimize(size) private func header() -> UIView {
        let mark = Self.mark(color: theme.primary)
        mark.isAccessibilityElement = false
        let title = label(model.stage == .ask ? FixAskStrings.yourFeedback : FixAskStrings.stillHappening, 14, .semibold,
                          .subheadline)
        title.accessibilityTraits = .header
        let close = WideTapButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)),
                       for: .normal)
        close.tintColor = ink.muted
        close.accessibilityLabel = FixAskStrings.close
        close.accessibilityHint = FixAskStrings.closeHint
        close.accessibilityIdentifier = "pintiv.fixAsk.close"
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [mark, title, close])
        row.spacing = 8
        row.alignment = .center
        return row
    }

    // The parts a change of state updates in place (the card is rebuilt only for a new stage, so the
    // field keeps the keyboard and VoiceOver keeps its place).
    private let thumbnail = UIImageView()
    private var dateLabel: UILabel?
    private var quoteBox: UIView?
    private var attachControl: UIControl?
    private let attachBox = FixAskCheckbox()
    private var sendControl: UIControl?
    /// The attached screen's preview row, and its picture.
    private var previewBox: UIView?
    private let previewImage = FixAskPreviewImage()
    private var hideButton: UIButton?

    /// The quote: the thumbnail, the comment and when it was sent.
    @_optimize(size) private func quote() -> UIView {
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 8
        thumbnail.backgroundColor = ink.slot
        thumbnail.layer.borderColor = ink.slotEdge.resolvedColor(with: traitCollection).cgColor
        thumbnail.layer.borderWidth = 1
        if thumbnail.constraints.isEmpty {
            thumbnail.widthAnchor.constraint(equalToConstant: 48).isActive = true
            thumbnail.heightAnchor.constraint(equalToConstant: 64).isActive = true
        }
        var lines: [UIView] = []
        if !model.ask.comment.isEmpty { lines.append(label(FixAskStrings.quoted(model.ask.comment), 14, .medium, .subheadline)) }
        let date = label("", 12, .regular, .caption1, muted: true)
        dateLabel = date
        lines.append(date)
        let texts = UIStackView(arrangedSubviews: lines)
        texts.axis = .vertical
        texts.spacing = 2
        let box = UIStackView(arrangedSubviews: [thumbnail, texts])
        box.spacing = 12
        box.alignment = .top
        box.isLayoutMarginsRelativeArrangement = true
        box.insetsLayoutMarginsFromSafeArea = false
        box.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        box.backgroundColor = ink.quote
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        box.isAccessibilityElement = true
        box.accessibilityIdentifier = "pintiv.fixAsk.quote"
        quoteBox = box
        return box
    }

    /// The preview of the attached screen: the exact image the team gets (small), "This is what the
    /// team gets" and "Hide something".
    @_optimize(size) private func preview() -> UIView {
        let box = UIView()
        box.backgroundColor = ink.quote
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.accessibilityIdentifier = "pintiv.fixAsk.preview"
        previewImage.edge = ink.slotEdge.resolvedColor(with: traitCollection)
        previewImage.backgroundColor = ink.slot
        previewImage.isAccessibilityElement = true
        previewImage.accessibilityLabel = FixAskStrings.previewLabel
        previewImage.accessibilityTraits = .image
        previewImage.accessibilityIdentifier = "pintiv.fixAsk.previewImage"
        let caption = label(FixAskStrings.whatTheTeamGets, 14, .medium, .subheadline)
        caption.isAccessibilityElement = false
        let hide = WideTapButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.title = FixAskStrings.hideSomething
        config.baseForegroundColor = ink.accent
        config.contentInsets = .zero
        config.titleLineBreakMode = .byWordWrapping
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = FixAskViewController.font(14, .semibold, .subheadline)
            return attributes
        }
        hide.configuration = config
        hide.contentHorizontalAlignment = .leading
        hide.accessibilityHint = FixAskStrings.hideSomethingHint
        hide.accessibilityIdentifier = "pintiv.fixAsk.hideSomething"
        hide.addTarget(self, action: #selector(hideSomethingTapped), for: .touchUpInside)
        hideButton = hide
        let texts = FixAskHitStack(arrangedSubviews: [caption, hide])
        texts.axis = .vertical
        texts.alignment = .leading
        texts.spacing = 4
        texts.translatesAutoresizingMaskIntoConstraints = false
        previewImage.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(previewImage)
        box.addSubview(texts)
        // 82 pt as designed; taller when its words need it (larger text).
        let tall = box.heightAnchor.constraint(equalToConstant: Self.previewHeight)
        tall.priority = .defaultLow
        NSLayoutConstraint.activate([
            previewImage.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            previewImage.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            previewImage.widthAnchor.constraint(equalToConstant: Self.previewSide),
            previewImage.heightAnchor.constraint(equalToConstant: Self.previewSide),
            box.bottomAnchor.constraint(greaterThanOrEqualTo: previewImage.bottomAnchor, constant: 8),
            texts.leadingAnchor.constraint(equalTo: previewImage.trailingAnchor, constant: 14),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -12),
            texts.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            texts.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: 8),
            box.bottomAnchor.constraint(greaterThanOrEqualTo: texts.bottomAnchor, constant: 8),
            tall,
        ])
        previewBox = box
        return box
    }

    /// Draws the card for the model's state: a new stage rebuilds it (keeping the reply's field,
    /// its text and its keyboard); anything else updates it in place.
    @_optimize(size) func render() {
        guard shownStage != model.stage else { return update() }
        let editing = field.isFirstResponder
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        attachControl = nil
        sendControl = nil
        previewBox = nil
        hideButton = nil
        stack.addArrangedSubview(header())
        stack.addArrangedSubview(quote())
        if model.stage == .ask {
            let question = label(FixAskStrings.question(version: model.ask.shippedInVersion), 18, .semibold, .title3)
            question.accessibilityTraits = .header
            question.accessibilityIdentifier = "pintiv.fixAsk.question"
            stack.addArrangedSubview(question)
            let yes = button(FixAskStrings.yes, "pintiv.fixAsk.yes", filled: true, action: #selector(yesTapped))
            stack.addArrangedSubview(yes)
            stack.setCustomSpacing(Self.buttonGap, after: yes)
            stack.addArrangedSubview(button(FixAskStrings.stillHappening, "pintiv.fixAsk.still", action: #selector(stillTapped)))
        } else {
            let prompt = label(FixAskStrings.whatsWrong, 14, .semibold, .subheadline)
            prompt.isAccessibilityElement = false
            stack.addArrangedSubview(prompt)
            let frame = UIStackView(arrangedSubviews: [field])
            frame.isLayoutMarginsRelativeArrangement = true
            frame.insetsLayoutMarginsFromSafeArea = false
            frame.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            frame.layer.cornerRadius = 14
            frame.layer.cornerCurve = .continuous
            frame.layer.borderWidth = 1.5
            frame.layer.borderColor = ink.accent.resolvedColor(with: traitCollection).cgColor
            frame.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            stack.addArrangedSubview(frame)
            let title = FixAskStrings.attach(version: model.appVersion)
            attachBox.setContentHuggingPriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [attachBox, label(title, 14, .regular, .subheadline)])
            row.spacing = 10
            row.alignment = .center
            let attach = control(row, id: "pintiv.fixAsk.attach", action: #selector(attachTapped), minHeight: 20,
                                 insets: .zero, label: title)
            attach.layer.cornerRadius = 0
            attachControl = attach
            stack.addArrangedSubview(attach)
            stack.addArrangedSubview(preview())
            let send = button(FixAskStrings.send, "pintiv.fixAsk.send", filled: true, action: #selector(sendTapped))
            sendControl = send
            stack.addArrangedSubview(send)
            stack.addArrangedSubview(label(FixAskStrings.footer, 12, .regular, .footnote, muted: true))
        }
        update()
        if editing { field.becomeFirstResponder() }
        shownStage = model.stage
        if !restyling { UIAccessibility.post(notification: .screenChanged, argument: stack.arrangedSubviews.first) }
    }

    /// The parts that follow the state within a stage.
    @_optimize(size) private func update() {
        thumbnail.image = model.thumbnail
        let sent = FixAskStrings.reportLine(date: model.sentDate, version: model.reportedVersion, screen: model.screenName)
        dateLabel?.text = sent
        dateLabel?.isHidden = sent.isEmpty
        quoteBox?.accessibilityLabel = [model.ask.comment.isEmpty ? "" : FixAskStrings.quoted(model.ask.comment), sent]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        attachControl?.isHidden = !model.canAttach
        let on = model.attachScreen
        attachBox.set(on: on, fill: ink.accent, check: ink.card, edge: ink.checkboxOff)
        attachControl?.accessibilityValue = on ? "On" : "Off"
        attachControl?.accessibilityTraits = on ? [.button, .selected] : .button
        // The preview shows the exact image that goes: only with the switch on and the image ready.
        previewImage.image = model.preview
        previewBox?.isHidden = !model.showsPreview
        hideButton?.isEnabled = !model.hiding && !model.sending
        sendControl?.isEnabled = !model.sending && !model.hiding
        sendControl?.alpha = model.sending || model.hiding ? 0.6 : 1
    }

    // MARK: Actions

    @_optimize(size) @objc private func outsideTapped(_ tap: UITapGestureRecognizer) {
        guard presentedViewController == nil, !card.frame.contains(tap.location(in: view)) else { return }
        model.onDismiss()
    }

    @_optimize(size) @objc private func closeTapped() { model.onDismiss() }
    @objc private func yesTapped() { model.onFixed() }
    @_optimize(size) @objc private func stillTapped() { model.onStillHappening() }
    @_optimize(size) @objc private func attachTapped() { model.attachScreen.toggle() }
    @objc private func sendTapped() { model.onSend() }
    @_optimize(size) @objc private func hideSomethingTapped() {
        view.endEditing(true)
        model.onHideSomething()
    }

    @_optimize(size) @objc private func textChanged() {
        // At most the API's 1,000 characters, as it counts them (UTF-16).
        let text = field.text ?? ""
        if text.utf16.count > APIRequests.maxFixAnswerTextLength {
            field.text = APIRequests.cutToUTF16(text, APIRequests.maxFixAnswerTextLength)
        }
        model.text = field.text ?? ""
    }

    @_optimize(size) func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @_optimize(size) override func accessibilityPerformEscape() -> Bool {
        model.onDismiss()
        return true
    }
}

/// A control whose touch area reaches 44 pt high however short it's drawn (the design's 20 pt
/// "Attach this screen" row).
final class FixAskControl: UIControl {
    @_optimize(size) override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: 0, dy: dy).contains(point)
    }
}

/// The preview's two lines: "Hide something" (18 pt tall, as designed) takes touches 14 pt above and
/// below it, a 44 pt target, without moving the text.
final class FixAskHitStack: UIStackView {
    static let reach: CGFloat = 14

    @_optimize(size) override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: -Self.reach).contains(point)
    }

    @_optimize(size) override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event), !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
        // Below the caption's middle: Hide something's (the caption takes nothing).
        if let hide = arrangedSubviews.last as? UIControl, hide.isEnabled, point.y > (arrangedSubviews.first?.frame.midY ?? 0) {
            return hide
        }
        return super.hitTest(point, with: event)
    }
}

extension FixAskViewController {
    /// pintiv's mark on the card: a 22 pt disc in the accent with an 8 pt white dot.
    @_optimize(size) static func mark(color: UIColor) -> UIView {
        let mark = UIView()
        mark.backgroundColor = color
        mark.layer.cornerRadius = 11
        let dot = UIView(frame: CGRect(x: 7, y: 7, width: 8, height: 8))
        dot.backgroundColor = .white
        dot.layer.cornerRadius = 4
        mark.addSubview(dot)
        mark.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([mark.widthAnchor.constraint(equalToConstant: 22), mark.heightAnchor.constraint(equalToConstant: 22)])
        return mark
    }
}

/// The "Attach this screen" box: 20 pt, 6 pt corners, filled in the accent with a ✓ when on, an
/// outline when off.
final class FixAskCheckbox: UIView {
    private let check = UIImageView(image: UIImage(systemName: "checkmark",
                                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))

    @_optimize(size) init() {
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        check.contentMode = .center
        check.translatesAutoresizingMaskIntoConstraints = false
        addSubview(check)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20), heightAnchor.constraint(equalToConstant: 20),
            check.centerXAnchor.constraint(equalTo: centerXAnchor), check.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Private to the box: whether it's ticked, for tests.
    private(set) var isOn = false

    @_optimize(size) func set(on: Bool, fill: UIColor, check color: UIColor, edge: UIColor) {
        isOn = on
        backgroundColor = on ? fill : .clear
        layer.borderWidth = on ? 0 : 1.5
        layer.borderColor = edge.resolvedColor(with: traitCollection).cgColor
        check.isHidden = !on
        check.tintColor = color
    }
}

/// The preview's picture: the image as wide as the square, from its top (as the design crops the
/// screen), 6 pt corners and a 1 pt edge.
final class FixAskPreviewImage: UIView {
    private let imageView = UIImageView()
    var edge: UIColor = .clear { didSet { layer.borderColor = edge.cgColor } }
    var image: UIImage? {
        get { imageView.image }
        set {
            guard imageView.image !== newValue else { return }
            imageView.image = newValue
            setNeedsLayout()
        }
    }

    @_optimize(size) override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @_optimize(size) override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = Self.imageFrame(imageSize: imageView.image?.size ?? .zero, in: bounds)
    }

    /// The image's frame in `bounds`: its width, from the top; zero for an empty or broken size.
    @_optimize(size) static func imageFrame(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0 else { return .zero }
        let height = bounds.width * imageSize.height / imageSize.width
        return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
    }
}

/// The card's colors. Light: the theme's (the dim the ink at 12%, the card's 1 pt edge). Dark: the
/// approved dark design's values (the dim #000 at 55%, the card #1E1F26 with a white 14% edge, the
/// quote #2A2B34, text #F2F3F8, muted #9EA3B8, an outlined button's white 28% edge), so text keeps at
/// least 4.5:1 on the card.
struct FixAskInk {
    let dim, card, edge, quote, text, muted, outline, slot, slotEdge, checkboxOff, accent: UIColor

    init(theme: PintivTheme) {
        func ink(_ light: UIColor, _ dark: UIColor) -> UIColor {
            UIColor { $0.userInterfaceStyle == .dark ? dark : light.resolvedColor(with: $0) }
        }
        let white = UIColor.white
        dim = ink(PintivTheme.rgb(0x040838).withAlphaComponent(0.12), UIColor.black.withAlphaComponent(0.55))
        card = ink(theme.surface, PintivTheme.rgb(0x1E1F26))
        edge = ink(theme.outlineVariant, white.withAlphaComponent(0.14))
        quote = ink(theme.surfaceContainer, PintivTheme.rgb(0x2A2B34))
        text = ink(theme.onSurface, PintivTheme.rgb(0xF2F3F8))
        muted = ink(theme.onSurfaceVariant, PintivTheme.rgb(0x9EA3B8))
        outline = ink(theme.outlineVariant, white.withAlphaComponent(0.28))
        slot = ink(theme.outlineVariant.withAlphaComponent(0.5), white.withAlphaComponent(0.06))
        slotEdge = ink(theme.outlineVariant, white.withAlphaComponent(0.12))
        checkboxOff = ink(theme.outline, PintivTheme.rgb(0x9EA3B8))
        // The reply's focused field, its ticked box and "Hide something": the accent in light; in
        // dark, the theme's accent made readable on the card (pintiv blue alone is under 3:1 on #1E1F26).
        accent = theme.brandText
    }

    /// The thanks toast: the pill's look in light; in dark, the card's (#1E1F26, text #F2F3F8), as
    /// The dark design draws pintiv's surfaces.
    static func toastFill(_ theme: PintivTheme) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? PintivTheme.rgb(0x1E1F26) : theme.inverseSurface.resolvedColor(with: $0) }
    }
    static func toastText(_ theme: PintivTheme) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? PintivTheme.rgb(0xF2F3F8) : theme.onInverseSurface.resolvedColor(with: $0) }
    }
}
