import UIKit

// Comments on the whole screen. Pin mode shows "Comment on the whole
// screen" at the bottom (VoiceOver reads it first: it is the way in for people who can't tap a
// spot). It opens the comment field with no pin, a dashed outline around the screen and a "Whole
// screen" chip at the top; the comment is sent as `meta.target: screen` with no annotation. A pin
// dropped meanwhile makes it a pinned comment again. All of it is in pintiv's overlay window,
// excluded from capture: never in the screenshot that is sent.

enum WholeScreenStrings {
    static let pill = "Comment on the whole screen"
    static let pillHint = "Opens the comment field without a pin."
    static let chip = "Whole screen"
}

/// "Comment on the whole screen": a navy pill with a small square at its left, white text and a
/// soft shadow, at the bottom of pin mode.
final class WholeScreenPillView: UIControl {
    let label = UILabel()
    let icon = UIImageView()
    var onActivate: (() -> Void)?

    /// The design: 18 pt sides, 12 pt top and bottom, 6 pt between the square and the text.
    static let padding = UIEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
    static let gap: CGFloat = 6
    static let iconSide: CGFloat = 11
    /// The design's navy (`#040838`) and white; in dark mode `#2C2C2E`, white text and a
    /// 1 pt edge of 14% white, so it stays apart from a dark app.
    static let fill = PintivTheme.dynamic(light: 0x040838, dark: 0x2C2C2E)
    static let text = PintivTheme.dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let edge = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : .clear
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.fill
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Self.edge.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = PintivTheme.rgb(0x040838).cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 6)
        label.text = WholeScreenStrings.pill
        label.textColor = Self.text
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        icon.image = UIImage(systemName: "square",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: Self.iconSide, weight: .semibold))
        icon.tintColor = Self.text
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = WholeScreenStrings.pill
        accessibilityHint = WholeScreenStrings.pillHint
        accessibilityIdentifier = "pintiv.wholeScreen.pill"
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped() { PintivFailSafe.run(.sheet) { onActivate?() } }

    override func accessibilityActivate() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            onActivate?()
            return true
        }
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.8 : 1 }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let padding = Self.padding
        let available = max(0, size.width - padding.left - padding.right - Self.iconSide - Self.gap)
        let text = label.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        let width = ceil(text.width) + Self.iconSide + Self.gap + padding.left + padding.right
        return CGSize(width: min(size.width, width), height: max(44, ceil(text.height) + padding.top + padding.bottom))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height / 2, 24)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        let padding = Self.padding
        let available = max(0, bounds.width - padding.left - padding.right - Self.iconSide - Self.gap)
        let text = label.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        let textWidth = min(available, ceil(text.width))
        let start = (bounds.width - (Self.iconSide + Self.gap + textWidth)) / 2
        icon.frame = CGRect(x: start, y: (bounds.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
        label.frame = CGRect(x: icon.frame.maxX + Self.gap, y: padding.top, width: textWidth,
                             height: max(0, bounds.height - padding.top - padding.bottom))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = Self.edge.resolvedColor(with: traitCollection).cgColor
        superview?.setNeedsLayout()
    }
}

/// The dashed brand outline around the screen while a comment is about the whole screen: 2 pt,
/// dashes of 6 and 4, 6 pt inside the screen's edges, rounded with the screen's corners.
final class WholeScreenOutlineView: UIView {
    static let inset: CGFloat = 6
    static let lineWidth: CGFloat = 2
    static let dashes: [NSNumber] = [6, 4]

    private let line = CAShapeLayer()
    private var color: UIColor
    /// The screen's corner radii (the overlay's border has them).
    var cornerRadii = CornerRadii(0) {
        didSet { if cornerRadii != oldValue { setNeedsLayout() } }
    }

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityIdentifier = "pintiv.wholeScreen.outline"
        backgroundColor = .clear
        line.fillColor = UIColor.clear.cgColor
        line.lineWidth = Self.lineWidth
        line.lineDashPattern = Self.dashes
        layer.addSublayer(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = bounds
        line.path = Self.path(in: bounds, radii: cornerRadii)
        line.strokeColor = color.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    /// A new brand color (a fresh config's Branding).
    func setColor(_ color: UIColor) {
        self.color = color
        line.strokeColor = color.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }

    /// The outline: `bounds` less `inset`, each corner rounded with the screen's own radius (as the
    /// design draws it), at most half the rectangle's shorter side.
    static func path(in bounds: CGRect, radii: CornerRadii) -> CGPath {
        let rect = bounds.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return CGMutablePath() }
        let limit = min(rect.width, rect.height) / 2
        func radius(_ corner: CGFloat) -> CGFloat { corner.isFinite ? min(max(0, corner), limit) : 0 }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + radius(radii.topLeft), y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY),
                    radius: radius(radii.topRight))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY),
                    radius: radius(radii.bottomRight))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY),
                    radius: radius(radii.bottomLeft))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY),
                    radius: radius(radii.topLeft))
        path.closeSubpath()
        return path
    }
}

