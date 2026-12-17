import UIKit

/// Pin mode's drawing tools while `features.drawing` is on: the tool bar (the color button first),
/// the color menu, Done, and the marks over the screenshot. The tools open only from the dock's
/// Draw (or the screenshot review's) and close with Done, back to the dock. Main thread; it only
/// appends points and redraws shape layers there. The marks reach the composer at Done (or when a
/// pin is dropped): the marks as `meta.annotations`, the hidden areas painted into the JPEG off
/// the main thread (`ComposerModel.setDrawing`).
@MainActor
final class DrawingModeController: NSObject, UIColorPickerViewControllerDelegate {
    let canvasView = DrawingCanvasView()
    let toolbar: DrawingToolbarView
    let colorMenu: DrawingColorMenuView
    let doneButton = UIButton(type: .system)

    /// The color last picked: the next marks, the next comment and the next pin mode in this run
    /// of the app start with it (memory only, never on disk).
    static var lastColor: DrawColor = .red

    private(set) var model = DrawingModel()
    /// The tools are open (the bar and Done show, and a finger draws).
    private(set) var isOpen = false
    /// The color menu shows above the bar.
    private(set) var isColorMenuOpen = false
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
    /// The color menu sits 10 pt above the bar, level with its leading edge.
    static let colorsGap: CGFloat = 10
    /// Done: 47 pt tall, 8 pt in from the trailing edge, at least 6 pt from the bar.
    static let doneHeight: CGFloat = 47
    static let doneTrailingInset: CGFloat = 8
    static let doneMinGap: CGFloat = 6

