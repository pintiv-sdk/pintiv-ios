import UIKit

/// Pin mode's drawing tools while `features.drawing` is on: the pencil, the
/// tool bar and its colors, Next, and the marks over the screenshot. Main thread; it only appends
/// points and redraws shape layers there. The marks reach the composer at Next (or when a pin is
/// dropped): the marks as `meta.annotations`, the hidden areas painted into the JPEG off the main
/// thread (`ComposerModel.setDrawing`).
@MainActor
final class DrawingModeController: NSObject {
    let canvasView = DrawingCanvasView()
    let toolbar: DrawingToolbarView
    let colors = DrawingColorsView(frame: CGRect(origin: .zero, size: DrawingColorsView.size))
    let nextButton = UIButton(type: .system)

    private(set) var model = DrawingModel()
    /// The tool bar is open (1b) rather than folded into the pencil (1a).
    private(set) var isOpen = false
    /// The sheet is up (or the screenshot is gone): the controls hide and nothing is drawn.
    private(set) var isSheetUp = false
    private var controlsAlpha: CGFloat = 1
    private weak var overlay: OverlayViewController?
    private var lastLayout: (bounds: CGRect, safe: CGRect)?

    /// Where the toolbar sits: 12 pt in from the leading edge, 24 pt up from the bottom (above the
    /// home indicator, level with the pins' stepper).
    static let edgeInset: CGFloat = 12
    static let bottomInset: CGFloat = 24
    static let bottomSafeMargin: CGFloat = 8
    /// The colors sit 10 pt above the bar, 44 pt in from its leading edge (over the first tool).
    static let colorsGap: CGFloat = 10
    static let colorsLeading: CGFloat = 44
    static let nextHeight: CGFloat = 48

