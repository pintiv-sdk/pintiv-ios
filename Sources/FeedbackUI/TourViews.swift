import UIKit

// The intro tour's bubbles (the where-to-find tips and the three step tips): the dark tour tip
// (12 pt corners, 12/14/10/14 padding, 14 pt medium text on a 20 pt line), and under the text one
// footer row: the step dots (step tips only, 1 to 3 of 3) at its leading edge and the action
// ("Got it" or "Skip tips") at its trailing edge. A 14 × 8 pointer aims at what the tip is about.
// Only the action takes touches: a tap anywhere else on the bubble reaches what is under it. The
// anchored where-to-find tip also dims the app (black, 45%) around the anchored view, which stays
// lit inside a 2 pt accent outline (pintiv blue, or Branding's accent).

/// One tour tip's bubble.
final class TourTipView: UIView {
    static let pointerHeight: CGFloat = 8
    private static let pointerHalfWidth: CGFloat = 7
    private static let cornerRadius: CGFloat = 12
    static let padding = UIEdgeInsets(top: 12, left: 14, bottom: 10, right: 14)
    /// The space between the text and the footer row.
    static let footerGap: CGFloat = 10
    /// The footer row's height (the dots and the action share it).
    static let footerHeight: CGFloat = 20
    /// The text's size and line (scaled with Dynamic Type).
    static let fontSize: CGFloat = 14
    static let lineHeight: CGFloat = 20
    /// The dots: 6 pt, 6 pt apart; the current one opaque, the others at 35%.
    static let dotSize: CGFloat = 6
    static let dotSpacing: CGFloat = 6
    static let stepCount = 3
    /// The design's widths: 280 pt for the after-send tip, else 300 pt; the unanchored
    /// where-to-find tip spans the screen less 16 pt a side.
    static func preferredWidth(for tip: TourTip) -> CGFloat? {
        switch tip {
        case .whereToFindText: return nil
        case .afterSend: return 280
        default: return 300
        }
    }

    /// The step a pin mode tip is (1 to 3 of 3); nil for the where-to-find tips, which have no
    /// dots.
    static func step(for tip: TourTip) -> Int? {
        switch tip {
        case .tap: return 1
        case .adjust: return 2
        case .afterSend: return 3
        default: return nil
        }
    }

    let tip: TourTip
    let label = UILabel()
    let button = UIButton(type: .system)
    /// The step dots (hidden from VoiceOver, which reads "Tip 1 of 3" instead).
    private(set) var dots: [UIView] = []
    private let bubble = UIView()
    private let pointer = CAShapeLayer()
    private var theme: PintivTheme
    private let text: String
    private let buttonTitle: String
    /// Where the pointer points: up (the bubble under its target), down (above it), or none.
    enum Pointer: Equatable { case up, down, none }
    var pointerDirection: Pointer = .none { didSet { setNeedsLayout() } }
    /// The pointer's center, in the view's own x.
    var pointerCenterX: CGFloat = 0 { didSet { setNeedsLayout() } }
    var onButton: (@MainActor () -> Void)?
    /// The theme's accent (the anchored tip's spotlight outline).
    var accent: UIColor { theme.primary }

    /// A fresh config's Branding while the tip shows.
    func apply(theme: PintivTheme) {
        self.theme = theme
        applyStyle()
        setNeedsLayout()
    }


