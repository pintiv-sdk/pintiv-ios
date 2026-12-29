import FeedbackNetwork
import UIKit

// The sandbox samples: the first time a team opens pin mode with a sandbox key
// (`pk_test_`) and the app has no test report yet (`GET /v1/sdk/config`'s `sandboxSamples`), pin
// mode shows the outreach preview's three sample pins, each tagged Sample, and "Samples · sandbox
// key only" above the tab bar, only on a screen where pin mode has nothing else: no numbered
// pins, no review pins, none of the person's own pins and no open-a-screen tip, once those are
// known; when any of them arrives the samples go (the overlay's `updateSandboxSamples`). A
// sample's thread is the preview's. The person's own pin and comment are a real test report, sent as always; after Send a 🔥 lands on it (~1 s) and a sample
// reply from "{appName} team" follows (~2 s), with "Your users get this when you reply."
//
// The samples are only on screen: views in pintiv's overlay window (excluded from capture), never
// a `PinSummary`, never the pins client, the outbox, the draft or any request. Tapping a sample's
// 🔥 or upvote changes the screen only. The only thing that leaves the device is the three usage
// counts (`sandboxSamplesShown`, `sandboxSampleOpened` with `sample` 1 to 3,
// `sandboxSampleReplyShown`), through the SDK's usual usage analytics.

// MARK: What the samples say

/// The words the samples show, the same as pintiv's web preview of them.
enum SandboxSamplesStrings {
    static let label = "Samples · sandbox key only"
    static let sampleTag = "Sample"
    static let sampleReplyTag = "Sample reply"
    static let yourFeedback = "Your feedback"
    static let you = "You"
    static let justNow = "Just now"
    static let sampleReply = "Thanks for the feedback! 🙌"
    static let callout = "Your users get this when you reply."
    static let close = "Close"
    static let upvote = "Upvote"

    /// VoiceOver's name for a sample pin: "Sample feedback 2: Could this screen have dark mode?"
    static func pinLabel(_ sample: SandboxSample) -> String { "Sample feedback " + String(sample.number) + ": " + sample.text }
    static let pinHint = "Opens the sample's thread. Samples show only with a sandbox key and are never sent."
    static func fireLabel(_ count: Int) -> String { "Fire, " + String(count) }
    static func upvoteLabel(_ count: Int) -> String { String(count) + " · Upvote" }
}

/// One of the three samples. (Its tests compare samples, their extras and the card's kind; the
/// SDK itself never does, so those comparisons live with the tests.)
struct SandboxSample {
    /// What the sample shows under its comment.
    enum Extra {
        /// 🔥 and its count.
        case fire(Int)
        /// The upvote box and its count.
        case upvote(Int)
        /// The team's reply (signed with the app's name and a Team badge): `teamReplyWhen`,
        /// `teamReplyText`.
        case teamReply
    }

    let number: Int
    let name: String
    let when: String
    let text: String
    /// The avatar's background and letter, as `0xRRGGBB`.
    let avatar: (background: UInt32, letter: UInt32)
    let extra: Extra
}

enum SandboxSamples {
    /// The three samples, exactly as the preview page has them (no Growth chip).
    static let all: [SandboxSample] = [
        SandboxSample(number: 1, name: "Maya L.", when: "2 days ago", text: "Love this app!",
                      avatar: (0xFDE7D8, 0x9A4A12), extra: .fire(3)),
        SandboxSample(number: 2, name: "Chris D.", when: "5 days ago", text: "Could this screen have dark mode?",
                      avatar: (0xE0F2FE, 0x075985), extra: .upvote(12)),
        SandboxSample(number: 3, name: "Priya S.", when: "1 week ago", text: "Where do I change my username?",
                      avatar: (0xFCE7F3, 0x9D174D),
                      extra: .teamReply),
    ]

    /// The team's avatar (sample 3's reply and the sample reply on the person's own feedback): the
    /// app's initial in white on the design's green, in either appearance, as Android draws it.
    static let teamAvatar: UInt32 = 0x2F6B5A

    /// Sample 3's team reply: when, and what it says.
    static let teamReplyWhen = "6 days ago"
    static let teamReplyText = "Thanks for asking! It’s in Settings, under Account."

    /// Where the sample pins sit on the screen, as fractions of its width and height: the preview's
    /// sample pin centers on its plain store screenshot.
    static let positions: [CGPoint] = [
        CGPoint(x: 0.4835, y: 0.3153),
        CGPoint(x: 0.1657, y: 0.4706),
        CGPoint(x: 0.559, y: 0.7637),
    ]

    /// After Send: the 🔥 lands this long after Send, and the sample reply this long after the 🔥.
    static let fireDelay: TimeInterval = 1
    static let replyDelay: TimeInterval = 1
    /// The longest comment the "Your feedback" card shows (its own text, on screen only).
    static let maxCommentCharacters = 500

    /// The project key a test report was sent with in this launch: the server's `sandboxSamples`
    /// turns false with it, but the config may be cached for a while, so the samples don't come
    /// back for that key meanwhile. Memory only.
    @MainActor static var reportSentWithKey: String?

    /// Whether pin mode shows the samples: the config says so (`sandboxSamples`, feedback on), the
    /// key is a sandbox key, and no test report went with that key in this launch. Never with any
    /// key that isn't a sandbox key, whatever the config says.
    @MainActor
    static func isOn(_ setup: FeaturesSetup?, projectKey: String?) -> Bool {
        guard let setup, setup.sandboxSamples, !setup.remoteOff,
              let projectKey, projectKey.hasPrefix(ProjectKeyCheck.sandboxPrefix),
              reportSentWithKey != projectKey else { return false }
        return true
    }

    /// A report went with `projectKey`: a sandbox key's samples stop for this launch.
    @MainActor
    static func noteReportSent(projectKey: String?) {
        guard let projectKey, projectKey.hasPrefix(ProjectKeyCheck.sandboxPrefix) else { return }
        reportSentWithKey = projectKey
    }

    /// The app's name for the samples: the config's `appName`, else the app's display name;
    /// nil when neither.
    @MainActor
    static func appName(config: String?, bundle: Bundle = .main) -> String? {
        if let config, !config.isEmpty { return config }
        return ComposerModel.appName(bundle: bundle)
    }

    /// Who signs sample 3's reply: the app's name alone, beside the Team chip ("{appName} · Team",
    /// never "{appName} team · Team"); "The team" without a name.
    static func teamName(appName: String?) -> String { appName ?? PinsStrings.authorTeam }

    /// Who signs the sample reply on the person's own feedback: "{appName} team"; "The team"
    /// without a name.
    static func replyTeamName(appName: String?) -> String {
        appName.map { $0 + " team" } ?? PinsStrings.authorTeam
    }

    /// The team avatar's letter: the name's first character, uppercased.
    static func initial(of name: String) -> String {
        name.first.map { String($0).uppercased() } ?? String(PinsStrings.teamBadge.prefix(1))
    }

