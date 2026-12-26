import UIKit

/// The words of "Discard your comment?". English only for now.
enum DiscardPromptStrings {
    static let title = "Discard your comment?"
    static let keep = "Keep it"
    static let discard = "Discard"
    static let keepHint = "Keeps the comment. Tap where to pin it."
    static let discardHint = "Removes the pin and the comment."
    /// The comment, quoted.
    static func quote(_ comment: String) -> String { "\u{201C}\(comment)\u{201D}" }
}

/// "Discard your comment?" after the comment sheet was swiped down with something in it, as the
/// approved design draws it: the screen dimmed, a 300 pt card (corner 20) with the title, the
/// comment quoted on 2 lines at most, Keep it (filled) and Discard (red on a tonal button). Nothing
/// else on the screen takes a touch until it's answered; VoiceOver reads it as an alert, starting
/// on Keep it, and VoiceOver's escape keeps the comment. Taller than the screen (the largest text
/// sizes), the card's content scrolls.
final class DiscardPromptView: UIView {
    let card = UIView()
    /// The card's content, scrolling when the card is capped at the screen's height.
    let content = UIScrollView()
    let titleLabel = UILabel()
    let quoteLabel = UILabel()
    let keepButton = UIButton(type: .custom)
    let discardButton = UIButton(type: .custom)
    var onKeep: (() -> Void)?
    var onDiscard: (() -> Void)?

    static let cardWidth: CGFloat = 300
    static let cardCorner: CGFloat = 20
    static let cardPadding = UIEdgeInsets(top: 24, left: 20, bottom: 16, right: 20)
    static let buttonHeight: CGFloat = 48
    static let buttonCorner: CGFloat = 14
    /// How far below the screen's middle the card's middle sits, as drawn.
    static let centerOffset: CGFloat = 40