    init(tip: TourTip, message: String, secondLine: String? = nil, button title: String, theme: PintivTheme) {
        self.tip = tip
        self.theme = theme
        self.text = [message, secondLine].compactMap { $0 }.joined(separator: "\n")
        self.buttonTitle = title
        super.init(frame: .zero)
        backgroundColor = .clear
        bubble.layer.cornerRadius = Self.cornerRadius
        bubble.layer.cornerCurve = .continuous
        bubble.isUserInteractionEnabled = false
        addSubview(bubble)
        layer.addSublayer(pointer)
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        addSubview(label)
        if Self.step(for: tip) != nil {
            for _ in 0..<Self.stepCount {
                let dot = UIView()
                dot.isUserInteractionEnabled = false
                dot.isAccessibilityElement = false
                dot.layer.cornerRadius = Self.dotSize / 2
                addSubview(dot)
                dots.append(dot)
            }
        }
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.maximumContentSizeCategory = .accessibilityLarge
        button.accessibilityLabel = title
        button.accessibilityHint = title == TourStrings.skipTips ? TourStrings.skipTipsHint : TourStrings.gotItHint
        button.accessibilityIdentifier = "pintiv.tour.\(tip.rawValue).button"
        button.addTarget(self, action: #selector(buttonTapped), for: .touchUpInside)
        addSubview(button)
        applyStyle()
        // VoiceOver reads the tip as one element ("Tip 1 of 3" as its value), then its button.
        let element = UIAccessibilityElement(accessibilityContainer: self)
        element.accessibilityLabel = [message, secondLine].compactMap { $0 }.joined(separator: " ")
        element.accessibilityValue = Self.step(for: tip).map(TourStrings.stepOf)
        element.accessibilityTraits = .staticText
        element.accessibilityIdentifier = "pintiv.tour.\(tip.rawValue)"
        textElement = element
        accessibilityElements = [element, button]
    }

    private var textElement: UIAccessibilityElement?

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func buttonTapped() { onButton?() }

    /// Only the action takes touches (its frame is at least 44 pt tall).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        !button.isHidden && button.frame.contains(point)
    }

    private var font: UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: Self.fontSize, weight: .medium),
                                                             compatibleWith: traitCollection)
    }

    private var scaledLineHeight: CGFloat {
        UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: Self.lineHeight, compatibleWith: traitCollection)
    }

    /// The footer row's height at the text size in use (20 pt at the default size).
    private var footerRowHeight: CGFloat {
        max(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: Self.footerHeight, compatibleWith: traitCollection),
            ceil(button.titleLabel?.font.lineHeight ?? 0))
    }

    private func textHeight(width: CGFloat) -> CGFloat {
        ceil(label.sizeThatFits(CGSize(width: max(0, width), height: .greatestFiniteMagnitude)).height)
    }

    /// The bubble's size (the pointer not included): the design's width (at most `maxWidth`; the
    /// unanchored tip takes all of it), the text's height, the footer row.
    func bubbleSize(maxWidth: CGFloat) -> CGSize {
        let width = max(0, min(maxWidth, Self.preferredWidth(for: tip) ?? maxWidth))
        let inner = max(0, width - Self.padding.left - Self.padding.right)
        let height = Self.padding.top + textHeight(width: inner) + Self.footerGap + footerRowHeight + Self.padding.bottom
        return CGSize(width: width, height: ceil(height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pointerHeight = pointerDirection == .none ? 0 : Self.pointerHeight
        bubble.frame = CGRect(x: 0, y: pointerDirection == .up ? pointerHeight : 0, width: bounds.width,
                              height: max(0, bounds.height - pointerHeight))
        let inner = bubble.frame.inset(by: Self.padding)
        label.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: textHeight(width: inner.width))
        let rowHeight = footerRowHeight
        let rowY = label.frame.maxY + Self.footerGap
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: inner.minX + CGFloat(index) * (Self.dotSize + Self.dotSpacing),
                               y: rowY + (rowHeight - Self.dotSize) / 2, width: Self.dotSize, height: Self.dotSize)
        }
        // The action, its text on the row's trailing edge; its touch area 44 pt tall and 8 pt wider.
        let title = button.titleLabel?.intrinsicContentSize ?? .zero
        let width = min(inner.width, ceil(title.width)) + 16
        let height = max(44, rowHeight)
        button.frame = CGRect(x: inner.maxX - width + 8, y: rowY + rowHeight / 2 - height / 2, width: width, height: height)
        textElement?.accessibilityFrameInContainerSpace = bubble.frame
        drawPointer()
    }

    private func drawPointer() {
        guard pointerDirection != .none else {
            pointer.path = nil
            return
        }
        let inset = Self.cornerRadius + Self.pointerHalfWidth
        let x = bounds.width > 2 * inset ? min(max(pointerCenterX, inset), bounds.width - inset) : bounds.midX
        let path = CGMutablePath()
        let half = Self.pointerHalfWidth, height = Self.pointerHeight
        if pointerDirection == .up {
            path.move(to: CGPoint(x: x - half, y: height))
            path.addLine(to: CGPoint(x: x + half, y: height))
            path.addLine(to: CGPoint(x: x, y: 0))
        } else {
            let top = bounds.height - height
            path.move(to: CGPoint(x: x - half, y: top))
            path.addLine(to: CGPoint(x: x + half, y: top))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        path.closeSubpath()
        pointer.path = path
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyStyle()
        superview?.setNeedsLayout()
    }

    private func applyStyle() {
        bubble.backgroundColor = theme.inverseSurface
        pointer.fillColor = theme.inverseSurface.resolvedColor(with: traitCollection).cgColor
        let paragraph = NSMutableParagraphStyle()
        let line = scaledLineHeight
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        let font = self.font
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: theme.onInverseSurface,
            .baselineOffset: max(0, (line - font.lineHeight) / 4),
        ])
        let current = Self.step(for: tip).map { $0 - 1 }
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = theme.onInverseSurface.withAlphaComponent(index == current ? 1 : 0.35)
        }
        var title = AttributeContainer()
        title.font = font
        title.foregroundColor = theme.tipAction.resolvedColor(with: traitCollection)
        button.configuration?.attributedTitle = AttributedString(buttonTitle, attributes: title)
        setNeedsLayout()
    }

    /// Announces the tip to VoiceOver and moves its focus there.
    func announce() {
        UIAccessibility.post(notification: .screenChanged, argument: textElement ?? self)
    }
}