    /// Where the person's own pin is drawn around its tip, with room to spare: 26 pt each side,
    /// 56 pt above and 10 pt below (Android's box). A sample pin there steps aside while the
    /// comment is written, so it never covers the person's pin. Pure math.
    static func ownPinBox(tip: CGPoint) -> CGRect {
        CGRect(x: tip.x - 26, y: tip.y - 56, width: 52, height: 66)
    }

    /// Whether a sample pin drawn in `pinFrame` (its disc and tag) steps aside for the person's own
    /// pin with its tip at `ownTip` (nil: none, or no comment being written). Pure math.
    static func stepsAside(pinFrame: CGRect, ownTip: CGPoint?) -> Bool {
        guard let ownTip, ownTip.x.isFinite, ownTip.y.isFinite else { return false }
        return pinFrame.intersects(ownPinBox(tip: ownTip))
    }

    /// The comment as the card shows it: trimmed, at most `maxCommentCharacters` characters.
    static func shownComment(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxCommentCharacters))
    }
}

/// The samples' usage counts. Tests read them here.
@MainActor
enum SandboxSamplesEvents {
    enum Event {
        case shown
        case opened(Int)
        case replyShown
    }

    /// Test hook: every event, in order.
    static var eventsForTests: [Event]?

    static func emit(_ event: Event) {
        eventsForTests?.append(event)
        switch event {
        case .shown: PintivStore.shared.emit(.sandboxSamplesShown)
        case .opened(let number): PintivStore.shared.emit(.sandboxSampleOpened, properties: PintivEventProperties(sample: number))
        case .replyShown: PintivStore.shared.emit(.sandboxSampleReplyShown)
        }
    }
}

// MARK: Views

/// A button's traits, with Selected while it's on.
@inline(never)
private func sampleButtonTraits(selected: Bool) -> UIAccessibilityTraits {
    selected ? UIAccessibilityTraits.button.union(.selected) : .button
}

/// A sample pin: the preview's numbered pin (a 28 pt white disc with an accent ring and number;
/// filled with the accent while its thread is open) and, beside it, a "Sample" tagView. Its center
/// sits on the pin's point; its touch area is at least 44 pt tall and covers the tagView.
final class SamplePinView: UIControl {
    static let diameter: CGFloat = 28
    static let touchHeight: CGFloat = 44
    static let tagGap: CGFloat = 4
    static let tagHeight: CGFloat = 20

    let sample: SandboxSample
    // Made in `init` (not here), so the unused coder init has nothing to make and drop.
    private let circle: UIView
    private let number: UILabel
    private let tagView: UIView
    private let tagLabel: UILabel
    private var theme: PintivTheme

    /// Its thread is open.
    var isOpen = false { didSet { if isOpen != oldValue { applyState() } } }

    @_optimize(size)
    init(sample: SandboxSample, theme: PintivTheme) {
        self.sample = sample
        self.theme = theme
        circle = UIView()
        number = UILabel()
        tagView = UIView()
        tagLabel = UILabel()
        super.init(frame: .zero)
        circle.isUserInteractionEnabled = false
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.shadowColor = UIColor(red: 5 / 255, green: 8 / 255, blue: 56 / 255, alpha: 1).cgColor
        circle.layer.shadowOpacity = 0.16
        circle.layer.shadowRadius = 6
        circle.layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(circle)
        number.text = String(sample.number)
        number.textAlignment = .center
        number.font = .systemFont(ofSize: 13, weight: .semibold)
        circle.addSubview(number)
        tagView.isUserInteractionEnabled = false
        tagView.backgroundColor = .white
        tagView.layer.cornerRadius = Self.tagHeight / 2
        tagView.layer.shadowColor = circle.layer.shadowColor
        tagView.layer.shadowOpacity = 0.12
        tagView.layer.shadowRadius = 3
        tagView.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(tagView)
        tagLabel.text = SandboxSamplesStrings.sampleTag
        tagLabel.font = .systemFont(ofSize: 11, weight: .medium)
        // On the white tag in either appearance: pintiv's muted ink.
        tagLabel.textColor = PintivTheme.rgb(0x5A6079)
        tagView.addSubview(tagLabel)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = SandboxSamplesStrings.pinLabel(sample)
        accessibilityHint = SandboxSamplesStrings.pinHint
        accessibilityIdentifier = "pintiv.samplePin." + String(sample.number)
        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var tagWidth: CGFloat { ceil(tagLabel.intrinsicContentSize.width) + 14 }

    /// The whole control's size: the disc, the gap and the tag, at least 44 pt tall.
    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.diameter + Self.tagGap + tagWidth, height: Self.touchHeight)
    }

    /// Places the control so the disc's center is on `point`.
    func place(at point: CGPoint) {
        let size = intrinsicContentSize
        frame = CGRect(x: (point.x - Self.diameter / 2).rounded(), y: (point.y - size.height / 2).rounded(),
                       width: size.width, height: size.height)
    }

    /// The disc's center, in the superview's coordinates.
    var pinCenter: CGPoint { CGPoint(x: frame.minX + Self.diameter / 2, y: frame.midY) }

    /// The disc and the tag, in the superview's coordinates (what a thread card points at).
    var visibleFrame: CGRect {
        CGRect(x: frame.minX, y: frame.midY - Self.diameter / 2, width: frame.width, height: Self.diameter)
    }

    /// A fresh config's Branding: the disc, its ring and number in the new accent and edge color.
    func apply(theme: PintivTheme) {
        self.theme = theme
        applyState()
    }

    private func applyState() {
        // The pin visibility rule (`PinEdge`): the open pin's ring and number in the accent's edge
        // color; a closed one's disc in it, its ring and number the accent.
        circle.backgroundColor = isOpen ? theme.primary : PinEdge.plainDisc(theme)
        circle.layer.borderWidth = isOpen ? 1.8 : 1.5
        number.textColor = isOpen ? PinEdge.color(on: theme.primary) : PinEdge.numberOnPlainDisc(theme)
        applyRingColor()
        accessibilityTraits = sampleButtonTraits(selected: isOpen)
    }

    private func applyRingColor() {
        let ring = isOpen ? PinEdge.color(on: theme.primary) : theme.primary
        circle.layer.borderColor = ring.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.diameter
        circle.frame = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        number.frame = circle.bounds.insetBy(dx: 3, dy: 3)
        tagView.frame = CGRect(x: side + Self.tagGap, y: (bounds.height - Self.tagHeight) / 2,
                           width: tagWidth, height: Self.tagHeight)
        tagView.layer.shadowPath = UIBezierPath(roundedRect: tagView.bounds, cornerRadius: Self.tagHeight / 2).cgPath
        tagLabel.frame = tagView.bounds.insetBy(dx: 7, dy: 0)
    }
}

/// A label in a rounded fill, not interactive: "Samples · sandbox key only" (`samplesLabel`) and
/// "Your users get this when you reply." (`callout`).
final class SamplePillView: UIView {
    private let label: UILabel
    /// The label's one fixed line (the samples' label); nil: as tall as its text (the callout).
    private let lineHeight: CGFloat?
    private let insets: UIEdgeInsets
    /// The samples' label's height.
    static let labelHeight: CGFloat = 26
    /// Between the card and the callout.
    static let calloutGap: CGFloat = 12

