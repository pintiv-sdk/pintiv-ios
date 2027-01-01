import FeedbackNetwork
import SwiftUI
import UIKit

// Pin mode with pins on: the pins already left on this screen, the edge markers,
// the ‹ n of N › stepper, the filter button (its sheet holds Mine/All), and the thread popover. All views live
// in pintiv's overlay window (excluded from capture). The overlay owns one `PinsModeController`
// while pins are on; with pins off, none of this exists and 0.2.0's pin mode is unchanged.

/// Pins' events go through here, so tests can read them (counts only).
@MainActor
enum PinsEventLog {
    /// Test hook: every event, in order.
    static var eventsForTests: [PinsUIEvent]?

    static func emit(_ event: PinsUIEvent) {
        eventsForTests?.append(event)
        PinsEvents.emit(event)
    }
}

// MARK: Views

/// Passes touches through except on its subviews (the screenshot under it keeps its taps).
final class PinsLayerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "pintiv.pinsLayer"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// A numbered pin: a 28 pt circle in the edge color (white, or the dark ink on a light accent) with
/// an accent 2 pt ring and number; the person's own pins are filled with the accent, ringed in the
/// edge color, and show "Y" in it instead of the number. A fixed
/// pin (`PinSummary.fixed`) is a green circle with a white check instead; the person's own shows a
/// red dot at its top right while the team's reply is new (`newReply`). Its touch target is 44 pt.
final class NumberedPinView: UIControl {
    /// Where it was when a scroll's offset-only frames began (nil: it doesn't follow them).
    var liveStart: CGPoint?
    /// Its thread's card height as last laid out (0: not yet), to plan its next open.
    var cardHeight: CGFloat = 0
    static let diameter: CGFloat = 28
    static let touchSide: CGFloat = 44
    /// The fixed pin's green (the design's #15803D; white on it reads at 5:1).
    static let fixedColor = UIColor(red: 0x15 / 255.0, green: 0x80 / 255.0, blue: 0x3D / 255.0, alpha: 1)
    /// The reply dot: 12 pt, #E53935 with a 2 pt white ring, its edge 3 pt past the circle's top right.
    static let replyDotColor = UIColor(red: 0xE5 / 255.0, green: 0x39 / 255.0, blue: 0x35 / 255.0, alpha: 1)
    static let replyDotSide: CGFloat = 12

    let pinId: String
    let number: Int
    /// The pin as drawn (its new reply cleared once its thread opened).
    private(set) var pin: PinSummary
    private let circle = UIView()
    let label = UILabel()
    /// The red dot of a new team reply (the person's own pins only).
    let replyDot = UIView()
    /// The ring's color (the accent), resolved for the view's style.
    private var ringColor: UIColor
    /// A soft disc behind the pin: the item just upvoted instead of a comment ("Sounds like…").
    private let halo = UIView()
    var showsHalo = false {
        didSet { halo.isHidden = !showsHalo }
    }

    /// Whether the reply dot shows: the person's own pin with a new team reply.
    var showsReplyDot: Bool { pin.mine && pin.newReply }

    /// The visible circle's diameter (the same for every style: someone's, the person's own, fixed).
    var circleDiameter: CGFloat { Self.diameter }

    /// Someone's pin is a disc in the accent's edge color (white, or the dark ink on a light accent:
    /// `PinEdge`) with an accent ring and the number in the accent (made readable on white); the
    /// person's own is filled with the accent, its ring and "Y" in the edge color, as a pin just
    /// sent. A fixed one is green with a white check (ringed in white when it's the person's own).
    init(pin: PinSummary, theme: PintivTheme) {
        pinId = pin.id
        number = pin.number
        self.pin = pin
        ringColor = Self.ringColor(pin, theme: theme)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.touchSide, height: Self.touchSide))
        circle.isUserInteractionEnabled = false
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.borderWidth = 2
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowOpacity = 0.18
        circle.layer.shadowRadius = 3
        circle.layer.shadowOffset = CGSize(width: 0, height: 1)
        halo.isUserInteractionEnabled = false
        halo.isHidden = true
        addSubview(halo)
        addSubview(circle)
        if pin.fixed {
            label.text = AnswersPinsStrings.fixedMark
            label.font = .systemFont(ofSize: 12, weight: .semibold)
        } else {
            label.text = pin.mine ? PintivStrings.yourPinMark : "\(pin.number)"
            label.font = .systemFont(ofSize: !pin.mine && pin.number >= 100 ? 10 : 13, weight: .semibold)
        }
        applyColors(theme)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        circle.addSubview(label)
        replyDot.isUserInteractionEnabled = false
        replyDot.isAccessibilityElement = false
        replyDot.backgroundColor = Self.replyDotColor
        replyDot.layer.cornerRadius = Self.replyDotSide / 2
        replyDot.layer.borderWidth = 2
        replyDot.layer.borderColor = UIColor.white.cgColor
        addSubview(replyDot)
        applyRingColor()
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = PintivStrings.pinThreadHint
        accessibilityIdentifier = "pintiv.pin.\(pin.number)"
        applyReplyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private static func ringColor(_ pin: PinSummary, theme: PintivTheme) -> UIColor {
        pin.fixed ? (pin.mine ? .white : fixedColor) : pin.mine ? PinEdge.color(on: theme.primary) : theme.primary
    }

    /// The theme's colors (at creation, and for a fresh config's Branding).
    func apply(theme: PintivTheme) {
        ringColor = Self.ringColor(pin, theme: theme)
        applyColors(theme)
        applyRingColor()
    }

    private func applyColors(_ theme: PintivTheme) {
        circle.backgroundColor = pin.fixed ? Self.fixedColor : pin.mine ? theme.primary : PinEdge.plainDisc(theme)
        halo.backgroundColor = theme.primary.withAlphaComponent(0.18)
        label.textColor = pin.fixed ? .white : pin.mine ? PinEdge.color(on: theme.primary) : PinEdge.numberOnPlainDisc(theme)
    }

    /// The thread opened: the reply dot goes (the server marks the reply seen with that fetch).
    func clearReplyDot() {
        guard pin.newReply else { return }
        pin.newReply = false
        applyReplyState()
    }

    private func applyReplyState() {
        replyDot.isHidden = !showsReplyDot
        accessibilityLabel = AnswersPinsStrings.pinLabel(number: pin.number, preview: pin.preview, mine: pin.mine,
                                                         fixed: pin.fixed, newReply: showsReplyDot)
    }

    private func applyRingColor() {
        circle.layer.borderColor = ringColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.diameter
        circle.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        halo.frame = circle.frame.insetBy(dx: -8, dy: -8)
        halo.layer.cornerRadius = halo.frame.width / 2
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        label.frame = circle.bounds.insetBy(dx: 3, dy: 3)
        let dot = Self.replyDotSide
        replyDot.frame = CGRect(x: circle.frame.maxX + 3 - dot, y: circle.frame.minY - 3, width: dot, height: dot)
    }

    /// The visible circle, in the superview's coordinates (what controls keep clear of).
    var circleFrame: CGRect {
        CGRect(x: center.x - Self.diameter / 2, y: center.y - Self.diameter / 2, width: Self.diameter, height: Self.diameter)
    }
}

/// The 36 pt round filter button (a funnel) with a small count badge, hidden at 0. Its touch
/// target is 44 pt.
final class PinsFilterButton: UIControl {
    static let side: CGFloat = 36
    private let icon = UIImageView()
    let badge = UILabel()

    init(theme: PintivTheme) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        let symbol = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        icon.image = UIImage(systemName: "line.3.horizontal.decrease", withConfiguration: symbol)
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.textAlignment = .center
        badge.layer.cornerRadius = 7
        badge.clipsToBounds = true
        badge.isHidden = true
        badge.isUserInteractionEnabled = false
        addSubview(badge)
        apply(theme: theme)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = PintivStrings.filtersHint
        accessibilityIdentifier = "pintiv.filters"
        showsLargeContentViewer = true
        largeContentTitle = PintivStrings.filters
        largeContentImage = icon.image
        addInteraction(UILargeContentViewerInteraction())
        setCount(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private(set) var count = 0

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        tapFrame.contains(point)
    }

    /// The touch target (44 x 44 around the button), in this view's coordinates.
    var tapFrame: CGRect {
        bounds.insetBy(dx: min(0, (bounds.width - TopStripGeometry.touchSide) / 2),
                       dy: min(0, (bounds.height - TopStripGeometry.touchSide) / 2))
    }

    /// The theme's colors (at creation, and for a fresh config's Branding).
    func apply(theme: PintivTheme) {
        backgroundColor = theme.surface
        icon.tintColor = theme.onSurface
        badge.textColor = theme.onPrimary
        badge.backgroundColor = theme.primary
    }

    func setCount(_ value: Int) {
        count = max(0, value)
        badge.text = "\(count)"
        badge.isHidden = count == 0
        accessibilityLabel = PintivStrings.filtersLabel(on: count)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        icon.frame = bounds
        let width = max(14, ceil(badge.intrinsicContentSize.width) + 6)
        badge.frame = CGRect(x: bounds.maxX - width + 3, y: -3, width: width, height: 14)
    }
}

/// The stepper's "2 of 5": VoiceOver's adjustable element (swipe up or down steps).
final class PinsStepperValueLabel: UILabel {
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?

    override func accessibilityIncrement() { PintivFailSafe.run(.pins) { onIncrement?() } }
    override func accessibilityDecrement() { PintivFailSafe.run(.pins) { onDecrement?() } }
}

/// ‹ n of N ›: a dark inverse-surface capsule at the bottom center.
final class PinsStepperView: UIView {
    static let height: CGFloat = 40
    let previousButton = UIButton(type: .system)
    let nextButton = UIButton(type: .system)
    let valueLabel = PinsStepperValueLabel()

    init(theme: PintivTheme) {
        super.init(frame: .zero)
        let symbol = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        for (button, image, label, identifier) in [
            (previousButton, "chevron.left", PintivStrings.previousPin, "pintiv.stepper.previous"),
            (nextButton, "chevron.right", PintivStrings.nextPin, "pintiv.stepper.next"),
        ] {
            button.setImage(UIImage(systemName: image, withConfiguration: symbol), for: .normal)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            addSubview(button)
        }
        valueLabel.font = OverlayViewController.compactFont(compatibleWith: nil)
        valueLabel.textAlignment = .center
        valueLabel.isAccessibilityElement = true
        valueLabel.accessibilityTraits = .adjustable
        valueLabel.accessibilityLabel = PintivStrings.stepperLabel
        valueLabel.accessibilityHint = PintivStrings.stepperHint
        valueLabel.accessibilityIdentifier = "pintiv.stepper"
        addSubview(valueLabel)
        accessibilityIdentifier = "pintiv.stepper.bar"
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The theme's colors (at creation, and for a fresh config's Branding).
    func apply(theme: PintivTheme) {
        backgroundColor = theme.inverseSurface
        previousButton.tintColor = theme.onInverseSurface
        nextButton.tintColor = theme.onInverseSurface
        valueLabel.textColor = theme.onInverseSurface
    }

    func setValue(selected: Int?, total: Int) {
        valueLabel.text = selected.map { PintivStrings.stepperValue($0, of: total) } ?? PintivStrings.stepperNone(total)
        valueLabel.accessibilityValue = valueLabel.text
        superview?.setNeedsLayout()
    }

    var preferredWidth: CGFloat {
        let text = (valueLabel.text ?? "") as NSString
        let font = valueLabel.font ?? OverlayViewController.compactFont(compatibleWith: nil)
        return 2 * Self.height + ceil(text.size(withAttributes: [.font: font]).width) + 4
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let side = bounds.height
        previousButton.frame = CGRect(x: 0, y: 0, width: side, height: side)
        nextButton.frame = CGRect(x: bounds.maxX - side, y: 0, width: side, height: side)
        valueLabel.frame = CGRect(x: side, y: 0, width: max(0, bounds.width - 2 * side), height: side)
    }
}

/// An edge marker: an accent pill, "↑ n above" or "↓ n below", 34 pt tall, with a 2 pt ring and
/// its text (14 pt semibold, growing with the text size up to xLarge) in the accent's edge color
/// (white, or the dark ink on a light accent: `PinEdge`). Its touch area is at least 44 pt tall.
final class PinsEdgeMarker: UIButton {
    static let height: CGFloat = 34
    static let ringWidth: CGFloat = 2
    static let fontSize: CGFloat = 14
    /// The touch area's least height (the pill stays 34 pt).
    static let touchHeight: CGFloat = 44

    /// The marker's text: 14 pt semibold, scaled with the text size up to xLarge (the pill keeps
    /// its height).
    static func font(compatibleWith traits: UITraitCollection?) -> UIFont {
        var category = traits?.preferredContentSizeCategory ?? .large
        if category == .unspecified { category = .large }
        if category > OverlayViewController.compactMaximumSize { category = OverlayViewController.compactMaximumSize }
        return UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .systemFont(ofSize: fontSize, weight: .semibold),
                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    let isAbove: Bool
    /// The ring's color, resolved for the view's appearance (a layer's border doesn't follow it).
    private var edgeColor: UIColor

    init(above: Bool, theme: PintivTheme) {
        isAbove = above
        edgeColor = PinEdge.color(on: theme.primary)
        super.init(frame: .zero)
        apply(theme: theme)
        titleLabel?.font = Self.font(compatibleWith: traitCollection)
        titleLabel?.textAlignment = .center
        accessibilityHint = PintivStrings.markerHint
        accessibilityIdentifier = above ? "pintiv.marker.above" : "pintiv.marker.below"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The theme's colors (at creation, and for a fresh config's Branding): the accent fill and
    /// the ring in its edge color (white, or the dark ink on a light accent).
    func apply(theme: PintivTheme) {
        edgeColor = PinEdge.color(on: theme.primary)
        backgroundColor = theme.primary
        setTitleColor(edgeColor, for: .normal)
        layer.borderWidth = Self.ringWidth
        applyRingColor()
    }

    private func applyRingColor() {
        layer.borderColor = edgeColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory {
            titleLabel?.font = Self.font(compatibleWith: traitCollection)
            superview?.setNeedsLayout()
        }
    }

    /// The touch area: the pill, grown to `touchHeight` tall (centered on it) when it's shorter.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return false }
        return bounds.insetBy(dx: 0, dy: min(0, (bounds.height - Self.touchHeight) / 2)).contains(point)
    }

    func setCount(_ count: Int) {
        setTitle(isAbove ? PintivStrings.markerAbove(count) : PintivStrings.markerBelow(count), for: .normal)
        accessibilityLabel = PintivStrings.markerLabel(count, above: isAbove)
    }

    var preferredWidth: CGFloat {
        let font = titleLabel?.font ?? Self.font(compatibleWith: traitCollection)
        let text = (title(for: .normal) ?? "") as NSString
        return ceil(text.size(withAttributes: [.font: font]).width) + 24
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        // 12 points each side, as `preferredWidth` counts them (`contentEdgeInsets` is deprecated
        // since iOS 15, and the release check refuses its warning).
        titleLabel?.frame = bounds.insetBy(dx: 12, dy: 0)
    }
}

/// Where a pin's thread card sits across: the screen's width less 16 pt a side, as the design
/// does; on wider screens (iPad) at most 560 pt, centered on the pin and kept inside the margins.
/// Pure: pin mode's popover uses it.
enum ThreadCardFrame {
    static let sideMargin: CGFloat = 16
    static let maxWidth: CGFloat = 560