/// Where a tip's bubble goes: pure, so the rules are tested without windows.
enum TourTipLayout {
    static let margin: CGFloat = 16
    static let gap: CGFloat = 6
    /// The anchored tip: the bubble's top 12 pt under the anchor (its pointer between them), the
    /// pointer 39 pt in from the bubble's leading edge.
    static let spotlightGap: CGFloat = 4
    static let spotlightPointerInset: CGFloat = 39
    /// The comment-box tip: the pointer's tip 4 pt above the comment sheet's top.
    static let sheetGap: CGFloat = 4
    /// The unanchored tip: 8 pt above a tab bar, else 16 pt above the safe area's bottom.
    static let tabBarGap: CGFloat = 8

    struct Placement: Equatable {
        var frame: CGRect
        var pointerX: CGFloat
        var pointer: TourTipView.Pointer
    }

    /// Pointing at `target`: under it when its center is in the top half, above it otherwise,
    /// aligned to its side, inside the safe area less the margins (`PinHerePromptLayout`'s rule).
    static func pointing(at target: CGRect, bubbleSize: CGSize, bounds: CGRect, safe: CGRect,
                         topLimit: CGFloat? = nil) -> Placement {
        let placement = PinHerePromptLayout.placement(bubbleSize: bubbleSize, pointerHeight: TourTipView.pointerHeight,
                                                      anchor: target, bounds: bounds, safe: safe,
                                                      stripBottom: topLimit ?? safe.minY - PinHerePromptLayout.gap)
        return Placement(frame: placement.frame, pointerX: placement.pointerX, pointer: placement.pointsUp ? .up : .down)
    }

