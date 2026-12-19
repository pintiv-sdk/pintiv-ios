import FeedbackNetwork
import UIKit

// App Review on the phone (the code name stays `buildReview`). In a tester build
// with App Review on (never an App Store install), pin mode also shows the team's review pins set
// to Team and testers on this screen of this build: a filled pin with its author's
// initials, beside the numbered pins. Tapping one opens its thread: the author's initials,
// name and the Team label, the replies and the Reply field. When the team asked this build's
// testers to open a screen, pin mode shows a tip saying which, until "Got it" hides it for
// this build. Everything lives in pin mode's own layer (pintiv's overlay window, never captured);
// nothing runs until feedback opens, and nothing of it is logged but counts.

// MARK: The gate and the client

/// What pin mode needs for App Review: the setup read from the cached config when feedback opened
/// (nil: off) and the routes.
struct ReviewPinsContext {
    var setup: ReviewPinsSetup
    /// The screen's key, as App Review's captures send it (nil: no review pins and no fetch).
    var screenKey: String?
}

/// App Review's calls in pin mode. The SDK's network; fakes in tests.
protocol ReviewPinsClient: AnyObject, Sendable {
    /// From the cached config (memory only): nil when App Review is off for this build.
    func reviewPinsSetup() -> ReviewPinsSetup?
    /// `GET /v1/sdk/review-build/pins`.
    func reviewPins(screen: String, app: AppBuild) async -> Result<[ReviewPin], APIFailure>
    /// `POST /v1/sdk/feedback/{id}/replies` on a review pin.
    func replyToReviewPin(pinId: String, text: String, app: AppBuild) async -> Result<PinReply, APIFailure>
}

extension PintivNetwork: ReviewPinsClient {}

/// Whether pin mode shows App Review, from what the SDK knows. Pure; unit-tested.
enum ReviewPinsGate {
    /// The context, or nil: App Review is on for this build (`setup`), the build isn't an App
    /// Store install (checked again here, whatever the setup says), and feedback was asked to open
    /// in this launch (nothing runs before).
    static func context(setup: ReviewPinsSetup?, buildKind: BuildKind, hasOpened: Bool,
                        screen: String?) -> ReviewPinsContext? {
        guard let setup, hasOpened, buildKind != .store, setup.buildKind != .store else { return nil }
        return ReviewPinsContext(setup: setup, screenKey: BuildReviewKey.clean(screen))
    }
}

/// The tip's screen: the first screen the team asked for that isn't the one on show (asking to
/// open the screen already open says nothing). Nil: no tip. Pure.
enum ReviewAskLogic {
    static func screen(openRequests: [String], current: String?) -> String? {
        let current = BuildReviewKey.clean(current)
        return openRequests.first { BuildReviewKey.isValid($0) && $0 != current }
    }
}

/// The builds whose tip was dismissed ("Got it"), kept on the device in the app's defaults (the
/// build's version and build number only, never a person or a screen), at most `maxBuilds`, the
/// oldest dropped first. Read and written off the main thread, in order; `Pintiv.reset()` clears
/// it.
@MainActor
final class ReviewAskStore {
    static let shared = ReviewAskStore()

    nonisolated static let key = "dev.pintiv.reviewAsk.dismissed"
    nonisolated static let maxBuilds = 20
    private nonisolated static let queue = DispatchQueue(label: "pintiv.reviewAsk.store", qos: .utility)
    /// The suite's name; nil: the app's standard defaults (tests use their own suite).
    var suiteName: String?
    /// What was read (nil until the first read finished).
    private(set) var dismissed: [String]?
    /// Bumped by `clear()`: a read that started before it is dropped.
    private var generation = 0

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private nonisolated static func defaults(_ suiteName: String?) -> UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// The list as stored: strings only, at most `maxBuilds`, each at most 200 characters.
    nonisolated static func decode(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return Array(list.compactMap { ($0 as? String).flatMap { $0.count <= 200 ? $0 : nil } }.suffix(maxBuilds))
    }