    /// The card's x and width in a container spanning `minX` to `minX + width`, for a pin at `pinMidX`.
    static func horizontal(containerMinX minX: CGFloat, containerWidth width: CGFloat,
                           pinMidX: CGFloat) -> (x: CGFloat, width: CGFloat) {
        guard width.isFinite, minX.isFinite else { return (0, 0) }
        let cardWidth = min(maxWidth, max(0, width - 2 * sideMargin))
        let lowest = minX + sideMargin
        let highest = max(lowest, minX + width - sideMargin - cardWidth)
        let centered = (pinMidX.isFinite ? pinMidX : minX + width / 2) - cardWidth / 2
        return (min(max(centered, lowest), highest), cardWidth)
    }
}

/// The thread popover: a rounded card with a small arrow toward the pin, as wide as
/// the screen less 16 pt a side (`ThreadCardFrame`).
final class PinThreadPopoverView: UIView {
    static let arrowSize = CGSize(width: 16, height: 8)
    let content = UIView()
    private let arrow = CAShapeLayer()
    /// The arrow's x in the popover's coordinates, and whether it points up (popover below the pin).
    var arrowX: CGFloat = 0 { didSet { setNeedsLayout() } }
    var pointsUp = true { didSet { setNeedsLayout() } }
    /// The arrow toward the pin; false: the card alone (the sandbox samples' cards draw none).
    var showsArrow = true { didSet { setNeedsLayout() } }
    private let fill: UIColor
    /// VoiceOver's escape gesture inside the popover: closes it (never the whole session).
    var onEscape: (() -> Void)?

    init(theme: PintivTheme) {
        fill = theme.surface
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.addSublayer(arrow)
        content.backgroundColor = theme.surface
        content.layer.cornerRadius = 16
        content.clipsToBounds = true
        addSubview(content)
        accessibilityIdentifier = "pintiv.thread"
        accessibilityViewIsModal = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.pins, fallback: false) {
            guard let onEscape else { return false }
            onEscape()
            return true
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard showsArrow else {
            content.frame = bounds
            arrow.path = nil
            return
        }
        let arrowHeight = Self.arrowSize.height
        content.frame = CGRect(x: 0, y: pointsUp ? arrowHeight : 0, width: bounds.width,
                               height: max(0, bounds.height - arrowHeight))
        let half = Self.arrowSize.width / 2
        let x = min(max(arrowX, 16 + half), max(16 + half, bounds.width - 16 - half))
        let path = UIBezierPath()
        if pointsUp {
            path.move(to: CGPoint(x: x - half, y: arrowHeight + 0.5))
            path.addLine(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x + half, y: arrowHeight + 0.5))
        } else {
            let base = bounds.height - arrowHeight - 0.5
            path.move(to: CGPoint(x: x - half, y: base))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
            path.addLine(to: CGPoint(x: x + half, y: base))
        }
        path.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.path = path.cgPath
        arrow.fillColor = fill.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

/// The filters sheet's host: VoiceOver's escape gesture closes the sheet (the responder chain
/// would otherwise reach the overlay, which cancels the session).
final class PinFiltersHostingController: UIHostingController<PinFiltersSheetView> {
    var onEscape: (() -> Void)?

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.pins, fallback: false) {
            guard let onEscape else { return false }
            onEscape()
            return true
        }
    }
}

// MARK: The controller

/// Pin mode's pins while pins are on: loads them, places and draws them, the stepper, the
/// markers, the filters (with Mine/All) and the thread. Main thread; network work runs off it and its
/// results are dropped once the overlay moved on (a generation check).
@MainActor
final class PinsModeController: NSObject {
    struct Context {
        var client: PinsClient
        var setup: PinsSetup
        /// The screen's name (`Pintiv.screen`, else the top view controller's class name): none, no pins (and no fetch).
        var screen: String?
        /// The key an unnamed sheet's pins were kept under before sheets were keyed by their content
        /// (`ScreenName.sharedClassKey`; nil: none). Its pins show only where their anchor's
        /// identifier is found on the sheet on top (`isOldKeyPinHere`), never anywhere else.
        var sharedClassScreen: String? = nil
        var runningVersion: String?
        /// The app's window that was key before the overlay (never pintiv's).
        var appWindow: @MainActor () -> UIWindow?
        /// The app's keyboard was up at open: its window no longer matches the screenshot, so
        /// every pin goes by its screenshot position.
        var placeByScreen = false
        /// App Review: on for this tester build, its review pins and the tip
        /// show too. Nil: off.
        var review: ReviewPinsContext? = nil
        /// App Review's routes (nil: none).
        var reviewClient: ReviewPinsClient? = nil
        /// Pins are on (`features.pins`): the numbered pins, the filters and the stepper. False:
        /// App Review's layer alone (its review pins, their threads and the tip), pins being off.
        var numberedPins = true
    }

    enum ThreadAnchor: Equatable {
        case pin(String)
        case marker(above: Bool)
        /// One of the team's review pins (App Review).
        case reviewPin(String)
    }

    /// The threads loaded ahead (the first few on screen), each with its own model: opening its pin
    /// shows that model, loaded or loading. At most `InstantPins.prefetchCount`.
    private var ahead: [PinThreadModel] = []
    private var aheadAt = Date.distantPast
    /// A just-sent pin's frame in the layer (the overlay draws it), for its thread's arrow.
    var sentPinFrame: ((String) -> CGRect?)?
    /// The just-sent pin whose thread is open.
    private(set) var openSent: SentPin?

    /// What pin mode started with; a fresh config's statuses replace its own (`apply(statuses:)`).
    private(set) var context: Context
    let layer = PinsLayerView()
    private weak var overlay: OverlayViewController?
    /// The overlay's theme (a fresh config's Branding replaces it: `apply(theme:)`).
    private(set) var theme: PintivTheme
    /// The bubbles of overlapping pins, the spread one and the reply dots reported
    /// (`PinClusters.swift`).
    let clusters = PinClusterState()

    /// The pins, by number: those under the old shared key (`Context.sharedClassScreen`) after them.
    private(set) var pins: [PinSummary] = []
    /// The pins that came under the old shared key.
    private(set) var sharedClassPinIds: Set<String> = []
    /// The loaded pins `dropPinsNotHere` took off the sheet on show, looked at again on every
    /// placement (a layout change can bring their views back), and each pin's place in the list.
    private var setAside: [PinSummary] = []
    private var loadOrder: [String: Int] = [:]
    private(set) var placements: [String: PinPlacement] = [:]
    /// Every version seen on this screen (for the filters sheet).
    private(set) var versions: [String] = []
    /// The stepper's pin (an index in `pins`).
    private(set) var selectedIndex: Int?
    /// The pin whose thread just opened (the stepper, a marker or a tap): until its thread has
    /// loaded and been laid out once, a card cut short where the pin sits makes the app scroll a
    /// little so the whole thread fits (once; never later, while the thread is being used).
    private var fitThreadPinId: String?
    var fitThreadPinIdForTests: String? { fitThreadPinId }
    /// Frames left that move the pins by the scroll offset alone, and where that started.
    private var liveSkip = 0
    private var liveBase: LiveBase?
    /// The scroll view the offset-only frames follow (held weakly), its offset and the pins' centers then.
    private struct LiveBase {
        weak var view: UIScrollView?
        var offset: CGPoint
    }
    /// The pins' IDs in screen order, top to bottom (those above the screen first, those below
    /// last), as the stepper counts them. Worked out on every placement.
    private(set) var stepOrder: [String] = []
    /// The queries sent, in order. For tests.
    private(set) var queries: [PinsQuery] = []
    private(set) var threadAnchor: ThreadAnchor?
    private(set) var threadModel: PinThreadModel?
    /// The review pin's thread, when that is the one open (App Review).
    private(set) var reviewThreadModel: ReviewPinThreadModel?
    private var threadHost: UIViewController?
    /// The open thread's natural height for a width (its hosting controller's).
    private var threadSizer: ((CGFloat) -> CGFloat)?
    private var threadPopover: PinThreadPopoverView?
    private var threadHeight: CGFloat = 0
    /// The open card's side of its pin (true: below it), once its height is known: kept for this
    /// open, so a card never flips sides as its content comes in.
    private var threadPointsUp: Bool?
    /// The next card's side and height, decided before anything moves (`bringToMiddleAndOpen`): it
    /// opens there, the app having scrolled once to where it fits whole. Nil: none decided.
    private var plannedCard: (pinId: String, pointsUp: Bool, height: CGFloat)?
    /// The thread whose card closed last, loaded: opened again within `InstantPins.prefetchFresh` (a
    /// step back to it), it reopens with its thread whole at once. One only; dropped on a new page.
    private var keptModel: PinThreadModel?
    private var keptAt = Date.distantPast
    /// The next card fades in at its place (a step, a marker, a tap): set until it is placed.
    private var fadesInNextCard = false
    /// The card open when a step started, closed but left in sight (taking no touches, hidden from
    /// VoiceOver): it stays on screen while the app moves, until the next card is placed and fades
    /// in over it (never an empty gap).
    private(set) var heldCard: UIView?
    /// The held card's hosting controller, let go with it.
    private var heldHost: UIViewController?
    /// The held card's pin: a step back to it reopens it in place, not another opening.
    private var heldThreadPinId: String?
    private var heldCardGeneration = 0
    /// How long a held card waits at most for the next one (a jump that opens nothing).
    static let heldCardTimeout: TimeInterval = 1.2
    /// The stepper's "N of M" during a jump: the value it goes to, shown from the jump's start, so
    /// it changes once (the live order may shift while the app moves).
    private var jumpValue: (selected: Int, total: Int)?
    /// The open thread's natural height, as its view reported it. For tests.
    var threadNaturalHeightForTests: CGFloat { threadHeight }
    private(set) weak var filtersHost: UIViewController?
    private(set) var filtersModel: PinFiltersModel?
    /// The pins' fetch in flight (cancelled by the next one and at teardown).
    private(set) var loadTask: Task<Void, Never>?
    /// How many times the popover was given VoiceOver's focus. For tests.
    private(set) var focusMovesForTests = 0
    /// How many times `place()` asked the overlay for a new layout pass. For tests.
    private(set) var layoutRequestsForTests = 0
    /// Whether the filters sheet's last dismissal was animated. For tests.
    private(set) var lastFiltersDismissAnimatedForTests: Bool?

    let filterButton: PinsFilterButton
    let stepper: PinsStepperView
    let markerAbove: PinsEdgeMarker
    let markerBelow: PinsEdgeMarker
    private(set) var pinViews: [NumberedPinView] = []
    /// The pin shown with a halo (the item just upvoted instead of a comment); nil: none.
    private(set) var highlightedPinId: String?

    // App Review: the team's review pins on this screen of this build, and the
    // tip when the team asked testers to open a screen.
    /// The review pins, in the server's order (oldest first).
    private(set) var reviewPins: [ReviewPin] = []
    private(set) var reviewPinViews: [TeamPinView] = []
    /// The review pins' fetch (once per pin mode; cancelled at teardown).
    private(set) var reviewLoadTask: Task<Void, Never>?
    private var reviewRequested = false
    /// The tip, while it shows; the screen it names.
    private(set) var askCard: ReviewAskCardView?
    private(set) var askScreen: String?
    /// The tip's check ("Got it" for this build, read off the main thread) is in flight.
    private(set) var isCheckingAsk = false
    /// `reload()` is still starting its fetches: a change reported meanwhile (the tip's check
    /// answering at once from its cache) doesn't read as "nothing loading".
    private var isStartingLoad = false
    /// The tip's store ("Got it" per build). A seam for tests.
    var askStore: ReviewAskStore = .shared

    private var generation = 0
    private var isTornDown = false
    /// Not feedback mode (text-only): the pins and every control hide.
    private(set) var isSuppressed = false
    /// A comment is being written (the dock is up): the pins and the filter button stay in sight,
    /// but a pin takes no tap (no thread opens under the dock) and the filter button is dimmed for
    /// VoiceOver and does nothing; the stepper and the markers hide.
    private(set) var isComposing = false
    /// The drawing tools are open: the pins, the stepper and the markers step aside (the filter
    /// button stays).
    private(set) var isSteppedAside = false
    /// The pins and the stepper as last laid out (overlay coordinates): the drawing's controls keep
    /// clear of them (pins win).
    private(set) var obstacleRects: [CGRect] = []
    private var controlsAlpha: CGFloat = 1
    /// Where the overlay laid out the top strip last (for relayouts on zoom and pan).
    private var lastStrip: (bounds: CGRect, safe: CGRect, strip: TopStripGeometry.Layout)?
    /// The pins routes, watched for `403 feature_off` (every call goes through it).
    let client: PinsClient
    /// "Reported. You won’t see it again." with Undo, for `reportToastSeconds`.
    private(set) var reportToast: UndoToastView?
    /// The pin the toast's Undo brings back, and where it was in the list.
    private var reportedPin: (pin: PinSummary, index: Int)?
    private var reportToastTimer: MainQueueTimeout?
    /// Undo's request in flight (one at a time).
    private(set) var undoTask: Task<Void, Never>?
    /// How long the "Reported" toast and its Undo stay.
    static let reportToastSeconds: TimeInterval = 5
    /// Whether the server has the report and hide routes: asked once per pin mode, by the list of
    /// hidden people (`ModerationSupport`); until it answers (or on a failure), ⋯ offers neither.
    private(set) var moderationSupport: ModerationSupport = .unknown
    private var moderationProbe: Task<Void, Never>?
    /// Report's reasons or Hide's confirmation, on show.
    private weak var moderationHost: UIViewController?
    /// The pins reported or hidden in this pin mode: a page fetched before the server took it
    /// (a load already on its way) never brings them back. At most `maxGone`.
    private var gonePinIds: [String] = []
    static let maxGone = 200
    private var moderationModel: ModerationSheetModel?
    /// The safe area's bottom part the pins' controls stay above.
    static let edgeMargin: CGFloat = 8