    /// The anchored tip: under the spotlit view, its leading edge on the view's, the pointer 39 pt
    /// in; above the view when there's no room under it. Inside the safe area less the margins.
    static func spotlight(_ anchor: CGRect, bubbleSize: CGSize, bounds: CGRect, safe: CGRect) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, min(bubbleSize.width, area.width))
        let height = bubbleSize.height + TourTipView.pointerHeight
        let x = max(area.minX, min(anchor.minX, area.maxX - width))
        let below = anchor.maxY + spotlightGap
        let pointerX = min(max(anchor.minX + spotlightPointerInset, anchor.minX + 8), anchor.maxX - 8) - x
        if below + height <= safe.maxY || anchor.midY < bounds.midY {
            return Placement(frame: CGRect(x: x, y: min(below, max(safe.minY, safe.maxY - height)), width: width,
                                           height: height), pointerX: pointerX, pointer: .up)
        }
        let above = max(safe.minY, anchor.minY - spotlightGap - height)
        return Placement(frame: CGRect(x: x, y: above, width: width, height: height), pointerX: pointerX, pointer: .down)
    }

    /// The unanchored tip: the screen's width less 16 pt a side (inside the safe area), at the
    /// bottom: 8 pt above a tab bar (`bottomLimit`, its top), else 16 pt above the safe area's bottom.
    static func bottom(bubbleSize: CGSize, bounds: CGRect, safe: CGRect, bottomLimit: CGFloat? = nil) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, area.width)
        let floor = bottomLimit.map { min($0 - tabBarGap, safe.maxY) } ?? safe.maxY - margin
        let y = max(safe.minY, floor - bubbleSize.height)
        return Placement(frame: CGRect(x: area.minX, y: y, width: width, height: bubbleSize.height),
                         pointerX: width / 2, pointer: .none)
    }

    /// Centered on `center` (the pin-mode tip in the hint pill's place), inside the safe area less
    /// the margins and below `topLimit`.
    static func centered(on center: CGPoint, bubbleSize: CGSize, bounds: CGRect, safe: CGRect,
                         topLimit: CGFloat) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, min(bubbleSize.width, area.width))
        let minY = max(safe.minY, topLimit)
        let maxY = max(minY, safe.maxY - margin - bubbleSize.height)
        let y = min(maxY, max(minY, (center.y - bubbleSize.height / 2).rounded()))
        let x = min(area.maxX - width, max(area.minX, (center.x - width / 2).rounded()))
        return Placement(frame: CGRect(x: x, y: y, width: width, height: bubbleSize.height), pointerX: width / 2,
                         pointer: .none)
    }

    /// The comment-box tip: centered over the comment sheet, right above it, pointing down at its
    /// handle (`handleX`), kept under `topLimit`.
    static func aboveSheet(sheetTop: CGFloat, handleX: CGFloat, bubbleSize: CGSize, bounds: CGRect, safe: CGRect,
                           topLimit: CGFloat) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, min(bubbleSize.width, area.width))
        let height = bubbleSize.height + TourTipView.pointerHeight
        let x = max(area.minX, min((handleX - width / 2).rounded(), area.maxX - width))
        let y = max(max(safe.minY, topLimit), sheetTop - sheetGap - height)
        return Placement(frame: CGRect(x: x, y: y, width: width, height: height), pointerX: handleX - x, pointer: .down)
    }

    /// Near the pin: above it, pointing down at its head, when there is room under `topLimit`;
    /// otherwise under it, pointing up, kept above `bottomLimit`.
    static func nearPin(_ pin: CGRect, bubbleSize: CGSize, bounds: CGRect, safe: CGRect, topLimit: CGFloat,
                        bottomLimit: CGFloat) -> Placement {
        let area = safe.insetBy(dx: margin, dy: 0)
        let width = max(0, min(bubbleSize.width, area.width))
        let height = bubbleSize.height + TourTipView.pointerHeight
        var x = (pin.midX - width / 2).rounded()
        x = max(area.minX, min(x, area.maxX - width))
        let above = pin.minY - gap - height
        let top = max(safe.minY, topLimit)
        if above >= top {
            return Placement(frame: CGRect(x: x, y: above, width: width, height: height), pointerX: pin.midX - x,
                             pointer: .down)
        }
        let below = min(pin.maxY + gap, max(top, bottomLimit - height))
        return Placement(frame: CGRect(x: x, y: below, width: width, height: height), pointerX: pin.midX - x,
                         pointer: .up)
    }

    /// The widest a bubble gets: the screen less 16 pt a side, inside the safe area.
    static func maxWidth(bounds: CGRect, safe: CGRect) -> CGFloat {
        max(0, min(bounds.width, safe.width) - 2 * margin)
    }
}