/// "Whole screen" at the top center: a light capsule with a brand edge and brand text; in dark mode
/// a `#2A2456` capsule with a dashed `#9588FF` edge and `#BDB4FF` text.
final class WholeScreenChipView: UIView {
    let label = UILabel()
    private var theme: PintivTheme
    /// The dark mode's dashed edge (hidden in light mode, where the layer's own border draws it).
    let dashedEdge = CAShapeLayer()
    /// The design: 10 pt sides, 5 pt top and bottom, a 1 pt edge.
    static let padding = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
    static let fill = PintivTheme.dynamic(light: 0xF4F2FF, dark: 0x2A2456)
    static let darkEdge = PintivTheme.rgb(0x9588FF)
    static let darkText = PintivTheme.rgb(0xBDB4FF)
    /// The dark edge's dashes: shorter than the screen outline's, for a small capsule.
    static let dashes: [NSNumber] = [4, 3]

    init(theme: PintivTheme) {
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = Self.fill
        layer.borderWidth = 1
        dashedEdge.fillColor = nil
        dashedEdge.lineWidth = 1
        dashedEdge.lineDashPattern = Self.dashes
        layer.addSublayer(dashedEdge)
        label.text = WholeScreenStrings.chip
        label.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        // The strip's small text stops growing at xLarge, as × and the filter's.
        maximumContentSizeCategory = OverlayViewController.compactMaximumSize
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = WholeScreenStrings.chip
        accessibilityIdentifier = "pintiv.wholeScreen.chip"
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let padding = Self.padding
        let text = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        let height = max(28, ceil(text.height) + padding.top + padding.bottom + 2)
        return CGSize(width: min(size.width, ceil(text.width) + padding.left + padding.right + 2), height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        label.frame = bounds.inset(by: Self.padding)
        let edge = bounds.insetBy(dx: 0.5, dy: 0.5)
        dashedEdge.frame = bounds
        dashedEdge.path = UIBezierPath(roundedRect: edge, cornerRadius: edge.height / 2).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
        superview?.setNeedsLayout()
    }

    /// A fresh config's Branding.
    func apply(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        layer.borderColor = dark ? UIColor.clear.cgColor : theme.primary.resolvedColor(with: traitCollection).cgColor
        dashedEdge.isHidden = !dark
        dashedEdge.strokeColor = Self.darkEdge.cgColor
        label.textColor = dark ? Self.darkText : theme.accentText
    }
}

/// Where the whole-screen chrome goes: pure, so the rules are tested without windows.
enum WholeScreenLayout {
    /// The pill's bottom above the safe area's (the design: 10 pt above the home indicator's band),
    /// and at least this far from the screen's bottom edge without one.
    static let safeMargin: CGFloat = 10
    static let edgeMargin: CGFloat = 16
    /// Space kept above other bottom chrome (the stepper, a toast, App Review's tip).
    static let chromeGap: CGFloat = 8

    /// The pill: centered, `size` (already fitted to the width), on the bottom, above every frame
    /// in `chrome` that reaches its band.
    static func pillFrame(size: CGSize, bounds: CGRect, safe: CGRect, chrome: [CGRect]) -> CGRect {
        var bottom = min(safe.maxY - safeMargin, bounds.maxY - edgeMargin)
        let x = (bounds.midX - size.width / 2).rounded()
        // Lowest first, so the pill climbs over each in turn.
        let valid = chrome.filter { !$0.isEmpty && $0.minY.isFinite && $0.maxY.isFinite }
        for frame in valid.sorted(by: { $0.minY > $1.minY }) {
            let overlapsSideways = frame.maxX > x && frame.minX < x + size.width
            let overlapsBand = frame.minY < bottom + chromeGap && frame.maxY > bottom - size.height - chromeGap
            if overlapsSideways, overlapsBand { bottom = frame.minY - chromeGap }
        }
        return CGRect(x: x, y: (bottom - size.height).rounded(), width: size.width, height: size.height)
    }

    /// The chip: centered at the top, on ×'s row where it fits between × and the filter button
    /// and clear of the camera cutout (`keepOut`); otherwise just under them.
    static func chipFrame(size: CGSize, bounds: CGRect, close: CGRect, filter: CGRect?, keepOut: CGRect?) -> CGRect {
        let x = (bounds.midX - size.width / 2).rounded()
        var frame = CGRect(x: x, y: (close.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        let blockers = [close.insetBy(dx: -4, dy: 0), filter?.insetBy(dx: -4, dy: 0), keepOut].compactMap { $0 }
        if blockers.contains(where: { $0.intersects(frame) }) {
            let below = max(close.maxY, filter?.maxY ?? 0, keepOut?.maxY ?? 0)
            frame.origin.y = (below + 8).rounded()
        }
        return frame
    }
}