    init(overlay: OverlayViewController) {
        self.overlay = overlay
        toolbar = DrawingToolbarView(theme: overlay.theme)
        colorMenu = DrawingColorMenuView(theme: overlay.theme)
        super.init()
        configureDone(theme: overlay.theme)
        toolbar.colorButton.addTarget(self, action: #selector(colorButtonTapped), for: .touchUpInside)
        toolbar.colorButton.addTarget(self, action: #selector(toolTouchedDown), for: .touchDown)
        toolbar.undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        toolbar.undoButton.addTarget(self, action: #selector(undoTouchedDown), for: .touchDown)
        for (tool, button) in toolbar.toolButtons {
            button.addAction(UIAction { [weak self] _ in self?.select(tool) }, for: .touchUpInside)
            button.addTarget(self, action: #selector(toolTouchedDown), for: .touchDown)
        }
        for swatch in colorMenu.swatches {
            let color = swatch.color
            swatch.addAction(UIAction { [weak self] _ in self?.pick(color) }, for: .touchUpInside)
        }
        colorMenu.customRow.addTarget(self, action: #selector(customColorTapped), for: .touchUpInside)
        canvasView.geometry = { [weak overlay] in
            overlay?.canvas.geometry ?? CanvasGeometry(imagePixelSize: .zero, viewportSize: .zero)
        }
        canvasView.onBegin = { [weak self] point in self?.touchBegan(at: point) }
        canvasView.onMove = { [weak self] points in self?.touchMoved(to: points) }
        canvasView.onEnd = { [weak self] in self?.touchEnded() }
        canvasView.onCancel = { [weak self] in self?.touchCancelled() }
        model.color = Self.lastColor
        toolbar.select(model.tool)
        toolbar.colorButton.setColor(model.color)
        colorMenu.select(model.color)
        applyState()
    }

    private func configureDone(theme: PintivTheme) {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = theme.primary
        configuration.baseForegroundColor = theme.onPrimary
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14)
        var title = AttributeContainer()
        title.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        configuration.attributedTitle = AttributedString(DrawingStrings.done, attributes: title)
        doneButton.configuration = configuration
        doneButton.accessibilityLabel = DrawingStrings.done
        doneButton.accessibilityHint = DrawingStrings.doneHint
        doneButton.accessibilityIdentifier = "pintiv.drawing.done"
        doneButton.maximumContentSizeCategory = .extraExtraLarge
        doneButton.layer.shadowColor = PintivTheme.rgb(0x080A2B).cgColor
        doneButton.layer.shadowOpacity = 0.25
        doneButton.layer.shadowRadius = 7
        doneButton.layer.shadowOffset = CGSize(width: 0, height: 4)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
    }

    /// The marks drawn so far, for the composer.
    var output: DrawingOutput {
        DrawingOutput(annotations: model.annotations, hideRects: model.hideRects)
    }

    // MARK: Tools

    @objc private func undoTouchedDown() { Haptics.prepareForUndo() }

    @objc private func undoTapped() { undo() }
    @objc private func doneTapped() { done() }
    @objc private func toolTouchedDown() { Haptics.prepareForSelection() }
    @objc private func colorButtonTapped() { toggleColorMenu() }
    @objc private func customColorTapped() { chooseCustomColor() }

    /// The dock's Draw (or the review's): the tools open and the other pins step aside.
    func open() {
        guard !isOpen, !isSheetUp else { return }
        isOpen = true
        DrawingEvents.emit(.toolboxOpened)
        applyState()
        overlay?.drawingToolsDidToggle(open: true)
        UIAccessibility.post(notification: .screenChanged, argument: toolbar.toolButtons[model.tool])
    }

    /// The tools close; the drawings stay. Done (`done()`) also takes the person back to the dock.
    func close() {
        guard isOpen else { return }
        isOpen = false
        isColorMenuOpen = false
        endStroke(keeping: false)
        DrawingEvents.emit(.toolboxClosed)
        applyState()
        overlay?.drawingToolsDidToggle(open: false)
    }

    /// Done: the tools close and the dock comes back with the keyboard, the marks with the
    /// screenshot (nothing drawn is fine).
    func done() {
        guard isOpen, !isSheetUp else { return }
        endStroke(keeping: false)
        close()
        overlay?.drawingDidTapDone()
    }

    func select(_ tool: DrawTool) {
        // Felt only when the tool changes (a tap on the chosen tool chooses nothing).
        if tool != model.tool { Haptics.toolChosen() }
        model.tool = tool
        toolbar.select(tool)
        // Hide is always black: no colors with it.
        if !tool.hasColors { isColorMenuOpen = false }
        applyState()
    }

    /// The color for the next marks; it stays picked (`lastColor`).
    func select(_ color: DrawColor) {
        model.color = color
        Self.lastColor = color
        toolbar.colorButton.setColor(color)
        colorMenu.select(color)
    }

    /// A swatch in the color menu: the color, and the menu closes.
    func pick(_ color: DrawColor) {
        select(color)
        setColorMenuOpen(false)
    }

    /// The color button: the color menu opens or closes.
    func toggleColorMenu() {
        setColorMenuOpen(!isColorMenuOpen)
    }

    func setColorMenuOpen(_ open: Bool) {
        let open = open && isOpen && !isSheetUp && model.tool.hasColors
        guard open != isColorMenuOpen else { return }
        isColorMenuOpen = open
        applyState()
        UIAccessibility.post(notification: .layoutChanged, argument: open ? colorMenu : toolbar.colorButton)
    }

    /// "Custom color…": iOS's own color picker, starting at the color in use.
    func chooseCustomColor() {
        setColorMenuOpen(false)
        overlay?.presentColorPicker(makeColorPicker())
    }

    /// iOS's color picker: no alpha, starting at the color in use, its picks coming here.
    func makeColorPicker() -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = model.color.uiColor
        picker.delegate = self
        return picker
    }

    // MARK: UIColorPickerViewControllerDelegate

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor,
                                   continuously: Bool) {
        PintivFailSafe.run(.sheet) {
            guard let picked = DrawColor(color) else { return }
            select(picked)
        }
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {}

    /// The marks of a comment sent for Undo, put back when it is undone (so its hidden
    /// areas stay when it is drawn on again). The color stays the last one picked.
    func restore(_ saved: DrawingModel) {
        endStroke(keeping: false)
        model = saved
        model.color = Self.lastColor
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

    /// VoiceOver's escape: the color menu closes first, then the tools close as with Done.
    func handleEscape() -> Bool {
        guard isOpen, !isSheetUp else { return false }
        if isColorMenuOpen {
            setColorMenuOpen(false)
        } else {
            done()
        }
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
        if up {
            endStroke(keeping: false)
            isColorMenuOpen = false
        }
        applyState()
    }

    /// While a finger is down, the controls fade (inside the overlay's animation).
    func setControlsAlpha(_ alpha: CGFloat) {
        controlsAlpha = alpha
        for view in [toolbar, colorMenu, doneButton] as [UIView] { view.alpha = alpha }
    }

    private func applyState() {
        let shown = isOpen && !isSheetUp
        canvasView.isUserInteractionEnabled = shown
        toolbar.isHidden = !shown
        doneButton.isHidden = !shown
        if !model.tool.hasColors { isColorMenuOpen = false }
        colorMenu.isHidden = !shown || !isColorMenuOpen
        toolbar.colorButton.isEnabled = model.tool.hasColors
        toolbar.colorButton.isMenuOpen = shown && isColorMenuOpen
        toolbar.undoButton.isEnabled = model.hasMarks
        for view in [toolbar, colorMenu, doneButton] as [UIView] { view.alpha = controlsAlpha }
        overlay?.view.setNeedsLayout()
    }

    /// The tool bar bottom-left, the color menu above it and Done beside it, bottom-right; they
    /// slide along the bottom away from the pins and the stepper (`obstacles`, pins win).
    func layout(bounds: CGRect, safe: CGRect, obstacles: [CGRect]) {
        lastLayout = (bounds, safe)
        canvasView.frame = canvasView.superview?.bounds ?? bounds
        let leading = max(bounds.minX + Self.edgeInset, safe.minX)
        let trailing = min(bounds.maxX - Self.edgeInset, safe.maxX)
        let doneTrailing = min(bounds.maxX - Self.doneTrailingInset, safe.maxX)
        let bottom = min(bounds.maxY - Self.bottomInset, safe.maxY - Self.bottomSafeMargin)
        let band = CGRect(x: leading, y: bounds.minY, width: max(0, doneTrailing - leading), height: bounds.height)
        let height = DrawingToolbarView.height
        let width = min(DrawingToolbarView.width, max(0, trailing - leading))
        var bar = CGRect(x: leading, y: bottom - height, width: width, height: height)
        let doneFit = doneButton.sizeThatFits(CGSize(width: band.width, height: Self.doneHeight))
        let doneSize = CGSize(width: min(band.width, max(64, ceil(doneFit.width))), height: Self.doneHeight)
        var done = CGRect(x: doneTrailing - doneSize.width, y: bar.midY - doneSize.height / 2, width: doneSize.width,
                          height: doneSize.height)
        if done.minX < bar.maxX + Self.doneMinGap {
            // A narrow screen: Done goes up, above the bar's trailing end.
            done.origin.y = bar.minY - Self.colorsGap - doneSize.height
        }
        let placed = PinsWin.place([bar, done], avoiding: obstacles, within: band, axis: .horizontal)
        if placed.count == 2 {
            bar = placed[0]
            done = placed[1]
        }
        toolbar.frame = bar
        doneButton.frame = done
        doneButton.layer.shadowPath = UIBezierPath(roundedRect: doneButton.bounds, cornerRadius: done.height / 2).cgPath
        let menuSize = CGSize(width: min(DrawingColorMenuView.size.width, band.width), height: DrawingColorMenuView.size.height)
        var menuY = bar.minY - Self.colorsGap - menuSize.height
        // Done above the bar (a narrow screen): the menu goes above Done.
        if done.maxY <= bar.minY, done.minX < bar.minX + menuSize.width { menuY = min(menuY, done.minY - Self.colorsGap - menuSize.height) }
        colorMenu.frame = CGRect(x: bar.minX, y: menuY, width: menuSize.width, height: menuSize.height)
    }

    /// The image moved (zoom, pan or layout): the marks follow it.
    func viewportChanged() {
        canvasView.redraw()
    }

    /// The overlay is closing or the screenshot went: everything goes.
    func tearDown() {
        endStroke(keeping: false)
        overlay?.dismissColorPicker()
        for view in [canvasView, toolbar, colorMenu, doneButton] as [UIView] { view.removeFromSuperview() }
    }
}