    /// The design's colors, light and dark.
    static let dim = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.48)
            : PintivTheme.rgb(0x040838).withAlphaComponent(0.32)
    }
    static let cardFill = PintivTheme.dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let titleColor = PintivTheme.dynamic(light: 0x040838, dark: 0xFFFFFF)
    static let quoteColor = PintivTheme.dynamic(light: 0x5B5F73, dark: 0x9EA1AD)
    static let discardFill = PintivTheme.dynamic(light: 0xF4F5F9, dark: 0x2C2C2E)
    static let discardText = PintivTheme.rgb(0xE5353D)

    init(theme: PintivTheme, comment: String) {
        super.init(frame: .zero)
        let palette = DockPalette(theme: theme)
        backgroundColor = Self.dim
        accessibilityIdentifier = "pintiv.discardPrompt"
        // VoiceOver stays inside it until it's answered.
        accessibilityViewIsModal = true

        card.backgroundColor = Self.cardFill
        card.layer.cornerRadius = Self.cardCorner
        card.layer.cornerCurve = .continuous
        card.layer.shadowColor = PintivTheme.rgb(0x040838).cgColor
        card.layer.shadowOpacity = 0.18
        card.layer.shadowRadius = 16
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        // Read as one alert: its title and the quote, then its buttons.
        card.accessibilityContainerType = .semanticGroup
        card.accessibilityLabel = comment.isEmpty ? DiscardPromptStrings.title
            : "\(DiscardPromptStrings.title) \(DiscardPromptStrings.quote(comment))"
        addSubview(card)

        titleLabel.text = DiscardPromptStrings.title
        titleLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
        titleLabel.textColor = Self.titleColor
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "pintiv.discardPrompt.title"

        quoteLabel.text = comment.isEmpty ? nil : DiscardPromptStrings.quote(comment)
        quoteLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14))
        quoteLabel.textColor = Self.quoteColor
        quoteLabel.textAlignment = .center
        quoteLabel.numberOfLines = 2
        quoteLabel.lineBreakMode = .byTruncatingTail
        quoteLabel.adjustsFontForContentSizeCategory = true
        quoteLabel.isHidden = comment.isEmpty
        quoteLabel.accessibilityIdentifier = "pintiv.discardPrompt.quote"

        configure(keepButton, title: DiscardPromptStrings.keep, fill: palette.send, text: palette.sendIcon,
                  hint: DiscardPromptStrings.keepHint, identifier: "pintiv.discardPrompt.keep")
        configure(discardButton, title: DiscardPromptStrings.discard, fill: Self.discardFill, text: Self.discardText,
                  hint: DiscardPromptStrings.discardHint, identifier: "pintiv.discardPrompt.discard")
        // Keep it on the card: the ink edge where the accent has under 3:1 there (`AccentButtonEdge`).
        AccentButtonEdge.attach(to: keepButton, fill: palette.send, surface: Self.cardFill)
        keepButton.addTarget(self, action: #selector(keepTapped), for: .touchUpInside)
        discardButton.addTarget(self, action: #selector(discardTapped), for: .touchUpInside)
        content.showsHorizontalScrollIndicator = false
        content.alwaysBounceVertical = false
        content.backgroundColor = .clear
        card.addSubview(content)
        [titleLabel, quoteLabel, keepButton, discardButton].forEach(content.addSubview)
        card.accessibilityElements = [titleLabel, quoteLabel, keepButton, discardButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// A fresh config's Branding while it asks: Keep it takes the new accent (the rest is the
    /// design's own colors).
    func apply(theme: PintivTheme) {
        let palette = DockPalette(theme: theme)
        keepButton.backgroundColor = palette.send
        keepButton.setTitleColor(palette.sendIcon, for: .normal)
        keepButton.setTitleColor(palette.sendIcon.withAlphaComponent(0.7), for: .highlighted)
        AccentButtonEdge.attach(to: keepButton, fill: palette.send, surface: Self.cardFill)
    }

    private func configure(_ button: UIButton, title: String, fill: UIColor, text: UIColor, hint: String,
                           identifier: String) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(text, for: .normal)
        button.setTitleColor(text.withAlphaComponent(0.7), for: .highlighted)
        button.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.backgroundColor = fill
        button.layer.cornerRadius = Self.buttonCorner
        button.layer.cornerCurve = .continuous
        button.accessibilityHint = hint
        button.accessibilityIdentifier = identifier
    }

    @objc private func keepTapped() { onKeep?() }
    @objc private func discardTapped() { onDiscard?() }

    /// VoiceOver's escape (the two-finger scrub) keeps the comment.
    override func accessibilityPerformEscape() -> Bool {
        onKeep?()
        return true
    }

    /// The card's frame in a `bounds`-sized prompt, inside `safe`.
    func cardFrame(in bounds: CGRect, safe: CGRect) -> CGRect {
        let width = min(Self.cardWidth, max(0, bounds.width - 48))
        let inner = width - Self.cardPadding.left - Self.cardPadding.right
        // At most the safe area's height (less 8 pt each side): the content scrolls past that.
        let natural = Self.cardPadding.top + contentHeight(width: inner) + Self.cardPadding.bottom
        let height = max(0, min(natural, safe.height - 16))
        let wanted = bounds.midY + Self.centerOffset - height / 2
        let y = max(safe.minY + 8, min(wanted, safe.maxY - 8 - height))
        return CGRect(x: ((bounds.width - width) / 2).rounded(), y: y.rounded(), width: width, height: height)
    }

    /// Title, 6, quote, 20, Keep it, 8, Discard (no quote: title, 20, the buttons).
    private func contentHeight(width: CGFloat) -> CGFloat {
        let fit = CGSize(width: width, height: .greatestFiniteMagnitude)
        var height = ceil(titleLabel.sizeThatFits(fit).height)
        if !quoteLabel.isHidden { height += 6 + ceil(quoteLabel.sizeThatFits(fit).height) }
        height += 20 + buttonHeight(keepButton, width: width) + 8 + buttonHeight(discardButton, width: width)
        return height
    }

    private func buttonHeight(_ button: UIButton, width: CGFloat) -> CGFloat {
        let text = button.titleLabel?.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude)).height ?? 0
        return max(Self.buttonHeight, ceil(text) + 20)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        card.frame = cardFrame(in: bounds, safe: safe)
        card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: Self.cardCorner).cgPath
        content.frame = card.bounds
        let width = max(0, card.bounds.width - Self.cardPadding.left - Self.cardPadding.right)
        let fit = CGSize(width: width, height: .greatestFiniteMagnitude)
        var y = Self.cardPadding.top
        let title = ceil(titleLabel.sizeThatFits(fit).height)
        titleLabel.frame = CGRect(x: Self.cardPadding.left, y: y, width: width, height: title)
        y += title
        if !quoteLabel.isHidden {
            y += 6
            let quote = ceil(quoteLabel.sizeThatFits(fit).height)
            quoteLabel.frame = CGRect(x: Self.cardPadding.left, y: y, width: width, height: quote)
            y += quote
        }
        y += 20
        let keep = buttonHeight(keepButton, width: width)
        keepButton.frame = CGRect(x: Self.cardPadding.left, y: y, width: width, height: keep)
        y += keep + 8
        discardButton.frame = CGRect(x: Self.cardPadding.left, y: y, width: width,
                                     height: buttonHeight(discardButton, width: width))
        content.contentSize = CGSize(width: card.bounds.width, height: discardButton.frame.maxY + Self.cardPadding.bottom)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }
}