    init(context: Context, overlay: OverlayViewController) {
        self.context = context
        self.overlay = overlay
        theme = overlay.theme
        // The client calls back before the caller sees the answer, so pin mode is gone by then.
        let relay = PinsFeatureOffRelay()
        client = PinsFeatureOffWatcher(context.client) { relay.controller?.featureTurnedOff() }
        filterButton = PinsFilterButton(theme: overlay.theme)
        stepper = PinsStepperView(theme: overlay.theme)
        markerAbove = PinsEdgeMarker(above: true, theme: overlay.theme)
        markerBelow = PinsEdgeMarker(above: false, theme: overlay.theme)
        super.init()
        // While a bubble is spread out, "Tap anywhere to leave feedback" makes way (Flow 14, step 2).
        clusters.onSpreadChanged = { [weak self] in self?.overlay?.updatePillVisibility() }
        layer.addSubview(markerAbove)
        layer.addSubview(markerBelow)
        layer.addSubview(stepper)
        layer.addSubview(filterButton)
        markerAbove.isHidden = true
        markerBelow.isHidden = true
        stepper.isHidden = true
        filterButton.addTarget(self, action: #selector(filtersTapped), for: .touchUpInside)
        markerAbove.addTarget(self, action: #selector(markerTapped(_:)), for: .touchUpInside)
        markerBelow.addTarget(self, action: #selector(markerTapped(_:)), for: .touchUpInside)
        stepper.previousButton.addTarget(self, action: #selector(previousTapped), for: .touchUpInside)
        stepper.nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        // A finger on ‹ › or a marker: the selection haptic is woken so it plays without delay.
        for control in [markerAbove, markerBelow, stepper.previousButton, stepper.nextButton] as [UIControl] {
            control.addTarget(self, action: #selector(selectionTouchDown), for: .touchDown)
        }
        stepper.valueLabel.onIncrement = { [weak self] in self?.step(by: 1, fromAdjustable: true) }
        stepper.valueLabel.onDecrement = { [weak self] in self?.step(by: -1, fromAdjustable: true) }
        filterButton.setCount(currentFilters.badgeCount(scope: PinsSessionState.shared.scope,
                                                        runningVersion: context.runningVersion))
        relay.controller = self
    }

    /// The session's filters (or where the sheet starts), without statuses the project no longer
    /// offers or invalid versions: what the query, the badge and the sheet use.
    var currentFilters: PinFilters {
        (PinsSessionState.shared.filters ?? PinFilters.initial(runningVersion: context.runningVersion))
            .sanitized(knownStatusIds: context.setup.statuses.map(\.id))
    }

    var isThreadOpen: Bool { threadPopover != nil }

    /// The open thread's card, for VoiceOver's focus.
    var threadCard: UIView? { threadPopover }

    /// Pin mode draws something of its own on this screen: a numbered pin (the person's own
    /// included, on screen or behind an edge marker, with the stepper), a review pin, or App
    /// Review's open-a-screen tip. The sandbox samples show only without any of these.
    var hasScreenContent: Bool { !pins.isEmpty || !reviewPins.isEmpty || askCard != nil }

    /// What this screen has isn't known yet: the pins' fetch, the review pins' fetch or the tip's
    /// check is still in flight.
    var isLoadingScreenContent: Bool { isStartingLoad || loadTask != nil || reviewLoadTask != nil || isCheckingAsk }

    /// Whether the numbered pins and their controls (the filter button, the stepper) are on, as
    /// opposed to App Review's layer alone.
    var showsNumberedPins: Bool { context.numberedPins }

    // MARK: Loading

    /// Fetches the pins for the screen with the session's filters and scope. `choiceChanged`: the
    /// filters (or Show: All | Mine) just changed, so a failed fetch clears the pins (the old ones don't
    /// match the new choice) instead of keeping them.
    func reload(choiceChanged: Bool = false) {
        guard !isTornDown else { return }
        isStartingLoad = true
        defer {
            isStartingLoad = false
            screenContentChanged()
        }
        startReview()
        probeModeration()
        generation += 1
        let session = generation
        loadTask?.cancel()
        loadTask = nil
        guard context.numberedPins, let screen = context.screen, !screen.isEmpty else {
            apply(PinsPage(pins: [], versions: []), emit: false)
            return
        }
        let query = currentFilters.query(screen: screen, scope: PinsSessionState.shared.scope)
        queries.append(query)
        let oldKey = context.sharedClassScreen.flatMap { $0.isEmpty || $0 == screen ? nil : $0 }
        let oldQuery = oldKey.map { currentFilters.query(screen: $0, scope: PinsSessionState.shared.scope) }
        if let oldQuery { queries.append(oldQuery) }
        if queries.count > 20 { queries.removeFirst(queries.count - 20) }
        let client = self.client
        loadTask = Task { @MainActor [weak self] in
            // The client's calls run off the main thread; the results come back here.
            let result = await client.pins(query)
            // The old shared key's pins (an unnamed sheet only), once the sheet's own came back.
            var oldResult: Result<PinsPage, APIFailure>?
            if let oldQuery, case .success = result, !Task.isCancelled { oldResult = await client.pins(oldQuery) }
            guard !Task.isCancelled, let self, !self.isTornDown, self.generation == session else { return }
            self.loadTask = nil
            switch result {
            case .success(let page):
                // The old key's pins after the sheet's own (a failed fetch of them: none).
                var oldPage = PinsPage(pins: [], versions: [])
                if case .success(let found)? = oldResult { oldPage = found }
                self.apply(page, sharedClassPage: oldPage, emit: true)
            case .failure:
                PintivUILog.debug("pins load failed")
                // After a new choice the old pins would show under it: cleared (the versions
                // stay for the sheet). Otherwise kept as they were. Nothing is shown about it.
                if choiceChanged { self.apply(PinsPage(pins: [], versions: self.versions), emit: false) }
            }
            self.screenContentChanged()
        }
    }

    @_optimize(size)
    private func apply(_ page: PinsPage, sharedClassPage: PinsPage? = nil, emit: Bool) {
        let sharedClassPins = sharedClassPage?.pins ?? []
        // A review pin's thread isn't one of these pins: it stays open.
        if case .reviewPin = threadAnchor {} else { closeThread() }
        // A new page (a reload, the filters): threads fetched for the last one may be older than it.
        clearAhead()
        let ownIds = Set(page.pins.prefix(PinsPage.maxPins).map(\.id))
        let all = withoutGone(Array(page.pins.prefix(PinsPage.maxPins)) + sharedClassPins.filter { !ownIds.contains($0.id) })
        // One sort: the sheet's own pins by number, then the old key's by number.
        let sorted = all.sorted { a, b in
            let (aOld, bOld) = (!ownIds.contains(a.id), !ownIds.contains(b.id))
            return aOld == bOld ? a.number < b.number : !aOld
        }
        let own = sorted.filter { ownIds.contains($0.id) }
        let old = sorted.filter { !ownIds.contains($0.id) }
        // The old key's pins numbered after the sheet's own, so no two pins share a number here.
        let firstOld = own.map(\.number).max() ?? 0
        let renumbered = old.enumerated().map { index, pin -> PinSummary in
            var pin = pin
            pin.number = firstOld + index + 1
            return pin
        }
        pins = Array((own + renumbered).prefix(PinsPage.maxPins))
        sharedClassPinIds = Set(renumbered.map(\.id))
        setAside = []
        loadOrder = [:]
        for (index, pin) in pins.enumerated() where loadOrder[pin.id] == nil { loadOrder[pin.id] = index }
        // The old key's versions too (their pins can show here), each once.
        var seen = Set<String>()
        versions = Array((page.versions + (sharedClassPage?.versions ?? [])).filter { seen.insert($0).inserted }
            .prefix(PinsPage.maxVersions))
        selectedIndex = nil
        // New pins: any spread bubble groups again.
        clusters.spread = nil
        place()
        if emit { PinsEventLog.emit(PinsEvents.shown(pins.compactMap { placements[$0.id] })) }
        screenContentChanged()
        prefetchOnScreen()
    }

    /// The first few threads on screen are loaded ahead, so opening one finds it there.
    private func prefetchOnScreen() {
        guard !isTornDown else { return }
        // The first few on screen, but a new reply (its thread's own load marks it seen) and a pin sent here.
        for pin in pins where ahead.count < InstantPins.prefetchCount && !(pin.mine && pin.newReply)
            && !InstantPins.isLocal(pin.id) && placements[pin.id].map({ !Self.isOffscreen($0.kind) }) == true {
            let model = makeThreadModel(pin: pin, client: client)
            model.load()
            ahead.append(model)
        }
        aheadAt = Date()
    }

    /// The threads loaded ahead go (a new page, pin mode's end); `id`: only that pin's.
    @inline(never)
    func clearAhead(_ id: String? = nil) {
        if id == nil {
            keptModel?.cancel()
            keptModel = nil
        }
        var kept: [PinThreadModel] = []
        for model in ahead {
            if id == nil || model.pin.id == id { model.cancel() } else { kept.append(model) }
        }
        ahead = kept
    }

    /// The screen's pins, review pins or tip changed, or a fetch ended: the overlay rechecks the
    /// sandbox samples.
    private func screenContentChanged() {
        guard !isTornDown else { return }
        overlay?.pinsModeScreenContentChanged()
    }

    /// Places the pins against the app's window as it is now (on load, and on a size change).
    /// `inLayoutPass`: called from the overlay's layout pass, which lays the pins out next (no
    /// new pass is asked for). `reusingViews`: the pins are the same ones, only moved (a scroll
    /// under pin mode): their views stay, and only those coming on screen or leaving it change.
    @_optimize(size)
    func place(inLayoutPass: Bool = false, reusingViews: Bool = false) {
        guard !isTornDown else { return }
        // Keyboard up at open: the window's layout changed since the screenshot; by position.
        let window = context.placeByScreen ? nil : context.appWindow()
        // A sheet on top: only pins anchored on it show (`PinPlacementKind.notHere`).
        let sheet = window.flatMap { ScreenName.topSheetView(appWindow: $0) }
        if !setAside.isEmpty {
            // The stepper's pin, by ID: its index changes with the merge.
            let selectedId = selectedIndex.flatMap { pins.indices.contains($0) ? pins[$0].id : nil }
            defer { selectedIndex = selectedId.flatMap { id in pins.firstIndex { $0.id == id } } }
            // Both lists are in load order: merged back into it.
            var merged: [PinSummary] = []
            var (shown, aside) = (pins[...], setAside[...])
            while let next = shown.first ?? aside.first {
                if let first = shown.first, let other = aside.first,
                   (loadOrder[other.id] ?? Int.max) < (loadOrder[first.id] ?? Int.max) {
                    merged.append(aside.removeFirst())
                } else if shown.first != nil {
                    merged.append(shown.removeFirst())
                } else {
                    merged.append(next)
                    aside.removeFirst()
                }
            }
            pins = merged
            setAside = []
        }
        placements = pins.isEmpty ? [:] : PinPlacer.place(pins, in: window, scope: sheet)
        dropPinsNotHere()
        if !reusingViews {
            // New views (or new pins): positions kept for the offset-only frames are stale.
            liveSkip = 0
            liveBase = nil
        }
        stepOrder = Self.screenOrder(pins, placements: placements, windowSize: window?.bounds.size ?? layer.bounds.size)
        let kept = reusingViews ? pinViews : []
        let old = pinViews
        pinViews = pins.compactMap { pin in
            guard let placement = placements[pin.id], !Self.isOffscreen(placement.kind) else { return nil }
            return kept.first { $0.pinId == pin.id } ?? makePinView(pin)
        }
        for view in old where !pinViews.contains(where: { $0 === view }) { view.removeFromSuperview() }
        // Under the controls, the markers and the popover.
        for view in pinViews where view.superview !== layer { layer.insertSubview(view, at: 0) }
        if !reusingViews { placeReviewPins() }
        markerAbove.setCount(offscreenPins(above: true).count)
        markerBelow.setCount(offscreenPins(above: false).count)
        updateStepper()
        applyVisibility()
        if !inLayoutPass {
            layoutRequestsForTests += 1
            overlay?.view.setNeedsLayout()
        }
    }

    /// A new pin's view, taking taps.
    @_optimize(size) @inline(never)
    private func makePinView(_ pin: PinSummary) -> NumberedPinView {
        let view = NumberedPinView(pin: pin, theme: theme)
        view.addTarget(self, action: #selector(pinTapped(_:)), for: .touchUpInside)
        view.showsHalo = pin.id == highlightedPinId
        return view
    }

    /// Takes off the pins that aren't on the sheet on show: those whose anchor isn't on it, and those
    /// under the old shared key that `isOldKeyPinHere` doesn't place on it. They're never drawn,
    /// behind an edge marker or counted by the stepper.
    @_optimize(size)
    private func dropPinsNotHere() {
        let gone = Set(pins.compactMap { pin -> String? in
            let placement = placements[pin.id]
            if placement?.kind == .notHere { return pin.id }
            if sharedClassPinIds.contains(pin.id), !Self.isOldKeyPinHere(pin, placement: placement) { return pin.id }
            return nil
        })
        guard !gone.isEmpty else { return }
        if let open = threadModel?.pin.id, gone.contains(open) { closeThread() }
        let selected = selectedIndex.flatMap { pins.indices.contains($0) ? pins[$0].id : nil }
        setAside = pins.filter { gone.contains($0.id) }
        pins.removeAll { gone.contains($0.id) }
        for id in gone { placements[id] = nil }
        selectedIndex = selected.flatMap { id in pins.firstIndex { $0.id == id } }
    }

    /// Whether a pin under the old shared key belongs on the sheet on show: placed by its target or
    /// its scroll container found on it, and the one it was placed by found by an identifier (an `id:` or a wrapper's
    /// `content:` one), never by a view path alone, which another sheet built the same way would
    /// match too.
    @_optimize(size)
    static func isOldKeyPinHere(_ pin: PinSummary, placement: PinPlacement?) -> Bool {
        guard let anchor = pin.anchor, let kind = placement?.kind else { return false }
        func identified(_ target: String) -> Bool {
            target.hasPrefix(PinViewTree.idPrefix) || target.hasPrefix(ContentAnchoring.prefix)
        }
        switch kind {
        case .anchored, .offscreenAbove, .offscreenBelow:
            // Placed by its target: that target must be the identified one (its scroll container's
            // identifier wasn't looked up for this placement).
            return identified(anchor.target)
        case .byScroll:
            return anchor.scroll.map { identified($0.container) } == true
        case .byScreen, .notHere:
            return false
        }
    }

    static func isOffscreen(_ kind: PinPlacementKind) -> Bool {
        kind == .offscreenAbove || kind == .offscreenBelow
    }

    func offscreenPins(above: Bool) -> [PinSummary] {
        pins.filter { placements[$0.id]?.kind == (above ? .offscreenAbove : .offscreenBelow) }
    }

    /// The pin nearest the screen above it (the lowest of those above) or below it (the highest of
    /// those below): what "↑ n above" and "↓ n below" bring into view.
    @_optimize(size)
    func nearestOffscreenPin(above: Bool) -> PinSummary? {
        let kind: PinPlacementKind = above ? .offscreenAbove : .offscreenBelow
        var found: String?
        for id in stepOrder where placements[id]?.kind == kind {
            found = id
            if !above { break }
        }
        guard let found else { return nil }
        return pins.first { $0.id == found }
    }

    /// The pins in screen order, top to bottom: those above the screen first, then those on it,
    /// then those below; within each by where their content is (top to bottom, then left to
    /// right), then by number.
    @_optimize(size)
    static func screenOrder(_ pins: [PinSummary], placements: [String: PinPlacement], windowSize: CGSize) -> [String] {
        func band(_ kind: PinPlacementKind?) -> Int {
            switch kind {
            case .offscreenAbove: return 0
            case .offscreenBelow: return 2
            default: return 1
            }
        }
        func spot(_ placement: PinPlacement?) -> CGPoint {
            guard let placement else { return .zero }
            if let point = placement.point { return point }
            return CGPoint(x: placement.normalized.x * windowSize.width, y: placement.normalized.y * windowSize.height)
        }
        // Sorted as `PinSummary`s (the type pins are already sorted as), keyed on the fly.
        return pins.sorted { a, b in
            let (pa, pb) = (placements[a.id], placements[b.id])
            let (ba, bb) = (band(pa?.kind), band(pb?.kind))
            if ba != bb { return ba < bb }
            let (sa, sb) = (spot(pa), spot(pb))
            if abs(sa.y - sb.y) > 0.5 { return sa.y < sb.y }
            if abs(sa.x - sb.x) > 0.5 { return sa.x < sb.x }
            return a.number < b.number
        }.map(\.id)
    }

    /// The app scrolled a frame under pin mode: the pins are placed again from the live layout
    /// (those leaving the screen join the markers, whose counts follow) and laid out at once.
    /// `driving`: the scroll view being moved. When placing took longer than `liveFrameBudget`
    /// (an app with a very large view tree), the next few frames only move the pins inside that
    /// scroll view with its offset, so the main thread stays free for the app's own drawing.
    @_optimize(size)
    func followLiveLayout(driving scrollView: UIScrollView? = nil) {
        guard !isTornDown else { return }
        if liveSkip > 0, let scrollView, let base = liveBase, base.view === scrollView {
            liveSkip -= 1
            let shift = scrollView.pintivContentShift(since: base.offset)
            for view in pinViews {
                guard let center = view.liveStart, shift.x.isFinite, shift.y.isFinite else { continue }
                view.center = CGPoint(x: center.x + shift.x, y: center.y + shift.y)
            }
            // A thread kept open (pintiv's nudge to fit it) follows its pin.
            if isThreadOpen { layoutThread() }
            return
        }
        let began = CACurrentMediaTime()
        place(inLayoutPass: true, reusingViews: true)
        relayout()
        let cost = CACurrentMediaTime() - began
        let budget = max(Self.liveFrameBudget, 0.0001)
        liveSkip = cost > budget && cost.isFinite ? min(Self.maxLiveSkip, Int(cost / budget)) : 0
        liveBase = nil
        guard liveSkip > 0, let scrollView else { return }
        for view in pinViews {
            view.liveStart = placements[view.pinId]?.source?.isDescendant(of: scrollView) == true ? view.center : nil
        }
        liveBase = LiveBase(view: scrollView, offset: scrollView.contentOffset)
    }

    /// The longest a frame's placement may take before the next frames move the pins by the
    /// offset alone (`followLiveLayout`), and how many frames at most.
    static var liveFrameBudget: CFTimeInterval = 0.004
    static let maxLiveSkip = 4

    // MARK: Visibility and fading

    /// Text-only: the pins and their controls hide.
    func setSuppressed(_ suppressed: Bool) {
        guard suppressed != isSuppressed else { return }
        isSuppressed = suppressed
        if suppressed {
            closeThread()
            dismissFilters()
        }
        applyVisibility()
    }

    /// The dock came up for a comment (or went): the pins stay in sight but take no taps, the
    /// filter button stays but waits, the stepper and the markers hide. An open thread or filters
    /// sheet closes.
    func setComposing(_ composing: Bool) {
        guard composing != isComposing else { return }
        isComposing = composing
        if composing {
            closeThread()
            dismissFilters()
        }
        applyVisibility()
        overlay?.view.setNeedsLayout()
    }

    /// The drawing tools opened (the pins step aside) or folded (they come back).
    func setSteppedAside(_ steppedAside: Bool) {
        guard steppedAside != isSteppedAside else { return }
        isSteppedAside = steppedAside
        if steppedAside { closeThread() }
        applyVisibility()
        overlay?.view.setNeedsLayout()
    }

    private func applyVisibility() {
        let hidden = isSuppressed
        let pinsHidden = hidden || isSteppedAside
        let controlsHidden = pinsHidden || isComposing
        let tappable = !isComposing
        // A pin inside a bubble stays hidden; the bubble takes taps as a pin does.
        if pinsHidden || isComposing { clusters.spread = nil }
        for view in pinViews {
            view.isHidden = pinsHidden || clusters.hidden.contains(.pin(view.pinId))
            view.isUserInteractionEnabled = tappable
            view.isAccessibilityElement = tappable
        }
        for view in clusters.bubbles {
            view.isHidden = pinsHidden || view.members.isEmpty
            view.isUserInteractionEnabled = tappable
            view.isAccessibilityElement = tappable
        }
        clusters.disc.isHidden = pinsHidden || clusters.spread == nil
        for view in reviewPinViews {
            view.isHidden = pinsHidden || clusters.hidden.contains(.review(view.pinId))
            view.isUserInteractionEnabled = tappable
            view.isAccessibilityElement = tappable
        }
        // App Review's tip steps aside while a thread is open, the drawing tools are out or a comment
        // is being written.
        askCard?.isHidden = controlsHidden || isThreadOpen
        filterButton.isHidden = hidden || !context.numberedPins
        // Always live in pin mode, also while a comment is open or its pin waits: a disabled button
        // let the tap through to the screen, which moved the waiting pin onto it.
        filterButton.isEnabled = true
        filterButton.accessibilityTraits = .button
        stepper.isHidden = controlsHidden || pins.isEmpty
        markerAbove.isHidden = controlsHidden || holdsMarkers || offscreenPins(above: true).isEmpty
        markerBelow.isHidden = controlsHidden || holdsMarkers || offscreenPins(above: false).isEmpty
    }

    /// The comment sheet is on its way down: "↑ N above" and "↓ N below" wait until it has closed.
    private(set) var holdsMarkers = false

    func holdMarkers() {
        guard !holdsMarkers else { return }
        holdsMarkers = true
        applyVisibility()
    }

    /// The sheet has closed: the markers show, fading in (Reduce Motion too: a fade is no movement).
    @_optimize(size)
    func releaseMarkers(animated: Bool) {
        guard holdsMarkers else { return }
        holdsMarkers = false
        guard !isTornDown else { return }
        applyVisibility()
        let shown = [markerAbove, markerBelow].filter { !$0.isHidden }
        guard animated, !shown.isEmpty else { return }
        let alpha = controlsAlpha
        shown.forEach { $0.alpha = 0 }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            shown.forEach { $0.alpha = alpha }
        }
    }

    /// While a finger is down, every control fades (inside the overlay's animation).
    func setControlsAlpha(_ alpha: CGFloat) {
        controlsAlpha = alpha
        for view in [filterButton, stepper, markerAbove, markerBelow] as [UIView] { view.alpha = alpha }
        askCard?.alpha = alpha
    }

    // MARK: Layout

    /// Lays out the pins and the controls: the top strip (× and the filter button) comes from the
    /// overlay; every control slides along its edge away from the pins (pins win), the strip's
    /// two along their row only, clear of the cutout's widest state. Returns ×'s frame.
    @discardableResult
    func layout(bounds: CGRect, safe: CGRect, strip: TopStripGeometry.Layout) -> CGRect {
        lastStrip = (bounds, safe, strip)
        layer.frame = bounds
        guard let overlay else { return strip.close }
        let geometry = overlay.geometry
        for view in pinViews {
            guard let placement = placements[view.pinId] else { continue }
            let point = geometry.overlayPoint(forNormalized: placement.normalized)
            guard point.x.isFinite, point.y.isFinite else { continue }
            view.bounds = CGRect(x: 0, y: 0, width: NumberedPinView.touchSide, height: NumberedPinView.touchSide)
            view.center = point
            Self.applyClip(placement.clip, to: view, geometry: geometry)
        }
        for view in reviewPinViews {
            guard let pin = reviewPins.first(where: { $0.id == view.pinId }) else { continue }
            let point = geometry.overlayPoint(forNormalized: CGPoint(x: pin.x, y: pin.y))
            guard point.x.isFinite, point.y.isFinite else { continue }
            view.bounds = CGRect(x: 0, y: 0, width: TeamPinView.touchSide, height: TeamPinView.touchSide)
            view.center = point
        }
        // Overlapping pins group into bubbles (or spread) where they are now: after a rotation, a
        // zoom or pan, a reload.
        var pinRects = layoutClusters(within: safe)
        for view in pinViews where !view.isHidden { pinRects.append(view.circleFrame.insetBy(dx: -2, dy: -2)) }
        for view in reviewPinViews where !view.isHidden { pinRects.append(view.circleFrame.insetBy(dx: -2, dy: -2)) }
        // The person's own pins just sent are pins too: the controls never sit on one.
        for frame in overlay.shownSentPinFrames() { pinRects.append(layer.convert(frame, from: overlay.view)) }
        reportReplyDots()

        // The top strip: the visual buttons slide; their touch targets (4 pt around) keep clear of
        // the keep-out (the cutout's widest state).
        let edge = (TopStripGeometry.touchSide - TopStripGeometry.buttonSide) / 2
        let topObstacles = pinRects + (strip.keepOut.map { [$0.insetBy(dx: -edge, dy: 0)] } ?? [])
        let filter = strip.filter ?? strip.close
        let top = PinsWin.place([strip.close, filter], avoiding: topObstacles, within: strip.band, axis: .horizontal)
        let placedClose = top.count == 2 ? top[0] : strip.close
        filterButton.frame = top.count == 2 ? top[1] : filter
        let stripBottom = max(placedClose.maxY, filterButton.frame.maxY)

        // App Review's tip at the bottom, 16 pt from each side, on the safe area's bottom.
        var askFrame: CGRect?
        if let card = askCard, !card.isHidden {
            let width = min(ReviewAskCardView.maxWidth, max(0, safe.width - 2 * ThreadCardFrame.sideMargin))
            let size = card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let frame = CGRect(x: (safe.midX - width / 2).rounded(), y: (safe.maxY - size.height).rounded(),
                               width: width, height: size.height)
            card.frame = frame
            askFrame = frame
        }
        // The stepper at the bottom center, inside the safe area (above the tip while it shows).
        let band = CGRect(x: safe.minX + 8, y: bounds.minY, width: max(0, safe.width - 16), height: bounds.height)
        let stepperWidth = min(stepper.preferredWidth, band.width)
        let stepperBottom = askFrame.map { $0.minY } ?? safe.maxY
        var stepperFrame = CGRect(x: (bounds.midX - stepperWidth / 2).rounded(),
                                  y: stepperBottom - Self.edgeMargin - PinsStepperView.height,
                                  width: stepperWidth, height: PinsStepperView.height)
        stepperFrame = PinsWin.place([stepperFrame], avoiding: pinRects, within: band, axis: .horizontal).first ?? stepperFrame
        stepper.frame = stepperFrame

        // "↑ N above": always in the top row, centered between × and the filter button (fitted to
        // the room between them). "↓ N below": above the stepper, at its first pin's x.
        let topRow = Self.markerAboveFrame(close: placedClose, filter: filterButton.isHidden ? nil : filterButton.frame,
                                           bounds: bounds, preferredWidth: markerAbove.preferredWidth,
                                           keepOut: strip.keepOut)
        for marker in [markerAbove, markerBelow] {
            if marker.isAbove {
                marker.frame = topRow
                continue
            }
            let width = min(marker.preferredWidth, band.width)
            let first = nearestOffscreenPin(above: marker.isAbove)
            let targetX = first.flatMap { placements[$0.id] }.map { geometry.overlayPoint(forNormalized: $0.normalized).x }
                ?? bounds.midX
            let x = min(max(targetX - width / 2, band.minX), band.maxX - width)
            let y = marker.isAbove
                ? max(stripBottom, safe.minY) + Self.edgeMargin
                : (stepper.isHidden ? stepperBottom - Self.edgeMargin : stepperFrame.minY - Self.edgeMargin) - PinsEdgeMarker.height
            let frame = CGRect(x: x.rounded(), y: y, width: width, height: PinsEdgeMarker.height)
            marker.frame = PinsWin.place([frame], avoiding: pinRects, within: band, axis: .horizontal).first ?? frame
            if !marker.isAbove {
                markerBelowBase = marker.frame
                markerBelowFloor = max(stripBottom, safe.minY) + Self.edgeMargin
            }
        }
        obstacleRects = pinRects + (stepper.isHidden ? [] : [stepperFrame]) + (askFrame.map { [$0] } ?? [])
        if let toast = reportToast {
            // At the bottom, above the stepper, on one line at a phone's width (8 pt from each edge).
            let size = toast.sizeThatFits(CGSize(width: min(480, max(0, safe.width - 16)), height: .greatestFiniteMagnitude))
            let bottom = (stepper.isHidden ? stepperBottom : stepperFrame.minY) - 12
            toast.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bottom - size.height).rounded(),
                                 width: size.width, height: size.height)
            layer.bringSubviewToFront(toast)
        }
        // "↓ n below" over the toasts at the bottom (the report toast's too): 8 pt above them.
        liftMarkerBelow()
        layoutThread()
        return placedClose
    }

    /// A pin near a bar drawn over its list is cut where its content stops showing (`clip`, 0 to 1
    /// of the screenshot); otherwise nothing masks it.
    @_optimize(size)
    static func applyClip(_ clip: CGRect?, to view: UIView, geometry: CanvasGeometry) {
        guard let clip else {
            if view.layer.mask != nil { view.layer.mask = nil }
            return
        }
        let topLeft = geometry.overlayPoint(forNormalized: CGPoint(x: clip.minX, y: clip.minY))
        let bottomRight = geometry.overlayPoint(forNormalized: CGPoint(x: clip.maxX, y: clip.maxY))
        guard topLeft.x.isFinite, topLeft.y.isFinite, bottomRight.x.isFinite, bottomRight.y.isFinite,
              let parent = view.superview else { return }
        let inParent = CGRect(x: topLeft.x, y: topLeft.y, width: max(0, bottomRight.x - topLeft.x),
                              height: max(0, bottomRight.y - topLeft.y))
        let local = view.convert(inParent, from: parent)
        let mask = view.layer.mask ?? CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = local
        CATransaction.commit()
        if view.layer.mask !== mask { view.layer.mask = mask }
    }

    /// "↑ N above"'s place: in the top row, level with ×, centered between × and the filter button
    /// (the screen's middle when there is no filter button), never over either (8 pt clear).
    /// A camera cutout between them (`keepOut`, the top row on the status bar's): the marker goes just
    /// below it instead, still centered, so the cutout never hides it.
    @_optimize(size)
    static func markerAboveFrame(close: CGRect, filter: CGRect?, bounds: CGRect, preferredWidth: CGFloat,
                                 keepOut: CGRect? = nil) -> CGRect {
        let height = PinsEdgeMarker.height
        let gap: CGFloat = 8
        let left: CGFloat, right: CGFloat
        if let filter {
            left = min(close.maxX, filter.maxX) + gap
            right = max(close.minX, filter.minX) - gap
        } else {
            // × alone: the middle of the screen, as wide as stays clear of × on both sides.
            let half = bounds.midX - (close.midX < bounds.midX ? close.maxX : bounds.maxX - close.minX) - gap
            left = bounds.midX - max(0, half)
            right = bounds.midX + max(0, half)
        }
        let room = max(0, right - left)
        let width = min(preferredWidth, room)
        let x = ((left + right) / 2 - width / 2).rounded()
        let y = (close.midY - height / 2).rounded()
        let frame = CGRect(x: x, y: y, width: width, height: height)
        guard let keepOut, !keepOut.isNull, keepOut.intersects(frame) else { return frame }
        // Under the cutout: centered on the screen below it, as wide as the screen allows.
        let below = min(preferredWidth, max(0, bounds.width - 2 * 16))
        return CGRect(x: (bounds.midX - below / 2).rounded(), y: (keepOut.maxY + gap).rounded(), width: below,
                      height: height)
    }

    /// Lays out again with the last strip (the canvas zoomed or panned).
    /// Shows a halo on the pin of feedback `id` (the item just upvoted instead of a comment); nil
    /// takes it away. A pin not on this screen shows nothing.
    @_optimize(size)
    func highlightPin(id: String?) {
        highlightedPinId = id
        for view in pinViews { view.showsHalo = id != nil && view.pinId == id }
    }

    /// "↓ n below" where the layout put it, before a toast or the saved pill lifted it, and the
    /// highest it may go (under the top strip).
    private var markerBelowBase: CGRect?
    private var markerBelowFloor: CGFloat = 0
    /// The toasts and pills at the bottom (the overlay's coordinates) that "↓ n below" keeps clear of.
    private var bottomNotes: [CGRect] = []

    /// A toast (the overlay's after Send) or the saved pill at the bottom: "↓ n below" sits 8 pt
    /// above the highest one across its width, never on top of it. `notes` are in the
    /// overlay view's coordinates.
    @_optimize(size)
    func keepMarkerClear(of notes: [CGRect]) {
        bottomNotes = notes
        liftMarkerBelow()
    }

    @_optimize(size)
    private func liftMarkerBelow() {
        guard let base = markerBelowBase, let view = layer.superview else { return }
        var frame = base
        var notes = bottomNotes.map { layer.convert($0, from: view) }
        if let toast = reportToast, !toast.isHidden, toast.superview === layer { notes.append(toast.frame) }
        for rect in notes {
            guard !rect.isEmpty, rect.maxX > frame.minX, rect.minX < frame.maxX,
                  rect.maxY > layer.bounds.midY else { continue }
            frame.origin.y = min(frame.origin.y, rect.minY - 8 - frame.height)
        }
        frame.origin.y = max(frame.origin.y, min(markerBelowFloor, base.origin.y)).rounded()
        if markerBelow.frame != frame { markerBelow.frame = frame }
    }

    func relayout() {
        guard let strip = lastStrip else { return }
        overlay?.pinsModeCloseFrameDidChange(layout(bounds: strip.bounds, safe: strip.safe, strip: strip.strip))
    }

    /// A thread opened: the pins (and bubbles) are laid out again with it, then the card; before the
    /// first layout pass, the card alone.
    func relayoutForThread() {
        if lastStrip != nil { relayout() } else { layoutThread() }
    }

    /// The person opened their own pin's thread: its new reply is seen, so the dot goes.
    private func replyOpened(_ id: String) {
        if let index = pins.firstIndex(where: { $0.id == id }) { pins[index].newReply = false }
        pinViews.first { $0.pinId == id }?.clearReplyDot()
    }

    // MARK: The stepper

    /// The person scrolled the app: the stepper counts from what shows (the open pin's place is let go).
    @_optimize(size)
    func clearSelection() {
        selectedIndex = nil
        // A jump the person took over (a drag of the app) is over: its count and its held card go.
        jumpValue = nil
        dropHeldCard()
        updateStepper()
    }

    /// The place in screen order (from 0) the stepper shows and steps from: the open pin's; at rest,
    /// the topmost pin on the screen's ("1 of 5", and "2 of 5" once the first is scrolled above);
    /// nil when none is on screen.
    var selectedPosition: Int? {
        if let selectedIndex, pins.indices.contains(selectedIndex) {
            return stepOrder.firstIndex(of: pins[selectedIndex].id)
        }
        return stepOrder.firstIndex { id in
            guard let kind = placements[id]?.kind else { return false }
            return !Self.isOffscreen(kind)
        }
    }

    @_optimize(size)
    private func updateStepper() {
        if let jumpValue {
            stepper.setValue(selected: jumpValue.selected, total: jumpValue.total)
        } else {
            stepper.setValue(selected: selectedPosition.map { $0 + 1 }, total: pins.count)
        }
        stepper.isHidden = isSuppressed || isComposing || isSteppedAside || pins.isEmpty
    }

    @objc private func previousTapped() { step(by: -1) }
    @objc private func nextTapped() { step(by: 1) }
    @objc private func selectionTouchDown() { Haptics.prepareForSelection() }

    /// Steps to the next (or previous) pin in screen order, off-screen ones included: the app
    /// scrolls so it sits near the middle of the screen (as near as the content allows), then its
    /// thread opens. `fromAdjustable`: VoiceOver's swipe on the stepper; focus stays on it (the new
    /// value is announced) so the next swipe steps again.
    @_optimize(size)
    func step(by delta: Int, fromAdjustable: Bool = false) {
        guard !pins.isEmpty, !isSuppressed, !isComposing else { return }
        if stepOrder.count != pins.count { stepOrder = pins.map(\.id) }
        let count = stepOrder.count
        let position: Int
        if let current = selectedPosition {
            position = ((current + delta) % count + count) % count
        } else {
            position = delta >= 0 ? 0 : count - 1
        }
        guard let index = pins.firstIndex(where: { $0.id == stepOrder[position] }) else { return }
        // One pin whose thread is already open: nothing changes, so nothing is felt.
        let wasShowing = isThreadOpen && selectedIndex == index
        selectedIndex = index
        jumpValue = (position + 1, count)
        updateStepper()
        bringToMiddleAndOpen(pins[index], movesFocus: !fromAdjustable) { [weak self] in
            guard let self else { return }
            if !wasShowing, self.isThreadOpen { Haptics.pinStepped() }
            PinsEventLog.emit(.stepped)
            UIAccessibility.post(notification: .announcement, argument: self.stepper.valueLabel.text)
        }
    }

    /// Scrolls the app so `pin` sits near the middle of the screen (nothing to scroll: at once),
    /// then opens its thread, on the pin (or on its marker, when the content can't bring it on
    /// screen), and calls `then`.
    @_optimize(size)
    @_semantics("optimize.sil.specialize.generic.never") @inline(never)
    private func bringToMiddleAndOpen(_ pin: PinSummary, movesFocus: Bool, then: @escaping () -> Void) {
        holdCardForJump()
        planAndJump(pin, movesFocus: movesFocus, then: then)
    }

    @_optimize(size)
    @_semantics("optimize.sil.specialize.generic.never") @inline(never)
    private func planAndJump(_ pin: PinSummary, movesFocus: Bool, then: @escaping () -> Void) {
        let placement = placements[pin.id]
        // Decided once, before anything moves: the card's height (as last laid out, or as loaded
        // ahead), its side, and where the pin goes for the whole card to fit. The app scrolls once.
        plannedCard = nil
        var towardY: CGFloat?
        if let point = placement?.point, point.x.isFinite, point.y.isFinite, let room = cardRoom() {
            let natural = expectedCardHeight(for: pin, width: room.width)
            // With room to spare for a little more content (a measure off screen can be a few lines
            // short of the card's own), so the whole card still fits as it grows, away from its pin.
            let wanted = max(80, natural) + PinThreadPopoverView.arrowSize.height + (natural > 0 ? Self.cardSlack : 0)
            let half = NumberedPinView.diameter / 2
            let onScreen = placement?.kind != .offscreenAbove && placement?.kind != .offscreenBelow
            let inView = onScreen && point.y - half >= room.top && point.y + half <= room.bottom
            let plan = Self.planCard(pinY: point.y, pinHeight: NumberedPinView.diameter, inView: inView,
                                     middleY: room.middle, wanted: wanted, topLimit: room.top, bottomLimit: room.bottom)
            plannedCard = (pin.id, plan.pointsUp, natural)
            towardY = plan.pinY
        }
        fadesInNextCard = true
        let open = { [weak self] in
            guard let self else { return }
            self.jumpValue = nil
            guard !self.isTornDown, !self.isSuppressed, !self.isComposing,
                  let index = self.pins.firstIndex(where: { $0.id == pin.id }) else {
                self.dropHeldCard()
                self.plannedCard = nil
                self.fadesInNextCard = false
                if !self.isTornDown { self.updateStepper() }
                return
            }
            self.selectedIndex = index
            self.updateStepper()
            let kind = self.placements[pin.id]?.kind
            let anchor: ThreadAnchor = kind == .offscreenAbove || kind == .offscreenBelow
                ? .marker(above: kind == .offscreenAbove) : .pin(pin.id)
            self.openThread(for: self.pins[index], anchor: anchor, movesFocus: movesFocus)
            then()
        }
        guard let overlay else {
            open()
            return
        }
        // When the app moves, the open thread stays as a held card; the new one fades in where the
        // pin lands, on its decided side.
        overlay.bringToMiddle(point: placement?.point, source: placement?.source, towardY: towardY, then: open)
    }

    // MARK: Taps

    @objc private func pinTapped(_ sender: NumberedPinView) {
        guard !isComposing, let index = pins.firstIndex(where: { $0.id == sender.pinId }) else { return }
        if threadAnchor == .pin(sender.pinId) {
            closeThread()
            return
        }
        selectedIndex = index
        updateStepper()
        // As a step does: the card's side and place decided first; the app scrolls once when the
        // whole card doesn't fit beside the pin where it is.
        bringToMiddleAndOpen(pins[index], movesFocus: true) { PinsEventLog.emit(.opened) }
    }

    /// Opens the thread of the pin numbered `number` (as a tap on it would). For tests and actions.
    func openPin(number: Int) {
        guard let view = pinViews.first(where: { $0.number == number }) else { return }
        pinTapped(view)
    }

    /// Open on the notice that a reply wasn't sent: the thread kept under `key` (`ThreadUnsent`)
    /// opens in place when its pin is on this screen, its words in the field. False when it isn't.
    @discardableResult
    @_optimize(size) func openKeptThread(_ key: String) -> Bool {
        guard overlay != nil, !isTornDown, !isComposing else { return false }
        if key.hasPrefix("r:") {
            let id = String(key.dropFirst(2))
            guard reviewPins.contains(where: { $0.id == id }) else { return false }
            openReviewPin(id: id)
            return true
        }
        guard key.hasPrefix("f:") else { return false }
        let id = String(key.dropFirst(2))
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return false }
        selectedIndex = index
        updateStepper()
        bringToMiddleAndOpen(pins[index], movesFocus: true) { PinsEventLog.emit(.opened) }
        return true
    }

    /// Whether the thread kept under `key` has its pin on this screen (`openKeptThread` opens it).
    @_optimize(size) func hasKeptThreadPin(_ key: String) -> Bool {
        guard overlay != nil, !isTornDown else { return false }
        if key.hasPrefix("r:") { return reviewPins.contains { $0.id == String(key.dropFirst(2)) } }
        return key.hasPrefix("f:") && pins.contains { $0.id == String(key.dropFirst(2)) }
    }

    /// "↑ n above" or "↓ n below": the nearest pin that way comes to the middle of the screen,
    /// and its thread opens.
    @_optimize(size)
    @objc private func markerTapped(_ sender: PinsEdgeMarker) {
        guard let pin = nearestOffscreenPin(above: sender.isAbove),
              let index = pins.firstIndex(where: { $0.id == pin.id }) else { return }
        let wasShowing = isThreadOpen && selectedIndex == index
        selectedIndex = index
        updateStepper()
        PinsEventLog.emit(.markerTapped)
        bringToMiddleAndOpen(pin, movesFocus: true) { [weak self] in
            guard let self else { return }
            if !wasShowing, self.isThreadOpen { Haptics.pinStepped() }
            PinsEventLog.emit(.opened)
        }
    }

    /// A tap on the screenshot: closes an open thread and groups spread pins again (and says it
    /// took the tap, so no pin drops).
    func handleCanvasTap() -> Bool {
        let wasOpen = isThreadOpen
        closeThread()
        let grouped = collapseSpread()
        return wasOpen || grouped
    }

    // MARK: Show: All | Mine (the filters sheet's first row)

    /// Show: All | Mine changed (applied from the filters sheet). Doesn't reload: the caller does.
    /// True when it changed.
    @discardableResult
    func setScope(_ scope: PinsScope) -> Bool {
        guard !isTornDown else { return false }
        let state = PinsSessionState.shared
        guard state.scope != scope else { return false }
        state.scope = scope
        PinsEventLog.emit(.scopeChanged(scope))
        return true
    }

    // MARK: The thread

    private func openThread(for pin: PinSummary, anchor: ThreadAnchor, movesFocus: Bool = true) {
        guard overlay != nil, !isTornDown else { return }
        // A step to the pin already open reopens it in place: not another thread opened.
        if (threadModel?.pin.id ?? heldThreadPinId) != pin.id {
            CommentEvents.threadOpened(from: .pinMode)
            if pin.fixed { AnswersEvents.fixedPinOpened() }
        }
        heldThreadPinId = nil
        let hadNewReply = pin.newReply
        var pin = pin
        if pin.mine, pin.newReply {
            // The server marks the reply seen with the thread's fetch; the dot goes now and stays
            // gone until a reload says otherwise.
            AnswersEvents.newReplyOpened()
            replyOpened(pin.id)
            pin.newReply = false
        }
        // A pin outside the spread bubble: it groups again (the pin opened leaves its own bubble).
        if clusters.spread?.contains(.pin(pin.id)) != true { clusters.spread = nil }
        closeThread()
        // Its model loaded ahead, when it's for this very pin (a new reply, marked seen by the
        // thread's own load, never is) and fresh; else a new one.
        let index = ahead.firstIndex { $0.pin == pin }
        let fresh = Date().timeIntervalSince(aheadAt) <= InstantPins.prefetchFresh
        // A load ahead that failed is tried again as a new open (its failure stays quiet).
        // Opened again a moment after it closed: its thread as loaded then, whole before it shows (a
        // new reply's thread is always fetched: its own load marks the reply seen).
        let kept = keptModel.flatMap { kept in
            kept.pin.id == pin.id && !hadNewReply && Date().timeIntervalSince(keptAt) <= InstantPins.prefetchFresh
                && kept.reopen() ? kept : nil
        }
        keptModel = nil
        let model = kept
            ?? index.flatMap { fresh && ahead[$0].loadState != .failed ? ahead.remove(at: $0) : nil }
            ?? makeThreadModel(pin: pin, client: client)
        clearAhead(pin.id)
        presentThread(model, anchor: anchor, movesFocus: movesFocus)
    }

    /// A just-sent pin's thread, at once from its own words, with Edit and Delete (`onDelete` before
    /// it lands). `onGone`: it was deleted (its pin goes).
    func openSentThread(_ sent: SentPin, onDelete: @escaping (SentPin) -> Result<Void, APIFailure>,
                        onGone: @escaping (SentPin) -> Void) {
        guard overlay != nil, !isTornDown, !isComposing, sent.opens else { return }
        if openSent === sent, isThreadOpen { return closeThread() }
        // As any pin's opening: counted once, as a thread opened in pin mode.
        CommentEvents.threadOpened(from: .pinMode)
        PinsEventLog.emit(.opened)
        clusters.spread = nil
        closeThread()
        selectedIndex = nil
        updateStepper()
        let model = makeThreadModel(pin: sent.summary, client: client)
        model.sent = sent
        model.onDeleteSent = onDelete
        model.onDeleted = { [weak self, weak sent] _ in
            guard let self, let sent else { return }
            if self.openSent === sent { self.closeThread() }
            onGone(sent)
        }
        // Its own images, from the comment sheet's previews.
        for (index, image) in sent.images.enumerated() {
            if let url = InstantPins.localImageURL(sent.key, index: index) { MyFeedbackThumbnails.pinImages.put(image, for: url) }
        }
        presentThread(model, anchor: .pin(model.pin.id), movesFocus: true)
        openSent = sent
        // Its own words show at once: its one chance to fit, by moving it a little, is this first
        // frame's (never again when it lands or its thread loads from the server).
        fitThreadPinId = model.pin.id
        threadLoadEnded()
    }

    private func makeThreadModel(pin: PinSummary, client: PinsClient) -> PinThreadModel {
        let model = PinThreadModel(pin: pin, statuses: context.setup.statuses, client: client)
        model.onPickImages = ImagePickerPresenter.threadPicker { [weak overlay] in overlay }
        model.onPinChanged = { [weak self] changed in self?.pinChanged(changed) }
        // Nothing reports once pin mode ended (`tearDown` also cancels the model).
        model.onReplySent = { [weak self] in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(.replySent)
            // A feature turned off while they wrote it goes now.
            self.overlay?.onThreadChanged?()
        }
        model.onUpvoteToggled = { [weak self] on, from in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(on ? .upvoted(from: from) : .unupvoted(from: from))
        }
        model.onReactionToggled = { [weak self] key, on in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(.reacted(key, on: on))
        }
        // The person's own feedback: ⋯ › Edit and Delete.
        model.onDeleted = { [weak self] pin in self?.ownFeedbackDeleted(pin) }
        // Someone else's: ⋯ › Report and Hide, when the server has them.
        model.moderationAllowed = moderationSupport == .supported
        model.onRequestReport = { [weak self] pin in self?.presentReport(for: pin) }
        model.onRequestHide = { [weak self] pin, name in self?.presentHide(for: pin, name: name) }
        // Once the thread is in (a run loop later, its height reported), the chance to fit it by
        // moving the pin has passed: a card that grows later never scrolls the app.
        model.onLoadEnded = { [weak self] _ in self?.threadLoadEnded() }
        return model
    }

    /// Shows `model`'s thread (loading it, unless it was loaded ahead).
    private func presentThread(_ model: PinThreadModel, anchor: ThreadAnchor, movesFocus: Bool) {
        guard let overlay else { return }
        let pinId = model.pin.id
        let host = UIHostingController(rootView: PinThreadView(model: model, theme: theme, onHeightChange: { [weak self] height in
            guard let self, height.isFinite, height > 0, abs(height - self.threadHeight) > 0.5 else { return }
            self.threadHeight = height
            self.pinViews.first { $0.pinId == pinId }?.cardHeight = height
            // A card already in sight grows (or shrinks) on its side, away from its pin, animated.
            let shown = self.threadPopover.map { $0.window != nil && $0.alpha > 0.01 } ?? false
            if shown, self.overlay?.reduceMotion() == false {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.layoutThread()
                }
            } else {
                self.layoutThread()
            }
        }, onClose: { [weak self] in self?.closeThread() }, onStep: { [weak self] delta in
            // After the gesture (or VoiceOver's action) ends: stepping replaces this popover.
            DispatchQueue.main.async { self?.step(by: delta) }
        }))
        threadModel = model
        // What was typed in this item's thread before it closed comes back.
        model.restoreUnsent()
        presentThread(host, sizer: { [weak host] width in
            host?.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
        }, anchor: anchor, overlay: overlay)
        if model.loadState == .loading, !model.isLoading { model.load() }
        // Loaded ahead: the chance to fit it by moving the pin is this first frame's (a run loop later).
        if model.loadState != .loading { threadLoadEnded() }
        model.announceLoadingIfSlow()
        // The open pin never hides in a bubble: the clusters are redone before the card is placed.
        relayoutForThread()
        crossFadeHeldCard()
        guard movesFocus, let popover = threadPopover else { return }
        focusMovesForTests += 1
        UIAccessibility.post(notification: .layoutChanged, argument: popover)
    }

    /// Where a pin should sit for its thread's card (`wanted` tall, arrow included) to fit whole beside
    /// it, and on which side (`pointsUp`: below the pin), all in the overlay's points. A pin in full
    /// view (`inView`) stays where it is when the card fits there; else the middle (`middleY`), the
    /// card below when it fits, else above; else as near the middle as the whole card allows; a card
    /// taller than the room goes below a pin near the top and scrolls inside. Decided once, before the
    /// app moves: the card never changes side afterwards.
    @_optimize(size)
    static func planCard(pinY current: CGFloat, pinHeight: CGFloat, inView: Bool, middleY: CGFloat, wanted: CGFloat,
                         topLimit: CGFloat, bottomLimit: CGFloat) -> (pinY: CGFloat, pointsUp: Bool) {
        let half = pinHeight / 2
        func fitsBelow(_ y: CGFloat) -> Bool { y + half + 4 + wanted <= bottomLimit + 0.5 }
        func fitsAbove(_ y: CGFloat) -> Bool { y - half - 4 - wanted >= topLimit - 0.5 }
        if inView, current.isFinite {
            if fitsBelow(current) { return (current, true) }
            if fitsAbove(current) { return (current, false) }
        }
        if fitsBelow(middleY) { return (middleY, true) }
        if fitsAbove(middleY) { return (middleY, false) }
        let belowY = bottomLimit - wanted - 4 - half
        if belowY - half >= topLimit + 8 { return (belowY, true) }
        let aboveY = topLimit + wanted + 4 + half
        if aboveY + half <= bottomLimit - 8 { return (aboveY, false) }
        return (topLimit + 8 + half, true)
    }

    /// The room a planned card keeps spare beyond its expected height.
    static let cardSlack: CGFloat = 48

    /// The room a card has (above the stepper, below the top row) and its width, in the layer's points.
    @_optimize(size)
    private func cardRoom() -> (top: CGFloat, bottom: CGFloat, width: CGFloat, middle: CGFloat)? {
        guard let strip = lastStrip else { return nil }
        let bounds = strip.bounds, safe = strip.safe
        let bottom = stepper.isHidden ? safe.maxY - Self.edgeMargin : stepper.frame.minY - Self.edgeMargin
        let top = max(safe.minY, filterButton.frame.maxY) + Self.edgeMargin
        let width = ThreadCardFrame.horizontal(containerMinX: bounds.minX, containerWidth: bounds.width,
                                               pinMidX: bounds.midX).width
        guard top < bottom, width > 0 else { return nil }
        return (top, bottom, width, bounds.midY)
    }

    /// The height `pin`'s card will have: its last laid out height, else its thread's as loaded ahead
    /// (measured off screen, once), else 0 (unknown: the smallest card).
    @_optimize(size)
    private func expectedCardHeight(for pin: PinSummary, width: CGFloat) -> CGFloat {
        if let known = pinViews.first(where: { $0.pinId == pin.id })?.cardHeight, known.isFinite, known > 0 { return known }
        let kept = keptModel.flatMap { $0.pin.id == pin.id ? $0 : nil }
        guard let model = kept ?? ahead.first(where: { $0.pin.id == pin.id }), model.loadState == .loaded else { return 0 }
        // Laid out in the layer (hidden), so it has the screen's traits as the card will, and read
        // the way the card reports its own height.
        var reported: CGFloat = 0
        let sizer = UIHostingController(rootView: PinThreadView(model: model, theme: theme,
                                                                onHeightChange: { reported = $0 }))
        sizer.view.isHidden = true
        sizer.view.frame = CGRect(x: 0, y: 0, width: width, height: 2_000)
        layer.addSubview(sizer.view)
        sizer.view.setNeedsLayout()
        sizer.view.layoutIfNeeded()
        sizer.view.removeFromSuperview()
        let height = reported > 0 ? reported
            : sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return height.isFinite && height > 0 && height < 10_000 ? height : 0
    }

    /// A step starts with a card open: the card closes (its thread let go as any close) but stays
    /// where it is while the app moves, until the next card fades in over it.
    @_optimize(size)
    private func holdCardForJump() {
        dropHeldCard()
        guard let popover = threadPopover, popover.superview === layer, !popover.isHidden else { return }
        closeThread(holdingCard: true)
        heldCardGeneration &+= 1
        let generation = heldCardGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.heldCardTimeout) { [weak self] in
            guard let self, self.heldCardGeneration == generation else { return }
            self.fadeOutHeldCard()
        }
    }