    @_optimize(size)
    private init(text: String, identifier: String, lineHeight: CGFloat?, insets: UIEdgeInsets) {
        self.lineHeight = lineHeight
        self.insets = insets
        label = UILabel()
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        label.text = text
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = text
        accessibilityIdentifier = identifier
    }

    /// "Samples · sandbox key only": a light amber capsule with an amber border and dark amber
    /// text, centered just above the app's tab bar (or the bottom of the safe area).
    @_optimize(size)
    static func samplesLabel() -> SamplePillView {
        let view = SamplePillView(text: SandboxSamplesStrings.label, identifier: "pintiv.samplesLabel",
                                  lineHeight: labelHeight, insets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10))
        // The same colors in either appearance (the chip sits on the screenshot).
        view.backgroundColor = PintivTheme.rgb(0xFFF7E6)
        view.layer.borderColor = PintivTheme.rgb(0xF2D28B).cgColor
        view.layer.borderWidth = 1
        view.layer.cornerRadius = labelHeight / 2
        view.label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        view.label.textColor = PintivTheme.rgb(0x6B4500)
        view.label.lineBreakMode = .byTruncatingTail
        return view
    }

    /// "Your users get this when you reply.": a lilac pill of its own, centered under the
    /// person's "Your feedback" card once the sample reply is in.
    @_optimize(size)
    static func callout(theme: PintivTheme) -> SamplePillView {
        let view = SamplePillView(text: SandboxSamplesStrings.callout, identifier: "pintiv.sampleThread.callout",
                                  lineHeight: nil, insets: UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14))
        applyCalloutColors(view, theme: theme)
        view.layer.cornerRadius = 12
        view.layer.shadowColor = UIColor(red: 5 / 255, green: 8 / 255, blue: 56 / 255, alpha: 1).cgColor
        view.layer.shadowOpacity = 0.08
        view.layer.shadowRadius = 6
        view.layer.shadowOffset = CGSize(width: 0, height: 4)
        view.label.font = SampleCardFonts.font(14, .semibold, .subheadline)
        view.label.numberOfLines = 0
        return view
    }

    /// The callout's colors: the accent's tint, with its readable text.
    static func applyCalloutColors(_ view: SamplePillView, theme: PintivTheme) {
        view.backgroundColor = theme.primaryContainer
        view.label.textColor = theme.onPrimaryContainer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let across = insets.left + insets.right
        if let lineHeight {
            return CGSize(width: min(size.width, ceil(label.intrinsicContentSize.width) + across), height: lineHeight)
        }
        let text = label.sizeThatFits(CGSize(width: max(0, size.width - across), height: .greatestFiniteMagnitude))
        return CGSize(width: min(size.width, ceil(text.width) + across), height: ceil(text.height) + insets.top + insets.bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lineHeight != nil {
            label.frame = bounds.insetBy(dx: insets.left, dy: 0)
        } else {
            label.frame = bounds.inset(by: insets)
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
        }
    }
}

// MARK: The thread card

/// A sample's thread, or the person's own feedback after Send. Everything here is on screen only:
/// toggling the 🔥 or the upvote changes these counts and nothing else.
@MainActor
final class SampleThreadModel {
    enum Kind {
        case sample(SandboxSample)
        /// The person's own comment, just sent.
        case own(comment: String)
    }

    let kind: Kind
    /// The app's name for the replies (nil: "The team").
    let appName: String?
    private(set) var fireCount: Int
    private(set) var fireReacted = false
    private(set) var upvotes: Int
    private(set) var upvoted = false
    /// The person's own feedback: the 🔥 landed, and the sample reply showed.
    private(set) var showsFire = false
    private(set) var showsReply = false
    /// Something on the card changed (a count, the 🔥 landing, the reply coming in).
    var onChange: (() -> Void)?

    init(kind: Kind, appName: String?) {
        self.kind = kind
        self.appName = appName
        switch kind {
        case .sample(let sample):
            if case .fire(let count) = sample.extra { fireCount = count } else { fireCount = 0 }
            if case .upvote(let count) = sample.extra { upvotes = count } else { upvotes = 0 }
        case .own:
            fireCount = 1
            upvotes = 0
        }
    }

    var isOwn: Bool { if case .own = kind { return true } else { return false } }

    /// 🔥 tapped: on screen only.
    func toggleFire() {
        fireReacted.toggle()
        fireCount = max(0, fireCount + (fireReacted ? 1 : -1))
        onChange?()
    }

    /// The upvote box tapped: on screen only.
    func toggleUpvote() {
        upvoted.toggle()
        upvotes = max(0, upvotes + (upvoted ? 1 : -1))
        onChange?()
    }

    func landFire() {
        guard isOwn, !showsFire else { return }
        showsFire = true
        onChange?()
    }

    func showReply() {
        guard isOwn, !showsReply else { return }
        showsReply = true
        onChange?()
    }
}

/// The card's type: pintiv's thread sizes, scaled with Dynamic Type up to accessibility XL (as the
/// thread card caps it).
enum SampleCardFonts {
    /// The app's text size, capped at accessibility XL. (UIKit's `>` on text sizes, available since
    /// iOS 11; `Comparable`'s `min` on them is iOS 17 only.)
    static func cappedTraits() -> UITraitCollection {
        let current = UIApplication.shared.preferredContentSizeCategory
        let capped: UIContentSizeCategory = current > .accessibilityExtraLarge ? .accessibilityExtraLarge : current
        return UITraitCollection(preferredContentSizeCategory: capped)
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight),
                                                      compatibleWith: cappedTraits())
    }
}

/// A label with padding and a rounded fill (the Sample, Sample reply and Team chips).
final class SampleChipLabel: UIView {
    private let label = UILabel()
    private static let insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
    /// No corner given: a capsule.
    private let capsule: Bool

    init(text: String, font: UIFont, textColor: UIColor, fill: UIColor, corner: CGFloat?) {
        capsule = corner == nil
        super.init(frame: .zero)
        label.text = text
        label.font = font
        label.textColor = textColor
        label.numberOfLines = 1
        addSubview(label)
        backgroundColor = fill
        layer.cornerRadius = corner ?? 0
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        let insets = Self.insets
        return CGSize(width: ceil(text.width) + insets.left + insets.right,
                      height: ceil(text.height) + insets.top + insets.bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.inset(by: Self.insets)
        if capsule { layer.cornerRadius = bounds.height / 2 }
    }
}

/// The card's content, in UIKit: "Sample" (or "Your feedback") and ×, then the
/// comment with its byline, and the 🔥, the upvote box or the team's reply.
final class SampleThreadCardView: UIView {
    let model: SampleThreadModel
    private let theme: PintivTheme
    var onClose: () -> Void
    private var fireButton: UIButton?
    private var reactionsRow: UIView?
    private var upvoteButton: UIButton?
    private var upvoteCount: UILabel?
    private var upvoteChevron: UIImageView?
    private var replyViews: [UIView]
    /// Around a message (the comment or a reply).
    private static let messageInsets = UIEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)

