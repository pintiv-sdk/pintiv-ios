import UIKit

// MARK: Go to the screen

/// pintiv's pin (the floating button's look), its own × beside it on the side facing the screen,
/// and the hint above it, in a pass-through window: every touch outside the pin and the × reaches
/// the app. Tapping the pin captures the screen on show; the × ends "Go to the screen". Past the
/// touch slop the pin drags; on release it snaps to the nearer side edge at the height it was
/// dropped. Geometry: `PickScreenLayout`.
final class PickScreenViewController: FloatingButtonViewController {
    var onTap: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
    /// The pin snapped to a new position (a drag, or a VoiceOver action).
    var onMoved: (@MainActor (PickScreenPosition) -> Void)?
    let hint = PickScreenHintView()
    let closeButton = PickScreenCloseButton(frame: .zero)
    private(set) var position: PickScreenPosition
    let showsHint: Bool
    private(set) var isDraggingPin = false
    /// How the pin comes on screen.
    let entrance: PickScreenEntrance
    /// The pin is flying (or fading) in: taps on it are ignored, and the × and the hint wait.
    private(set) var isArriving = false
    private var entranceStarted = false
    /// Reduce Motion, read when the entrance starts. A seam for tests.
    var reduceMotion: () -> Bool = { PintivMotion.reduceMotion }
    /// The entrance finished (the pin landed). For tests.
    var onLanded: (() -> Void)?

    /// What shows beside the pin: the hint (either wording), the after-send tip, or nothing.
    let hintKind: PickScreenHintKind
    /// The after-send tip's bubble ("Sent! You're still giving feedback…", "Got it"), in the
    /// hint's place.
    private(set) var tourTip: TourTipView?
    /// The after-send tip's "Got it" was tapped (the bubble goes).
    var onTourTipDone: (@MainActor () -> Void)?

    init(theme: PintivTheme, position: PickScreenPosition = .default, showsHint: Bool = true,
         entrance: PickScreenEntrance = .none) {
        self.position = position
        self.showsHint = showsHint
        self.hintKind = showsHint ? .navigate : .none
        self.entrance = entrance
        super.init(theme: theme, allowsDragging: false)
    }

    init(theme: PintivTheme, position: PickScreenPosition = .default, hintKind: PickScreenHintKind,
         entrance: PickScreenEntrance = .none) {
        self.position = position
        self.hintKind = hintKind
        self.showsHint = hintKind == .navigate
        self.entrance = entrance
        super.init(theme: theme, allowsDragging: false)
    }

    /// The bubble beside the pin now: the hint or the after-send tip (nil: none).
    private var accessoryBubble: UIView? {
        if let tourTip { return tourTip }
        return showsHint ? hint : nil
    }

