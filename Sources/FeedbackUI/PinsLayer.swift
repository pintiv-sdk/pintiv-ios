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

/// A numbered pin: a 28 pt white circle with a pintiv-blue 2 pt ring and number; the
/// person's own pins are filled blue. Its touch target is 44 pt.
final class NumberedPinView: UIControl {
    static let diameter: CGFloat = 28
    static let touchSide: CGFloat = 44

    let pinId: String
    let number: Int
    private let circle = UIView()
    private let label = UILabel()
    /// The ring's color (the accent), resolved for the view's style.
    private let ringColor: UIColor

    /// Someone's pin is a white disc with an accent ring and the number in the accent (made
    /// readable on white); the person's own is filled with the accent, its number in `onPrimary`
    /// (white or near-black, whichever reads better on it).
    init(pin: PinSummary, theme: PintivTheme) {
        pinId = pin.id
        number = pin.number
        ringColor = theme.primary
        super.init(frame: CGRect(x: 0, y: 0, width: Self.touchSide, height: Self.touchSide))
        circle.isUserInteractionEnabled = false
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.borderWidth = 2
        circle.backgroundColor = pin.mine ? theme.primary : .white
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowOpacity = 0.18
        circle.layer.shadowRadius = 3
        circle.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(circle)
        label.text = "\(pin.number)"
        label.textAlignment = .center
        label.font = .systemFont(ofSize: pin.number >= 100 ? 10 : 13, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.textColor = pin.mine ? theme.onPrimary : theme.pinNumberOnWhite
        circle.addSubview(label)
        applyRingColor()
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = PintivStrings.pinThreadLabel(number: pin.number, preview: pin.preview)
        accessibilityHint = PintivStrings.pinThreadHint
        accessibilityIdentifier = "pintiv.pin.\(pin.number)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        label.frame = circle.bounds.insetBy(dx: 3, dy: 3)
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
        backgroundColor = theme.surface
        layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        let symbol = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        icon.image = UIImage(systemName: "line.3.horizontal.decrease", withConfiguration: symbol)
        icon.tintColor = theme.onSurface
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.textColor = theme.onPrimary
        badge.backgroundColor = theme.primary
        badge.textAlignment = .center
        badge.layer.cornerRadius = 7
        badge.clipsToBounds = true
        badge.isHidden = true
        badge.isUserInteractionEnabled = false
        addSubview(badge)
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
        backgroundColor = theme.inverseSurface
        let symbol = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        for (button, image, label, identifier) in [
            (previousButton, "chevron.left", PintivStrings.previousPin, "pintiv.stepper.previous"),
            (nextButton, "chevron.right", PintivStrings.nextPin, "pintiv.stepper.next"),
        ] {
            button.setImage(UIImage(systemName: image, withConfiguration: symbol), for: .normal)
            button.tintColor = theme.onInverseSurface
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            addSubview(button)
        }
        valueLabel.font = OverlayViewController.compactFont(compatibleWith: nil)
        valueLabel.textColor = theme.onInverseSurface
        valueLabel.textAlignment = .center
        valueLabel.isAccessibilityElement = true
        valueLabel.accessibilityTraits = .adjustable
        valueLabel.accessibilityLabel = PintivStrings.stepperLabel
        valueLabel.accessibilityHint = PintivStrings.stepperHint
        valueLabel.accessibilityIdentifier = "pintiv.stepper"
        addSubview(valueLabel)
        accessibilityIdentifier = "pintiv.stepper.bar"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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

/// An edge marker: a pintiv-blue pill, "↑ n above" or "↓ n below".
final class PinsEdgeMarker: UIButton {
    static let height: CGFloat = 32
    let isAbove: Bool

    init(above: Bool, theme: PintivTheme) {
        isAbove = above
        super.init(frame: .zero)
        backgroundColor = theme.primary
        setTitleColor(theme.onPrimary, for: .normal)
        titleLabel?.font = OverlayViewController.compactFont(compatibleWith: nil)
        titleLabel?.textAlignment = .center
        accessibilityHint = PintivStrings.markerHint
        accessibilityIdentifier = above ? "pintiv.marker.above" : "pintiv.marker.below"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setCount(_ count: Int) {
        setTitle(isAbove ? PintivStrings.markerAbove(count) : PintivStrings.markerBelow(count), for: .normal)
        accessibilityLabel = PintivStrings.markerLabel(count, above: isAbove)
    }

    var preferredWidth: CGFloat {
        let font = titleLabel?.font ?? OverlayViewController.compactFont(compatibleWith: nil)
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
        /// The `setScreen` name: no name, no pins (and no fetch).
        var screen: String?
        var runningVersion: String?
        /// The app's window that was key before the overlay (never pintiv's).
        var appWindow: @MainActor () -> UIWindow?
        /// The app's keyboard was up at open: its window no longer matches the screenshot, so
        /// every pin goes by its screenshot position.
        var placeByScreen = false
    }

    enum ThreadAnchor: Equatable {
        case pin(String)
        case marker(above: Bool)
    }

    let context: Context
    let layer = PinsLayerView()
    private weak var overlay: OverlayViewController?
    private let theme: PintivTheme

    /// The pins, by number.
    private(set) var pins: [PinSummary] = []
    private(set) var placements: [String: PinPlacement] = [:]
    /// Every version seen on this screen (for the filters sheet).
    private(set) var versions: [String] = []
    /// The stepper's pin (an index in `pins`).
    private(set) var selectedIndex: Int?
    /// The queries sent, in order. For tests.
    private(set) var queries: [PinsQuery] = []
    private(set) var threadAnchor: ThreadAnchor?
    private(set) var threadModel: PinThreadModel?
    private var threadHost: UIHostingController<PinThreadView>?
    private var threadPopover: PinThreadPopoverView?
    private var threadHeight: CGFloat = 0
    private weak var filtersHost: UIViewController?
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

    private var generation = 0
    private var isTornDown = false
    /// The person's own pin or the composer is up: the other pins hide.
    private(set) var isSuppressed = false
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

    var currentFilters: PinFilters {
        PinsSessionState.shared.filters ?? PinFilters.initial(runningVersion: context.runningVersion)
    }

    var isThreadOpen: Bool { threadPopover != nil }

    // MARK: Loading

    /// Fetches the pins for the screen with the session's filters and scope. `choiceChanged`: the
    /// filters (or Show: All | Mine) just changed, so a failed fetch clears the pins (the old ones don't
    /// match the new choice) instead of keeping them.
    func reload(choiceChanged: Bool = false) {
        guard !isTornDown else { return }
        generation += 1
        let session = generation
        loadTask?.cancel()
        loadTask = nil
        guard let screen = context.screen, !screen.isEmpty else {
            apply(PinsPage(pins: [], versions: []), emit: false)
            return
        }
        let query = currentFilters.query(screen: screen, scope: PinsSessionState.shared.scope)
        queries.append(query)
        if queries.count > 20 { queries.removeFirst(queries.count - 20) }
        let client = self.client
        loadTask = Task { @MainActor [weak self] in
            // The client's call runs off the main thread; the result comes back here.
            let result = await client.pins(query)
            guard !Task.isCancelled, let self, !self.isTornDown, self.generation == session else { return }
            self.loadTask = nil
            switch result {
            case .success(let page):
                self.apply(page, emit: true)
            case .failure:
                PintivUILog.debug("pins load failed")
                // After a new choice the old pins would show under it: cleared (the versions
                // stay for the sheet). Otherwise kept as they were. Nothing is shown about it.
                if choiceChanged { self.apply(PinsPage(pins: [], versions: self.versions), emit: false) }
            }
        }
    }

    private func apply(_ page: PinsPage, emit: Bool) {
        closeThread()
        pins = Array(page.pins.prefix(PinsPage.maxPins)).sorted { $0.number < $1.number }
        versions = Array(page.versions.prefix(PinsPage.maxVersions))
        selectedIndex = nil
        place()
        if emit { PinsEventLog.emit(PinsEvents.shown(pins.compactMap { placements[$0.id] })) }
    }

    /// Places the pins against the app's window as it is now (on load, and on a size change).
    /// `inLayoutPass`: called from the overlay's layout pass, which lays the pins out next (no
    /// new pass is asked for).
    func place(inLayoutPass: Bool = false) {
        guard !isTornDown else { return }
        // Keyboard up at open: the window's layout changed since the screenshot; by position.
        let window = context.placeByScreen ? nil : context.appWindow()
        placements = pins.isEmpty ? [:] : PinPlacer.place(pins, in: window)
        pinViews.forEach { $0.removeFromSuperview() }
        pinViews = pins.compactMap { pin in
            guard let placement = placements[pin.id], !Self.isOffscreen(placement.kind) else { return nil }
            let view = NumberedPinView(pin: pin, theme: theme)
            view.addTarget(self, action: #selector(pinTapped(_:)), for: .touchUpInside)
            return view
        }
        // Under the controls, the markers and the popover.
        for view in pinViews { layer.insertSubview(view, at: 0) }
        markerAbove.setCount(offscreenPins(above: true).count)
        markerBelow.setCount(offscreenPins(above: false).count)
        updateStepper()
        applyVisibility()
        if !inLayoutPass {
            layoutRequestsForTests += 1
            overlay?.view.setNeedsLayout()
        }
    }

    static func isOffscreen(_ kind: PinPlacementKind) -> Bool {
        kind == .offscreenAbove || kind == .offscreenBelow
    }

    func offscreenPins(above: Bool) -> [PinSummary] {
        pins.filter { placements[$0.id]?.kind == (above ? .offscreenAbove : .offscreenBelow) }
    }

    // MARK: Visibility and fading

    /// The person's pin (and the composer) is up: the other pins and their controls hide.
    func setSuppressed(_ suppressed: Bool) {
        guard suppressed != isSuppressed else { return }
        isSuppressed = suppressed
        if suppressed {
            closeThread()
            dismissFilters()
        }
        applyVisibility()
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
        pinViews.forEach { $0.isHidden = pinsHidden }
        filterButton.isHidden = hidden
        stepper.isHidden = pinsHidden || pins.isEmpty
        markerAbove.isHidden = pinsHidden || offscreenPins(above: true).isEmpty
        markerBelow.isHidden = pinsHidden || offscreenPins(above: false).isEmpty
    }

    /// While a finger is down, every control fades (inside the overlay's animation).
    func setControlsAlpha(_ alpha: CGFloat) {
        controlsAlpha = alpha
        for view in [filterButton, stepper, markerAbove, markerBelow] as [UIView] { view.alpha = alpha }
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
        var pinRects: [CGRect] = []
        for view in pinViews {
            guard let placement = placements[view.pinId] else { continue }
            let point = geometry.overlayPoint(forNormalized: placement.normalized)
            guard point.x.isFinite, point.y.isFinite else { continue }
            view.bounds = CGRect(x: 0, y: 0, width: NumberedPinView.touchSide, height: NumberedPinView.touchSide)
            view.center = point
            if !view.isHidden { pinRects.append(view.circleFrame.insetBy(dx: -2, dy: -2)) }
        }

        // The top strip: the visual buttons slide; their touch targets (4 pt around) keep clear of
        // the keep-out (the cutout's widest state).
        let edge = (TopStripGeometry.touchSide - TopStripGeometry.buttonSide) / 2
        let topObstacles = pinRects + (strip.keepOut.map { [$0.insetBy(dx: -edge, dy: 0)] } ?? [])
        let filter = strip.filter ?? strip.close
        let top = PinsWin.place([strip.close, filter], avoiding: topObstacles, within: strip.band, axis: .horizontal)
        let placedClose = top.count == 2 ? top[0] : strip.close
        filterButton.frame = top.count == 2 ? top[1] : filter
        let stripBottom = max(placedClose.maxY, filterButton.frame.maxY)

        // The stepper at the bottom center, inside the safe area.
        let band = CGRect(x: safe.minX + 8, y: bounds.minY, width: max(0, safe.width - 16), height: bounds.height)
        let stepperWidth = min(stepper.preferredWidth, band.width)
        var stepperFrame = CGRect(x: (bounds.midX - stepperWidth / 2).rounded(),
                                  y: safe.maxY - Self.edgeMargin - PinsStepperView.height,
                                  width: stepperWidth, height: PinsStepperView.height)
        stepperFrame = PinsWin.place([stepperFrame], avoiding: pinRects, within: band, axis: .horizontal).first ?? stepperFrame
        stepper.frame = stepperFrame

        // The markers: below the strip and above the stepper, at their first pin's x.
        for marker in [markerAbove, markerBelow] {
            let width = min(marker.preferredWidth, band.width)
            let first = offscreenPins(above: marker.isAbove).first
            let targetX = first.flatMap { placements[$0.id] }.map { geometry.overlayPoint(forNormalized: $0.normalized).x }
                ?? bounds.midX
            let x = min(max(targetX - width / 2, band.minX), band.maxX - width)
            let y = marker.isAbove
                ? max(stripBottom, safe.minY) + Self.edgeMargin
                : (stepper.isHidden ? safe.maxY - Self.edgeMargin : stepperFrame.minY - Self.edgeMargin) - PinsEdgeMarker.height
            let frame = CGRect(x: x.rounded(), y: y, width: width, height: PinsEdgeMarker.height)
            marker.frame = PinsWin.place([frame], avoiding: pinRects, within: band, axis: .horizontal).first ?? frame
        }
        obstacleRects = pinRects + (stepper.isHidden ? [] : [stepperFrame])
        layoutThread()
        return placedClose
    }

    /// Lays out again with the last strip (the canvas zoomed or panned).
    func relayout() {
        guard let strip = lastStrip else { return }
        overlay?.pinsModeCloseFrameDidChange(layout(bounds: strip.bounds, safe: strip.safe, strip: strip.strip))
    }

    // MARK: The stepper

    private func updateStepper() {
        stepper.setValue(selected: selectedIndex.map { $0 + 1 }, total: pins.count)
        stepper.isHidden = isSuppressed || isSteppedAside || pins.isEmpty
    }

    @objc private func previousTapped() { step(by: -1) }
    @objc private func nextTapped() { step(by: 1) }
    @objc private func selectionTouchDown() { Haptics.prepareForSelection() }

    /// Steps to the next (or previous) pin, off-screen ones included, and opens its thread.
    /// `fromAdjustable`: VoiceOver's swipe on the stepper; focus stays on it (the new value is
    /// announced) so the next swipe steps again.
    func step(by delta: Int, fromAdjustable: Bool = false) {
        guard !pins.isEmpty, !isSuppressed else { return }
        let count = pins.count
        let index: Int
        if let selectedIndex {
            index = ((selectedIndex + delta) % count + count) % count
        } else {
            index = delta >= 0 ? 0 : count - 1
        }
        // One pin whose thread is already open: nothing changes, so nothing is felt.
        let wasShowing = isThreadOpen && selectedIndex == index
        selectedIndex = index
        updateStepper()
        let pin = pins[index]
        let kind = placements[pin.id]?.kind
        let anchor: ThreadAnchor = kind == .offscreenAbove || kind == .offscreenBelow
            ? .marker(above: kind == .offscreenAbove) : .pin(pin.id)
        openThread(for: pin, anchor: anchor, movesFocus: !fromAdjustable)
        if !wasShowing, isThreadOpen { Haptics.pinStepped() }
        PinsEventLog.emit(.stepped)
        UIAccessibility.post(notification: .announcement, argument: stepper.valueLabel.text)
    }

    // MARK: Taps

    @objc private func pinTapped(_ sender: NumberedPinView) {
        guard let index = pins.firstIndex(where: { $0.id == sender.pinId }) else { return }
        if threadAnchor == .pin(sender.pinId) {
            closeThread()
            return
        }
        selectedIndex = index
        updateStepper()
        openThread(for: pins[index], anchor: .pin(sender.pinId))
        PinsEventLog.emit(.opened)
    }

    /// Opens the thread of the pin numbered `number` (as a tap on it would). For tests and actions.
    func openPin(number: Int) {
        guard let view = pinViews.first(where: { $0.number == number }) else { return }
        pinTapped(view)
    }

    @objc private func markerTapped(_ sender: PinsEdgeMarker) {
        guard let pin = offscreenPins(above: sender.isAbove).first,
              let index = pins.firstIndex(where: { $0.id == pin.id }) else { return }
        let wasShowing = isThreadOpen && selectedIndex == index
        selectedIndex = index
        updateStepper()
        openThread(for: pin, anchor: .marker(above: sender.isAbove))
        if !wasShowing, isThreadOpen { Haptics.pinStepped() }
        PinsEventLog.emit(.opened)
    }

    /// A tap on the screenshot: closes an open thread (and says it took the tap).
    func handleCanvasTap() -> Bool {
        guard isThreadOpen else { return false }
        closeThread()
        return true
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
        guard let overlay, !isTornDown else { return }
        // A step to the pin already open reopens it in place: not another thread opened.
        if threadModel?.pin.id != pin.id { CommentEvents.threadOpened(from: .pinMode) }
        closeThread()
        let model = PinThreadModel(pin: pin, statuses: context.setup.statuses, client: client)
        model.onPickImages = ImagePickerPresenter.threadPicker { [weak overlay] in overlay }
        model.onPinChanged = { [weak self] changed in self?.pinChanged(changed) }
        // Nothing reports once pin mode ended (`tearDown` also cancels the model).
        model.onReplySent = { [weak self] in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(.replySent)
        }
        model.onUpvoteToggled = { [weak self] on in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(on ? .upvoted : .unupvoted)
        }
        model.onReactionToggled = { [weak self] key, on in
            guard let self, !self.isTornDown else { return }
            PinsEventLog.emit(.reacted(key, on: on))
        }
        let host = UIHostingController(rootView: PinThreadView(model: model, theme: theme, onHeightChange: { [weak self] height in
            guard let self, height.isFinite, height > 0, abs(height - self.threadHeight) > 0.5 else { return }
            self.threadHeight = height
            self.layoutThread()
        }, onClose: { [weak self] in self?.closeThread() }, onStep: { [weak self] delta in
            // After the gesture (or VoiceOver's action) ends: stepping replaces this popover.
            DispatchQueue.main.async { self?.step(by: delta) }
        }))
        host.view.backgroundColor = .clear
        let popover = PinThreadPopoverView(theme: theme)
        popover.onEscape = { [weak self] in self?.closeThread() }
        overlay.addChild(host)
        popover.content.addSubview(host.view)
        layer.addSubview(popover)
        host.didMove(toParent: overlay)
        threadModel = model
        threadHost = host
        threadPopover = popover
        threadAnchor = anchor
        threadHeight = 0
        model.load()
        layoutThread()
        guard movesFocus else { return }
        focusMovesForTests += 1
        UIAccessibility.post(notification: .layoutChanged, argument: popover)
    }

    /// Closes the popover. Its thread's load is dropped; an upvote or reply already sent
    /// finishes and still reports (its events, and the pin's counts through `pinChanged`).
    /// `dropWork`: everything still running is dropped instead (the session ended).
    func closeThread(dropWork: Bool = false) {
        guard let popover = threadPopover else { return }
        if dropWork { threadModel?.cancel() } else { threadModel?.close() }
        threadHost?.willMove(toParent: nil)
        threadHost?.view.removeFromSuperview()
        threadHost?.removeFromParent()
        popover.removeFromSuperview()
        threadPopover = nil
        threadHost = nil
        threadModel = nil
        threadAnchor = nil
    }

    /// An upvote or reply result: only what it changed is merged into the list's pin (a late
    /// result never rolls back newer counts with its model's open-time snapshot).
    private func pinChanged(_ change: PinThreadChange) {
        guard !isTornDown, let index = pins.firstIndex(where: { $0.id == change.id }) else { return }
        pins[index] = change.merged(into: pins[index])
    }

    private func anchorRect(_ anchor: ThreadAnchor) -> CGRect? {
        switch anchor {
        case .pin(let id):
            guard let view = pinViews.first(where: { $0.pinId == id }), !view.isHidden else { return nil }
            return view.circleFrame
        case .marker(let above):
            let marker = above ? markerAbove : markerBelow
            return marker.isHidden ? nil : marker.frame
        }
    }

    /// The popover under its pin (or marker) with the arrow toward it; above when there is no room.
    private func layoutThread() {
        guard let popover = threadPopover, let host = threadHost, let anchor = threadAnchor,
              let strip = lastStrip else { return }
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
            natural = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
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
        let pointsUp = wanted <= below || below >= above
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
        popover.arrowX = target.midX - popover.frame.minX
        popover.layoutIfNeeded()
        host.view.frame = popover.content.bounds
    }

    // MARK: Filters

    @objc private func filtersTapped() { presentFilters() }

    /// The filters sheet, presented over the overlay.
    func presentFilters() {
        guard let overlay, !isTornDown, !isSuppressed, overlay.presentedViewController == nil else { return }
        closeThread()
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
            sheet.detents = [.medium(), .large()]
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
        let count = filters.badgeCount(scope: PinsSessionState.shared.scope, runningVersion: context.runningVersion)
        filterButton.setCount(count)
        dismissFilters()
        reload(choiceChanged: true)
        PinsEventLog.emit(.filtersApplied(count: count))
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
        return false
    }

    /// Whether the filters sheet is up.
    var isFiltersOpen: Bool { filtersHost != nil }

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
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        // An upvote or reply in flight is dropped too: no events after the session ended.
        closeThread(dropWork: true)
        // The thread's images live no longer than pin mode.
        MyFeedbackThumbnails.pinImages.clear()
        // The overlay is going: the sheet goes with it at once.
        dismissFilters(animated: false)
        layer.removeFromSuperview()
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

    func reply(feedbackId: String, text: String, images: [Data]) async -> Result<PinReply, APIFailure> {
        await watched(await inner.reply(feedbackId: feedbackId, text: text, images: images))
    }

    private func watched<Value>(_ result: Result<Value, APIFailure>) async -> Result<Value, APIFailure> {
        if case .failure(.featureOff) = result { await onFeatureOff() }
        return result
    }
}