    /// The next card is placed: it fades in over the held picture, which fades out (Reduce Motion
    /// too: a fade is no movement).
    @_optimize(size)
    private func crossFadeHeldCard() {
        let fades = fadesInNextCard
        fadesInNextCard = false
        guard let popover = threadPopover else { return }
        guard let still = heldCard else {
            // No card before it: it fades in at its place.
            if fades, popover.window != nil {
                popover.alpha = 0
                UIView.animate(withDuration: Self.cardFadeDuration, delay: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
                    popover.alpha = 1
                }
            }
            return
        }
        let host = heldHost
        heldCard = nil
        heldHost = nil
        heldCardGeneration &+= 1
        layer.bringSubviewToFront(still)
        layer.insertSubview(popover, aboveSubview: still)
        // The next card fades in over the open one, which stays solid under it (the app never shows
        // through two half cards); once the next is whole, what's left of the open one fades out.
        popover.alpha = 0
        UIView.animate(withDuration: Self.cardFadeDuration, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
            popover.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: Self.heldCardFadeOut, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                still.alpha = 0
            } completion: { _ in
                Self.remove(still, host: host)
            }
        }
    }

    /// How long what's left of the open card takes to go once the next one is whole.
    static let heldCardFadeOut: TimeInterval = 0.1

    /// Takes a held card and its hosting controller off the screen.
    private static func remove(_ card: UIView, host: UIViewController?) {
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        card.removeFromSuperview()
    }

    /// No card came after the step (nothing opened): the picture fades away.
    @_optimize(size)
    private func fadeOutHeldCard() {
        heldThreadPinId = nil
        guard let still = heldCard else { return }
        let host = heldHost
        heldCard = nil
        heldHost = nil
        heldCardGeneration &+= 1
        UIView.animate(withDuration: Self.cardFadeDuration, delay: 0, options: [.beginFromCurrentState]) {
            still.alpha = 0
        } completion: { _ in
            Self.remove(still, host: host)
        }
    }

    private func dropHeldCard() {
        heldCardGeneration &+= 1
        heldThreadPinId = nil
        if let card = heldCard { Self.remove(card, host: heldHost) }
        heldCard = nil
        heldHost = nil
    }

    /// The cross-fade between two threads' cards.
    static let cardFadeDuration: TimeInterval = 0.15

    /// Puts a thread's hosting controller in a new popover (pin mode's, for every thread).
    private func presentThread(_ host: UIViewController, sizer: @escaping (CGFloat) -> CGFloat, anchor: ThreadAnchor,
                               overlay: OverlayViewController) {
        host.view.backgroundColor = .clear
        let popover = PinThreadPopoverView(theme: theme)
        popover.onEscape = { [weak self] in self?.closeThread() }
        overlay.addChild(host)
        popover.content.addSubview(host.view)
        layer.addSubview(popover)
        host.didMove(toParent: overlay)
        threadHost = host
        threadSizer = sizer
        threadPopover = popover
        threadAnchor = anchor
        threadHeight = 0
        threadPointsUp = nil
        // A card decided before the jump opens on that side, at that height.
        if let plan = plannedCard, anchor == .pin(plan.pinId) {
            threadPointsUp = plan.pointsUp
            if plan.height > 0 { threadHeight = plan.height }
        }
        plannedCard = nil
        applyVisibility()
        // The hint pill makes way for the card.
        overlay.pinsThreadDidChange()
    }

    /// Closes the popover. Its thread's load is dropped; an upvote or reply already sent
    /// finishes and still reports (its events, and the pin's counts through `pinChanged`).
    /// `dropWork`: everything still running is dropped instead (the session ended).
    /// The thread's typed words stay for its item (`ThreadUnsent`), so it shows them again when it
    /// reopens; a reply, a save or a delete in flight finishes either way.
    /// `holdingCard`: the card stays in sight, taking no touches, as the held card of a step.
    func closeThread(dropWork: Bool = false, holdingCard: Bool = false) {
        fitThreadPinId = nil
        guard let popover = threadPopover else { return }
        if !dropWork, let model = threadModel, model.loadState == .loaded, model.sent == nil {
            keptModel = model
            keptAt = Date()
        }
        if dropWork { threadModel?.cancel() } else { threadModel?.close() }
        if dropWork { reviewThreadModel?.cancel() } else { reviewThreadModel?.close() }
        if holdingCard, !dropWork {
            popover.isUserInteractionEnabled = false
            popover.accessibilityElementsHidden = true
            heldCard = popover
            heldHost = threadHost
            heldThreadPinId = threadModel?.pin.id
        } else {
            threadHost?.willMove(toParent: nil)
            threadHost?.view.removeFromSuperview()
            threadHost?.removeFromParent()
            popover.removeFromSuperview()
        }
        threadPopover = nil
        threadHost = nil
        threadSizer = nil
        threadModel = nil
        reviewThreadModel = nil
        threadAnchor = nil
        openSent = nil
        // The tip comes back once no thread is open; the hint pill too.
        if !isTornDown { applyVisibility() }
        overlay?.pinsThreadDidChange()
    }

    /// An upvote or reply result: only what it changed is merged into the list's pin (a late
    /// result never rolls back newer counts with its model's open-time snapshot).
    private func pinChanged(_ change: PinThreadChange) {
        clearAhead(change.id)
        guard !isTornDown, let index = pins.firstIndex(where: { $0.id == change.id }) else { return }
        pins[index] = change.merged(into: pins[index])
    }

    // MARK: Delete (the person's own feedback)

    /// Deleted for everyone: the thread closes and the pin goes.
    func ownFeedbackDeleted(_ pin: PinSummary) {
        guard !isTornDown else { return }
        removePin(pin.id)
    }

    /// Closes the pin's thread and takes the pin off; returns where it was in the list.
    @discardableResult
    private func removePin(_ id: String) -> Int? {
        clearAhead(id)
        if threadModel?.pin.id == id { closeThread() }
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return nil }
        pins.remove(at: index)
        selectedIndex = nil
        place()
        screenContentChanged()
        return index
    }

    // MARK: Report and hide (someone else's feedback)

    /// Asks the server, once per pin mode, whether it has the report and hide routes. Its answer
    /// reaches the thread on show and the ones loaded ahead; a server without them (`404`), or no
    /// answer, leaves ⋯ as it was (Close), with nothing said.
    @_optimize(size)
    private func probeModeration() {
        guard moderationSupport == .unknown, moderationProbe == nil, context.numberedPins else { return }
        let client = self.client
        moderationProbe = Task { @MainActor [weak self] in
            let support = ModerationSupport.from(await client.hiddenPeople())
            guard !Task.isCancelled, let self, !self.isTornDown else { return }
            self.moderationProbe = nil
            // No answer (offline, a server error): asked again at the next load.
            guard support != .unknown else { return }
            self.moderationSupport = support
            let allowed = support == .supported
            self.threadModel?.moderationAllowed = allowed
            self.ahead.forEach { $0.moderationAllowed = allowed }
        }
    }

    /// ⋯ › Report: "What’s wrong with it?" over pin mode; the thread stays under it.
    @_optimize(size)
    func presentReport(for pin: PinSummary) {
        presentModeration(ModerationSheetModel(.report, pin: pin, theme: theme, client: client), height: 470)
    }

    /// ⋯ › Hide: "Hide everything from Sam?" over pin mode.
    @_optimize(size)
    func presentHide(for pin: PinSummary, name: String?) {
        presentModeration(ModerationSheetModel(.hide, pin: pin, name: name, theme: theme, client: client), height: 330)
    }

    @_optimize(size)

    private func presentModeration(_ model: ModerationSheetModel, height: CGFloat) {
        guard let overlay, !isTornDown, overlay.presentedViewController == nil else { return }
        dropModerationModels()
        let report = model.isReport
        // Only this sheet's own answer acts: a stale one never closes a newer sheet. The pin and
        // its thread go at once, under the sheet, so the card never shows again as the sheet
        // leaves; Report's toast comes once the sheet is gone, as before.
        model.onDone = { [weak self, weak model] pin, gone in
            guard let self, let model, self.moderationModel === model else { return }
            if !report {
                self.personHidden(pin)
                self.dismissModerationSheet()
            } else if gone {
                self.feedbackGone(pin)
                self.dismissModerationSheet()
            } else {
                let index = self.takeReportedOff(pin)
                self.dismissModerationSheet { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    self.showReportToast(for: pin, at: index)
                }
            }
        }
        model.onClose = { [weak self, weak model] in
            guard let self, let model, self.moderationModel === model else { return }
            self.dismissModerationSheet()
        }
        moderationModel = model
        if isComposing { overlay.dropKeyboard() }
        let host = ModerationSheetHostingController(rootView: ModerationSheetView(model: model))
        host.onEscape = model.onClose
        host.view.backgroundColor = theme.surface
        host.view.accessibilityIdentifier = report ? "pintiv.reportSheet" : "pintiv.hideSheet"
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            // As tall as the frame's sheet, more for large text; iOS 15 has no custom height.
            if #available(iOS 16.0, *) {
                let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: height)
                let fits = UISheetPresentationController.Detent.custom(identifier: .init("pintiv.moderation")) { context in
                    min(scaled, context.maximumDetentValue)
                }
                sheet.detents = [fits, .large()]
            } else {
                sheet.detents = [.medium(), .large()]
            }
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
        // A swipe down closes it as Cancel does: its request, if any, is dropped (no answer acts
        // after the sheet is gone).
        host.presentationController?.delegate = self
        moderationHost = host
        overlay.present(host, animated: !UIAccessibility.isReduceMotionEnabled)
        ModerationEvents.emit(report ? .reasonsShown : .hideShown)
    }

    /// Report's or Hide's sheet is on show.
    var isModerationSheetOpen: Bool { moderationHost != nil }

    /// Report's and Hide's models go, their requests dropped.
    @_optimize(size)
    private func dropModerationModels() {
        moderationModel?.cancel()
        moderationModel = nil
    }

    /// The sheet was swiped away: as Cancel.
    @_optimize(size)
    func moderationSheetSwipedAway(_ host: UIViewController) {
        guard host === moderationHost || moderationHost == nil else { return }
        dropModerationModels()
        moderationHost = nil
    }

    /// Closes Report's or Hide's sheet (a swipe down closes it by itself), then `then`.
    @_optimize(size)
    private func dismissModerationSheet(then: (() -> Void)? = nil) {
        dropModerationModels()
        guard let host = moderationHost, host.presentingViewController != nil, !host.isBeingDismissed else {
            moderationHost = nil
            then?()
            return
        }
        moderationHost = nil
        let animated = !UIAccessibility.isReduceMotionEnabled
        // Still coming up (Cancel or VoiceOver's escape at once): UIKit ignores a dismiss then,
        // so it waits for the presentation to end.
        if host.isBeingPresented, let coordinator = host.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in host.dismiss(animated: animated) { then?() } }
            return
        }
        host.dismiss(animated: animated) { then?() }
    }

    /// Reported: gone for the person right away (its thread closes, its pin leaves), and the
    /// toast offers Undo for 5 seconds.
    @_optimize(size)
    func feedbackReported(_ pin: PinSummary) {
        guard !isTornDown else { return }
        showReportToast(for: pin, at: takeReportedOff(pin))
    }

    /// The reported pin's thread closes and the pin leaves; where it was, for Undo.
    private func takeReportedOff(_ pin: PinSummary) -> Int {
        markGone(pin.id)
        return removePin(pin.id) ?? pins.count
    }

    /// The server no longer shows it (a report found it gone): it goes, with nothing to undo.
    @_optimize(size)
    func feedbackGone(_ pin: PinSummary) {
        guard !isTornDown else { return }
        markGone(pin.id)
        removePin(pin.id)
    }

    /// Hidden: the pin goes at once, and the pins are fetched again so everything else of that
    /// person's goes too (the server leaves it out from now on). A report's Undo on show goes: it
    /// could bring back a pin of the person just hidden.
    @_optimize(size)
    func personHidden(_ pin: PinSummary) {
        guard !isTornDown else { return }
        markGone(pin.id)
        removePin(pin.id)
        hideReportToast()
        reload()
    }

    @_optimize(size)

    private func markGone(_ id: String) {
        dropGone(id)
        gonePinIds.append(id)
        // One in at a time: one out once over the cap, the oldest.
        if gonePinIds.count > Self.maxGone { gonePinIds.removeFirst() }
    }

    /// `id` off the gone list (it's there once at most).
    private func dropGone(_ id: String) {
        if let index = gonePinIds.firstIndex(of: id) { gonePinIds.remove(at: index) }
    }

    /// `page`'s pins less the ones reported or hidden in this pin mode.
    @_optimize(size)
    private func withoutGone(_ pins: [PinSummary]) -> [PinSummary] {
        gonePinIds.isEmpty ? pins : pins.filter { !gonePinIds.contains($0.id) }
    }

    @_optimize(size)

    private func showReportToast(for pin: PinSummary, at index: Int) {
        // An Undo already sent for an earlier toast still lands (its pin comes back).
        hideReportToast(cancelUndo: false)
        let toast = UndoToastView(theme: theme, style: .flow)
        toast.configure(text: ModerationStrings.reported)
        toast.undoButton.accessibilityHint = ModerationStrings.undoHint
        toast.accessibilityIdentifier = "pintiv.reportToast"
        toast.onUndo = { [weak self] in PintivFailSafe.run(.pins) { self?.undoReport() } }
        layer.addSubview(toast)
        reportToast = toast
        reportedPin = (pin, index)
        scheduleReportToastEnd()
        PintivAccessibility.announce(ModerationStrings.reported)
        // The hint pill makes way for the toast.
        overlay?.pinsThreadDidChange()
        overlay?.view.setNeedsLayout()
    }

    @_optimize(size)

    private func scheduleReportToastEnd() {
        reportToastTimer?.cancel()
        var seconds = Self.reportToastSeconds
        #if DEBUG
        // UI tests and screenshots: `-pintivDebugUndoSeconds 15`, as the "Sent" toast. Debug only.
        let debugSeconds = UserDefaults.standard.double(forKey: "pintivDebugUndoSeconds")
        if debugSeconds > 0 { seconds = debugSeconds }
        #endif
        reportToastTimer = MainQueueTimeout(delay: seconds, part: .pins) { [weak self] in
            guard let self, self.undoTask == nil else { return }
            self.hideReportToast()
        }
    }

    /// The toast goes (its time ran out, or pin mode ended); its Undo with it, unless
    /// `cancelUndo` is false (another toast replaces it: an Undo already sent still lands).
    @_optimize(size)
    func hideReportToast(cancelUndo: Bool = true) {
        reportToastTimer?.cancel()
        reportToastTimer = nil
        if cancelUndo { undoTask?.cancel() }
        undoTask = nil
        let hadToast = reportToast != nil
        reportToast?.removeFromSuperview()
        reportToast = nil
        reportedPin = nil
        if hadToast { overlay?.pinsThreadDidChange() }
    }

    /// The toast's Undo: `DELETE …/report`; the pin comes back where it was. On failure the toast
    /// says so and keeps Undo for another 5 seconds.
    @_optimize(size)
    func undoReport() {
        guard !isTornDown, undoTask == nil, let reported = reportedPin, let toast = reportToast else { return }
        reportToastTimer?.cancel()
        toast.undoButton.isEnabled = false
        let client = self.client
        undoTask = Task { @MainActor [weak self] in
            let result = await client.setReported(feedbackId: reported.pin.id, reason: nil)
            guard !Task.isCancelled, let self, !self.isTornDown else { return }
            let current = self.reportToast === toast
            if current { self.undoTask = nil }
            switch result {
            case .success:
                if current { self.hideReportToast() }
                self.dropGone(reported.pin.id)
                if !self.pins.contains(where: { $0.id == reported.pin.id }) {
                    self.pins.insert(reported.pin, at: min(max(0, reported.index), self.pins.count))
                    self.place()
                    self.screenContentChanged()
                }
                ModerationEvents.emit(.reportUndone)
                PintivAccessibility.announce(OwnFeedbackStrings.restoredAnnouncement)
            case .failure:
                ModerationEvents.emit(.reportUndoFailed)
                // A toast that was replaced meanwhile has nothing left to show.
                guard current else { return }
                toast.configure(text: ModerationStrings.undoFailed)
                toast.undoButton.isEnabled = true
                self.scheduleReportToastEnd()
                self.overlay?.view.setNeedsLayout()
                PintivAccessibility.announce(ModerationStrings.undoFailed)
            }
        }
    }

    private func anchorRect(_ anchor: ThreadAnchor) -> CGRect? {
        switch anchor {
        case .pin(let id):
            // A pin sent in this pin mode is the overlay's (`sentPinFrame`).
            guard let view = pinViews.first(where: { $0.pinId == id }), !view.isHidden else { return sentPinFrame?(id) }
            return view.circleFrame
        case .marker(let above):
            let marker = above ? markerAbove : markerBelow
            return marker.isHidden ? nil : marker.frame
        case .reviewPin(let id):
            guard let view = reviewPinViews.first(where: { $0.pinId == id }), !view.isHidden else { return nil }
            return view.circleFrame
        }
    }

    /// The popover under its pin (or marker) with the arrow toward it; above when there is no room.
    @_optimize(size)
    private func layoutThread() {
        guard let popover = threadPopover, let host = threadHost, let anchor = threadAnchor,
              let strip = lastStrip else { return }
        let sizer = threadSizer
        guard let target = anchorRect(anchor) else {
            closeThread()
            return
        }
        let bounds = strip.bounds, safe = strip.safe
        let across = ThreadCardFrame.horizontal(containerMinX: bounds.minX, containerWidth: bounds.width,
                                                pinMidX: target.midX)
        let width = across.width
        var natural = threadHeight
        if natural <= 0 {
            natural = sizer?(width) ?? 0
        }
        let arrow = PinThreadPopoverView.arrowSize.height
        var bottomLimit = stepper.isHidden ? safe.maxY - Self.edgeMargin : stepper.frame.minY - Self.edgeMargin
        // Above the keyboard (the reply field's), so "Add to this…" and Send stay in sight.
        let keyboard = overlay?.keyboardOverlap ?? 0
        if keyboard > 0 { bottomLimit = min(bottomLimit, bounds.maxY - keyboard - Self.edgeMargin) }
        let topLimit = max(safe.minY, filterButton.frame.maxY) + Self.edgeMargin
        let below = bottomLimit - (target.maxY + 4)
        let above = (target.minY - 4) - topLimit
        let wanted = max(80, natural.isFinite ? natural : 80) + arrow
        let pointsUp = threadPointsUp ?? (wanted <= below || below >= above)
        // Its side is kept once its real height is in: it never flips as the thread loads or grows.
        // (Chosen where the pin rests: not mid-scroll.)
        if threadHeight > 0, threadPointsUp == nil, overlay?.appScroller.isMoving != true { threadPointsUp = pointsUp }
        var height = min(wanted, max(arrow + 60, pointsUp ? below : above))
        let x = across.x
        var y = pointsUp ? target.maxY + 4 : target.minY - 4 - height
        if keyboard > 0 {
            // Either way (above the pin too, when the pin is under the keyboard), the reply field
            // and Send stay above the keyboard: moved up, and shorter when it must be.
            let keyboardTop = bounds.maxY - keyboard - Self.edgeMargin
            if y + height > keyboardTop { y = keyboardTop - height }
            if y < topLimit {
                y = topLimit
                height = max(0, keyboardTop - topLimit)
            }
        }
        popover.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height.rounded())
        popover.pointsUp = pointsUp
        if keyboard <= 0, fitThreadPinId != nil, height + 0.5 < wanted {
            fitThread(pin: target, wanted: wanted, topLimit: topLimit, bottomLimit: bottomLimit)
        }
        popover.arrowX = target.midX - popover.frame.minX
        popover.layoutIfNeeded()
        host.view.frame = popover.content.bounds
    }

    /// The open thread came in: a run loop later (its height reported), the last chance to fit it.
    @_optimize(size)
    private func threadLoadEnded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.fitThreadPinId != nil else { return }
            self.layoutThread()
            self.fitThreadPinId = nil
        }
    }

    /// Where the pin should sit so a card `wanted` tall (arrow included) fits whole beside it:
    /// below the pin when it can, else above; nil when neither fits with the pin still on screen
    /// (8 points inside the limits). `pin` is the pin's circle, in the same coordinates.
    @_optimize(size)
    static func fittingPinY(pin: CGRect, wanted: CGFloat, topLimit: CGFloat, bottomLimit: CGFloat) -> CGFloat? {
        guard pin.minY.isFinite, pin.maxY.isFinite, wanted.isFinite, topLimit < bottomLimit else { return nil }
        // Below: the pin's bottom 4 points above where the card must start.
        let belowMaxY = bottomLimit - wanted - 4
        if belowMaxY - pin.height >= topLimit + 8 { return min(pin.midY, belowMaxY - pin.height / 2) }
        // Above: the pin's top 4 points below where the card must end.
        let aboveMinY = topLimit + wanted + 4
        if aboveMinY + pin.height <= bottomLimit - 8 { return max(pin.midY, aboveMinY + pin.height / 2) }
        return nil
    }

    /// The stepper's thread is cut short: once, the app scrolls so the pin sits where the whole
    /// card fits (`fittingPinY`), the card following it.
    @_optimize(size)
    private func fitThread(pin target: CGRect, wanted: CGFloat, topLimit: CGFloat, bottomLimit: CGFloat) {
        guard let id = fitThreadPinId, threadAnchor == .pin(id), let overlay, !overlay.appScroller.isMoving,
              let y = Self.fittingPinY(pin: target, wanted: wanted, topLimit: topLimit, bottomLimit: bottomLimit),
              abs(y - target.midY) > 0.5 else { return }
        // A pin of the screen's, where it was placed; a pin sent here, where its view is in the app.
        let spot = placements[id].flatMap { placement in placement.point.map { ($0, placement.source) } }
            ?? overlay.appSpot(under: CGPoint(x: target.midX, y: target.midY))
        guard let (point, source) = spot else { return }
        fitThreadPinId = nil
        // The pin moves to where the whole card fits: its side is chosen again there.
        threadPointsUp = nil
        // The overlay's points are the app window's here (the screenshot fills the screen, unzoomed).
        overlay.nudgeApp(point: point, source: source, toY: point.y + (y - target.midY))
    }

    // MARK: Filters

    @objc private func filtersTapped() { presentFilters() }

    /// The filters sheet, presented over the overlay.
    /// The filters sheet's height when it opens (iOS 16 and later): every section and the button,
    /// at the default text size; larger text scrolls, or the sheet is pulled up to full height.
    static let filtersSheetHeight: CGFloat = 600
    @available(iOS 16.0, *)
    static var filtersDetent: UISheetPresentationController.Detent.Identifier { .init("pintiv.filters") }

    func presentFilters() {
        guard let overlay, !isTornDown, !isSuppressed, context.numberedPins,
              overlay.presentedViewController == nil else { return }
        closeThread()
        // A comment open (or its pin waiting): the keyboard goes down; the pin, the sheet and the
        // text stay as they are while Filters is open and after it.
        // Through the overlay, so a keyboard request still waiting for the field goes too (it never
        // comes back up by itself when Filters closes).
        if isComposing { overlay.dropKeyboard() }
        PinsEventLog.emit(.filtersOpened)
        let client = self.client
        let screen = context.screen
        let model = PinFiltersModel(filters: currentFilters, scope: PinsSessionState.shared.scope, versions: versions,
                                    runningVersion: context.runningVersion,
                                    statuses: context.setup.statuses, count: { filters, scope in
                                        guard let screen, !screen.isEmpty else { return nil }
                                        let result = await client.pins(filters.query(screen: screen, scope: scope))
                                        guard case .success(let page) = result else { return nil }
                                        return page.pins.count
                                    })
        model.onApply = { [weak self] filters, scope in self?.applyFilters(filters, scope: scope) }
        model.onClose = { [weak self] in self?.dismissFilters() }
        let host = PinFiltersHostingController(rootView: PinFiltersSheetView(model: model, theme: theme))
        host.onEscape = { [weak self] in self?.dismissFilters() }
        host.view.backgroundColor = theme.surface
        host.view.accessibilityIdentifier = "pintiv.filtersSheet"
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            // Tall enough for every section down to Type and "Show N pins"; a half
            // sheet hid Type under the button. iOS 15 has no custom height: it opens large.
            if #available(iOS 16.0, *) {
                let fits = UISheetPresentationController.Detent.custom(identifier: Self.filtersDetent) { context in
                    min(Self.filtersSheetHeight, context.maximumDetentValue)
                }
                sheet.detents = [fits, .large()]
            } else {
                sheet.detents = [.large()]
            }
            sheet.prefersGrabberVisible = true
        }
        filtersModel = model
        filtersHost = host
        overlay.present(host, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self, weak host] in
            guard let host else { return }
            guard let self else {
                if host.presentingViewController != nil, !host.isBeingDismissed { host.dismiss(animated: false) }
                return
            }
            self.filtersPresentationEnded(host)
        }
    }

    /// "Show N pins": the filters and Show: All | Mine (`scope`; nil keeps the current one).
    func applyFilters(_ filters: PinFilters, scope: PinsScope? = nil) {
        PinsSessionState.shared.filters = filters
        if let scope { setScope(scope) }
        let changed = filters.changedFilters(scope: PinsSessionState.shared.scope, runningVersion: context.runningVersion)
        filterButton.setCount(changed.count)
        dismissFilters()
        reload(choiceChanged: true)
        PinsEventLog.emit(.filtersApplied(count: changed.count, filters: changed))
    }

    func dismissFilters(animated: Bool = true) {
        filtersModel?.cancel()
        filtersModel = nil
        if let host = filtersHost {
            let animates = animated && !UIAccessibility.isReduceMotionEnabled
            lastFiltersDismissAnimatedForTests = animates
            // While the sheet is still being presented UIKit ignores this; the presentation's
            // completion dismisses it then (`presentFilters`), and a short, bounded retry makes
            // sure it goes even when that completion doesn't run.
            host.dismiss(animated: animates)
            Self.dismissWhenSettled(host, attempts: 20)
        }
        filtersHost = nil
    }

    /// Dismisses `host` once no presentation is running, checking every 0.1 s, `attempts` times
    /// at most (2 s). Does nothing once it is gone or being dismissed.
    private static func dismissWhenSettled(_ host: UIViewController, attempts: Int) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak host] in
            guard let host, host.presentingViewController != nil, !host.isBeingDismissed else { return }
            if host.isBeingPresented {
                dismissWhenSettled(host, attempts: attempts - 1)
            } else {
                host.dismiss(animated: false)
            }
        }
    }

    /// The filters sheet finished appearing: one no longer wanted by then (closed, or pin mode
    /// ended, while it was still being presented) goes now.
    private func filtersPresentationEnded(_ host: UIViewController) {
        guard isTornDown || filtersHost !== host else { return }
        guard host.presentingViewController != nil, !host.isBeingDismissed else { return }
        host.dismiss(animated: !isTornDown && !UIAccessibility.isReduceMotionEnabled)
    }

    /// VoiceOver's escape gesture: closes the filters sheet or the thread popover first (true
    /// when it did); false leaves it to the overlay.
    func handleEscape() -> Bool {
        if filtersHost != nil {
            dismissFilters()
            return true
        }
        if isThreadOpen {
            closeThread()
            return true
        }
        // Spread pins group again (VoiceOver's escape, as a tap outside), before pin mode closes.
        if collapseSpread() { return true }
        return false
    }

    /// Whether the filters sheet is up.
    var isFiltersOpen: Bool { filtersHost != nil }

    // MARK: A fresh config

    /// A fresh config's Branding while pin mode shows: its controls, its pins and the open thread
    /// take the new colors (the overlay crossfades them).
    func apply(theme: PintivTheme) {
        guard !isTornDown else { return }
        self.theme = theme
        filterButton.apply(theme: theme)
        stepper.apply(theme: theme)
        markerAbove.apply(theme: theme)
        markerBelow.apply(theme: theme)
        pinViews.forEach { $0.apply(theme: theme) }
        clusters.bubbles.forEach { $0.apply(theme: theme) }
        // The team's review pins are made again with the new colors, where they are.
        if !reviewPins.isEmpty {
            placeReviewPins()
            overlay?.view.setNeedsLayout()
        }
        if let host = threadHost as? UIHostingController<PinThreadView> {
            var root = host.rootView
            root.theme = theme
            host.rootView = root
        }
        // App Review's open thread too (a UIKit card).
        (threadHost as? ReviewPinThreadViewController)?.apply(theme: theme)
    }

    /// A fresh config's statuses: the open thread's chip, the filters and the next threads.
    func apply(statuses: [PinStatus]) {
        guard !isTornDown, statuses != context.setup.statuses else { return }
        context.setup.statuses = statuses
        threadModel?.statuses = statuses
    }

    // MARK: Feature off

    /// A pins call answered `403 feature_off`: pins are off for this install now. Pin mode goes
    /// back to 0.2.0's, quietly (nothing is shown about it); the person's own pin and the
    /// composer stay as they are.
    func featureTurnedOff() {
        guard !isTornDown else { return }
        PintivUILog.debug("pins feature off")
        overlay?.pinsFeatureTurnedOff()
    }

    // MARK: Teardown

    /// Pin mode ends (text-only, close): work still running is dropped and the views go.
    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        dropHeldCard()
        jumpValue = nil
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        // An upvote or reply in flight is dropped too: no events after the session ended.
        closeThread(dropWork: true)
        clearAhead()
        reviewLoadTask?.cancel()
        reviewLoadTask = nil
        hideAsk()
        hideReportToast()
        moderationProbe?.cancel()
        moderationProbe = nil
        moderationModel?.cancel()
        moderationModel = nil
        if let host = moderationHost, host.presentingViewController != nil { host.dismiss(animated: false) }
        moderationHost = nil
        // The thread's images live no longer than pin mode.
        MyFeedbackThumbnails.pinImages.clear()
        // The overlay is going: the sheet goes with it at once.
        dismissFilters(animated: false)
        layer.removeFromSuperview()
    }
}

