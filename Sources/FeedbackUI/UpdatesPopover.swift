import UIKit

/// The Updates popover, above the dock, pointing down at the Updates switch: "Updates go to
/// <email>" / "From your <app> account. Tap to turn off." for a person the app identified whose
/// update emails its identity covers. A tap anywhere on it turns updates off for this feedback,
/// and a tap again turns them back on. pintiv's dark tip bubble; memory only (the email is the
/// person's own, shown to them alone, never logged).
final class UpdatesPopoverView: UIControl {
    static let pointerHeight: CGFloat = 8
    static let pointerHalfWidth: CGFloat = 7
    static let cornerRadius: CGFloat = 12
    static let padding = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    static let lineGap: CGFloat = 4
    /// The design's width; narrower screens take what they have less the margins.
    static let preferredWidth: CGFloat = 300
    static let margin: CGFloat = 12

    let titleLabel = UILabel()
    let detailLabel = UILabel()
    private let bubble = UIView()
    private let pointer = CAShapeLayer()
    private let theme: PintivTheme
    /// The pointer's center, in the view's own x.
    var pointerCenterX: CGFloat = 0 { didSet { setNeedsLayout() } }
    var onTap: (() -> Void)?

    init(theme: PintivTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = .clear
        bubble.layer.cornerRadius = Self.cornerRadius
        bubble.layer.cornerCurve = .continuous
        bubble.isUserInteractionEnabled = false
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = 0.18
        bubble.layer.shadowRadius = 8
        bubble.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(bubble)
        layer.addSublayer(pointer)
        for label in [titleLabel, detailLabel] {
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.adjustsFontForContentSizeCategory = true
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            addSubview(label)
        }
        // 13 pt medium and 12 pt regular, as the design, scaled with Dynamic Type (capped).
        titleLabel.font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .systemFont(ofSize: 13, weight: .medium), maximumPointSize: 22)
        detailLabel.font = UIFontMetrics(forTextStyle: .caption1)
            .scaledFont(for: .systemFont(ofSize: 12, weight: .regular), maximumPointSize: 20)
        titleLabel.accessibilityIdentifier = "pintiv.updatesPopover.title"
        detailLabel.accessibilityIdentifier = "pintiv.updatesPopover.detail"
        applyColors()
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = DockStrings.updatesPopoverHint
        accessibilityIdentifier = "pintiv.updatesPopover"
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(title: String, detail: String) {
        titleLabel.text = title
        detailLabel.text = detail
        accessibilityLabel = title + ". " + detail
        setNeedsLayout()
    }

    @objc private func tapped() { PintivFailSafe.run(.sheet) { onTap?() } }

    /// VoiceOver's double tap: the same as a tap.
    override func accessibilityActivate() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            onTap?()
            return true
        }
    }

    override var isHighlighted: Bool {
        didSet { bubble.alpha = isHighlighted ? 0.85 : 1 }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    private func applyColors() {
        let resolved = theme.inverseSurface.resolvedColor(with: traitCollection)
        bubble.backgroundColor = resolved
        pointer.fillColor = resolved.cgColor
        titleLabel.textColor = theme.onInverseSurface
        detailLabel.textColor = theme.onInverseSurface.withAlphaComponent(0.78)
    }

    /// The size for `maxWidth` (the bubble and its pointer under it).
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = min(size.width, Self.preferredWidth)
        let textWidth = max(40, width - Self.padding.left - Self.padding.right)
        let title = titleLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        let detail = detailLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        let textHeight = ceil(title.height) + Self.lineGap + ceil(detail.height)
        let contentWidth = ceil(max(title.width, detail.width)) + Self.padding.left + Self.padding.right
        return CGSize(width: min(width, max(120, contentWidth)),
                      height: Self.padding.top + textHeight + Self.padding.bottom + Self.pointerHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bubbleFrame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Self.pointerHeight))
        bubble.frame = bubbleFrame
        bubble.layer.shadowPath = UIBezierPath(roundedRect: bubble.bounds, cornerRadius: Self.cornerRadius).cgPath
        let textWidth = max(0, bounds.width - Self.padding.left - Self.padding.right)
        let title = titleLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        titleLabel.frame = CGRect(x: Self.padding.left, y: Self.padding.top, width: textWidth, height: ceil(title.height))
        let detail = detailLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        detailLabel.frame = CGRect(x: Self.padding.left, y: titleLabel.frame.maxY + Self.lineGap, width: textWidth,
                                   height: ceil(detail.height))
        let inset = Self.cornerRadius + Self.pointerHalfWidth
        let x = UpdatesPopoverLayout.clamp(pointerCenterX, min: inset, max: bounds.width - inset)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: x - Self.pointerHalfWidth, y: bubbleFrame.maxY))
        path.addLine(to: CGPoint(x: x, y: bubbleFrame.maxY + Self.pointerHeight))
        path.addLine(to: CGPoint(x: x + Self.pointerHalfWidth, y: bubbleFrame.maxY))
        path.close()
        pointer.path = path.cgPath
    }
}

/// Where the popover goes: above the sheet, its pointer over the Updates switch, kept inside the
/// screen's margins. Pure, for the tests.
enum UpdatesPopoverLayout {
    /// The gap between the pointer's tip and the sheet's top.
    static let gap: CGFloat = 2

    /// The popover's frame, and its pointer's x in the popover's own coordinates.
    /// - Parameters:
    ///   - chipMidX: the Updates switch's center, in the overlay's x (nil: the sheet's right part).
    ///   - size: the popover's size (`sizeThatFits`).
    ///   - bounds: the overlay's bounds; `safe`: its safe area.
    ///   - sheetTop: the sheet's top, in the overlay's y.
    static func placement(chipMidX: CGFloat?, size: CGSize, bounds: CGRect, safe: CGRect,
                          sheetTop: CGFloat) -> (frame: CGRect, pointerX: CGFloat) {
        let margin = UpdatesPopoverView.margin
        let left = max(bounds.minX, safe.minX) + margin
        let right = min(bounds.maxX, safe.maxX) - margin
        let target = chipMidX ?? (right - size.width / 4)
        let width = min(size.width, max(0, right - left))
        let x = clamp((target - width / 2).rounded(), min: left, max: max(left, right - width))
        let y = (sheetTop - gap - size.height).rounded()
        let frame = CGRect(x: x, y: y, width: width, height: size.height)
        return (frame, target - frame.minX)
    }

    static func clamp(_ value: CGFloat, min low: CGFloat, max high: CGFloat) -> CGFloat {
        guard value.isFinite else { return low }
        return Swift.min(Swift.max(value, low), Swift.max(low, high))
    }
}

/// Lets a tap recognizer watch taps alongside the views' own (it never takes them).
final class SimultaneousGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = SimultaneousGestureDelegate()

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