    /// The pin's look (the floating button's), and a fresh config's Branding on the hint and the
    /// after-send tip beside it too.
    override func apply(theme: PintivTheme, animated: Bool = false) {
        super.apply(theme: theme, animated: animated)
        guard isViewLoaded else { return }
        hint.configure(theme: theme)
        tourTip?.apply(theme: theme)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityExtraLarge
        button.accessibilityLabel = PintivStrings.pickScreenPin
        button.accessibilityHint = PintivStrings.pickScreenPinHint
        button.largeContentTitle = PintivStrings.pickScreenPin
        button.accessibilityIdentifier = "pintiv.pickScreen.pin"
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: PintivStrings.pickScreenMoveLeft) { [weak self] _ in
                PintivFailSafe.value(.pins, fallback: false) { self?.move(to: .left) ?? false }
            },
            UIAccessibilityCustomAction(name: PintivStrings.pickScreenMoveRight) { [weak self] _ in
                PintivFailSafe.value(.pins, fallback: false) { self?.move(to: .right) ?? false }
            },
        ]
        // A pan starts only past the touch slop, and then cancels the button's touch: a tap still
        // taps, a drag moves.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pinDragged(_:)))
        button.addGestureRecognizer(pan)

        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        hint.configure(theme: theme)
        if let text = hintKind.text, showsHint { hint.text = text }
        hint.isHidden = !showsHint
        view.insertSubview(hint, belowSubview: button)
        if hintKind == .afterSend {
            let tip = TourTipView(tip: .afterSend, message: TourStrings.afterSend, button: TourStrings.gotIt, theme: theme)
            tip.onButton = { [weak self] in self?.tourTipDone() }
            view.insertSubview(tip, belowSubview: button)
            tourTip = tip
        }
        view.accessibilityElements = accessibilityList(hidden: false)

        // A finger down on the pin: a drag may start (its haptic plays without delay).
        button.addTarget(self, action: #selector(pinTouchedDown), for: .touchDown)
        if entrance != .none {
            // Nothing shows until the entrance starts (on the first appearance).
            isArriving = true
            button.alpha = 0
            setAccessoriesHidden(true)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startEntranceIfNeeded()
    }

    @objc private func pinTouchedDown() { Haptics.prepareForDrag() }

    // Taps during the flight are ignored.
    override func didTap() {
        guard !isArriving else { return }
        onTap?()
    }

    // MARK: The entrance

    /// Runs the entrance once: the flight from its starting frame (on a slight arc, growing to the
    /// pin's size, about 350 ms on a decelerating spring with no bounce), or a fade at its spot
    /// (no starting frame, or Reduce Motion). The × and the hint wait until it lands.
    func startEntranceIfNeeded() {
        guard !entranceStarted, entrance != .none else { return }
        entranceStarted = true
        view.layoutIfNeeded()
        let end = PickScreenLayout.pinCenter(for: position, in: safeArea)
        guard case let .flight(from) = entrance, !reduceMotion(),
              let window = view.window, PickScreenFlight.isUsable(from) else {
            PintivUILog.debug("pin entrance: fade")
            fadeIn(at: end)
            return
        }
        PintivUILog.debug("pin entrance: flight, \(Int(PickScreenFlight.duration * PintivMotion.slowdown * 1000)) ms")
        let startFrame = view.convert(from, from: window.screen.coordinateSpace)
        let start = CGPoint(x: startFrame.midX, y: startFrame.midY)
        let control = PickScreenFlight.control(from: start, to: end, center: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        let scale = PickScreenFlight.startScale(from: startFrame)
        button.center = start
        button.transform = CGAffineTransform(scaleX: scale, y: scale)
        button.alpha = 1
        // Keyframes along the arc, timed by a critically damped spring (decelerating, no bounce):
        // keyframe i, at time i/steps, sits at the spring's progress for that time.
        let steps = PickScreenFlight.keyframes
        let duration = PickScreenFlight.duration * PintivMotion.slowdown
        UIView.animateKeyframes(withDuration: duration, delay: 0, options: [.calculationModeLinear]) {
            for step in 1...steps {
                let time = Double(step) / Double(steps)
                let t = PickScreenFlight.springProgress(at: time)
                UIView.addKeyframe(withRelativeStartTime: Double(step - 1) / Double(steps),
                                   relativeDuration: 1 / Double(steps)) {
                    self.button.center = PickScreenFlight.point(at: t, start: start, control: control, end: end)
                    let s = scale + (1 - scale) * t
                    self.button.transform = CGAffineTransform(scaleX: s, y: s)
                }
            }
        } completion: { [weak self] _ in
            guard let self else { return }
            self.button.transform = .identity
            self.button.center = PickScreenLayout.pinCenter(for: self.position, in: self.safeArea)
            self.landedAfterFlight()
        }
    }

    /// The flight's end: the pin lands with its haptic, then the hint grows out of it. A method of
    /// this (main-actor) view controller: called straight from the animation's completion, the
    /// haptic drew Xcode 26.6's main-actor warning, which the release's 0-warning check refuses.
    private func landedAfterFlight() {
        Haptics.pinLanded()
        landed(growingHint: true)
    }

    private func fadeIn(at center: CGPoint) {
        button.center = center
        button.transform = .identity
        let finish: () -> Void = { [weak self] in self?.landed(growingHint: false) }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
            self.button.alpha = 1
        } completion: { _ in finish() }
    }

    /// The pin is at its spot: the × and the hint show (the hint grows out of the pin after a
    /// flight, 200 ms from the pin's corner).
    private func landed(growingHint: Bool) {
        isArriving = false
        // Back under pintiv's sheets (it flew in above the chooser's).
        view.window?.windowLevel = PickScreenWindowLevel.resting
        button.alpha = 1
        layoutAccessories()
        setAccessoriesHidden(false)
        if let bubble = accessoryBubble, growingHint, !reduceMotion() {
            let corner = hintGrowthCorner()
            bubble.transform = PickScreenFlight.grow(from: corner, bounds: bubble.bounds, scale: 0.05)
            bubble.alpha = 0
            closeButton.alpha = 0
            UIView.animate(withDuration: PickScreenFlight.hintDuration * PintivMotion.slowdown, delay: 0,
                           options: [.curveEaseOut]) {
                bubble.transform = .identity
                bubble.alpha = 1
                self.closeButton.alpha = 1
            }
        }
        if let tourTip {
            tourTip.announce()
        } else {
            UIAccessibility.post(notification: .layoutChanged, argument: showsHint ? hint : button)
        }
        onLanded?()
    }

    /// The hint's corner nearest the pin, in the hint's own bounds: where it grows from.
    private func hintGrowthCorner() -> CGPoint {
        let bounds = accessoryBubble?.bounds ?? hint.bounds
        let x = position.side == .right ? bounds.maxX : bounds.minX
        let pointsUp = tourTip.map { $0.pointerDirection == .up } ?? hint.pointsUp
        let y = pointsUp ? bounds.minY : bounds.maxY
        return CGPoint(x: x, y: y)
    }

    @objc private func closeTapped() { onCancel?() }

    override func layoutButton(in area: CGRect) {
        guard !isDraggingPin, !isArriving else { return }
        button.center = PickScreenLayout.pinCenter(for: position, in: area)
        layoutAccessories()
    }

    /// The × and the hint beside the pin, on its side.
    private func layoutAccessories() {
        let size = PickScreenLayout.closeSize
        let center = PickScreenLayout.closeCenter(pinFrame: button.frame, side: position.side)
        closeButton.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        if let tourTip {
            let area = safeArea.insetBy(dx: PickScreenHintView.sideMargin, dy: 0)
            let width = PickScreenHintView.maxWidth(screenWidth: view.bounds.width, safeArea: safeArea)
            let bubble = tourTip.bubbleSize(maxWidth: width)
            let placement = PickScreenLayout.hintPlacement(bubbleSize: bubble, pointerHeight: TourTipView.pointerHeight,
                                                           pinFrame: button.frame, side: position.side, area: area)
            tourTip.pointerDirection = placement.pointsUp ? .up : .down
            tourTip.frame = placement.frame
            tourTip.pointerCenterX = placement.pointerX
            return
        }
        guard showsHint else { return }
        // The bubble is as wide as its widest line unwrapped (so neither line wraps), up to the
        // screen's width less 32 pt, inside the safe area.
        let area = safeArea.insetBy(dx: PickScreenHintView.sideMargin, dy: 0)
        let width = PickScreenHintView.maxWidth(screenWidth: view.bounds.width, safeArea: safeArea)
        let hintWidth = min(width, hint.unwrappedWidth)
        let hintHeight = ceil(hint.systemLayoutSizeFitting(CGSize(width: hintWidth, height: 0),
                                                           withHorizontalFittingPriority: .required,
                                                           verticalFittingPriority: .fittingSizeLevel).height)
        let placement = PickScreenLayout.hintPlacement(bubbleSize: CGSize(width: hintWidth, height: hintHeight),
                                                       pointerHeight: PickScreenHintView.pointerHeight,
                                                       pinFrame: button.frame, side: position.side, area: area)
        hint.pointsUp = placement.pointsUp
        hint.frame = placement.frame
        hint.pointerCenterX = placement.pointerX
    }

    private func setAccessoriesHidden(_ hidden: Bool) {
        closeButton.isHidden = hidden
        hint.isHidden = hidden || !showsHint
        tourTip?.isHidden = hidden
        // The list is explicit, so hidden views would stay in it: VoiceOver reaches the × and the
        // hint only while they show (not during the flight or a drag).
        view.accessibilityElements = accessibilityList(hidden: hidden)
    }

    private func accessibilityList(hidden: Bool) -> [Any] {
        if hidden { return [button] }
        if let tourTip { return [tourTip, button, closeButton] }
        return showsHint ? [hint, button, closeButton] : [button, closeButton]
    }

    /// The after-send tip's "Got it": the bubble goes; the pin and its × stay.
    private func tourTipDone() {
        guard let tip = tourTip else { return }
        tourTip = nil
        tip.removeFromSuperview()
        view.accessibilityElements = accessibilityList(hidden: closeButton.isHidden)
        UIAccessibility.post(notification: .layoutChanged, argument: button)
        onTourTipDone?()
    }

    /// Whether the after-send tip is on show. For tests.
    var isShowingTourTip: Bool { tourTip != nil && tourTip?.isHidden == false }

    /// Taps the after-send tip's "Got it". For tests.
    func tapTourTipButtonForTests() { tourTipDone() }

    /// Whether the × and the hint are on show. For tests.
    var areAccessoriesShown: Bool { !closeButton.isHidden }

    @objc private func pinDragged(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // Not while it flies in.
            guard beginDrag() else {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
                return
            }
        case .changed:
            let translation = recognizer.translation(in: view)
            let bounds = view.bounds
            let moved = CGPoint(x: button.center.x + translation.x, y: button.center.y + translation.y)
            button.center = CGPoint(x: min(bounds.maxX, max(bounds.minX, moved.x)),
                                    y: min(bounds.maxY, max(bounds.minY, moved.y)))
            recognizer.setTranslation(.zero, in: view)
        case .ended, .cancelled, .failed:
            endDrag()
        default:
            break
        }
    }

    /// A drag starts on the pin (false while it flies in: nothing moves).
    func beginDrag() -> Bool {
        guard !isArriving, !isDraggingPin else { return false }
        isDraggingPin = true
        setAccessoriesHidden(true)
        Haptics.dragStarted()
        // The snap on release plays without delay.
        Haptics.prepareForSnap()
        return true
    }

    /// The drag ends: the pin snaps to the nearer side at the height it was dropped.
    func endDrag() {
        guard isDraggingPin else { return }
        isDraggingPin = false
        let snapped = PickScreenLayout.snapped(button.center, in: safeArea)
        Haptics.pinSnapped()
        settle(at: snapped, animated: !PintivMotion.reduceMotion)
    }

    /// VoiceOver's "Move to left side" / "Move to right side": the same height, the other side.
    @discardableResult
    func move(to side: PickScreenSide) -> Bool {
        guard !isDraggingPin, !isArriving else { return false }
        settle(at: PickScreenPosition(side: side, heightFraction: position.heightFraction), animated: false)
        UIAccessibility.post(notification: .layoutChanged, argument: button)
        return true
    }

    /// The pin goes to `target`; the × and the hint come back beside it, on its side.
    private func settle(at target: PickScreenPosition, animated: Bool) {
        position = target
        let center = PickScreenLayout.pinCenter(for: target, in: safeArea)
        let finish = { [weak self] in
            guard let self else { return }
            self.layoutAccessories()
            self.setAccessoriesHidden(false)
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: { self.button.center = center },
                           completion: { _ in finish() })
        } else {
            button.center = center
            finish()
        }
        onMoved?(target)
    }
}