    /// Whether `buildKey`'s tip was dismissed; `completion` on the main thread (at once when read
    /// already).
    func isDismissed(_ buildKey: String, completion: @escaping @MainActor (Bool) -> Void) {
        if let dismissed {
            completion(dismissed.contains(buildKey))
            return
        }
        let suiteName = suiteName
        let started = generation
        Self.queue.async {
            let list = Self.decode(Self.defaults(suiteName).array(forKey: Self.key))
            DispatchQueue.main.async {
                PintivFailSafe.onMain(.pins) {
                    let store = self
                    if store.generation == started, store.dismissed == nil { store.dismissed = list }
                    completion((store.dismissed ?? list).contains(buildKey))
                }
            }
        }
    }

    /// "Got it": kept for `buildKey`.
    func dismiss(_ buildKey: String) {
        var list = (dismissed ?? []).filter { $0 != buildKey }
        list.append(buildKey)
        list = Array(list.suffix(Self.maxBuilds))
        let read = dismissed != nil
        dismissed = list
        let suiteName = suiteName
        Self.queue.async {
            let defaults = Self.defaults(suiteName)
            // Not read yet in this launch: merged with what's stored, so nothing kept is lost.
            var stored = read ? list : Self.decode(defaults.array(forKey: Self.key)).filter { $0 != buildKey } + [buildKey]
            stored = Array(stored.suffix(Self.maxBuilds))
            defaults.set(stored, forKey: Self.key)
        }
    }

    /// `Pintiv.reset()`: forgotten.
    func clear() {
        generation &+= 1
        dismissed = []
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).removeObject(forKey: Self.key) }
    }

    /// For tests: waits for the store's queue (its writes) to finish.
    nonisolated static func drainForTests() {
        queue.sync {}
    }

    func resetForTests(suiteName: String?) {
        self.suiteName = suiteName
        dismissed = nil
        generation &+= 1
    }
}

// MARK: Strings

/// App Review's words in pin mode. English only for now.
enum ReviewPinsStrings {
    static let teamLabel = PinsStrings.teamBadge
    static let gotIt = "Got it"
    static let gotItHint = "Hides this tip for this build."
    static let askBody = "No tester has opened it in this build yet. Open it when you can, so your team can review it."
    static let reviewPinHint = "Opens its thread."
    static let threadLabel = "Review pin thread"

    /// "Your team asked you to open Settings".
    static func askTitle(_ screen: String) -> String {
        "Your team asked you to open \(screen)"
    }

    /// VoiceOver's label for a review pin: "Review pin by Alex K., Team: Does the total…".
    static func reviewPinLabel(_ pin: ReviewPin) -> String {
        let preview = DeviceInfo.prefix(pin.comment, scalars: 120)
        return "Review pin by \(pin.byline.name), \(teamLabel): \(preview)"
    }
}

// MARK: The pin

/// A review pin: a 30 pt circle filled with the accent, a 2 pt white ring and its author's
/// initials (11 pt semibold), with the design's soft shadow. Its touch target is 44 pt.
final class TeamPinView: UIControl {
    static let diameter: CGFloat = 30
    static let touchSide: CGFloat = 44

    let pinId: String
    private let circle = UIView()
    private let label = UILabel()

    init(pin: ReviewPin, theme: PintivTheme) {
        pinId = pin.id
        super.init(frame: CGRect(x: 0, y: 0, width: Self.touchSide, height: Self.touchSide))
        circle.isUserInteractionEnabled = false
        circle.backgroundColor = theme.primary
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.borderWidth = 2
        circle.layer.borderColor = UIColor.white.cgColor
        // The design's shadow: #050838 at 16 %, 8 pt down, a 24 pt blur.
        circle.layer.shadowColor = UIColor(red: 0x05 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        circle.layer.shadowOpacity = 0.16
        circle.layer.shadowRadius = 12
        circle.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(circle)
        label.text = pin.byline.shortInitials
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.textColor = theme.onPrimary
        circle.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = ReviewPinsStrings.reviewPinLabel(pin)
        accessibilityHint = ReviewPinsStrings.reviewPinHint
        accessibilityIdentifier = "pintiv.reviewPin"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.diameter
        circle.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        label.frame = circle.bounds.insetBy(dx: 3, dy: 3)
    }

    /// The visible circle, in the superview's coordinates.
    var circleFrame: CGRect {
        CGRect(x: center.x - Self.diameter / 2, y: center.y - Self.diameter / 2, width: Self.diameter, height: Self.diameter)
    }
}

// MARK: The thread

@MainActor
final class ReviewPinThreadModel {
    enum ReplyState: Equatable {
        case idle
        case sending
        case failed
    }

