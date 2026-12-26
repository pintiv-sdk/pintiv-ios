import UIKit

// State 5: the screenshot review. The customer sees the screenshot as it will be sent, with the
// app's masks labeled, and can hide more areas (a drag across the image), undo their own areas
// (a tap), or drop the screenshot. Nothing is painted here: the composer paints the masks into
// the JPEG off the main thread after Done.

/// Maps between the review's view coordinates and the image's normalized coordinates (0...1 of
/// the image's width and height, top-left origin) for an image aspect-fitted into a container.
struct ReviewImageGeometry: Equatable {
    /// The image's size (pixels or points: only its proportions matter).
    let imageSize: CGSize
    /// Where the image is fitted, in view coordinates.
    let container: CGRect

    /// The image's rect in view coordinates: as large as fits in `container`, centered. Zero when
    /// either size is empty or not finite.
    var imageRect: CGRect {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0,
              container.width.isFinite, container.height.isFinite, container.width > 0, container.height > 0
        else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: container.midX - size.width / 2, y: container.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// A view point as a normalized image point (not clamped: points outside the image fall
    /// outside 0...1). Nil when there is no image rect.
    func normalized(forViewPoint point: CGPoint) -> CGPoint? {
        let rect = imageRect
        guard rect.width > 0, rect.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    /// A normalized point in view coordinates.
    func viewPoint(forNormalized point: CGPoint) -> CGPoint {
        let rect = imageRect
        return CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
    }

    /// A normalized rect in view coordinates.
    func viewRect(forNormalized rect: CGRect) -> CGRect {
        let image = imageRect
        let standard = rect.standardized
        return CGRect(x: image.minX + standard.minX * image.width, y: image.minY + standard.minY * image.height,
                      width: standard.width * image.width, height: standard.height * image.height)
    }
}

/// The customer's masks while the review is open: add (capped, oldest dropped), undo one.
struct ReviewMaskList: Equatable {
    private(set) var masks: [CGRect]

    init(_ masks: [CGRect] = []) {
        self.masks = CustomerMaskPainter.capped(masks.compactMap(Self.validated))
    }

    /// Adds a normalized rect (clipped to the image). False when it is not a usable rect.
    @discardableResult
    mutating func add(_ rect: CGRect) -> Bool {
        // At the cap a new area is refused: an area the customer hid is never un-hidden.
        guard masks.count < CustomerMaskPainter.maxMasks, let valid = Self.validated(rect) else { return false }
        masks.append(valid)
        return true
    }

    /// Removes the mask at `index` (undo). False when there is none.
    @discardableResult
    mutating func remove(at index: Int) -> Bool {
        guard masks.indices.contains(index) else { return false }
        masks.remove(at: index)
        return true
    }

    /// The image's top (0), middle (1) or bottom (2) third, normalized: VoiceOver's way to hide
    /// an area without dragging.
    static func band(_ third: Int) -> CGRect? {
        guard (0...2).contains(third) else { return nil }
        let top = CGFloat(third) / 3
        let bottom = CGFloat(third + 1) / 3
        return CGRect(x: 0, y: top, width: 1, height: bottom - top)
    }

    private static func validated(_ rect: CGRect) -> CGRect? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let clipped = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return clipped
    }
}

/// State 5. Presented full screen by the overlay; it never dismisses itself: every way out is a
/// callback, and the presenter dismisses it.
@MainActor
final class ScreenshotReviewViewController: UIViewController, UIGestureRecognizerDelegate {
    private(set) var theme: PintivTheme
    private let image: UIImage
    private let pin: CGPoint?
    private let appMasks: [CGRect]
    private var maskList: ReviewMaskList
    private let onAreaHidden: () -> Void
    private let onDone: ([CGRect]) -> Void
    private let onRemove: () -> Void
    private let onCancel: () -> Void
    /// "Draw", when given: the customer's masks so far, then the drawing tools open.
    private let onDraw: (([CGRect]) -> Void)?