/// The anchored tip's spotlight: the anchored view's frame (in the screen's coordinates) and its
/// corners.
struct TourSpotlight: Equatable {
    var frame: CGRect
    var cornerRadius: CGFloat

    /// The design's corners when the view has none of its own.
    static let defaultCornerRadius: CGFloat = 12

    /// The radius `.pintivTourAnchor(cornerRadius:)` gave (0 included), else the view's own corner
    /// radius when it has one, else 12 pt; never more than half its height.
    static func cornerRadius(of view: UIView, frame: CGRect) -> CGFloat {
        let own = view.layer.cornerRadius
        let explicit = (view as? PintivTourAnchorView)?.spotlightCornerRadius
        let radius = explicit ?? (own > 0.5 ? own : defaultCornerRadius)
        return max(0, min(radius, min(frame.width, frame.height) / 2))
    }
}

/// The where-to-find tips' window: excluded from capture, under pintiv's own windows. For the
/// unanchored tip it lets every touch through but the action's. For the anchored tip it dims the
/// app around the anchored view: a touch on the view goes through to it (and counts the tip done),
/// a tap anywhere else closes the tip.
@MainActor
final class TourWindowPresenter: TourPresenting {
    private var window: PintivPassThroughWindow?
    private weak var controller: TourTipViewController?

    /// Under the waiting pin and pintiv's overlay windows.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue - 2)

    func show(_ tip: TourTip, lines: (String, String?), spotlight: TourSpotlight?, bottomLimit: CGFloat?,
              theme: PintivTheme, onGotIt: @escaping @MainActor () -> Void,
              onAnchorTouched: @escaping @MainActor () -> Void,
              onTouchedOutside: @escaping @MainActor () -> Void) -> Bool {
        guard let scene = PintivCapture.preferredScene(), scene.activationState == .foregroundActive else { return false }
        hide()
        let window = PintivPassThroughWindow(windowScene: scene)
        window.windowLevel = Self.level
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        window.accessibilityIdentifier = "pintiv.tourWindow"
        let tipView = TourTipView(tip: tip, message: lines.0, secondLine: lines.1, button: TourStrings.gotIt, theme: theme)
        tipView.onButton = onGotIt
        let controller = TourTipViewController(tipView: tipView, spotlight: spotlight, bottomLimit: bottomLimit,
                                               onOutsideTap: onTouchedOutside, onAnchorTouched: onAnchorTouched)
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        window.isHidden = false
        self.window = window
        self.controller = controller
        controller.appear()
        return true
    }

    func restyle(theme: PintivTheme, animated: Bool) {
        guard let window, let controller else { return }
        let change = {
            controller.tipView.apply(theme: theme)
            controller.scrim.outlineColor = theme.primary
            window.applyPintivAppearance(theme)
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            change()
            return
        }
        UIView.transition(with: controller.view, duration: LiveConfig.crossfade,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                          animations: { PintivFailSafe.run(.other) { change() } })
    }

    func retarget(_ spotlight: TourSpotlight) {
        controller?.retarget(spotlight)
    }

    func hide() {
        guard let window else { return }
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
    }
}