    @_optimize(size)
    init(model: SampleThreadModel, theme: PintivTheme) {
        self.model = model
        self.theme = theme
        // Set here (not at the declarations), so the unused coder init has nothing to set.
        onClose = {}
        replyViews = []
        super.init(frame: .zero)
        backgroundColor = theme.surface
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        Self.pinned(stack, in: self, .zero)
        stack.addArrangedSubview(head())
        stack.addArrangedSubview(divider())
        switch model.kind {
        case .sample(let sample):
            stack.addArrangedSubview(message(sample))
            if case .teamReply = sample.extra {
                stack.addArrangedSubview(divider())
                stack.addArrangedSubview(teamRow(name: SandboxSamples.teamName(appName: model.appName),
                                                 isSampleReply: false, when: SandboxSamples.teamReplyWhen,
                                                 text: SandboxSamples.teamReplyText))
            }
        case .own(let comment):
            stack.addArrangedSubview(ownMessage(comment))
            replyViews = [divider(), teamRow(name: SandboxSamples.replyTeamName(appName: model.appName),
                                             isSampleReply: true, when: nil, text: SandboxSamplesStrings.sampleReply)]
            for view in replyViews {
                view.isHidden = true
                stack.addArrangedSubview(view)
            }
        }
        accessibilityIdentifier = "pintiv.sampleThread.card"
        refresh(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The card's height at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let size = systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                           withHorizontalFittingPriority: .required,
                                           verticalFittingPriority: .fittingSizeLevel)
        return ceil(size.height)
    }

    /// Shows the model's counts and whether the 🔥 and the reply are in.
    @_optimize(size)
    func refresh(animated: Bool) {
        // Layer colors don't follow the appearance: resolved again here (in the window, and on
        // each light or dark change), as the 🔥's stroke did in the thread view.
        let traits = traitCollection
        if let fireButton {
            fireButton.setTitle("🔥 " + String(model.fireCount), for: .normal)
            fireButton.accessibilityLabel = SandboxSamplesStrings.fireLabel(model.fireCount)
            fireButton.accessibilityTraits = sampleButtonTraits(selected: model.fireReacted)
            // Your own reaction's outline, as the real chips' (`ReactionChipColors`): readable on the
            // card with any accent, light and dark.
            fireButton.layer.borderColor = ReactionChipColors.edge(theme: theme, style: traits.userInterfaceStyle).cgColor
        }
        if let upvoteButton, let upvoteCount, let upvoteChevron {
            let upvoted = model.upvoted
            upvoteCount.text = String(model.upvotes)
            let color = upvoted ? theme.primary : theme.onSurface
            upvoteCount.textColor = color
            upvoteChevron.tintColor = color
            upvoteButton.backgroundColor = upvoted ? theme.primaryContainer : .clear
            // The upvoted outline is the real upvote box's (`UpvoteBoxColors.accentOutline`).
            upvoteButton.layer.borderColor = (upvoted
                ? UpvoteBoxColors.accentOutline(theme: theme, style: traits.userInterfaceStyle)
                : theme.outlineVariant.resolvedColor(with: traits)).cgColor
            upvoteButton.accessibilityLabel = SandboxSamplesStrings.upvoteLabel(model.upvotes)
            upvoteButton.accessibilityTraits = sampleButtonTraits(selected: upvoted)
        }
        guard model.isOwn else { return }
        let motion = animated && !UIAccessibility.isReduceMotionEnabled
        if let row = reactionsRow, row.isHidden == model.showsFire {
            row.isHidden = !model.showsFire
            if model.showsFire, motion {
                row.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
                row.alpha = 0
                UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0.4,
                               options: [.allowUserInteraction]) {
                    row.transform = .identity
                    row.alpha = 1
                }
            }
        }
        if replyViews.first?.isHidden == model.showsReply {
            let shows = model.showsReply
            for view in replyViews {
                view.isHidden = !shows
                guard shows, motion else { continue }
                view.alpha = 0
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    view.alpha = 1
                }
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { refresh(animated: false) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Built detached: the overlay's appearance (Branding may force one) only now applies.
        if window != nil { refresh(animated: false) }
    }

    // MARK: Pieces

    @inline(never) @_optimize(size)
    private func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = theme.outlineVariant
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        line.isAccessibilityElement = false
        return line
    }

    @inline(never) @_optimize(size)
    private static func spacer() -> UIView {
        let view = UIView()
        view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        return view
    }