// MARK: Report and Hide's sheet swiped away

extension PinsModeController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        PintivFailSafe.run(.pins) { moderationSheetSwipedAway(presentationController.presentedViewController) }
    }

    /// No swipe while a request is on its way: its answer is waited for.
    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        moderationModel?.state != .sending
    }
}

// MARK: App Review

extension PinsModeController {
    /// Once per pin mode, when App Review is on for this build: fetches the team's review pins for
    /// this screen and looks whether the tip shows.
    func startReview() {
        guard !isTornDown, !reviewRequested, let review = context.review else { return }
        reviewRequested = true
        showAskIfNeeded(review)
        guard let client = context.reviewClient, let screen = review.screenKey else { return }
        let app = review.setup.app
        reviewLoadTask = Task { @MainActor [weak self] in
            // The client's call runs off the main thread; the result comes back here.
            let result = await client.reviewPins(screen: screen, app: app)
            guard !Task.isCancelled, let self, !self.isTornDown else { return }
            self.reviewLoadTask = nil
            switch result {
            case .success(let pins):
                self.reviewPins = Array(pins.prefix(ReviewPin.maxPins))
                self.place()
            case .failure:
                // Nothing is shown about it: pin mode goes on without them.
                PintivUILog.debug("review pins load failed")
            }
            self.screenContentChanged()
        }
    }