    /// True while a drag across the image hides an area ("Hide an area" is on).
    private(set) var isHiding = false
    /// Set once a way out was taken, so a double tap does not call two callbacks.
    private var finished = false

    private let closeButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let scrollView = UIScrollView()
    private let canvas = ReviewCanvasView()
    private let card = UIView()
    private let imageView = UIImageView()
    private let pinView = ReviewPinView()
    private let noteLabel = UILabel()
    private let actionStack = UIStackView()
    private let hideButton = UIButton(type: .system)
    private let removeButton = UIButton(type: .system)
    private let drawButton = UIButton(type: .system)
    private var appMaskViews: [ReviewMaskView] = []
    private var customerMaskViews: [ReviewMaskView] = []
    private var previewView: ReviewMaskView?
    private let drawGesture = UIPanGestureRecognizer()
    private var dragStart: CGPoint?

    /// The image card's largest width (iPad, landscape).
    private static let maxCardWidth: CGFloat = 600
    private static let minCanvasHeight: CGFloat = 240
    /// The near-black of the masks.
    static let maskColor = UIColor(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x14 / 255.0, alpha: 1)

    init(theme: PintivTheme, image: UIImage, pin: CGPoint?, appMasks: [CGRect], customerMasks: [CGRect],
         onAreaHidden: @escaping () -> Void,
         onDone: @escaping ([CGRect]) -> Void,
         onRemove: @escaping () -> Void,
         onCancel: @escaping () -> Void,
         onDraw: (([CGRect]) -> Void)? = nil) {
        self.theme = theme
        self.onDraw = onDraw
        self.image = image
        self.pin = pin.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        self.appMasks = appMasks.filter { $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite }
        self.maskList = ReviewMaskList(customerMasks)
        self.onAreaHidden = onAreaHidden
        self.onDone = onDone
        self.onRemove = onRemove
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The customer's masks now, normalized.
    var customerMasks: [CGRect] { maskList.masks }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.surface
        view.accessibilityViewIsModal = true

        let topBar = makeTopBar()
        configureContent()

        let contentStack = UIStackView(arrangedSubviews: [canvas, noteLabel, actionStack])
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 16
        contentStack.setCustomSpacing(12, after: noteLabel)
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 24, bottom: 16, trailing: 24)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        scrollView.alwaysBounceVertical = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        view.addSubview(topBar)
        view.addSubview(scrollView)