    let pin: ReviewPin
    private(set) var replies: [PinReply] { didSet { onChange?() } }
    private(set) var replyState: ReplyState = .idle { didSet { onChange?() } }
    /// "Reply": at most `PinThread.maxReplyLength` Unicode scalars (cut at a character boundary).
    var replyText = "" {
        didSet {
            if replyText.unicodeScalars.count > PinThread.maxReplyLength {
                replyText = PinThreadModel.capped(replyText)
            }
            onChange?()
        }
    }

    /// The reply route (nil: none, the field can't send).
    private let send: (@Sendable (String) async -> Result<PinReply, APIFailure>)?
    private var replyTask: Task<Void, Never>?
    private var isClosed = false
    /// A reply went in (its pin's copy in pin mode takes it).
    var onReplied: ((PinReply) -> Void)?
    /// Something the card shows changed.
    var onChange: (() -> Void)?
    /// The clock for "just now" (tests set it).
    var now: () -> Date = Date.init

    init(pin: ReviewPin, send: (@Sendable (String) async -> Result<PinReply, APIFailure>)?) {
        self.pin = pin
        replies = Array(pin.replies.suffix(ReviewPin.maxReplies))
        self.send = send
    }

    var canSendReply: Bool {
        send != nil && replyState != .sending && !isClosed
            && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "just now", "5 minutes ago" (nil without a date).
    func age(_ date: Date?) -> String? {
        date.map { MyFeedbackDates.age($0, now: now()) }
    }

    /// Sends the reply (also the retry after a failure). Off the main thread; the result comes back
    /// to it.
    func sendReply() {
        guard canSendReply, let send else { return }
        let text = PinThreadModel.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        replyState = .sending
        replyTask = Task { [weak self] in
            let result = await send(text)
            guard !Task.isCancelled else { return }
            self?.applyReply(result)
        }
    }

    private func applyReply(_ result: Result<PinReply, APIFailure>) {
        replyTask = nil
        switch result {
        case .success(var reply):
            // A team pin's reply takes no images.
            reply.images = []
            // Pin mode's copy takes it even when the popover closed meanwhile, so it shows on the
            // next open (and isn't sent twice).
            onReplied?(reply)
            guard !isClosed else { return }
            var list = replies
            list.append(reply)
            if list.count > ReviewPin.maxReplies { list.removeFirst(list.count - ReviewPin.maxReplies) }
            replies = list
            replyText = ""
            replyState = .idle
        case .failure:
            replyState = .failed
            PinsViewLog.debug("review pin reply failed")
        }
    }

    /// The popover closed: nothing new starts, but a reply already sent finishes and still
    /// reports (`onReplied`), as pin mode's other threads do.
    func close() {
        isClosed = true
        onChange = nil
    }

    /// Pin mode ended: a reply in flight is dropped (nothing reports).
    func cancel() {
        close()
        replyTask?.cancel()
        replyTask = nil
    }
}

/// Fonts for the review thread and the tip: the design's size and weight, scaled with Dynamic Type
/// up to twice the size (as pin mode's cap at the third accessibility size).
enum ReviewPinsFont {
    static func make(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight),
                                                      maximumPointSize: size * 2)
    }
}