    @inline(never) @_optimize(size)
    private static func label(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle,
                              _ color: UIColor, lines: Int = 1) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = SampleCardFonts.font(size, weight, style)
        label.textColor = color
        label.numberOfLines = lines
        return label
    }

    /// An SF Symbol at the card's type size.
    @inline(never) @_optimize(size)
    private static func symbol(_ name: String, _ size: CGFloat, _ weight: UIFont.Weight,
                               _ style: UIFont.TextStyle) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: SampleCardFonts.font(size, weight, style)))
    }

    @inline(never) @_optimize(size)
    private static func row(_ views: [UIView], axis: NSLayoutConstraint.Axis, spacing: CGFloat,
                            alignment: UIStackView.Alignment) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.spacing = spacing
        stack.alignment = alignment
        return stack
    }

    /// `content` in `box`, its edges `insets` inside the box's; returns `box`.
    @inline(never) @_optimize(size) @discardableResult
    private static func pinned(_ content: UIView, in box: UIView, _ insets: UIEdgeInsets) -> UIView {
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: box.topAnchor, constant: insets.top),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -insets.right),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -insets.bottom),
        ])
        return box
    }

    private static func padded(_ content: UIView, _ insets: UIEdgeInsets) -> UIView {
        pinned(content, in: UIView(), insets)
    }

    /// "Sample" (a sample) or "Your feedback", and ×.
    @_optimize(size)
    private func head() -> UIView {
        let lead: UIView
        if model.isOwn {
            lead = Self.label(SandboxSamplesStrings.yourFeedback, 15, .semibold, .subheadline, theme.onSurface)
        } else {
            lead = sampleChip(SandboxSamplesStrings.sampleTag)
            lead.isAccessibilityElement = true
            lead.accessibilityLabel = SandboxSamplesStrings.sampleTag
        }
        lead.accessibilityTraits = .header
        let close = UIButton(type: .system)
        close.setImage(Self.symbol("xmark", 14, .medium, .subheadline), for: .normal)
        close.tintColor = theme.onSurfaceVariant
        close.accessibilityLabel = SandboxSamplesStrings.close
        close.accessibilityIdentifier = "pintiv.sampleThread.close"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let line = Self.row([lead, Self.spacer(), close], axis: .horizontal, spacing: 6, alignment: .center)
        return Self.padded(line, UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 2))
    }

    @inline(never) @_optimize(size)
    private func sampleChip(_ text: String) -> SampleChipLabel {
        SampleChipLabel(text: text, font: SampleCardFonts.font(12, .medium, .caption1), textColor: theme.onSurfaceVariant,
                        fill: theme.surfaceContainer, corner: nil)
    }

    /// A message: the byline (the avatar's letter on its colors, the name, a Team or Sample reply
    /// chip, when), the text and `below` (the 🔥 row), in a column. `chip`: nil none, false Team,
    /// true Sample reply. The comment's text is marked as the comment.
    @inline(never) @_optimize(size)
    private func messageColumn(initial: String, background: UIColor, letter: UIColor, name: String, chip: Bool?,
                               when: String?, text: String, lines: Int, isComment: Bool,
                               below: UIView?) -> UIStackView {
        var line: [UIView] = [avatar(text: initial, background: background, letter: letter),
                              Self.label(name, 13, .semibold, .footnote, theme.onSurface)]
        if let chip {
            line.append(chip ? sampleChip(SandboxSamplesStrings.sampleReplyTag)
                : SampleChipLabel(text: PinsStrings.teamBadge, font: SampleCardFonts.font(12, .medium, .caption1),
                                  textColor: theme.onPrimaryContainer, fill: theme.primaryContainer, corner: 10))
        }
        if let when { line.append(Self.label(when, 12, .regular, .caption1, theme.onSurfaceVariant)) }
        line.append(Self.spacer())
        let byline = Self.row(line, axis: .horizontal, spacing: 7, alignment: .center)
        // VoiceOver reads the byline as one: "Maya L., 2 days ago".
        byline.isAccessibilityElement = true
        byline.accessibilityLabel = when.map { name + ", " + $0 } ?? name
        byline.accessibilityIdentifier = "pintiv.sampleThread.byline"
        let body = Self.label(text, 15, .regular, .subheadline, theme.onSurface, lines: lines)
        if isComment { body.accessibilityIdentifier = "pintiv.sampleThread.comment" }
        var column: [UIView] = [byline, body]
        if let below { column.append(below) }
        return Self.row(column, axis: .vertical, spacing: 6, alignment: .fill)
    }

    @inline(never) @_optimize(size)
    private func avatar(text: String, background: UIColor, letter: UIColor) -> UIView {
        let side = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 26, compatibleWith: SampleCardFonts.cappedTraits())
        let circle = UIView()
        circle.backgroundColor = background
        circle.layer.cornerRadius = side / 2
        circle.translatesAutoresizingMaskIntoConstraints = false
        let initial = Self.label(text, 12, .semibold, .caption1, letter)
        initial.textAlignment = .center
        initial.adjustsFontSizeToFitWidth = true
        initial.minimumScaleFactor = 0.5
        initial.translatesAutoresizingMaskIntoConstraints = false
        circle.addSubview(initial)
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: side),
            circle.heightAnchor.constraint(equalToConstant: side),
            initial.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            initial.widthAnchor.constraint(lessThanOrEqualTo: circle.widthAnchor, constant: -4),
        ])
        circle.isAccessibilityElement = false
        circle.accessibilityElementsHidden = true
        return circle
    }

    @_optimize(size)
    private func message(_ sample: SandboxSample) -> UIView {
        var fire: UIView?
        var upvote: UIView?
        switch sample.extra {
        case .fire: fire = reactions()
        case .upvote: upvote = upvoteBox()
        case .teamReply: break
        }
        let left = messageColumn(initial: SandboxSamples.initial(of: sample.name),
                                 background: PintivTheme.rgb(sample.avatar.background),
                                 letter: PintivTheme.rgb(sample.avatar.letter), name: sample.name, chip: nil,
                                 when: sample.when, text: sample.text, lines: 0, isComment: true, below: fire)
        let line = upvote.map { [left, $0] } ?? [left]
        return Self.padded(Self.row(line, axis: .horizontal, spacing: 10, alignment: .top), Self.messageInsets)
    }

    @_optimize(size)
    private func ownMessage(_ comment: String) -> UIView {
        let fire = reactions()
        fire.isHidden = true
        reactionsRow = fire
        let column = messageColumn(initial: "Y", background: theme.primary, letter: theme.onPrimary,
                                   name: SandboxSamplesStrings.you, chip: nil, when: SandboxSamplesStrings.justNow,
                                   text: comment, lines: 4, isComment: true, below: fire)
        return Self.padded(column, Self.messageInsets)
    }

    @_optimize(size)
    private func teamRow(name: String, isSampleReply: Bool, when: String?, text: String) -> UIView {
        let column = messageColumn(initial: SandboxSamples.initial(of: name),
                                   background: PintivTheme.rgb(SandboxSamples.teamAvatar), letter: .white, name: name, chip: isSampleReply, when: when, text: text,
                                   lines: 0, isComment: false, below: nil)
        let box = Self.padded(column, Self.messageInsets)
        box.isAccessibilityElement = true
        let chip = isSampleReply ? SandboxSamplesStrings.sampleReplyTag : PinsStrings.teamBadge
        box.accessibilityLabel = [name, chip, when, text].compactMap { $0 }.joined(separator: ", ")
        box.accessibilityIdentifier = isSampleReply ? "pintiv.sampleThread.sampleReply" : "pintiv.sampleThread.teamReply"
        return box
    }

    /// 🔥 and its count (the accent's chip), then the smiley.
    @_optimize(size)
    private func reactions() -> UIView {
        // The chip's padding without `contentEdgeInsets` (deprecated since iOS 15; the release check
        // refuses its warning).
        let button = PaddedTitleButton(padding: UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9))
        button.titleLabel?.font = SampleCardFonts.font(13, .medium, .footnote)
        button.setTitleColor(theme.onPrimaryContainer, for: .normal)
        button.backgroundColor = theme.primaryContainer
        button.layer.cornerRadius = 10
        button.layer.borderWidth = 1
        button.layer.borderColor = theme.primary.resolvedColor(with: traitCollection).cgColor
        button.accessibilityIdentifier = "pintiv.sampleThread.fire"
        button.addTarget(self, action: #selector(fireTapped), for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        fireButton = button
        let smiley = UIImageView(image: Self.symbol("face.smiling", 13, .medium, .footnote))
        smiley.tintColor = theme.onSurfaceVariant
        smiley.contentMode = .center
        let pill = Self.padded(smiley, UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 6))
        pill.backgroundColor = theme.surfaceContainer
        pill.layer.cornerRadius = 10
        pill.accessibilityElementsHidden = true
        return Self.row([button, pill, Self.spacer()], axis: .horizontal, spacing: 6, alignment: .center)
    }

    /// The upvote box: ▲ over the count.
    @_optimize(size)
    private func upvoteBox() -> UIView {
        let button = UIButton(type: .custom)
        button.layer.cornerRadius = 10
        button.layer.borderWidth = 1.5
        let chevron = UIImageView(image: Self.symbol("chevron.up", 12, .semibold, .caption1))
        let count = Self.label("", 13, .semibold, .footnote, theme.onSurface)
        let column = Self.row([chevron, count], axis: .vertical, spacing: 2, alignment: .center)
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(column)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 48),
            column.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        button.isAccessibilityElement = true
        button.accessibilityIdentifier = "pintiv.sampleThread.upvote"
        button.addTarget(self, action: #selector(upvoteTapped), for: .touchUpInside)
        upvoteButton = button
        upvoteCount = count
        upvoteChevron = chevron
        return button
    }

    @objc private func closeTapped() { PintivFailSafe.run(.pins) { onClose() } }
    @objc private func fireTapped() { PintivFailSafe.run(.pins) { model.toggleFire() } }
    @objc private func upvoteTapped() { PintivFailSafe.run(.pins) { model.toggleUpvote() } }
}