        let safe = view.safeAreaLayoutGuide
        let fillHeight = contentStack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor)
        let canvasMin = canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minCanvasHeight)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 4),
            topBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 4),
            topBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            fillHeight,
            canvasMin,
        ])
        // The canvas takes whatever height the text leaves; the text never gives way.
        canvas.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        canvas.setContentCompressionResistancePriority(UILayoutPriority(1), for: .vertical)
        // Fill the screen when everything fits; scroll when it does not (accessibility sizes).
        let fillExactly = contentStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        fillExactly.priority = .defaultLow
        fillExactly.isActive = true

        applyButtonStyles()
        updateActionAxis()
        rebuildCustomerMaskViews()
        updateAccessibilityOrder()
    }

    private func makeTopBar() -> UIStackView {
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)),
                             for: .normal)
        closeButton.tintColor = theme.onSurface
        closeButton.accessibilityLabel = PintivStrings.reviewClose
        closeButton.accessibilityHint = PintivStrings.reviewCloseHint
        closeButton.accessibilityIdentifier = "pintiv.review.close"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            closeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.text = PintivStrings.reviewTitle
        titleLabel.font = UIFont.preferredFont(forTextStyle: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = theme.onSurface
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        doneButton.accessibilityIdentifier = "pintiv.review.done"
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.setContentHuggingPriority(.required, for: .horizontal)
        doneButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let bar = UIStackView(arrangedSubviews: [closeButton, titleLabel, doneButton])
        bar.axis = .horizontal
        bar.alignment = .center
        bar.spacing = 12
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }

    private func configureContent() {
        canvas.onLayout = { [weak self] in self?.layoutCanvas() }

        card.layer.cornerRadius = 20
        card.layer.borderWidth = 1
        card.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        canvas.addSubview(card)

        imageView.image = image
        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = pin == nil ? PintivStrings.canvasLabel : PintivStrings.thumbnailLabel
        imageView.accessibilityTraits = .image
        imageView.accessibilityIdentifier = "pintiv.review.image"
        imageView.accessibilityCustomActions = bandActions()
        card.addSubview(imageView)

        for rect in appMasks {
            let mask = ReviewMaskView(kind: .app, theme: theme)
            mask.normalizedRect = rect
            appMaskViews.append(mask)
            card.addSubview(mask)
        }

        pinView.color = theme.primary
        pinView.isHidden = pin == nil
        canvas.addSubview(pinView)

        drawGesture.maximumNumberOfTouches = 1
        drawGesture.delegate = self
        drawGesture.addTarget(self, action: #selector(handleDraw(_:)))
        canvas.addGestureRecognizer(drawGesture)
        // While hiding, a drag on the image draws; elsewhere (and otherwise) it scrolls.
        scrollView.panGestureRecognizer.require(toFail: drawGesture)

        noteLabel.text = PintivStrings.reviewNote
        noteLabel.font = UIFont.preferredFont(forTextStyle: .subheadline)
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = theme.onSurfaceVariant
        noteLabel.textAlignment = .center
        noteLabel.numberOfLines = 0

        hideButton.accessibilityIdentifier = "pintiv.review.hideArea"
        hideButton.addTarget(self, action: #selector(hideTapped), for: .touchUpInside)
        removeButton.accessibilityIdentifier = "pintiv.review.remove"
        removeButton.accessibilityHint = PintivStrings.removeScreenshotHint
        removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
        drawButton.accessibilityIdentifier = "pintiv.review.draw"
        drawButton.accessibilityHint = PintivStrings.reviewDrawHint
        drawButton.addTarget(self, action: #selector(drawTapped), for: .touchUpInside)
        for button in [hideButton, removeButton, drawButton] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        }

        // With Draw, "Hide an area" and "Draw" share the row and "Remove screenshot" goes under
        // them (three don't fit across a phone).
        let row = UIStackView(arrangedSubviews: onDraw == nil ? [hideButton, removeButton] : [hideButton, drawButton])
        row.spacing = 16
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        actionStack.addArrangedSubview(row)
        if onDraw != nil {
            actionStack.addArrangedSubview(removeButton)
            actionStack.spacing = 4
        }
        actionStack.axis = .vertical
        actionStack.alignment = .center
        actionRow = row
    }

    private var actionRow: UIStackView?

    private func layoutCanvas() {
        let bounds = canvas.bounds
        let width = min(bounds.width, Self.maxCardWidth)
        let container = CGRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: bounds.height)
        let fitted = ReviewImageGeometry(imageSize: image.size, container: container).imageRect
        card.frame = fitted
        imageView.frame = card.bounds
        let inCard = ReviewImageGeometry(imageSize: image.size, container: card.bounds)
        for mask in appMaskViews + customerMaskViews {
            mask.frame = inCard.viewRect(forNormalized: mask.normalizedRect)
        }
        if let pin {
            let height: CGFloat = 25
            let size = CGSize(width: height * PintivPinPath.designSize.width / PintivPinPath.designSize.height, height: height)
            let tip = inCard.viewPoint(forNormalized: pin)
            pinView.frame = CGRect(x: card.frame.minX + tip.x - size.width / 2, y: card.frame.minY + tip.y - size.height,
                                   width: size.width, height: size.height)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        card.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyButtonStyles()
            updateActionAxis()
            canvas.setNeedsLayout()
        }
        for mask in appMaskViews + customerMaskViews { mask.setNeedsLayout() }
        previewView?.setNeedsLayout()
    }

    /// A fresh config's Branding while the review shows: the pin takes the new accent and edge
    /// color at once, with the buttons, the masks' outlines and the text.
    func apply(theme: PintivTheme) {
        self.theme = theme
        pinView.color = theme.primary
        guard isViewLoaded else { return }
        view.backgroundColor = theme.surface
        closeButton.tintColor = theme.onSurface
        titleLabel.textColor = theme.onSurface
        noteLabel.textColor = theme.onSurfaceVariant
        card.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        for mask in appMaskViews + customerMaskViews { mask.theme = theme }
        previewView?.theme = theme
        applyButtonStyles()
    }

    /// The pin's color (for tests).
    var pinColor: UIColor { pinView.color }

    private func updateActionAxis() {
        actionRow?.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    }

    private func applyButtonStyles() {
        let font = { (style: UIFont.TextStyle) -> UIConfigurationTextAttributesTransformer in
            UIConfigurationTextAttributesTransformer { attributes in
                var updated = attributes
                updated.font = ReviewFonts.scaled(style, weight: .semibold)
                return updated
            }
        }

        var done = UIButton.Configuration.plain()
        done.title = PintivStrings.reviewDone
        done.baseForegroundColor = theme.accentText
        done.titleTextAttributesTransformer = font(.body)
        doneButton.configuration = done

        var hide = UIButton.Configuration.filled()
        hide.title = isHiding ? PintivStrings.hideAreaActive : PintivStrings.hideArea
        hide.image = isHiding ? UIImage(systemName: "checkmark") : nil
        hide.imagePadding = 6
        hide.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .callout)
        hide.baseBackgroundColor = isHiding ? theme.primary : theme.primaryContainer
        hide.baseForegroundColor = isHiding ? theme.onPrimary : theme.onPrimaryContainer
        hide.cornerStyle = .capsule
        // While hiding it's filled with the accent: the ink edge where that has under 3:1 on the surface.
        hide.background.strokeColor = isHiding ? AccentButtonEdge.color(fill: theme.primary, surface: theme.surface) : .clear
        hide.background.strokeWidth = AccentButtonEdge.width
        hide.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        hide.titleTextAttributesTransformer = font(.subheadline)
        hide.titleAlignment = .center
        hideButton.configuration = hide
        hideButton.isSelected = isHiding
        hideButton.accessibilityLabel = PintivStrings.hideArea
        hideButton.accessibilityHint = UIAccessibility.isVoiceOverRunning ? PintivStrings.hideAreaVoiceOver : PintivStrings.hideAreaHint
        hideButton.accessibilityTraits = isHiding ? [.button, .selected] : .button

        // "Draw": the same tonal pill as "Hide an area", with a pencil.
        var draw = UIButton.Configuration.filled()
        draw.title = PintivStrings.reviewDraw
        draw.image = UIImage(systemName: "pencil")
        draw.imagePadding = 6
        draw.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .callout)
        draw.baseBackgroundColor = theme.primaryContainer
        draw.baseForegroundColor = theme.onPrimaryContainer
        draw.cornerStyle = .capsule
        draw.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        draw.titleTextAttributesTransformer = font(.subheadline)
        draw.titleAlignment = .center
        drawButton.configuration = draw

        var remove = UIButton.Configuration.plain()
        remove.title = PintivStrings.removeScreenshot
        remove.baseForegroundColor = theme.accentText
        remove.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        remove.titleTextAttributesTransformer = font(.subheadline)
        remove.titleAlignment = .center
        removeButton.configuration = remove
    }

    private func updateAccessibilityOrder() {
        card.accessibilityElements = [imageView] + appMaskViews + customerMaskViews
    }

    // MARK: Masks

    private func rebuildCustomerMaskViews() {
        customerMaskViews.forEach { $0.removeFromSuperview() }
        customerMaskViews = maskList.masks.enumerated().map { index, rect in
            let mask = ReviewMaskView(kind: .customer, theme: theme)
            mask.normalizedRect = rect
            mask.onUndo = { [weak self] in self?.undoMask(at: index) }
            card.addSubview(mask)
            return mask
        }
        updateAccessibilityOrder()
        canvas.setNeedsLayout()
    }

    /// Adds a customer mask (normalized). False when it is not usable.
    @discardableResult
    func addMask(_ rect: CGRect) -> Bool {
        guard maskList.add(rect) else {
            if maskList.masks.count >= CustomerMaskPainter.maxMasks {
                PintivAccessibility.announce(PintivStrings.maxAreasHidden)
            }
            return false
        }
        rebuildCustomerMaskViews()
        canvas.layoutIfNeeded()
        if !UIAccessibility.isReduceMotionEnabled, let added = customerMaskViews.last {
            added.alpha = 0
            UIView.animate(withDuration: 0.15) { added.alpha = 1 }
        }
        PintivUILog.debug("review: area hidden (\(maskList.masks.count) customer masks)")
        onAreaHidden()
        PintivAccessibility.announce(PintivStrings.areaHiddenAnnouncement)
        return true
    }

    /// Undoes the customer mask at `index`.
    func undoMask(at index: Int) {
        guard maskList.remove(at: index) else { return }
        rebuildCustomerMaskViews()
        PintivAccessibility.announce(PintivStrings.areaShownAnnouncement)
    }

    private func bandActions() -> [UIAccessibilityCustomAction] {
        let names = [PintivStrings.hideTopThird, PintivStrings.hideMiddleThird, PintivStrings.hideBottomThird]
        return names.enumerated().map { third, name in
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                PintivFailSafe.value(.mask, fallback: false) {
                    guard let self, let band = ReviewMaskList.band(third) else { return false }
                    return self.addMask(band)
                }
            }
        }
    }

    // MARK: Drawing

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === drawGesture, isHiding, !finished else { return false }
        let start = drawStartPoint()
        return card.frame.contains(start)
    }

    /// Where the drag began, in the canvas (the recognizer starts after some movement).
    private func drawStartPoint() -> CGPoint {
        let location = drawGesture.location(in: canvas)
        let translation = drawGesture.translation(in: canvas)
        return CGPoint(x: location.x - translation.x, y: location.y - translation.y)
    }

    @objc private func handleDraw(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            dragStart = drawStartPoint()
            let preview = ReviewMaskView(kind: .preview, theme: theme)
            canvas.insertSubview(preview, belowSubview: pinView)
            previewView = preview
            updatePreview(to: gesture.location(in: canvas))
        case .changed:
            updatePreview(to: gesture.location(in: canvas))
        case .ended:
            let end = gesture.location(in: canvas)
            finishDrag(to: end)
        default:
            endPreview()
        }
    }

    private func updatePreview(to point: CGPoint) {
        guard let start = dragStart, let preview = previewView else { return }
        let frame = card.frame
        let clamp = { (p: CGPoint) in
            CGPoint(x: min(frame.maxX, max(frame.minX, p.x)), y: min(frame.maxY, max(frame.minY, p.y)))
        }
        let a = clamp(start), b = clamp(point)
        preview.frame = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func finishDrag(to end: CGPoint) {
        defer { endPreview() }
        guard let start = dragStart else { return }
        let geometry = ReviewImageGeometry(imageSize: image.size, container: card.frame)
        guard let from = geometry.normalized(forViewPoint: start), let to = geometry.normalized(forViewPoint: end),
              let rect = CustomerMaskPainter.normalizedRect(from: from, to: to) else { return }
        addMask(rect)
    }

    private func endPreview() {
        previewView?.removeFromSuperview()
        previewView = nil
        dragStart = nil
    }

    /// Turns hiding on or off ("Hide an area").
    func setHiding(_ on: Bool) {
        guard isHiding != on else { return }
        isHiding = on
        applyButtonStyles()
        if on {
            PintivAccessibility.announce(UIAccessibility.isVoiceOverRunning ? PintivStrings.hideAreaVoiceOver : PintivStrings.hideAreaActive)
        } else {
            endPreview()
        }
    }

    // MARK: Actions

    @objc private func hideTapped() {
        setHiding(!isHiding)
    }

    @objc private func closeTapped() {
        cancel()
    }

    @objc private func doneTapped() {
        guard !finished else { return }
        finished = true
        endPreview()
        onDone(maskList.masks)
    }

    /// "Remove screenshot" asks first: remove anyway, hide just a part, or keep it.
    @objc private func removeTapped() {
        guard !finished, presentedViewController == nil else { return }
        let confirm = RemoveScreenshotConfirm.make(
            theme: theme,
            onRemove: { [weak self] in self?.answerRemoveConfirm(.remove) },
            onHidePart: { [weak self] in self?.answerRemoveConfirm(.hidePart) },
            onKeep: { [weak self] in self?.answerRemoveConfirm(.keep) })
        CommentEvents.screenshotRemoveAsked()
        presentRemoveConfirm(confirm)
    }

    /// Shows the remove question. Tests replace it to catch the question.
    lazy var presentRemoveConfirm: (RemoveScreenshotConfirmViewController) -> Void = { [weak self] confirm in
        self?.present(confirm, animated: true)
    }

    /// "Draw": closes the review (keeping the areas hidden so far) and opens the drawing tools.
    @objc private func drawTapped() {
        guard !finished, let onDraw else { return }
        finished = true
        endPreview()
        onDraw(maskList.masks)
    }

    /// The answers to the remove question.
    enum RemoveConfirmAnswer {
        case remove, hidePart, keep
    }

    /// Acts on the remove question's answer: "Remove anyway" drops the screenshot, "Hide part"
    /// turns on Hide an area, "Keep it" does nothing. "Remove anyway" is counted as
    /// `screenshotRemoved` where the screenshot goes (`ComposerModel.removeScreenshot`); the
    /// others as `screenshotRemoveCancelled`.
    func answerRemoveConfirm(_ answer: RemoveConfirmAnswer) {
        guard !finished else { return }
        switch answer {
        case .remove:
            finished = true
            endPreview()
            onRemove()
        case .hidePart:
            CommentEvents.screenshotRemoveCancelled(via: .hidePart)
            setHiding(true)
        case .keep:
            CommentEvents.screenshotRemoveCancelled(via: .keep)
        }
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        endPreview()
        onCancel()
    }

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            cancel()
            return true
        }
    }
}