/// The comment or a reply: the 24 pt initials avatar, the name (13 pt semibold), the Team label for
/// the team, the age (12 pt, muted), then the text (15 pt).
final class ReviewPinEntryView: UIView {
    /// The avatar's side: 24 pt, scaled with the text as the name is.
    static var avatarSide: CGFloat { UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 24) }
    private let avatar = UIView()
    private let initialsLabel = UILabel()
    private let nameLabel = UILabel()
    private let teamLabel = PaddedLabel()
    private let ageLabel = UILabel()
    private let textLabel = UILabel()

    init(initials: String, name: String, isTeam: Bool, age: String?, text: String, avatarFontSize: CGFloat,
         theme: PintivTheme) {
        super.init(frame: .zero)
        avatar.backgroundColor = theme.primary
        avatar.isAccessibilityElement = false
        addSubview(avatar)
        initialsLabel.text = initials
        initialsLabel.font = .systemFont(ofSize: avatarFontSize, weight: .semibold)
        initialsLabel.textColor = theme.onPrimary
        initialsLabel.textAlignment = .center
        initialsLabel.adjustsFontSizeToFitWidth = true
        initialsLabel.minimumScaleFactor = 0.5
        initialsLabel.isAccessibilityElement = false
        avatar.addSubview(initialsLabel)
        nameLabel.text = name
        nameLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
        nameLabel.textColor = theme.onSurface
        addSubview(nameLabel)
        if isTeam {
            teamLabel.text = ReviewPinsStrings.teamLabel
            teamLabel.font = ReviewPinsFont.make(12, .medium, .caption1)
            teamLabel.textColor = theme.pinNumberOnWhite
            teamLabel.backgroundColor = theme.primaryContainer
            teamLabel.layer.cornerRadius = 10
            teamLabel.layer.cornerCurve = .continuous
            teamLabel.clipsToBounds = true
            teamLabel.accessibilityIdentifier = "pintiv.reviewThread.teamLabel"
            addSubview(teamLabel)
        }
        if let age {
            ageLabel.text = age
            ageLabel.font = ReviewPinsFont.make(12, .regular, .caption1)
            ageLabel.textColor = theme.onSurfaceVariant
            addSubview(ageLabel)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        textLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: ReviewPinsFont.make(15, .regular, .subheadline), .foregroundColor: theme.onSurface,
            .paragraphStyle: paragraph,
        ])
        textLabel.numberOfLines = 0
        addSubview(textLabel)
        // VoiceOver reads it as one: "Alex K., Team, just now, Does the total…".
        isAccessibilityElement = true
        accessibilityLabel = [name, isTeam ? ReviewPinsStrings.teamLabel : nil, age, text].compactMap { $0 }
            .joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The header row's height: the avatar's, or the name's when the text is larger.
    private var rowHeight: CGFloat {
        max(Self.avatarSide, ceil(nameLabel.font.lineHeight), teamLabel.superview == nil ? 0 : ceil(teamLabel.intrinsicContentSize.height))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = textLabel.sizeThatFits(CGSize(width: size.width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: size.width, height: rowHeight + 6 + ceil(text))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let row = rowHeight
        let side = Self.avatarSide
        avatar.frame = CGRect(x: 0, y: (row - side) / 2, width: side, height: side)
        avatar.layer.cornerRadius = side / 2
        initialsLabel.frame = avatar.bounds.insetBy(dx: 2, dy: 2)
        var x = avatar.frame.maxX + 8
        // The name takes what's left after the label and the age, never less than a third.
        let team = teamLabel.superview == nil ? .zero : teamLabel.intrinsicContentSize
        let age = ageLabel.superview == nil ? .zero : ageLabel.intrinsicContentSize
        let others = (team.width > 0 ? ceil(team.width) + 8 : 0) + (age.width > 0 ? ceil(age.width) + 8 : 0)
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width), max(bounds.width / 3, bounds.width - x - others))
        nameLabel.frame = CGRect(x: x, y: 0, width: max(0, nameWidth), height: row)
        x = nameLabel.frame.maxX + 8
        if team.width > 0 {
            teamLabel.frame = CGRect(x: x, y: ((row - ceil(team.height)) / 2).rounded(), width: ceil(team.width), height: ceil(team.height))
            x = teamLabel.frame.maxX + 8
        }
        if age.width > 0 {
            ageLabel.frame = CGRect(x: x, y: 0, width: max(0, min(ceil(age.width), bounds.width - x)), height: row)
        }
        let text = ceil(textLabel.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
        textLabel.frame = CGRect(x: 0, y: row + 6, width: bounds.width, height: text)
    }
}