    init(overlay: OverlayViewController) {
        self.overlay = overlay
        toolbar = DrawingToolbarView(theme: overlay.theme)
        super.init()
        configureNext(theme: overlay.theme)
        toolbar.pencilButton.addTarget(self, action: #selector(pencilTapped), for: .touchUpInside)
        toolbar.closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        toolbar.undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        toolbar.undoButton.addTarget(self, action: #selector(undoTouchedDown), for: .touchDown)
        for (tool, button) in toolbar.toolButtons {
            button.addAction(UIAction { [weak self] _ in self?.select(tool) }, for: .touchUpInside)
            button.addTarget(self, action: #selector(toolTouchedDown), for: .touchDown)
        }
        for swatch in colors.swatches {
            let color = swatch.color
            swatch.addAction(UIAction { [weak self] _ in self?.select(color) }, for: .touchUpInside)
        }
        canvasView.geometry = { [weak overlay] in
            overlay?.canvas.geometry ?? CanvasGeometry(imagePixelSize: .zero, viewportSize: .zero)
        }
        canvasView.onBegin = { [weak self] point in self?.touchBegan(at: point) }
        canvasView.onMove = { [weak self] points in self?.touchMoved(to: points) }
        canvasView.onEnd = { [weak self] in self?.touchEnded() }
        canvasView.onCancel = { [weak self] in self?.touchCancelled() }
        toolbar.select(model.tool)
        colors.select(model.color)
        applyState()
    }

    private func configureNext(theme: PintivTheme) {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = theme.primary
        configuration.baseForegroundColor = theme.onPrimary
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18)
        var title = AttributeContainer()
        title.font = UIFont.systemFont(ofSize: 16, weight: .medium)
        configuration.attributedTitle = AttributedString(DrawingStrings.next, attributes: title)
        nextButton.configuration = configuration
        nextButton.accessibilityLabel = DrawingStrings.next
        nextButton.accessibilityHint = DrawingStrings.nextHint
        nextButton.accessibilityIdentifier = "pintiv.drawing.next"
        nextButton.maximumContentSizeCategory = .extraExtraLarge
        nextButton.layer.shadowColor = PintivTheme.rgb(0x080A2B).cgColor
        nextButton.layer.shadowOpacity = 0.25
        nextButton.layer.shadowRadius = 7
        nextButton.layer.shadowOffset = CGSize(width: 0, height: 4)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
    }

    /// The marks drawn so far, for the composer.
    var output: DrawingOutput {
        DrawingOutput(annotations: model.annotations, hideRects: model.hideRects)
    }

    // MARK: Tools

    @objc private func pencilTapped() { open() }
    @objc private func closeTapped() { close() }
    @objc private func undoTouchedDown() { Haptics.prepareForUndo() }

    @objc private func undoTapped() { undo() }
    @objc private func nextTapped() { next() }
    @objc private func toolTouchedDown() { Haptics.prepareForSelection() }

    /// The pencil: the tools open (1b) and the other pins step aside.
    func open() {
        guard !isOpen, !isSheetUp else { return }
        isOpen = true
        DrawingEvents.emit(.toolboxOpened)
        applyState()
        overlay?.drawingToolsDidToggle(open: true)
        UIAccessibility.post(notification: .layoutChanged, argument: toolbar.toolButtons[model.tool])
    }

    /// ×: the tools fold back into the pencil; the drawings stay.
    func close() {
        guard isOpen else { return }
        isOpen = false
        endStroke(keeping: false)
        DrawingEvents.emit(.toolboxClosed)
        applyState()
        overlay?.drawingToolsDidToggle(open: false)
        UIAccessibility.post(notification: .layoutChanged, argument: toolbar.pencilButton)
    }

    func select(_ tool: DrawTool) {
        // Felt only when the tool changes (a tap on the chosen tool chooses nothing).
        if tool != model.tool { Haptics.toolChosen() }
        model.tool = tool
        toolbar.select(tool)
        applyState()
    }

    func select(_ color: DrawColor) {
        model.color = color
        colors.select(color)
    }

    /// The marks of a comment sent for Undo, put back when it is undone (so its hidden
    /// areas stay when it is drawn on again).
    func restore(_ saved: DrawingModel) {
        endStroke(keeping: false)
        model = saved
        canvasView.setMarks(model.marks)
        applyState()
    }

    /// Removes the last mark (a hidden area too).
    func undo() {
        guard model.undo() else { return }
        canvasView.setMarks(model.marks)
        DrawingEvents.emit(.undone)
        Haptics.undone()
        PintivAccessibility.announce(DrawingStrings.undoneAnnouncement)
        applyState()
    }

    /// Next: the comment sheet opens with the marks.
    func next() {
        guard model.hasMarks, !isSheetUp else { return }
        endStroke(keeping: false)
        overlay?.drawingDidTapNext()
    }

    /// VoiceOver's escape closes the open tools first.
    func handleEscape() -> Bool {
        guard isOpen, !isSheetUp else { return false }
        close()
        return true
    }

    // MARK: Drawing

    private func normalized(_ point: CGPoint, clamped: Bool) -> CGPoint? {
        guard let overlay else { return nil }
        let geometry = overlay.canvas.geometry
        return clamped ? geometry.clampedNormalizedPoint(forOverlayPoint: point) : geometry.normalizedPoint(forOverlayPoint: point)
    }

    func touchBegan(at point: CGPoint) {
        guard isOpen, !isSheetUp, let start = normalized(point, clamped: false) else { return }
        guard model.begin(at: start) else {
            PintivUILog.debug("drawing cap reached")
            return
        }
        canvasView.setCurrent(model.current)
    }

    func touchMoved(to point: CGPoint) {
        touchMoved(to: [point])
    }

    /// One move's samples (the touches between frames too): all go into the mark, which is then
    /// redrawn once.
    func touchMoved(to points: [CGPoint]) {
        guard model.current != nil, let overlay else { return }
        let geometry = overlay.canvas.geometry
        let positions = points.compactMap { geometry.clampedNormalizedPoint(forOverlayPoint: $0) }
        guard !positions.isEmpty else { return }
        for position in positions { model.move(to: position) }
        canvasView.setCurrent(model.current)
    }

    func touchEnded() {
        endStroke(keeping: true)
    }

    func touchCancelled() {
        endStroke(keeping: false)
    }

    private func endStroke(keeping: Bool) {
        canvasView.dropTouch()
        guard model.current != nil else { return }
        if keeping, let mark = model.end() {
            canvasView.setMarks(model.marks)
            DrawingEvents.emit(.toolUsed(mark.tool))
        } else {
            model.cancel()
        }
        canvasView.setCurrent(nil)
        applyState()
    }

    // MARK: State and layout

    /// The sheet rose (or went down): the controls hide while it is up.
    func setSheetUp(_ up: Bool) {
        guard up != isSheetUp else { return }
        isSheetUp = up
        if up { endStroke(keeping: false) }
        applyState()
    }

    /// While a finger is down, the controls fade (inside the overlay's animation).
    func setControlsAlpha(_ alpha: CGFloat) {
        controlsAlpha = alpha
        for view in [toolbar, colors, nextButton] as [UIView] { view.alpha = alpha }
    }

    private func applyState() {
        canvasView.isUserInteractionEnabled = isOpen && !isSheetUp
        toolbar.setOpen(isOpen)
        toolbar.isHidden = isSheetUp
        colors.isHidden = isSheetUp || !isOpen || !model.tool.hasColors
        nextButton.isHidden = isSheetUp || !model.hasMarks
        toolbar.undoButton.isEnabled = model.hasMarks
        for view in [toolbar, colors, nextButton] as [UIView] { view.alpha = controlsAlpha }
        overlay?.view.setNeedsLayout()
    }

    /// The tool bar bottom-left, its colors above it and Next bottom-right; each slides along the
    /// bottom away from the pins and the stepper (`obstacles`, pins win).
    func layout(bounds: CGRect, safe: CGRect, obstacles: [CGRect]) {
        lastLayout = (bounds, safe)
        canvasView.frame = canvasView.superview?.bounds ?? bounds
        let leading = max(bounds.minX + Self.edgeInset, safe.minX)
        let trailing = min(bounds.maxX - Self.edgeInset, safe.maxX)
        let bottom = min(bounds.maxY - Self.bottomInset, safe.maxY - Self.bottomSafeMargin)
        let band = CGRect(x: leading, y: bounds.minY, width: max(0, trailing - leading), height: bounds.height)
        let height = DrawingToolbarView.height
        let width = min(toolbar.preferredWidth, band.width)
        var bar = CGRect(x: leading, y: bottom - height, width: width, height: height)
        let nextFit = nextButton.sizeThatFits(CGSize(width: band.width, height: Self.nextHeight))
        let nextSize = CGSize(width: min(band.width, max(70, ceil(nextFit.width))), height: Self.nextHeight)
        var next = CGRect(x: trailing - nextSize.width, y: bar.midY - nextSize.height / 2, width: nextSize.width,
                          height: nextSize.height)
        if next.minX < bar.maxX + 8 {
            // A narrow screen with the tools open: Next goes up, above the bar's trailing end.
            next.origin.y = bar.minY - Self.colorsGap - nextSize.height
        }
        let placed = PinsWin.place([bar, next], avoiding: obstacles, within: band, axis: .horizontal)
        if placed.count == 2 {
            bar = placed[0]
            next = placed[1]
        }
        toolbar.frame = bar
        nextButton.frame = next
        nextButton.layer.shadowPath = UIBezierPath(roundedRect: nextButton.bounds, cornerRadius: next.height / 2).cgPath
        colors.frame = CGRect(x: bar.minX + Self.colorsLeading, y: bar.minY - Self.colorsGap - DrawingColorsView.size.height,
                              width: DrawingColorsView.size.width, height: DrawingColorsView.size.height)
    }

    /// The image moved (zoom, pan or layout): the marks follow it.
    func viewportChanged() {
        canvasView.redraw()
    }

    /// The overlay is closing or the screenshot went: everything goes.
    func tearDown() {
        endStroke(keeping: false)
        for view in [canvasView, toolbar, colors, nextButton] as [UIView] { view.removeFromSuperview() }
    }
}