/// The anchored tip's scrim: black at 45% over the app, with a cut-out (the anchored view, lit) and
/// its 2 pt accent outline (pintiv blue, or Branding's accent). A touch in the cut-out goes through
/// to the app; a tap elsewhere closes the tip.
final class TourScrimView: UIView {
    static let opacity: Float = 0.45
    static let outlineWidth: CGFloat = 2
    /// The outline's color: the theme's accent (set by the tip's controller).
    var outlineColor: UIColor = PintivTheme.defaultPrimary { didSet { applyOutlineColor() } }

    private let dim = CAShapeLayer()
    private let outline = CAShapeLayer()
    /// A 1 pt line in the accent's edge color (white, or the dark ink on a light accent: `PinEdge`)
    /// just inside the outline, so the outline shows around a white element too.
    private let edgeLine = CAShapeLayer()
    static let edgeLineWidth: CGFloat = 1
    /// The cut-out, in the view's coordinates (nil: the whole screen is dimmed).
    var cutout: CGRect? { didSet { setNeedsLayout() } }
    var cornerRadius: CGFloat = TourSpotlight.defaultCornerRadius { didSet { setNeedsLayout() } }
    /// A touch began outside the anchored view: the tip closes (not counted done), and the touch
    /// goes on to the app.
    var onOutsideTap: (() -> Void)?
    /// A touch began on the anchored view (it goes on to the app).
    var onCutoutTouched: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityIdentifier = "pintiv.tour.scrim"
        dim.fillRule = .evenOdd
        dim.fillColor = UIColor.black.cgColor
        dim.opacity = Self.opacity
        layer.addSublayer(dim)
        outline.fillColor = UIColor.clear.cgColor
        outline.strokeColor = outlineColor.resolvedColor(with: traitCollection).cgColor
        outline.lineWidth = Self.outlineWidth
        layer.addSublayer(outline)
        edgeLine.fillColor = UIColor.clear.cgColor
        edgeLine.lineWidth = Self.edgeLineWidth
        layer.addSublayer(edgeLine)
        applyOutlineColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The scrim never takes a touch (it doesn't block the app): a touch on the anchored view
    /// closes the tip and goes on to the view; a touch anywhere else closes the tip and goes on to
    /// the app too.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard event?.type == .touches else { return false }
        if let cutout, cutout.contains(point) {
            onCutoutTouched?()
        } else {
            onOutsideTap?()
        }
        return false
    }

    /// The cut-out kept `outlineWidth` in from the screen's sides, so its outline shows.
    static func visibleCutout(_ cutout: CGRect, in bounds: CGRect) -> CGRect {
        let inner = bounds.insetBy(dx: outlineWidth, dy: 0)
        let clipped = cutout.intersection(inner)
        return clipped.isNull || clipped.isEmpty ? cutout : clipped
    }

    /// The cut-out's path (its outline is drawn 1 pt outside it).
    static func cutoutPath(_ rect: CGRect, cornerRadius: CGFloat) -> UIBezierPath {
        UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
    }

    private func applyOutlineColor() {
        let resolved = outlineColor.resolvedColor(with: traitCollection)
        outline.strokeColor = resolved.cgColor
        edgeLine.strokeColor = PinEdge.edge(PintivBranding.RGB(resolved, traits: traitCollection)).cgColor
    }

    /// The outline's and its edge line's colors as drawn, for tests.
    var drawnOutlineColors: (outline: CGColor?, edge: CGColor?) { (outline.strokeColor, edgeLine.strokeColor) }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyOutlineColor() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dim.frame = bounds
        outline.frame = bounds
        edgeLine.frame = bounds
        let path = UIBezierPath(rect: bounds)
        // A full-width anchor (a plain table cell): its outline stays on screen, 2 pt in.
        let visible = cutout.map { TourScrimView.visibleCutout($0, in: bounds) }
        if let cutout = visible {
            path.append(Self.cutoutPath(cutout, cornerRadius: cornerRadius))
            let half = Self.outlineWidth / 2
            outline.path = Self.cutoutPath(cutout.insetBy(dx: -half, dy: -half), cornerRadius: cornerRadius + half).cgPath
            let inner = Self.edgeLineWidth / 2
            edgeLine.path = cutout.width > 2 * Self.edgeLineWidth && cutout.height > 2 * Self.edgeLineWidth
                ? Self.cutoutPath(cutout.insetBy(dx: inner, dy: inner), cornerRadius: max(0, cornerRadius - inner)).cgPath
                : nil
        } else {
            outline.path = nil
            edgeLine.path = nil
        }
        dim.path = path.cgPath
        CATransaction.commit()
    }
}