/// The 30-point send button, with a 44-point tap area.
final class ReviewPinSendButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -7, dy: -7).contains(point)
    }
}

/// A label with the Team label's padding (8 by 3).
final class PaddedLabel: UILabel {
    static let insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + Self.insets.left + Self.insets.right,
                      height: size.height + Self.insets.top + Self.insets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: Self.insets))
    }
}

/// The review pin's thread card, as the design draws it: "Feedback" with ⋯ and × over a hairline;
/// the team's comment (the author's initials avatar, name, the Team label and its age, then the
/// text); each reply the same way; the Reply field with its send button. No upvote and no
/// reactions. UIKit, laid out by hand: the card is small, and SwiftUI's generic views would cost
/// the host app several times its size.
final class ReviewPinThreadViewController: UIViewController, UITextFieldDelegate {
    let model: ReviewPinThreadModel
    private let theme: PintivTheme
    /// The card's natural height changed (pin mode lays the popover out again).
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onClose: () -> Void = {}

    private let scroll = UIScrollView()
    private let titleLabel = UILabel()
    private let moreButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let divider = UIView()
    private var entries: [ReviewPinEntryView] = []
    private var shownReplyIds: [String] = []
    private let field = UIView()
    let textField = UITextField()
    let sendButton = ReviewPinSendButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
    let retryButton = UIButton(type: .custom)
    private var lastHeight: CGFloat = 0

    static let cornerRadius: CGFloat = 16
    private static let entryInsets = UIEdgeInsets(top: 12, left: 14, bottom: 4, right: 46)

    init(model: ReviewPinThreadModel, theme: PintivTheme) {
        self.model = model
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        PintivFailSafe.run(.pins) { build() }
    }