/// The waiting pin's ×: a 32 pt white circle with a 12 pt dark ✕ and a light shadow; its touch
/// target reaches 44 pt.
final class PickScreenCloseButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let size = PickScreenLayout.closeSize
        bounds = CGRect(x: 0, y: 0, width: size, height: size)
        backgroundColor = .white
        layer.cornerRadius = size / 2
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        setTitle("✕", for: .normal)
        // Fixed, not Dynamic Type: the ✕ is a drawing on a fixed 32 pt circle.
        titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        setTitleColor(UIColor(red: 0x1C / 255, green: 0x1B / 255, blue: 0x1F / 255, alpha: 1), for: .normal)
        accessibilityLabel = PintivStrings.pickScreenClose
        accessibilityHint = PintivStrings.pickScreenCloseHint
        accessibilityIdentifier = "pintiv.pickScreen.close"
        showsLargeContentViewer = true
        largeContentTitle = PintivStrings.pickScreenClose
        addInteraction(UILargeContentViewerInteraction())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.8 : 1 }
    }

    /// The 44 pt touch target around the 32 pt circle.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let target = PickScreenLayout.closeTouchTarget
        let dx = min(0, (bounds.width - target) / 2), dy = min(0, (bounds.height - target) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
    }
}

/// The hint bubble, two lines ("1. Navigate to the screen you want", "2. Then tap this icon to
/// drop feedback"), each on one line (the bubble is sized to the wider; it wraps only past the
/// screen's width), with a pointer to the pin. It takes no touches: they reach the app.
final class PickScreenHintView: UIView {
    static let pointerHeight: CGFloat = 8
    /// The hint's text: 17 pt on a 24 pt line (up from 14 on 20), medium, scaled with Dynamic Type.
    static let fontSize: CGFloat = 17
    static let lineHeight: CGFloat = 24
    /// The space kept between the bubble and each side of the safe area.
    static let sideMargin: CGFloat = 16
    /// The text's inset from the bubble's sides (the design's 16 pt) and from its top and bottom.
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 12