/// Lays out one tip in its window: under the spotlit anchor (anchored tip), or at the bottom
/// (unanchored tip).
final class TourTipViewController: UIViewController {
    let tipView: TourTipView
    private(set) var spotlight: TourSpotlight?
    private let bottomLimit: CGFloat?
    let scrim = TourScrimView()
    private let onOutsideTap: @MainActor () -> Void
    private let onAnchorTouched: @MainActor () -> Void
    private var touchHandled = false

    init(tipView: TourTipView, spotlight: TourSpotlight?, bottomLimit: CGFloat? = nil,
         onOutsideTap: @escaping @MainActor () -> Void = {}, onAnchorTouched: @escaping @MainActor () -> Void = {}) {
        self.tipView = tipView
        self.spotlight = spotlight
        self.bottomLimit = bottomLimit
        self.onOutsideTap = onOutsideTap
        self.onAnchorTouched = onAnchorTouched
        super.init(nibName: nil, bundle: nil)
        scrim.outlineColor = tipView.accent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityExtraLarge
        scrim.isHidden = spotlight == nil
        // Once (hit-testing may ask more than once per touch), on the next turn of the main queue:
        // the touch itself goes on to the app.
        scrim.onOutsideTap = { [weak self] in
            PintivFailSafe.onMain(.other) {
                guard let self, !self.touchHandled else { return }
                self.touchHandled = true
                DispatchQueue.main.async { [weak self] in self?.onOutsideTap() }
            }
        }
        scrim.onCutoutTouched = { [weak self] in
            PintivFailSafe.onMain(.other) {
                guard let self, !self.touchHandled else { return }
                self.touchHandled = true
                DispatchQueue.main.async { [weak self] in self?.onAnchorTouched() }
            }
        }
        view.addSubview(scrim)
        view.addSubview(tipView)
        view.accessibilityElements = [tipView]
    }

    func appear() {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if !PintivMotion.reduceMotion {
            tipView.alpha = 0
            scrim.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.tipView.alpha = 1
                self.scrim.alpha = 1
            }
        }
        tipView.announce()
    }

    func retarget(_ spotlight: TourSpotlight) {
        guard spotlight != self.spotlight else { return }
        self.spotlight = spotlight
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let safe = bounds.inset(by: view.safeAreaInsets)
        scrim.frame = bounds
        let size = tipView.bubbleSize(maxWidth: TourTipLayout.maxWidth(bounds: bounds, safe: safe))
        let placement: TourTipLayout.Placement
        let screen = view.window?.screen
        if let spotlight, let screen {
            let local = view.convert(spotlight.frame, from: screen.coordinateSpace)
            scrim.cutout = local
            scrim.cornerRadius = spotlight.cornerRadius
            placement = TourTipLayout.spotlight(local, bubbleSize: size, bounds: bounds, safe: safe)
        } else {
            let limit = bottomLimit.flatMap { y -> CGFloat? in
                guard let screen else { return nil }
                return view.convert(CGPoint(x: 0, y: y), from: screen.coordinateSpace).y
            }
            placement = TourTipLayout.bottom(bubbleSize: size, bounds: bounds, safe: safe, bottomLimit: limit)
        }
        tipView.pointerDirection = placement.pointer
        tipView.frame = placement.frame
        tipView.pointerCenterX = placement.pointerX
    }
}