// MARK: The controller

/// Pin mode's sandbox samples, owned by the overlay while they show: the sample pins, the label,
/// the open card (a sample's thread or the person's own feedback after Send) and the timed 🔥 and
/// reply. Main thread only; nothing here touches the network, the disk or the pins client.
@MainActor
final class SandboxSamplesController: NSObject {
    /// Set once when pin mode opens (a class: one reference to hand around, nothing to copy).
    final class Context {
        /// The app's name for the replies (the config's, else the bundle's; nil: "The team").
        let appName: String?
        /// The clock for the 🔥 and the reply (the session's).
        let clock: PintivClock
        /// The app's window under the overlay (for its tab bar).
        let appWindow: () -> UIWindow?

        init(appName: String?, clock: PintivClock, appWindow: @escaping () -> UIWindow?) {
            self.appName = appName
            self.clock = clock
            self.appWindow = appWindow
        }
    }

    /// What the card shows.
    enum OpenCard: Equatable {
        case sample(Int)
        case own
    }

    let layer = PinsLayerView()
    let label: SamplePillView
    private(set) var pinViews: [SamplePinView] = []
    private let context: Context
    private(set) var theme: PintivTheme
    private weak var overlay: OverlayViewController?
    private(set) var openCard: OpenCard?
    private(set) var cardModel: SampleThreadModel?
    private(set) var cardView: SampleThreadCardView?
    /// The card scrolls when the screen can't hold it (a large text size).
    private var cardScroll: UIScrollView?
    private(set) var cardPopover: PinThreadPopoverView?
    /// "Your users get this when you reply.", under the person's own card once the reply is in.
    let callout: SamplePillView
    /// The person's own sent pin the "Your feedback" card points at.
    private weak var ownPin: SentPinView?
    /// Its comment, for the card shown again (on screen only).
    private var ownComment = ""
    /// It landed: the card no longer opens on it (its real thread does).
    private var ownLanded = false
    private var replyTask: Task<Void, Never>?
    /// The sample reply showed in this pin mode (it shows once).
    private(set) var replyShown = false
    private(set) var isTornDown = false
    private var isSuppressed = false
    private var isSteppedAside = false
    /// A comment is being written (the dock is up, or its pin waits to drop again).
    private(set) var isComposing = false
    /// The person's own pin's tip while a comment is written, in the overlay (nil: none).
    private var ownTip: CGPoint?
    /// The controls' fade now (0 while a finger is down on the screenshot).
    private var controlsAlpha: CGFloat = 1
    /// The app's tab bar's top, as a distance from the window's bottom (nil: no tab bar), read
    /// once at start.
    private var tabBarInset: CGFloat?
    /// The chip's gap above the tab bar (or the safe area's bottom).
    nonisolated static let labelGap: CGFloat = 21
    /// Between the pin and its card (the cards draw no arrow).
    static let cardGap: CGFloat = 8
    /// The last layout's area, for relayouts outside a full pass.
    private var lastBounds: CGRect = .zero
    private var lastTopLimit: CGFloat = 0
    private var lastBottomLimit: CGFloat = 0
    private var point: (CGPoint) -> CGPoint = { $0 }

    /// `countsShown`: `sandboxSamplesShown` is counted (once per pin mode: false when they come
    /// back after something else had the screen).
    @_optimize(size)
    init(context: Context, overlay: OverlayViewController, theme: PintivTheme, countsShown: Bool = true) {
        self.context = context
        self.overlay = overlay
        self.theme = theme
        label = SamplePillView.samplesLabel()
        callout = SamplePillView.callout(theme: theme)
        super.init()
        callout.isHidden = true
        layer.accessibilityIdentifier = "pintiv.samplesLayer"
        // The label first: the pins draw above it, so none hides under it (after a zoom, say).
        layer.addSubview(label)
        for sample in SandboxSamples.all {
            let view = SamplePinView(sample: sample, theme: theme)
            view.addTarget(self, action: #selector(pinTapped(_:)), for: .touchUpInside)
            layer.addSubview(view)
            pinViews.append(view)
        }
        layer.addSubview(callout)
        if let window = context.appWindow() {
            // Once, when pin mode opens: the app's tab bar (at most 1,500 views looked at).
            tabBarInset = Self.tabBarInset(windowBounds: window.bounds, safeAreaBottom: window.safeAreaInsets.bottom,
                                           tabBarFrames: ScreenshotPromptPlacement.tabBarFrames(in: window))
        }
        if countsShown { SandboxSamplesEvents.emit(.shown) }
    }

    var isCardOpen: Bool { openCard != nil }

    /// The app's tab bar's top as a distance from the window's bottom: the highest of the bars on
    /// screen in the window's bottom half that reach its bottom (the safe area at least); nil when
    /// there is none. Pure math.
    @_optimize(size)
    nonisolated static func tabBarInset(windowBounds: CGRect, safeAreaBottom: CGFloat, tabBarFrames: [CGRect]) -> CGFloat? {
        let safe = max(0, safeAreaBottom.isFinite ? safeAreaBottom : 0)
        let height = windowBounds.height
        var top: CGFloat?
        for frame in tabBarFrames
        where frame.width > 0 && frame.height > 0 && frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite
            && frame.height.isFinite && frame.intersects(windowBounds) && frame.maxY >= height - safe - 1
            && frame.minY > height / 2 {
            top = min(top ?? frame.minY, frame.minY)
        }
        guard let top else { return nil }
        return max(safe, height - top)
    }

    /// The chip's bottom edge: `labelGap` above the tab bar's top, or above the safe area's bottom
    /// without a tab bar. Pure math.
    nonisolated static func labelBottom(bounds: CGRect, safe: CGRect, tabBarInset: CGFloat?) -> CGFloat {
        (tabBarInset.map { bounds.maxY - $0 } ?? safe.maxY) - labelGap
    }

    // MARK: Layout

    /// Lays the pins, the label and the card out. `point` maps a screen fraction to the overlay;
    /// `topLimit` is below the top strip; `bottomLimit` above the bottom chrome (the sent bar,
    /// the toast, the pins' stepper).
    func layout(bounds: CGRect, safe: CGRect, topLimit: CGFloat, bottomLimit: CGFloat,
                point: @escaping (CGPoint) -> CGPoint) {
        guard !isTornDown else { return }
        self.point = point
        lastBounds = bounds
        lastTopLimit = topLimit
        layer.frame = bounds
        placePins()
        // Centered across the screen, just above the app's tab bar (or the safe area's bottom), and
        // above the bottom chrome.
        let size = label.sizeThatFits(CGSize(width: max(0, safe.width - 32), height: .greatestFiniteMagnitude))
        var labelBottom = min(Self.labelBottom(bounds: bounds, safe: safe, tabBarInset: tabBarInset), bottomLimit)
        labelBottom = max(labelBottom, topLimit + size.height)
        label.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (labelBottom - size.height).rounded(),
                             width: size.width, height: size.height)
        lastBottomLimit = min(bottomLimit, label.frame.minY - 8)
        layoutCard()
    }