    /// The widest the bubble gets: the screen's width less 32 pt, inside the safe area (less the
    /// same 16 pt margins); never under 120 pt.
    static func maxWidth(screenWidth: CGFloat, safeArea: CGRect) -> CGFloat {
        let screen = screenWidth - 2 * sideMargin
        let safe = safeArea.width - 2 * sideMargin
        let width = min(screen, safe)
        return width.isFinite ? max(120, width) : 120
    }

    let label = UILabel()
    /// The hint's two lines (the navigate wording by default; the scroll wording after a drag left
    /// pin mode).
    var text: String = PintivStrings.pickScreenHint {
        didSet { applyText() }
    }
    private let bubble = UIView()
    private let pointer = CAShapeLayer()
    private var theme = PintivTheme.default
    private var bubbleTop: NSLayoutConstraint?
    private var bubbleBottom: NSLayoutConstraint?
    var pointerCenterX: CGFloat = 0 { didSet { setNeedsLayout() } }
    /// Under the pin (no room above it): the pointer is on top, pointing up.
    var pointsUp = false {
        didSet {
            guard pointsUp != oldValue else { return }
            bubbleTop?.constant = pointsUp ? Self.pointerHeight : 0
            bubbleBottom?.constant = pointsUp ? 0 : -Self.pointerHeight
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        bubble.layer.cornerRadius = 12
        bubble.layer.cornerCurve = .continuous
        bubble.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubble)
        layer.addSublayer(pointer)

        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        applyText()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isAccessibilityElement = true
        label.accessibilityIdentifier = "pintiv.pickScreen.hint"
        bubble.addSubview(label)

        let top = bubble.topAnchor.constraint(equalTo: topAnchor)
        let bottom = bubble.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.pointerHeight)
        bubbleTop = top
        bubbleBottom = bottom
        NSLayoutConstraint.activate([
            top, bottom,
            bubble.leadingAnchor.constraint(equalTo: leadingAnchor),
            bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: Self.verticalPadding),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -Self.verticalPadding),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: Self.horizontalPadding),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -Self.horizontalPadding),
            bubble.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        accessibilityElements = [label]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(theme: PintivTheme) {
        self.theme = theme
        applyColors()
    }

    /// The hint never takes touches: the app under it stays usable.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        // The bubble alone (the caller adds the pointer).
        bubble.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal,
                                       verticalFittingPriority: vertical)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = min(max(pointerCenterX, 14 + 7), bounds.width - 14 - 7)
        let path = CGMutablePath()
        if pointsUp {
            let base = Self.pointerHeight
            path.move(to: CGPoint(x: x - 7, y: base))
            path.addLine(to: CGPoint(x: x + 7, y: base))
            path.addLine(to: CGPoint(x: x, y: 0))
        } else {
            let top = bounds.height - Self.pointerHeight
            path.move(to: CGPoint(x: x - 7, y: top))
            path.addLine(to: CGPoint(x: x + 7, y: top))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        path.closeSubpath()
        pointer.path = path
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyText()
        }
        applyColors()
    }

    /// The hint's font: 17 pt medium, scaled with Dynamic Type like the body style.
    static func font(compatibleWith traits: UITraitCollection?) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: fontSize, weight: .medium),
                                                      compatibleWith: traits)
    }

    /// The bubble's width with no line wrapped: its widest line, measured unwrapped in the hint's
    /// font, plus the side padding (rounded up, and a point spare so the label never wraps it).
    var unwrappedWidth: CGFloat {
        guard let attributed = label.attributedText, attributed.length > 0 else { return 2 * Self.horizontalPadding }
        let attributes = attributed.attributes(at: 0, effectiveRange: nil)
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        var widest: CGFloat = 0
        for line in attributed.string.components(separatedBy: "\n") {
            let size = NSAttributedString(string: line, attributes: attributes)
                .boundingRect(with: unbounded, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if size.width.isFinite { widest = max(widest, size.width) }
        }
        return ceil(widest) + 1 + 2 * Self.horizontalPadding
    }

    /// The text on a 24 pt line (scaled as the font is).
    private func applyText() {
        let font = Self.font(compatibleWith: traitCollection)
        let line = UIFontMetrics(forTextStyle: .body).scaledValue(for: Self.lineHeight, compatibleWith: traitCollection)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        let offset = max(0, (line - font.lineHeight) / 4)
        label.attributedText = NSAttributedString(string: text,
                                                  attributes: [.font: font, .paragraphStyle: paragraph,
                                                               .baselineOffset: offset,
                                                               .foregroundColor: theme.onInverseSurface])
        label.accessibilityLabel = text
    }

    private func applyColors() {
        if label.attributedText != nil { applyText() }
        bubble.backgroundColor = theme.inverseSurface
        label.textColor = theme.onInverseSurface
        pointer.fillColor = theme.inverseSurface.resolvedColor(with: traitCollection).cgColor
    }
}