/// Fonts that follow Dynamic Type with a weight the text styles do not have.
enum ReviewFonts {
    static func scaled(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let weighted = base.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: weighted, size: 0))
    }
}

/// Calls back after every layout pass (the image card follows the canvas' size).
final class ReviewCanvasView: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// A black box over the screenshot: the app's (labeled, not interactive), the customer's (dashed
/// border, tap to undo) or the one being drawn.
final class ReviewMaskView: UIView {
    enum Kind { case app, customer, preview }

    let kind: Kind
    /// Where it is, normalized to the image.
    var normalizedRect: CGRect = .zero
    var onUndo: (() -> Void)?

    private let label = UILabel()
    private let border = CAShapeLayer()
    var theme: PintivTheme { didSet { setNeedsLayout() } }

    init(kind: Kind, theme: PintivTheme) {
        self.kind = kind
        self.theme = theme
        super.init(frame: .zero)
        backgroundColor = ScreenshotReviewViewController.maskColor.withAlphaComponent(kind == .preview ? 0.85 : 1)
        layer.masksToBounds = true
        layer.cornerCurve = .continuous

        if kind != .app {
            border.fillColor = nil
            border.lineWidth = 2
            border.lineDashPattern = [6, 4]
            layer.addSublayer(border)
        }

        switch kind {
        case .app:
            label.text = PintivStrings.hiddenByApp
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityLabel = PintivStrings.hiddenByApp
            accessibilityTraits = .staticText
            accessibilityIdentifier = "pintiv.review.appMask"
        case .customer:
            label.text = PintivStrings.hiddenByYou
            isAccessibilityElement = true
            accessibilityLabel = PintivStrings.hiddenByYouLabel
            accessibilityHint = PintivStrings.hiddenByYouHint
            accessibilityTraits = .button
            accessibilityIdentifier = "pintiv.review.customerMask"
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        case .preview:
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        if kind != .preview {
            label.font = ReviewFonts.scaled(.caption1, weight: .medium)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 0
            label.isAccessibilityElement = false
            addSubview(label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = min(12, min(bounds.width, bounds.height) / 2)
        layer.cornerRadius = radius
        if kind != .app {
            border.strokeColor = theme.primary.resolvedColor(with: traitCollection).cgColor
            border.frame = bounds
            border.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: max(0, radius - 1)).cgPath
        }
        guard kind != .preview else { return }
        let available = bounds.insetBy(dx: 8, dy: 2)
        let fitting = label.sizeThatFits(CGSize(width: max(0, available.width), height: .greatestFiniteMagnitude))
        // A label that does not fit is hidden; the box stays.
        let fits = available.width > 0 && fitting.height <= available.height && fitting.width <= available.width + 0.5
        label.isHidden = !fits
        label.frame = CGRect(x: available.minX, y: available.midY - fitting.height / 2, width: available.width, height: fitting.height)
    }

    @objc private func tapped() {
        onUndo?()
    }

    override func accessibilityActivate() -> Bool {
        PintivFailSafe.value(.sheet, fallback: false) {
            guard kind == .customer, let onUndo else { return false }
            onUndo()
            return true
        }
    }
}

/// The pin on the review's screenshot: brand fill with the speech bubble cut out, on a backing with
/// an edge in its edge color (white, or the dark ink on a light color: `PinEdge`), soft shadow; its tip on the bottom
/// center. Decorative.
final class ReviewPinView: UIView {
    var color: UIColor = PintivTheme.defaultPrimary {
        didSet { setNeedsLayout() }
    }

    private let edge = CAShapeLayer()
    private let fill = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        // The dropped pin's backing: the outline filled with the edge color, with an edge of it
        // outside, so the bubble shows it, not the screenshot (colored in `layoutSubviews`).
        edge.lineWidth = Self.edgeWidth * 2
        edge.lineJoin = .round
        fill.fillRule = .evenOdd
        // Each layer casts the design's shadow, as on the dropped pin.
        PintivPinPath.applyShadow(to: edge)
        PintivPinPath.applyShadow(to: fill)
        layer.addSublayer(edge)
        layer.addSublayer(fill)
    }

    /// The white edge outside the pin (the design's 2 pt at 32 pt tall, scaled to this pin's 25).
    static let edgeWidth: CGFloat = 1.5

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        edge.frame = bounds
        fill.frame = bounds
        let resolved = color.resolvedColor(with: traitCollection)
        let edgeColor = PinEdge.edge(PintivBranding.RGB(resolved, traits: traitCollection)).cgColor
        edge.fillColor = edgeColor
        edge.strokeColor = edgeColor
        edge.path = PintivPinPath.outline(in: bounds)
        edge.shadowPath = PintivPinPath.backingShadowPath(in: bounds, edgeWidth: Self.edgeWidth)
        fill.fillColor = resolved.cgColor
        fill.path = PintivPinPath.path(in: bounds)
        fill.shadowPath = PintivPinPath.shadowPath(in: bounds)
    }
}