    /// The screenshot moved under the samples (a refit, a zoom or a pan; every frame of one): the
    /// pins go to their points again, and an open card follows its pin. The label and the limits
    /// stay as the last full layout had them.
    func follow(point: @escaping (CGPoint) -> CGPoint) {
        guard !isTornDown else { return }
        self.point = point
        placePins()
        if cardPopover != nil { layoutCard(remeasure: false) }
    }

    /// The pins on their points; while a comment is written, one over the person's own pin steps
    /// aside (hides) until the pin moves off it.
    private func placePins() {
        let tip = isComposing ? ownTip : nil
        for (view, position) in zip(pinViews, SandboxSamples.positions) {
            view.place(at: point(position))
            view.isHidden = SandboxSamples.stepsAside(pinFrame: view.visibleFrame, ownTip: tip)
        }
    }

    /// The person's own pin moved (or went: nil), in the overlay's coordinates.
    func ownPinMoved(tip: CGPoint?) {
        guard !isTornDown, tip != ownTip else { return }
        ownTip = tip
        placePins()
    }

    /// The card again, as the last layout had it (its content grew).
    func relayoutCard() { layoutCard() }

    /// The open card's last measured natural height, and for which card and width: `follow` (each
    /// frame of a zoom or pan) reuses it; every other layout measures again.
    private weak var measuredCard: UIView?
    private var measuredWidth: CGFloat = -1
    private var measuredHeight: CGFloat = 0

    private func naturalHeight(of card: SampleThreadCardView, width: CGFloat, remeasure: Bool) -> CGFloat {
        if !remeasure, measuredCard === card, measuredWidth == width { return measuredHeight }
        let height = card.height(forWidth: width)
        measuredCard = card
        measuredWidth = width
        measuredHeight = height
        return height
    }

    private func layoutCard(remeasure: Bool = true) {
        guard let popover = cardPopover, let card = cardView, let scroll = cardScroll, let target = cardTarget() else {
            callout.isHidden = true
            return
        }
        let bounds = lastBounds
        let across = ThreadCardFrame.horizontal(containerMinX: bounds.minX, containerWidth: bounds.width,
                                                pinMidX: target.midX)
        let width = across.width
        let natural = naturalHeight(of: card, width: width, remeasure: remeasure)
        // No arrow: the card sits `cardGap` from the pin.
        let arrow: CGFloat = 0
        let gap = Self.cardGap
        // The callout takes its place beside the card, on the side away from the pin.
        let showsCallout = openCard == .own && card.model.showsReply
        let calloutSize = callout.sizeThatFits(CGSize(width: max(0, width), height: .greatestFiniteMagnitude))
        let calloutSpace = showsCallout ? calloutSize.height + SamplePillView.calloutGap : 0
        let topLimit = lastTopLimit
        let bottomLimit = lastBottomLimit
        let below = bottomLimit - (target.maxY + gap)
        let above = (target.minY - gap) - topLimit
        let wanted = max(60, natural.isFinite ? natural : 60) + arrow
        let pointsUp = wanted + calloutSpace <= below || below >= above
        let height = min(wanted, max(arrow + 60, (pointsUp ? below : above) - calloutSpace))
        let y = pointsUp ? target.maxY + gap : target.minY - gap - height
        popover.frame = CGRect(x: across.x.rounded(), y: y.rounded(), width: width, height: height.rounded())
        popover.pointsUp = pointsUp
        popover.arrowX = target.midX - popover.frame.minX
        popover.layoutIfNeeded()
        scroll.frame = popover.content.bounds
        card.frame = CGRect(x: 0, y: 0, width: width, height: max(natural, scroll.bounds.height))
        scroll.contentSize = CGSize(width: width, height: natural)
        callout.isHidden = !showsCallout
        if showsCallout {
            let calloutY = pointsUp ? popover.frame.maxY + SamplePillView.calloutGap
                : popover.frame.minY - SamplePillView.calloutGap - calloutSize.height
            callout.frame = CGRect(x: (popover.frame.midX - calloutSize.width / 2).rounded(), y: calloutY.rounded(),
                                   width: calloutSize.width, height: calloutSize.height)
        }
    }

