import FeedbackCore
import FeedbackNetwork
import UIKit

// The "Is this fixed for you?" card: "Your feedback" with the person's own comment, their
// screenshot's thumbnail and when they sent it, "The team fixed this in 3.2.2. Is it fixed for
// you?", and "Yes, it's fixed", "Still happening" and "Not now"; "Still happening" turns it into a
// short reply. It rises from the bottom over a dimmed app, in a window of its own that's never in a
// capture; ✕ or a tap outside it counts as Not now. UIKit, as the SDK's other cards (the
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
    var attachScreen = true { didSet { onChange?() } }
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

    var onFixed: () -> Void = {}
    var onStillHappening: () -> Void = {}
    var onNotNow: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onSend: () -> Void = {}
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

    @_optimize(size) func hide(animated: Bool) {
        guard let window else { return }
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
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOffset = CGSize(width: 0, height: 6)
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
        stack.spacing = 16
        stack.isLayoutMarginsRelativeArrangement = true
        stack.insetsLayoutMarginsFromSafeArea = false
        // The ask's padding: the space under Not now matches the space above "Your feedback". Never the
        // safe area's (the card rises from below the screen, through the home indicator's area).
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 18, trailing: 20)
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
        let width = card.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -24)
        width.priority = .defaultHigh
        // The card hugs its content, up to the space above the keyboard (then it scrolls).
        let hug = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        hug.priority = .init(999)
        // Above the safe area (the home indicator), or the keyboard when it's up: the keyboard
        // guide alone, which would cover the safe area too.
        if #available(iOS 17.0, *) { view.keyboardLayoutGuide.usesBottomSafeArea = false }
        let aboveSafeArea = card.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12)
        aboveSafeArea.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
            card.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -24),
            width,
            card.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            card.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -12),
            aboveSafeArea,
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
        card.layer.borderWidth = dark ? 1 : 0
        card.layer.borderColor = ink.edge.resolvedColor(with: traitCollection).cgColor
        // The dark design's shadow: black 60%, 4 pt up, a 24 pt blur (a layer's radius is half Figma's).
        card.layer.shadowOpacity = dark ? 0.6 : 0.18
        card.layer.shadowRadius = dark ? 12 : 16
        card.layer.shadowOffset = CGSize(width: 0, height: dark ? -4 : 6)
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

    /// The card's three button looks: filled in the accent, outlined, and plain text. A control with
    /// its title in a label pinned inside, so a title that wraps (larger text) makes it taller.
    @_optimize(size)
    private func button(_ title: String, _ id: String, filled: Bool = false, outlined: Bool = false,
                        action: Selector) -> UIControl {
        let text = label(title, 16, filled || outlined ? .semibold : .medium, .body)
        text.textAlignment = .center
        text.textColor = filled ? theme.onPrimary : outlined ? ink.text : ink.muted
        let button = control(text, id: id, action: action, minHeight: 50,
                             insets: UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16),
                             fill: filled ? theme.primary : outlined ? ink.card : nil, border: outlined ? ink.outline : nil,
                             label: title)
        // Filled with the accent on the card: the ink edge where it has under 3:1 there.
        if filled { AccentButtonEdge.attach(to: button, fill: theme.primary, surface: ink.card) }
        return button
    }

    /// A tappable control around `content` (pinned inside `insets`), read by VoiceOver as one button.
    @_optimize(size)
    private func control(_ content: UIView, id: String, action: Selector, minHeight: CGFloat, insets: UIEdgeInsets,
                         fill: UIColor? = nil, border: UIColor? = nil, label: String) -> UIControl {
        let control = UIControl()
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
        control.layer.cornerRadius = 10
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

    /// The header: pintiv's mark, the title and ✕.
    @_optimize(size) private func header() -> UIView {
        let mark = UIImageView(image: UIImage(systemName: "smallcircle.filled.circle.fill",
                                              withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, theme.primary])))
        mark.setContentHuggingPriority(.required, for: .horizontal)
        mark.isAccessibilityElement = false
        let title = label(model.stage == .ask ? FixAskStrings.yourFeedback : FixAskStrings.stillHappening, 15, .semibold,
                          .subheadline)
        title.accessibilityTraits = .header
        let close = WideTapButton(type: .system)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.tintColor = ink.muted
        close.accessibilityLabel = FixAskStrings.close
        close.accessibilityHint = FixAskStrings.closeHint
        close.accessibilityIdentifier = "pintiv.fixAsk.close"
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [mark, title, close])
        row.spacing = 10
        row.alignment = .center
        return row
    }

    // The parts a change of state updates in place (the card is rebuilt only for a new stage, so the
    // field keeps the keyboard and VoiceOver keeps its place).
    private let thumbnail = UIImageView()
    private var dateLabel: UILabel?
    private var quoteBox: UIView?
    private var attachControl: UIControl?
    private let attachImage = UIImageView()
    private var sendControl: UIControl?

    /// The quote: the thumbnail, the comment and when it was sent.
    @_optimize(size) private func quote() -> UIView {
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 6
        thumbnail.backgroundColor = ink.slot
        thumbnail.layer.borderColor = ink.slotEdge.resolvedColor(with: traitCollection).cgColor
        thumbnail.layer.borderWidth = traitCollection.userInterfaceStyle == .dark ? 1 : 0
        if thumbnail.constraints.isEmpty {
            thumbnail.widthAnchor.constraint(equalToConstant: 34).isActive = true
            thumbnail.heightAnchor.constraint(equalToConstant: 56).isActive = true
        }
        var lines: [UIView] = []
        if !model.ask.comment.isEmpty { lines.append(label(FixAskStrings.quoted(model.ask.comment), 15, .medium, .subheadline)) }
        let date = label("", 12, .regular, .caption1, muted: true)
        dateLabel = date
        lines.append(date)
        let texts = UIStackView(arrangedSubviews: lines)
        texts.axis = .vertical
        texts.spacing = 4
        let box = UIStackView(arrangedSubviews: [thumbnail, texts])
        box.spacing = 12
        box.alignment = .center
        box.isLayoutMarginsRelativeArrangement = true
        box.insetsLayoutMarginsFromSafeArea = false
        box.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        box.backgroundColor = ink.quote
        box.layer.cornerRadius = 12
        box.isAccessibilityElement = true
        box.accessibilityIdentifier = "pintiv.fixAsk.quote"
        quoteBox = box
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
        stack.addArrangedSubview(header())
        stack.addArrangedSubview(quote())
        if model.stage == .ask {
            let question = label(FixAskStrings.question(version: model.ask.shippedInVersion), 19, .semibold, .title3)
            question.accessibilityTraits = .header
            question.accessibilityIdentifier = "pintiv.fixAsk.question"
            stack.addArrangedSubview(question)
            stack.addArrangedSubview(button(FixAskStrings.yes, "pintiv.fixAsk.yes", filled: true, action: #selector(yesTapped)))
            stack.addArrangedSubview(button(FixAskStrings.stillHappening, "pintiv.fixAsk.still", outlined: true,
                                            action: #selector(stillTapped)))
            stack.addArrangedSubview(button(FixAskStrings.notNow, "pintiv.fixAsk.notNow", action: #selector(notNowTapped)))
        } else {
            let prompt = label(FixAskStrings.whatsWrong, 15, .semibold, .subheadline)
            prompt.isAccessibilityElement = false
            stack.addArrangedSubview(prompt)
            let frame = UIStackView(arrangedSubviews: [field])
            frame.isLayoutMarginsRelativeArrangement = true
            frame.insetsLayoutMarginsFromSafeArea = false
            frame.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            frame.layer.cornerRadius = 10
            frame.layer.borderWidth = 2
            frame.layer.borderColor = ink.accent.resolvedColor(with: traitCollection).cgColor
            frame.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            stack.addArrangedSubview(frame)
            let title = FixAskStrings.attach(version: model.appVersion)
            attachImage.setContentHuggingPriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [attachImage, label(title, 15, .regular, .subheadline)])
            row.spacing = 10
            row.alignment = .center
            let attach = control(row, id: "pintiv.fixAsk.attach", action: #selector(attachTapped), minHeight: 44,
                                 insets: .zero, label: title)
            attachControl = attach
            stack.addArrangedSubview(attach)
            let send = button(FixAskStrings.send, "pintiv.fixAsk.send", filled: true, action: #selector(sendTapped))
            sendControl = send
            stack.addArrangedSubview(send)
            stack.addArrangedSubview(label(FixAskStrings.footer, 13, .regular, .footnote, muted: true))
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
        attachImage.image = UIImage(systemName: on ? "checkmark.square.fill" : "square",
                                    withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
        attachImage.tintColor = on ? ink.accent : ink.checkboxOff
        attachControl?.accessibilityValue = on ? "On" : "Off"
        attachControl?.accessibilityTraits = on ? [.button, .selected] : .button
        sendControl?.isEnabled = !model.sending
        sendControl?.alpha = model.sending ? 0.6 : 1
    }

    // MARK: Actions

    @_optimize(size) @objc private func outsideTapped(_ tap: UITapGestureRecognizer) {
        guard !card.frame.contains(tap.location(in: view)) else { return }
        model.onDismiss()
    }

    @_optimize(size) @objc private func closeTapped() { model.onDismiss() }
    @objc private func yesTapped() { model.onFixed() }
    @_optimize(size) @objc private func stillTapped() { model.onStillHappening() }
    @objc private func notNowTapped() { model.onNotNow() }
    @_optimize(size) @objc private func attachTapped() { model.attachScreen.toggle() }
    @objc private func sendTapped() { model.onSend() }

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

/// The card's colors. Light: the theme's, as before. Dark: the approved dark design's values (the dim #000 at 55%,
/// the card #1E1F26 with a white 14% edge, the quote #2A2B34, text #F2F3F8, muted #9EA3B8, an
/// outlined button's white 28% edge), so text keeps at least 4.5:1 on the card.
struct FixAskInk {
    let dim, card, edge, quote, text, muted, outline, slot, slotEdge, checkboxOff, accent: UIColor

    init(theme: PintivTheme) {
        func ink(_ light: UIColor, _ dark: UIColor) -> UIColor {
            UIColor { $0.userInterfaceStyle == .dark ? dark : light.resolvedColor(with: $0) }
        }
        let white = UIColor.white
        dim = ink(UIColor.black.withAlphaComponent(0.32), UIColor.black.withAlphaComponent(0.55))
        card = ink(theme.surface, PintivTheme.rgb(0x1E1F26))
        edge = ink(.clear, white.withAlphaComponent(0.14))
        quote = ink(theme.surfaceContainer, PintivTheme.rgb(0x2A2B34))
        text = ink(theme.onSurface, PintivTheme.rgb(0xF2F3F8))
        muted = ink(theme.onSurfaceVariant, PintivTheme.rgb(0x9EA3B8))
        outline = ink(theme.outlineVariant, white.withAlphaComponent(0.28))
        slot = ink(theme.outlineVariant.withAlphaComponent(0.5), white.withAlphaComponent(0.06))
        slotEdge = ink(.clear, white.withAlphaComponent(0.12))
        checkboxOff = ink(theme.outline, PintivTheme.rgb(0x9EA3B8))
        // The reply's focused field and its ticked box: the accent in light; in dark, the theme's
        // accent made readable on the card (pintiv blue alone is under 3:1 on #1E1F26).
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