    /// Makes the review pins' views (under the numbered pins' controls, over the screenshot).
    func placeReviewPins() {
        reviewPinViews.forEach { $0.removeFromSuperview() }
        reviewPinViews = reviewPins.map { pin in
            let view = TeamPinView(pin: pin, theme: theme)
            view.addTarget(self, action: #selector(reviewPinTapped(_:)), for: .touchUpInside)
            return view
        }
        // Above the numbered pins (they were inserted at the bottom), under the controls.
        for view in reviewPinViews { layer.insertSubview(view, at: pinViews.count) }
    }

    @objc func reviewPinTapped(_ sender: TeamPinView) {
        PintivFailSafe.run(.pins) {
            if threadAnchor == .reviewPin(sender.pinId) {
                closeThread()
                return
            }
            openReviewPin(id: sender.pinId)
        }
    }

    /// Opens a review pin's thread (as a tap on it would). For tests and actions too.
    func openReviewPin(id: String) {
        guard let overlay, !isTornDown, let pin = reviewPins.first(where: { $0.id == id }) else { return }
        if clusters.spread?.contains(.review(id)) != true { clusters.spread = nil }
        closeThread()
        selectedIndex = nil
        updateStepper()
        let send: ReviewPinThreadModel.Send?
        let react: ReviewPinThreadModel.React?
        if let client = context.reviewClient, let app = context.review?.setup.app {
            send = { text, key in await client.replyToReviewPin(pinId: id, text: text, app: app, idempotencyKey: key) }
            react = { replyId, key, on in
                await client.setReviewPinReaction(pinId: id, replyId: replyId, reaction: key, on: on, app: app)
            }
        } else {
            send = nil
            react = nil
        }
        let model = ReviewPinThreadModel(pin: pin, keyedSend: send, react: react)
        model.restoreUnsent()
        model.onReplied = { [weak self] reply in self?.reviewPinReplied(id: id, reply: reply) }
        model.onReacted = { [weak self] target, reactions, key, on in
            guard let self, !self.isTornDown else { return }
            self.reviewPinReacted(id: id, target: target, reactions: reactions)
            PinsEventLog.emit(.reacted(key, on: on))
        }
        model.onRolledBack = { [weak self] target, reactions in
            guard let self, !self.isTornDown else { return }
            self.reviewPinReacted(id: id, target: target, reactions: reactions)
        }
        let host = ReviewPinThreadViewController(model: model, theme: theme)
        host.onHeightChange = { [weak self] height in
            guard let self, height.isFinite, height > 0, abs(height - self.threadHeight) > 0.5 else { return }
            self.threadHeight = height
            self.layoutThread()
        }
        host.onClose = { [weak self] in self?.closeThread() }
        reviewThreadModel = model
        presentThread(host, sizer: { [weak host] width in
            host?.naturalHeight(width: width) ?? 0
        }, anchor: .reviewPin(id), overlay: overlay)
        relayoutForThread()
        PinsEventLog.emit(.reviewPinOpened)
        guard let popover = threadPopover else { return }
        focusMovesForTests += 1
        UIAccessibility.post(notification: .layoutChanged, argument: popover)
    }

    /// A reply went in: the pin's copy keeps it, so the thread shows it when opened again.
    private func reviewPinReplied(id: String, reply: PinReply) {
        guard !isTornDown, let index = reviewPins.firstIndex(where: { $0.id == id }) else { return }
        var pin = reviewPins[index]
        // A retry the server answered with the reply it made already (the same key): once.
        guard !pin.replies.contains(where: { $0.id == reply.id }) else { return }
        pin.replies.append(reply)
        if pin.replies.count > ReviewPin.maxReplies { pin.replies.removeFirst(pin.replies.count - ReviewPin.maxReplies) }
        pin.replyCount += 1
        reviewPins[index] = pin
    }

    /// The server took a reaction (or refused one, rolled back): the pin's copy keeps the
    /// message's reactions, every emoji, so the thread shows them when opened again.
    private func reviewPinReacted(id: String, target: ReactionTarget, reactions: [PinReaction]) {
        guard !isTornDown, let index = reviewPins.firstIndex(where: { $0.id == id }) else { return }
        switch target {
        case .feedback:
            reviewPins[index].reactions = reactions
        case .reply(let replyId):
            guard let reply = reviewPins[index].replies.firstIndex(where: { $0.id == replyId }) else { return }
            reviewPins[index].replies[reply].reactions = reactions
        }
    }

    // MARK: The tip

    /// The tip shows when the team asked for a screen other than this one and "Got it" wasn't
    /// tapped for this build (read off the main thread).
    private func showAskIfNeeded(_ review: ReviewPinsContext) {
        guard let screen = ReviewAskLogic.screen(openRequests: review.setup.openRequests,
                                                 current: review.screenKey ?? context.screen) else { return }
        let buildKey = review.setup.buildKey
        isCheckingAsk = true
        askStore.isDismissed(buildKey) { [weak self] dismissed in
            guard let self else { return }
            self.isCheckingAsk = false
            guard !self.isTornDown, !dismissed, self.askCard == nil else {
                self.screenContentChanged()
                return
            }
            self.showAsk(screen: screen, buildKey: buildKey)
        }
    }

    private func showAsk(screen: String, buildKey: String) {
        let card = ReviewAskCardView(screen: screen, theme: theme)
        card.onGotIt = { [weak self] in self?.askDismissed(buildKey: buildKey) }
        card.alpha = controlsAlpha
        layer.addSubview(card)
        askCard = card
        askScreen = screen
        applyVisibility()
        PinsEventLog.emit(.reviewAskShown)
        overlay?.pinsModeReviewLayerChanged()
        overlay?.view.setNeedsLayout()
        screenContentChanged()
    }

    /// "Got it": the tip goes, for this build, kept on the device.
    func askDismissed(buildKey: String) {
        guard !isTornDown, askCard != nil else { return }
        askStore.dismiss(buildKey)
        hideAsk()
        PinsEventLog.emit(.reviewAskDismissed)
        overlay?.pinsModeReviewLayerChanged()
        overlay?.view.setNeedsLayout()
        screenContentChanged()
    }

    private func hideAsk() {
        askCard?.removeFromSuperview()
        askCard = nil
        askScreen = nil
    }
}

/// Lets the pins client's watcher reach pin mode (set once it exists).
@MainActor
final class PinsFeatureOffRelay {
    weak var controller: PinsModeController?
}

/// The pins client pin mode uses: every call is passed through, and a `403 feature_off` answer is
/// reported on the main thread before the caller gets it.
final class PinsFeatureOffWatcher: PinsClient {
    let inner: PinsClient
    private let onFeatureOff: @MainActor @Sendable () -> Void