    private func build() {
        view.backgroundColor = theme.surface
        view.layer.cornerRadius = Self.cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        view.clipsToBounds = true
        view.accessibilityIdentifier = "pintiv.reviewThread"
        view.accessibilityLabel = ReviewPinsStrings.threadLabel
        view.accessibilityContainerType = .semanticGroup
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        view.addSubview(scroll)

        titleLabel.text = PinsStrings.feedbackTitle
        titleLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
        titleLabel.textColor = theme.onSurface
        titleLabel.accessibilityTraits = .header
        scroll.addSubview(titleLabel)
        let symbol = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        for (button, name, label, identifier) in [
            (moreButton, "ellipsis", PinsStrings.moreActions, "pintiv.reviewThread.more"),
            (closeButton, "xmark", PinsStrings.close, "pintiv.reviewThread.close"),
        ] {
            button.setImage(UIImage(systemName: name, withConfiguration: symbol), for: .normal)
            button.tintColor = theme.onSurfaceVariant
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            scroll.addSubview(button)
        }
        // ⋯ holds Close, as pin mode's other threads that aren't the person's own.
        moreButton.menu = UIMenu(children: [UIAction(title: PinsStrings.close) { [weak self] _ in
            PintivFailSafe.run(.pins) { self?.onClose() }
        }])
        moreButton.showsMenuAsPrimaryAction = true
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        divider.backgroundColor = theme.outlineVariant
        divider.isAccessibilityElement = false
        scroll.addSubview(divider)


        field.backgroundColor = theme.surfaceContainer
        field.layer.cornerRadius = 20
        field.layer.cornerCurve = .continuous
        scroll.addSubview(field)
        textField.font = ReviewPinsFont.make(15, .regular, .subheadline)
        textField.adjustsFontForContentSizeCategory = true
        textField.textColor = theme.onSurface
        // The cursor in the field's own text color, not the window's accent (see `pintivCaret`).
        textField.tintColor = theme.onSurface
        textField.attributedPlaceholder = NSAttributedString(string: PinsStrings.reply, attributes: [
            .foregroundColor: ReviewPinsColors.placeholder,
        ])
        textField.accessibilityLabel = PinsStrings.reply
        textField.accessibilityIdentifier = "pintiv.reviewThread.replyField"
        textField.returnKeyType = .send
        textField.delegate = self
        textField.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        field.addSubview(textField)
        sendButton.layer.cornerRadius = 15
        sendButton.setImage(UIImage(systemName: "arrow.up",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
        sendButton.accessibilityIdentifier = "pintiv.reviewThread.send"
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        field.addSubview(sendButton)
        spinner.color = theme.onPrimary
        spinner.hidesWhenStopped = true
        sendButton.addSubview(spinner)

        retryButton.setTitle(PinsStrings.replyFailed, for: .normal)
        retryButton.setImage(UIImage(systemName: "exclamationmark.circle")?.withRenderingMode(.alwaysTemplate), for: .normal)
        retryButton.tintColor = theme.onErrorContainer
        retryButton.setTitleColor(theme.onErrorContainer, for: .normal)
        retryButton.titleLabel?.font = ReviewPinsFont.make(13, .medium, .footnote)
        retryButton.contentHorizontalAlignment = .leading
        retryButton.accessibilityHint = PinsStrings.replyFailedHint
        retryButton.accessibilityIdentifier = "pintiv.reviewThread.replyRetry"
        retryButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        scroll.addSubview(retryButton)

        model.onChange = { [weak self] in PintivFailSafe.run(.pins) { self?.refresh() } }
        refresh()
    }

    @objc private func closeTapped() { PintivFailSafe.run(.pins) { onClose() } }
    @objc private func sendTapped() { PintivFailSafe.run(.pins) { model.sendReply() } }
    @objc private func textChanged() {
        PintivFailSafe.run(.pins) { model.replyText = textField.text ?? "" }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        PintivFailSafe.run(.pins) { model.sendReply() }
        return false
    }

    /// The replies, the field and the send button as the model has them.
    private func refresh(rebuild: Bool = false) {
        let ids = model.replies.map(\.id)
        if rebuild || entries.isEmpty || ids != shownReplyIds {
            entries.forEach { $0.removeFromSuperview() }
            let comment = ReviewPinEntryView(initials: model.pin.byline.shortInitials, name: model.pin.byline.name,
                                             isTeam: true, age: model.age(model.pin.createdAt), text: model.pin.comment,
                                             avatarFontSize: 8.5, theme: theme)
            comment.accessibilityIdentifier = "pintiv.reviewThread.comment"
            scroll.addSubview(comment)
            entries = [comment] + model.replies.map { reply in
                let entry = ReviewPinEntryView(initials: Self.initial(reply),
                                               name: PinsStrings.replyAuthor(reply.author, byline: reply.byline),
                                               isTeam: reply.author == .team, age: model.age(reply.createdAt),
                                               text: reply.text, avatarFontSize: 11, theme: theme)
                entry.accessibilityIdentifier = "pintiv.reviewThread.reply"
                scroll.addSubview(entry)
                return entry
            }
            shownReplyIds = ids
        }
        if textField.text != model.replyText { textField.text = model.replyText }
        let sending = model.replyState == .sending
        let enabled = model.canSendReply
        textField.isEnabled = !sending
        // Never `isEnabled = false`: UIKit would dim the arrow; the design draws it white on grey.
        // A tap with nothing to send does nothing (the model checks), and VoiceOver hears it's off.
        sendButton.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        sendButton.backgroundColor = enabled || sending ? theme.primary : ReviewPinsColors.sendDisabled
        sendButton.tintColor = enabled ? theme.onPrimary : .white
        sendButton.imageView?.alpha = sending ? 0 : 1
        if sending { spinner.startAnimating() } else { spinner.stopAnimating() }
        sendButton.accessibilityLabel = sending ? PinsStrings.sendingReply : PinsStrings.sendReply
        sendButton.accessibilityHint = enabled || sending ? nil : PinsStrings.sendReplyDisabledHint
        retryButton.isHidden = model.replyState != .failed
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// A reply's avatar letter: the server's initial, else "Y" for the caller's own, "T" for the
    /// team and "A" for another app user.
    static func initial(_ reply: PinReply) -> String {
        if let byline = reply.byline { return String(byline.initial.prefix(ReviewPinByline.shownInitials)) }
        switch reply.author {
        case .you: return String(PinsStrings.authorYou.prefix(1))
        case .team: return String(PinsStrings.authorTeam.prefix(1))
        case .tester: return String(PinsStrings.authorAnotherAppUser.prefix(1))
        }
    }

    /// The card's height for `width`, laying it out at that width.
    func naturalHeight(width: CGFloat) -> CGFloat {
        layout(width: width)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        PintivFailSafe.run(.pins) {
            scroll.frame = view.bounds
            let height = layout(width: view.bounds.width)
            scroll.contentSize = CGSize(width: view.bounds.width, height: height)
            if abs(height - lastHeight) > 0.5 {
                lastHeight = height
                // Pin mode resizes this view from inside this pass: the scroll view (which clips)
                // takes the new size now, or a reply's failure line would stay cut off.
                onHeightChange(height)
                scroll.frame = view.bounds
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        PintivFailSafe.run(.pins) {
            view.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
            // The text size changed while the thread is open: the fonts and the avatars follow.
            guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory,
                  !entries.isEmpty else { return }
            titleLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
            retryButton.titleLabel?.font = ReviewPinsFont.make(13, .medium, .footnote)
            refresh(rebuild: true)
        }
    }

    /// Lays the card out at `width`; returns its height.
    @discardableResult
    private func layout(width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        // The header: 14 in, 10 from the top, ⋯ and × (18 pt, 12 apart) 10 from the right, each
        // in a 44-point tap area.
        let titleHeight = ceil(titleLabel.font.lineHeight)
        let headHeight = max(18, titleHeight) + 20
        let icon: CGFloat = 18, touch: CGFloat = 44
        let closeMidX = width - 10 - icon / 2
        let moreMidX = closeMidX - icon - 12
        closeButton.frame = CGRect(x: closeMidX - touch / 2, y: headHeight / 2 - touch / 2, width: touch, height: touch)
        moreButton.frame = CGRect(x: moreMidX - touch / 2, y: headHeight / 2 - touch / 2, width: touch, height: touch)
        titleLabel.frame = CGRect(x: 14, y: (headHeight - titleHeight) / 2, width: max(0, moreButton.frame.minX - 14),
                                  height: titleHeight)
        divider.frame = CGRect(x: 0, y: headHeight, width: width, height: 1)
        var y = divider.frame.maxY
        let inner = max(0, width - Self.entryInsets.left - Self.entryInsets.right)
        for entry in entries {
            y += Self.entryInsets.top
            let height = entry.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
            entry.frame = CGRect(x: Self.entryInsets.left, y: y, width: inner, height: height)
            y = entry.frame.maxY + Self.entryInsets.bottom
        }
        // The Reply field: 10 around it, 40 high at least, 14 in, the send button 5 from its edge.
        y += 10
        let fieldWidth = max(0, width - 20)
        let lineHeight = ceil(textField.font?.lineHeight ?? 18)
        let fieldHeight = max(40, lineHeight + 10)
        field.frame = CGRect(x: 10, y: y, width: fieldWidth, height: fieldHeight)
        sendButton.frame = CGRect(x: fieldWidth - 5 - 30, y: (fieldHeight - 30) / 2, width: 30, height: 30)
        spinner.center = CGPoint(x: 15, y: 15)
        textField.frame = CGRect(x: 14, y: 0, width: max(0, sendButton.frame.minX - 8 - 14), height: fieldHeight)
        y = field.frame.maxY
        if !retryButton.isHidden {
            retryButton.frame = CGRect(x: 10, y: y + 6, width: fieldWidth, height: 44)
            y = retryButton.frame.maxY
        }
        return ceil(y + 10)
    }
}

/// The design's colors App Review adds, light and dark.
enum ReviewPinsColors {
    /// The send button with nothing to send (#C9CCD8).
    static let sendDisabled = PintivTheme.dynamic(light: 0xC9CCD8, dark: 0x4A4E62)
    /// The Reply field's placeholder (#9A9FB5).
    static let placeholder = PintivTheme.dynamic(light: 0x9A9FB5, dark: 0x8A8FA8)
}

// MARK: The tip

/// "Your team asked you to open <screen>", its line, and "Got it": a white card with a 16 pt
/// corner, 20 pt inside, the design's soft shadow, at the bottom of pin mode.
final class ReviewAskCardView: UIView {
    let titleLabel = UILabel()
    let bodyLabel = UILabel()
    let gotItButton = UIButton(type: .custom)
    var onGotIt: (() -> Void)?

    static let padding: CGFloat = 20
    static let maxWidth: CGFloat = 560
    private static let buttonHeight: CGFloat = 36

    init(screen: String, theme: PintivTheme) {
        super.init(frame: .zero)
        backgroundColor = theme.surface
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor(red: 0x05 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 8)
        titleLabel.text = ReviewPinsStrings.askTitle(screen)
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = theme.onSurface
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "pintiv.reviewAsk.title"
        addSubview(titleLabel)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 19
        let bodyFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .regular))
        bodyLabel.attributedText = NSAttributedString(string: ReviewPinsStrings.askBody, attributes: [
            .font: bodyFont, .foregroundColor: theme.onSurfaceVariant, .paragraphStyle: paragraph,
        ])
        bodyLabel.numberOfLines = 0
        bodyLabel.accessibilityIdentifier = "pintiv.reviewAsk.body"
        addSubview(bodyLabel)
        gotItButton.setTitle(ReviewPinsStrings.gotIt, for: .normal)
        gotItButton.setTitleColor(theme.pinNumberOnWhite, for: .normal)
        gotItButton.titleLabel?.font = UIFontMetrics(forTextStyle: .callout)
            .scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        gotItButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // The accent at 6 % on the card (#F4EFFF on pintiv blue).
        gotItButton.backgroundColor = theme.primary.withAlphaComponent(0.06)
        gotItButton.layer.cornerRadius = 10
        gotItButton.layer.cornerCurve = .continuous
        gotItButton.accessibilityHint = ReviewPinsStrings.gotItHint
        gotItButton.accessibilityIdentifier = "pintiv.reviewAsk.gotIt"
        gotItButton.addTarget(self, action: #selector(gotItTapped), for: .touchUpInside)
        addSubview(gotItButton)
        accessibilityIdentifier = "pintiv.reviewAsk"
        accessibilityElements = [titleLabel, bodyLabel, gotItButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func gotItTapped() {
        PintivFailSafe.run(.pins) { onGotIt?() }
    }

    private var buttonSize: CGSize {
        let title = gotItButton.titleLabel?.intrinsicContentSize ?? .zero
        return CGSize(width: ceil(title.width) + 32, height: max(Self.buttonHeight, ceil(title.height) + 18))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = min(size.width, Self.maxWidth)
        let inner = max(0, width - 2 * Self.padding)
        let title = titleLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        let body = bodyLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        // 8 between the lines, 8 + 6 above the button (the design's gap and the actions' top).
        let height = Self.padding + ceil(title) + 8 + ceil(body) + 8 + 6 + buttonSize.height + Self.padding
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inner = max(0, bounds.width - 2 * Self.padding)
        let title = ceil(titleLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        let body = ceil(bodyLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        titleLabel.frame = CGRect(x: Self.padding, y: Self.padding, width: inner, height: title)
        bodyLabel.frame = CGRect(x: Self.padding, y: titleLabel.frame.maxY + 8, width: inner, height: body)
        let button = buttonSize
        gotItButton.frame = CGRect(x: Self.padding, y: bodyLabel.frame.maxY + 14, width: min(button.width, inner),
                                   height: button.height)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 16).cgPath
    }
}