    /// What the card points at, in the overlay: the sample's disc, or the person's own pin.
    private func cardTarget() -> CGRect? {
        let center: CGPoint
        switch openCard {
        case .sample(let number)?:
            guard let view = pinViews.first(where: { $0.sample.number == number }) else { return nil }
            center = view.pinCenter
        case .own?:
            guard let ownPin, ownPin.superview != nil else { return nil }
            center = point(ownPin.position)
        case nil:
            return nil
        }
        // The sample's disc and the person's own pin are both 28 pt.
        let side = SamplePinView.diameter
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    // MARK: Visibility

    /// Hidden while pin mode isn't on the screenshot (text-only).
    func setSuppressed(_ suppressed: Bool) {
        guard suppressed != isSuppressed else { return }
        isSuppressed = suppressed
        if suppressed { closeCard() }
        applyVisibility()
    }

    /// A comment is being written (the dock is up, or its pin waits to drop again): the sample pins
    /// stay where they are, as the design draws them, but take no taps (a tap moves the person's
    /// pin) and VoiceOver skips them; the label goes behind the comment field, an open card closes
    /// (the reply waits for nobody), and a sample pin over the person's own pin steps aside. As
    /// Android's `setComposing`.
    func setComposing(_ composing: Bool) {
        guard !isTornDown, composing != isComposing else { return }
        isComposing = composing
        if composing { closeCard() }
        for view in pinViews {
            view.isUserInteractionEnabled = !composing
            view.isAccessibilityElement = !composing
            // Not their number or tag either.
            view.accessibilityElementsHidden = composing
            // A fade from a finger down while writing never stays on the pins, nor one from before
            // on the label.
            view.alpha = 1
        }
        label.alpha = composing ? 1 : controlsAlpha
        applyVisibility()
        placePins()
    }

    /// Stepped aside while the drawing tools are open.
    func setSteppedAside(_ aside: Bool) {
        guard aside != isSteppedAside else { return }
        isSteppedAside = aside
        if aside { closeCard() }
        applyVisibility()
    }

    /// The controls' fade while a finger is down on the screenshot: the label; while a comment is
    /// written, the sample pins instead (the person is dragging their own pin), as Android fades them.
    func setControlsAlpha(_ alpha: CGFloat) {
        controlsAlpha = alpha
        if isComposing {
            pinViews.forEach { $0.alpha = alpha }
        } else {
            label.alpha = alpha
        }
    }

    private func applyVisibility() {
        let hidden = isSuppressed || isSteppedAside
        layer.isHidden = hidden
        label.isHidden = isComposing
    }

    // MARK: Taps

    @objc private func pinTapped(_ sender: SamplePinView) {
        PintivFailSafe.run(.pins) {
            guard !isTornDown, !isComposing else { return }
            if openCard == .sample(sender.sample.number) {
                closeCard()
            } else {
                openSample(sender.sample.number)
            }
        }
    }

    /// Opens sample `number`'s thread (1 to 3).
    @_optimize(size)
    func openSample(_ number: Int) {
        guard !isTornDown, let sample = SandboxSamples.all.first(where: { $0.number == number }) else { return }
        closeCard()
        let model = SampleThreadModel(kind: .sample(sample), appName: context.appName)
        showCard(model, as: .sample(number))
        pinViews.forEach { $0.isOpen = $0.sample.number == number }
        SandboxSamplesEvents.emit(.opened(number))
    }

    /// A tap on the screenshot: an open card closes (and the tap drops nothing).
    func handleCanvasTap() -> Bool {
        guard isCardOpen else { return false }
        closeCard()
        return true
    }

    /// A fresh config's Branding while the samples show: the pins and the callout take the new
    /// colors at once, and an open card is made again in them, in place (its reply goes on).
    func apply(theme: PintivTheme) {
        self.theme = theme
        pinViews.forEach { $0.apply(theme: theme) }
        SamplePillView.applyCalloutColors(callout, theme: theme)
        guard let model = cardModel, let card = openCard, let popover = cardPopover else { return }
        let offset = cardScroll?.contentOffset
        // VoiceOver's focus was in the card: it goes to the new card, not somewhere else.
        let hadFocus = UIAccessibility.isVoiceOverRunning
            && (UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView)?.isDescendant(of: popover) == true
        popover.removeFromSuperview()
        showCard(model, as: card, announce: false)
        if let offset, let scroll = cardScroll {
            let maxY = max(0, scroll.contentSize.height - scroll.bounds.height)
            scroll.contentOffset = CGPoint(x: 0, y: min(max(0, offset.y), maxY))
        }
        if hadFocus, let fresh = cardPopover { UIAccessibility.post(notification: .layoutChanged, argument: fresh) }
    }

    @_optimize(size)
    private func showCard(_ model: SampleThreadModel, as card: OpenCard, announce: Bool = true) {
        guard let overlay else { return }
        let view = SampleThreadCardView(model: model, theme: theme)
        view.onClose = { [weak self] in self?.closeCard() }
        model.onChange = { [weak self, weak view] in
            view?.refresh(animated: true)
            self?.layoutCard()
        }
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.addSubview(view)
        let popover = PinThreadPopoverView(theme: theme)
        popover.showsArrow = false
        popover.accessibilityIdentifier = card == .own ? "pintiv.ownSampleThread" : "pintiv.sampleThread"
        popover.onEscape = { [weak self] in self?.closeCard() }
        popover.content.addSubview(scroll)
        layer.insertSubview(popover, belowSubview: callout)
        cardModel = model
        cardView = view
        cardScroll = scroll
        cardPopover = popover
        openCard = card
        layoutCard()
        guard announce else { return }
        overlay.sampleCardDidToggle()
        UIAccessibility.post(notification: .layoutChanged, argument: popover)
    }

    /// Closes the card. The person's own card closing before its reply showed drops the reply.
    @_optimize(size)
    func closeCard() {
        guard let popover = cardPopover else { return }
        if openCard == .own, !replyShown { cancelReply() }
        popover.removeFromSuperview()
        callout.isHidden = true
        cardPopover = nil
        cardView = nil
        cardScroll = nil
        cardModel?.onChange = nil
        cardModel = nil
        openCard = nil
        pinViews.forEach { $0.isOpen = false }
        overlay?.sampleCardDidToggle()
    }

    // MARK: After Send

    /// The person's comment went (its pin is `pin`): "Your feedback" opens on it, the 🔥 lands
    /// after `fireDelay` and the sample reply follows after `replyDelay`. On screen only; once per
    /// pin mode (until the reply has shown). `comment` is shown on this card and kept nowhere else.
    @_optimize(size)
    func commentSent(pin: SentPinView, comment: String) {
        guard !isTornDown, !replyShown, replyTask == nil else { return }
        closeCard()
        ownPin = pin
        ownLanded = false
        ownComment = SandboxSamples.shownComment(comment)
        let model = SampleThreadModel(kind: .own(comment: ownComment), appName: context.appName)
        showCard(model, as: .own)
        let clock = context.clock
        replyTask = Task { @MainActor [weak self, weak model] in
            do {
                try await clock.sleep(seconds: SandboxSamples.fireDelay)
                guard let self, !self.isTornDown, let model, self.cardModel === model else { return }
                model.landFire()
                try await clock.sleep(seconds: SandboxSamples.replyDelay)
                guard !self.isTornDown, self.cardModel === model else { return }
                model.showReply()
                self.replyShown = true
                self.replyTask = nil
                SandboxSamplesEvents.emit(.replyShown)
                PintivAccessibility.announce(SandboxSamples.replyTeamName(appName: model.appName) + ": "
                    + SandboxSamplesStrings.sampleReply + " " + SandboxSamplesStrings.callout)
                self.overlay?.view.setNeedsLayout()
            } catch {
                // Cancelled (Undo, the card closed, pin mode ended): nothing more shows.
            }
        }
    }

    /// Whether a tap on `pin` shows the "Your feedback" card: it's the one the card is for, until it lands.
    func showsOwnBox(for pin: SentPinView) -> Bool {
        !isTornDown && ownPin === pin && !ownLanded
    }

    /// A tap on the person's own sent pin before it lands: the card closes, or shows again (with the
    /// 🔥 and the sample reply once they showed).
    @_optimize(size)
    func toggleOwnBox() {
        guard !isTornDown, ownPin != nil else { return }
        if openCard == .own {
            closeCard()
            return
        }
        closeCard()
        let model = SampleThreadModel(kind: .own(comment: ownComment), appName: context.appName)
        if replyShown {
            model.landFire()
            model.showReply()
        }
        showCard(model, as: .own)
    }

    /// The person's own sent pin landed: the card goes, and a tap on the pin opens its real thread.
    /// While its 🔥 and sample reply are still on their way, the card stays for them (only the next
    /// tap on the pin opens the real thread).
    func ownPinLanded(_ pin: SentPinView) {
        guard ownPin === pin else { return }
        ownLanded = true
        if openCard == .own, replyTask == nil { closeCard() }
    }

    /// The person's own sent pin was deleted: its card and the timed 🔥 and reply go.
    func ownPinGone(_ pin: SentPinView) {
        guard ownPin === pin else { return }
        if openCard == .own { closeCard() }
        cancelReply()
        ownPin = nil
    }

    /// Undo: the comment came back, so its card and the timed 🔥 and reply go (they start again
    /// on the next Send).
    func commentUndone() {
        if openCard == .own { closeCard() }
        cancelReply()
        // The comment the reply landed on came back: the next Send gets its 🔥 and reply again.
        replyShown = false
        ownPin = nil
    }

    private func cancelReply() {
        replyTask?.cancel()
        replyTask = nil
    }

    /// Pin mode ended: everything goes, at once.
    func tearDown() {
        guard !isTornDown else { return }
        cancelReply()
        closeCard()
        isTornDown = true
        layer.removeFromSuperview()
    }
}