    init(_ inner: PinsClient, onFeatureOff: @escaping @MainActor @Sendable () -> Void) {
        self.inner = inner
        self.onFeatureOff = onFeatureOff
    }

    func pinsSetup() -> PinsSetup { inner.pinsSetup() }

    func pins(_ query: PinsQuery) async -> Result<PinsPage, APIFailure> { await watched(await inner.pins(query)) }

    func thread(feedbackId: String) async -> Result<PinThread, APIFailure> {
        await watched(await inner.thread(feedbackId: feedbackId))
    }

    func reply(feedbackId: String, text: String) async -> Result<PinReply, APIFailure> {
        await watched(await inner.reply(feedbackId: feedbackId, text: text))
    }

    func setUpvote(feedbackId: String, on: Bool) async -> Result<UpvoteState, APIFailure> {
        await watched(await inner.setUpvote(feedbackId: feedbackId, on: on))
    }

    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool) async -> Result<ReactionState, APIFailure> {
        await watched(await inner.setReaction(feedbackId: feedbackId, reaction: reaction, on: on))
    }

    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey,
                          on: Bool) async -> Result<ReplyReactionState, APIFailure> {
        await watched(await inner.setReplyReaction(feedbackId: feedbackId, replyId: replyId, reaction: reaction, on: on))
    }

    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool,
                     from: String?) async -> Result<ReactionState, APIFailure> {
        await watched(await inner.setReaction(feedbackId: feedbackId, reaction: reaction, on: on, from: from))
    }

    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey, on: Bool,
                          from: String?) async -> Result<ReplyReactionState, APIFailure> {
        await watched(await inner.setReplyReaction(feedbackId: feedbackId, replyId: replyId, reaction: reaction, on: on,
                                                   from: from))
    }

    func reply(feedbackId: String, text: String, images: [Data]) async -> Result<PinReply, APIFailure> {
        await watched(await inner.reply(feedbackId: feedbackId, text: text, images: images))
    }

    func reply(feedbackId: String, text: String, images: [Data],
               idempotencyKey: String?) async -> Result<PinReply, APIFailure> {
        await watched(await inner.reply(feedbackId: feedbackId, text: text, images: images, idempotencyKey: idempotencyKey))
    }

    func setReported(feedbackId: String, reason: ReportReason?) async -> Result<Bool, APIFailure> {
        await watched(await inner.setReported(feedbackId: feedbackId, reason: reason))
    }

    func hidePerson(feedbackId: String) async -> Result<HiddenPerson, APIFailure> {
        await watched(await inner.hidePerson(feedbackId: feedbackId))
    }

    func hiddenPeople() async -> Result<[HiddenPerson], APIFailure> {
        await inner.hiddenPeople()
    }

    func showAgain(hiddenId: String) async -> Result<Void, APIFailure> {
        await watched(await inner.showAgain(hiddenId: hiddenId))
    }

    func deleteFeedback(feedbackId: String) async -> Result<Void, APIFailure> {
        await watched(await inner.deleteFeedback(feedbackId: feedbackId))
    }

    func deleteReply(feedbackId: String, replyId: String) async -> Result<Void, APIFailure> {
        await watched(await inner.deleteReply(feedbackId: feedbackId, replyId: replyId))
    }

    func editFeedback(feedbackId: String, text: String) async -> Result<FeedbackEdited, APIFailure> {
        await watched(await inner.editFeedback(feedbackId: feedbackId, text: text))
    }

    private func watched<Value>(_ result: Result<Value, APIFailure>) async -> Result<Value, APIFailure> {
        if case .failure(.featureOff) = result { await onFeatureOff() }
        return result
    }
}
