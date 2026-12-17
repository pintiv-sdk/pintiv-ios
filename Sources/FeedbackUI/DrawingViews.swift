import UIKit

// The drawing tools' views: the marks over the screenshot, the dark tool bar
// with its color button first, the color menu above it, and Done. All live in pintiv's overlay window, which is
// excluded from capture: none of them is ever in the image that is sent ("hide" reaches the image
// only by being painted into the JPEG, `CustomerMaskPainter`).

/// The design's dark surface for the tool bar and the colors (#070A2B).
private let drawingBarColor = PintivTheme.rgb(0x070A2B)
/// The tools' icon color on the dark bar (#F6F7FB).
private let drawingIconColor = PintivTheme.rgb(0xF6F7FB)

// MARK: The marks

/// Draws the marks over the screenshot and takes one finger's drags while the tools are open. It
/// lies inside the canvas's container, so it moves with the sheet's shift; points go through the
/// canvas's geometry, so marks stay on the image under zoom. Light on the main thread: one shape
/// layer per mark, and only the mark under the finger is redrawn while it moves.
final class DrawingCanvasView: UIView {
    /// Where the image is, now (zoom and pan, without the sheet's shift).
    var geometry: () -> CanvasGeometry = { CanvasGeometry(imagePixelSize: .zero, viewportSize: .zero) }
    /// A finger went down, moved, lifted or was taken away (view coordinates).
    var onBegin: ((CGPoint) -> Void)?
    /// Every sample of one move, in order: the mark is redrawn once for them all.
    var onMove: (([CGPoint]) -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?

    private var markLayers: [CAShapeLayer] = []
    private let currentLayer = CAShapeLayer()
    private var marks: [DrawMark] = []
    private var current: DrawMark?
    private var activeTouch: UITouch?

    static let penWidth: CGFloat = 4
    static let arrowWidth: CGFloat = 4
    static let boxWidth: CGFloat = 3.5
    static let highlightWidth: CGFloat = 16
    static let highlightAlpha: CGFloat = 0.45
    static let boxCornerRadius: CGFloat = 8
    static let arrowHeadLength: CGFloat = 16

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityIdentifier = "pintiv.drawing.canvas"
        layer.addSublayer(currentLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The finished marks changed (a mark was added or undone): their layers are rebuilt.
    func setMarks(_ newMarks: [DrawMark]) {
        marks = newMarks
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while markLayers.count > marks.count { markLayers.removeLast().removeFromSuperlayer() }
        while markLayers.count < marks.count {
            let shape = CAShapeLayer()
            layer.insertSublayer(shape, below: currentLayer)
            markLayers.append(shape)
        }
        for (mark, shape) in zip(marks, markLayers) { style(shape, for: mark) }
        CATransaction.commit()
    }

    /// The mark under the finger changed.
    func setCurrent(_ mark: DrawMark?) {
        current = mark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let mark {
            style(currentLayer, for: mark)
        } else {
            currentLayer.path = nil
        }
        CATransaction.commit()
    }

    /// The image moved (zoom, pan, layout): every mark is redrawn where it now is.
    func redraw() {
        setMarks(marks)
        setCurrent(current)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for shape in markLayers + [currentLayer] { shape.frame = bounds }
        redraw()
    }

    /// The number of mark layers. For tests.
    var markLayerCount: Int { markLayers.count }

    private func style(_ shape: CAShapeLayer, for mark: DrawMark) {
        let geometry = geometry()
        let points = mark.points.map { geometry.overlayPoint(forNormalized: $0) }
        shape.frame = bounds
        shape.path = Self.path(for: mark.tool, points: points)
        shape.lineCap = .round
        shape.lineJoin = .round
        switch mark.tool {
        case .hide:
            shape.fillColor = UIColor.black.cgColor
            shape.strokeColor = nil
            shape.lineWidth = 0
        case .highlight:
            shape.fillColor = nil
            shape.strokeColor = mark.color.uiColor.withAlphaComponent(Self.highlightAlpha).cgColor
            shape.lineWidth = Self.highlightWidth
        case .arrow, .box, .pen:
            shape.fillColor = nil
            shape.strokeColor = mark.color.uiColor.cgColor
            shape.lineWidth = mark.tool == .box ? Self.boxWidth : (mark.tool == .arrow ? Self.arrowWidth : Self.penWidth)
        }
    }

    /// A mark's path on screen, from its points in view coordinates.
    static func path(for tool: DrawTool, points: [CGPoint]) -> CGPath? {
        guard let first = points.first, let last = points.last,
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let path = CGMutablePath()
        switch tool {
        case .hide:
            path.addRect(rect(first, last))
        case .box:
            let box = rect(first, last)
            let radius = min(boxCornerRadius, box.width / 2, box.height / 2)
            path.addRoundedRect(in: box, cornerWidth: radius, cornerHeight: radius)
        case .arrow:
            path.move(to: first)
            path.addLine(to: last)
            let length = hypot(last.x - first.x, last.y - first.y)
            guard length > 0 else { return path }
            // The head: two strokes back from the tip, 30° each side of the shaft.
            let head = min(arrowHeadLength, length / 2)
            let angle = atan2(last.y - first.y, last.x - first.x)
            for side in [CGFloat.pi / 6, -CGFloat.pi / 6] {
                path.move(to: last)
                path.addLine(to: CGPoint(x: last.x - head * cos(angle + side), y: last.y - head * sin(angle + side)))
            }
        case .pen, .highlight:
            path.move(to: first)
            if points.count == 1 {
                path.addLine(to: first)
            } else {
                for point in points.dropFirst() { path.addLine(to: point) }
            }
        }
        return path
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    // MARK: Touches: one finger draws.

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        onBegin?(touch.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        // The touches between frames too, so a fast stroke stays smooth (the model drops points
        // closer than its step, and caps them).
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        onMove?(samples.suffix(32).map { $0.location(in: self) })
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        onMove?([touch.location(in: self)])
        onEnd?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        onCancel?()
    }

    /// The tools closed or the sheet rose mid-stroke: the stroke is dropped.
    func dropTouch() {
        activeTouch = nil
    }
}

// MARK: Icons

/// The tools' icons, drawn in a 24 pt box as the design places them.
enum DrawingIcons {
    /// The icons' light colors (white and #F6F7FB), drawn on the dark bar.
    static func isLightIconColor(_ color: UIColor) -> Bool { color == .white || color == drawingIconColor }

    struct Part {
        var path: CGPath
        var stroke: UIColor?
        var fill: UIColor?
        var lineWidth: CGFloat = 0
    }

    /// `path`, drawn in `source`, scaled into `target`.
    static func fit(_ path: UIBezierPath, from source: CGRect, to target: CGRect) -> CGPath {
        guard source.width > 0, source.height > 0 else { return path.cgPath }
        var transform = CGAffineTransform(translationX: target.minX, y: target.minY)
            .scaledBy(x: target.width / source.width, y: target.height / source.height)
            .translatedBy(x: -source.minX, y: -source.minY)
        return path.cgPath.copy(using: &transform) ?? path.cgPath
    }

    static func lines(_ segments: [[CGPoint]]) -> UIBezierPath {
        let path = UIBezierPath()
        for segment in segments {
            guard let first = segment.first else { continue }
            path.move(to: first)
            for point in segment.dropFirst() { path.addLine(to: point) }
        }
        return path
    }

    /// 59-2504-Arrow.svg.
    static var arrow: [Part] {
        let path = lines([[CGPoint(x: 2, y: 34), CGPoint(x: 34, y: 2)],
                          [CGPoint(x: 34, y: 20), CGPoint(x: 34, y: 2), CGPoint(x: 16, y: 2)]])
        return [Part(path: fit(path, from: CGRect(x: 2, y: 2, width: 32, height: 32), to: CGRect(x: 4, y: 4, width: 16, height: 16)),
                     stroke: drawingIconColor, lineWidth: 2)]
    }

    /// The box tool: an 18 × 14 pt rounded rectangle.
    static var box: [Part] {
        [Part(path: UIBezierPath(roundedRect: CGRect(x: 3, y: 5, width: 18, height: 14), cornerRadius: 3).cgPath,
              stroke: drawingIconColor, lineWidth: 2)]
    }

    /// 59-2510-Pen.svg.
    static var pen: [Part] {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 2.00044, y: 22.0004))
        path.addCurve(to: CGPoint(x: 20, y: 14.0006), controlPoint1: CGPoint(x: 10.0002, y: 2.00093),
                      controlPoint2: CGPoint(x: 16.0001, y: 2.00093))
        path.addCurve(to: CGPoint(x: 37.9996, y: 2.00093), controlPoint1: CGPoint(x: 23.9999, y: 26.0003),
                      controlPoint2: CGPoint(x: 31.9997, y: 24.0004))
        return [Part(path: fit(path, from: CGRect(x: 2, y: 2, width: 36, height: 20), to: CGRect(x: 3, y: 7, width: 18, height: 10)),
                     stroke: drawingIconColor, lineWidth: 2)]
    }

    /// The highlight tool: a yellow bar at 85%.
    static var highlight: [Part] {
        [Part(path: UIBezierPath(roundedRect: CGRect(x: 2, y: 8, width: 20, height: 8), cornerRadius: 4).cgPath,
              fill: DrawColor.yellow.uiColor.withAlphaComponent(0.85))]
    }

    /// The hide tool: a filled rectangle with 59-2517-Slash.svg across it.
    static var hide: [Part] {
        let slash = lines([[CGPoint(x: 2.00021, y: 17.9997), CGPoint(x: 25.9998, y: 1.99997)]])
        return [Part(path: UIBezierPath(roundedRect: CGRect(x: 3, y: 5, width: 18, height: 14), cornerRadius: 3).cgPath,
                     fill: drawingIconColor),
                Part(path: fit(slash, from: CGRect(x: 2, y: 2, width: 24, height: 16), to: CGRect(x: 6, y: 8, width: 12, height: 8)),
                     stroke: drawingBarColor, lineWidth: 2)]
    }

    /// 59-2521-Undo.svg.
    static var undo: [Part] {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 10, y: 18))
        path.addLine(to: CGPoint(x: 2, y: 10))
        path.addLine(to: CGPoint(x: 10, y: 2))
        path.move(to: CGPoint(x: 2, y: 10))
        path.addLine(to: CGPoint(x: 22, y: 10))
        path.addCurve(to: CGPoint(x: 34, y: 20), controlPoint1: CGPoint(x: 30, y: 10), controlPoint2: CGPoint(x: 34, y: 16))
        path.addCurve(to: CGPoint(x: 22, y: 30), controlPoint1: CGPoint(x: 34, y: 26), controlPoint2: CGPoint(x: 30, y: 30))
        return [Part(path: fit(path, from: CGRect(x: 2, y: 2, width: 32, height: 28), to: CGRect(x: 4, y: 6, width: 16, height: 14)),
                     stroke: drawingIconColor, lineWidth: 2)]
    }

    static func icon(for tool: DrawTool) -> [Part] {
        switch tool {
        case .arrow: return arrow
        case .box: return box
        case .pen: return pen
        case .highlight: return highlight
        case .hide: return hide
        }
    }
}

// MARK: The tool bar

/// A 38 pt round button on the dark bar with a 24 pt icon; filled with the theme's primary when it
/// is the chosen tool. Its touch target reaches the bar's edges (44 pt and more).
final class DrawingToolButton: UIControl {
    static let side: CGFloat = 38
    private let background = CAShapeLayer()
    private let iconLayer = CALayer()
    private let selectedColor: UIColor
    /// With Branding colors: the icon's light strokes and fills on the selected accent
    /// circle (`onPrimary`: white or near-black, whichever reads better), and its dark cut (the
    /// hide tool's slash) in the accent. Nil: the icon keeps its own colors, as before.
    private let selectedIconColor: UIColor?
    /// Each icon layer with its own stroke and fill, to restore when it isn't selected.
    private var iconShapes: [(layer: CAShapeLayer, part: DrawingIcons.Part)] = []
    /// How far the touch target reaches past the button (into the bar's padding).
    var touchOutsets = UIEdgeInsets(top: -6, left: -1, bottom: -6, right: -1)

    init(icon: [DrawingIcons.Part], selectedColor: UIColor, selectedIconColor: UIColor? = nil, label: String,
         hint: String, identifier: String) {
        self.selectedColor = selectedColor
        self.selectedIconColor = selectedIconColor
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        background.path = UIBezierPath(ovalIn: bounds).cgPath
        background.fillColor = UIColor.clear.cgColor
        layer.addSublayer(background)
        iconLayer.frame = CGRect(x: (Self.side - 24) / 2, y: (Self.side - 24) / 2, width: 24, height: 24)
        for part in icon {
            let shape = CAShapeLayer()
            shape.path = part.path
            shape.fillColor = part.fill?.cgColor ?? UIColor.clear.cgColor
            shape.strokeColor = part.stroke?.cgColor
            shape.lineWidth = part.lineWidth
            shape.lineCap = .round
            shape.lineJoin = .round
            iconLayer.addSublayer(shape)
            iconShapes.append((shape, part))
        }
        layer.addSublayer(iconLayer)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityHint = hint
        accessibilityIdentifier = identifier
        showsLargeContentViewer = true
        largeContentTitle = label
        addInteraction(UILargeContentViewerInteraction())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isSelected: Bool {
        didSet {
            applyState()
            accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
    }

    override var isHighlighted: Bool { didSet { applyState() } }
    override var isEnabled: Bool {
        didSet {
            applyState()
            accessibilityTraits = isEnabled ? (isSelected ? [.button, .selected] : .button) : [.button, .notEnabled]
        }
    }

    private func applyState() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.fillColor = isSelected ? selectedColor.resolvedColor(with: traitCollection).cgColor : UIColor.clear.cgColor
        for (shape, part) in iconShapes {
            shape.fillColor = iconColor(part.fill)?.cgColor ?? UIColor.clear.cgColor
            shape.strokeColor = iconColor(part.stroke)?.cgColor
        }
        iconLayer.opacity = !isEnabled ? 0.35 : (isHighlighted ? 0.6 : 1)
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyState()
    }

    /// A part's color as drawn now: on the selected accent with Branding colors, the light icon
    /// colors become `selectedIconColor` and the bar's dark color the accent; else its own.
    func iconColor(_ color: UIColor?) -> UIColor? {
        guard let color, isSelected, let selectedIconColor else { return color }
        let icon = selectedIconColor.resolvedColor(with: traitCollection)
        // Clear: this style has no Branding accent, so the icon keeps its own colors.
        guard icon.cgColor.alpha > 0 else { return color }
        if DrawingIcons.isLightIconColor(color) { return icon }
        if color == drawingBarColor { return selectedColor.resolvedColor(with: traitCollection) }
        return color
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: touchOutsets).contains(point)
    }
}

/// The dark bar bottom-left, shown while the tools are open: the color button, arrow, box,
/// pen, highlight, hide, a divider and undo (293 × 50 pt, as the design draws it).
final class DrawingToolbarView: UIView {
    static let height: CGFloat = 50
    static let width: CGFloat = 293
    static let padding: CGFloat = 6
    static let gap: CGFloat = 2

    let colorButton: DrawingColorButton
    let toolButtons: [DrawTool: DrawingToolButton]
    let undoButton: DrawingToolButton
    private let divider = UIView()
    private let background = UIView()

    init(theme: PintivTheme) {
        colorButton = DrawingColorButton()
        var buttons: [DrawTool: DrawingToolButton] = [:]
        for tool in DrawTool.allCases {
            buttons[tool] = DrawingToolButton(icon: DrawingIcons.icon(for: tool), selectedColor: theme.primary,
                                              selectedIconColor: theme.brandedOnPrimary,
                                              label: DrawingStrings.tool(tool), hint: DrawingStrings.toolHint(tool),
                                              identifier: "pintiv.drawing.tool.\(tool.rawValue)")
        }
        toolButtons = buttons
        undoButton = DrawingToolButton(icon: DrawingIcons.undo, selectedColor: theme.primary, selectedIconColor: theme.brandedOnPrimary, label: DrawingStrings.undo,
                                       hint: DrawingStrings.undoHint, identifier: "pintiv.drawing.undo")
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        accessibilityIdentifier = "pintiv.drawing.toolbar"
        accessibilityLabel = DrawingStrings.toolbarLabel
        accessibilityContainerType = .semanticGroup
        background.backgroundColor = drawingBarColor
        background.isUserInteractionEnabled = false
        background.layer.cornerRadius = Self.height / 2
        layer.shadowColor = PintivTheme.rgb(0x080A2B).cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 7
        layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(background)
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        divider.isUserInteractionEnabled = false
        divider.isAccessibilityElement = false
        addSubview(divider)
        addSubview(colorButton)
        for tool in DrawTool.allCases { if let button = toolButtons[tool] { addSubview(button) } }
        addSubview(undoButton)
        accessibilityElements = [colorButton] + DrawTool.allCases.compactMap { toolButtons[$0] } + [undoButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(_ tool: DrawTool) {
        for (key, button) in toolButtons { button.isSelected = key == tool }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.height / 2).cgPath
        let side = DrawingToolButton.side
        let y = (bounds.height - side) / 2
        var x = Self.padding
        colorButton.frame = CGRect(x: x, y: y, width: side, height: side)
        for tool in DrawTool.allCases {
            x += side + Self.gap
            toolButtons[tool]?.frame = CGRect(x: x, y: y, width: side, height: side)
        }
        // The divider (1 × 24 pt) and undo, as the design spaces them.
        x += side + Self.gap
        divider.frame = CGRect(x: x, y: (bounds.height - 24) / 2, width: 1, height: 24)
        undoButton.frame = CGRect(x: x + 3, y: y, width: side, height: side)
    }
}

/// The bar's first button: the color in use as a 22 pt dot with a white edge. A light halo
/// while the color menu is open; dimmed and off with the hide tool (hide is always black).
final class DrawingColorButton: UIControl {
    private let halo = CAShapeLayer()
    private let dot = CAShapeLayer()
    /// The color shown.
    private(set) var color: DrawColor = .red
    /// The color menu is open.
    var isMenuOpen = false {
        didSet {
            applyState()
            accessibilityValue = isMenuOpen ? DrawingStrings.color(color) + ", " + DockStrings.selected
                : DrawingStrings.color(color)
        }
    }
    /// The touch target reaches the bar's edges, as the tools'.
    var touchOutsets = UIEdgeInsets(top: -6, left: -1, bottom: -6, right: -1)

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: DrawingToolButton.side, height: DrawingToolButton.side))
        halo.fillColor = UIColor.white.withAlphaComponent(0.18).cgColor
        dot.lineWidth = 2.5
        dot.strokeColor = UIColor.white.cgColor
        layer.addSublayer(halo)
        layer.addSublayer(dot)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = DrawingStrings.colorButton
        accessibilityHint = DrawingStrings.colorButtonHint
        accessibilityIdentifier = "pintiv.drawing.color"
        showsLargeContentViewer = true
        largeContentTitle = DrawingStrings.colorButton
        addInteraction(UILargeContentViewerInteraction())
        setColor(.red)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setColor(_ color: DrawColor) {
        self.color = color
        accessibilityValue = DrawingStrings.color(color)
        applyState()
    }

    override var isEnabled: Bool {
        didSet {
            applyState()
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }

    override var isHighlighted: Bool { didSet { applyState() } }

    private func applyState() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.fillColor = color.uiColor.cgColor
        halo.isHidden = !isMenuOpen
        let alpha: Float = !isEnabled ? 0.35 : (isHighlighted ? 0.6 : 1)
        dot.opacity = alpha
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        halo.path = UIBezierPath(ovalIn: bounds).cgPath
        let side: CGFloat = 22
        dot.path = UIBezierPath(ovalIn: CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2,
                                               width: side, height: side)).cgPath
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: touchOutsets).contains(point)
    }
}

// MARK: The color menu

/// The color button's menu, a white card above the bar: "Color", the seven defaults (the one in
/// use ringed in the theme's primary), a divider and "Custom color…" (iOS's color picker).
final class DrawingColorMenuView: UIView {
    static let size = CGSize(width: 283, height: 131)
    static let swatch: CGFloat = 26
    static let swatchStep: CGFloat = 38
    static let inset: CGFloat = 14.5

    final class Swatch: UIControl {
        let color: DrawColor
        private let dot = CAShapeLayer()
        private let ring = CAShapeLayer()
        private let selectedRing: UIColor

        init(color: DrawColor, selectedRing: UIColor) {
            self.color = color
            self.selectedRing = selectedRing
            super.init(frame: .zero)
            dot.fillColor = color.uiColor.cgColor
            dot.strokeColor = PintivTheme.rgb(0xD1D4DE).cgColor
            dot.lineWidth = 1
            ring.fillColor = UIColor.clear.cgColor
            ring.lineWidth = 2.5
            ring.isHidden = true
            layer.addSublayer(dot)
            layer.addSublayer(ring)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityLabel = DrawingStrings.color(color)
            accessibilityIdentifier = "pintiv.drawing.color.\(color.defaultName ?? "custom")"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var isSelected: Bool {
            didSet {
                ring.isHidden = !isSelected
                accessibilityTraits = isSelected ? [.button, .selected] : .button
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let side = DrawingColorMenuView.swatch
            let circle = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            dot.path = UIBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5)).cgPath
            ring.path = UIBezierPath(ovalIn: circle.insetBy(dx: 1.25, dy: 1.25)).cgPath
            ring.strokeColor = selectedRing.resolvedColor(with: traitCollection).cgColor
        }
    }

    /// "Custom color…": a color wheel and the words, one row.
    final class CustomRow: UIControl {
        private let wheel = CAGradientLayer()
        private let wheelMask = CAShapeLayer()
        private let ring = CAShapeLayer()
        let label = UILabel()
        private let selectedRing: UIColor

        init(selectedRing: UIColor) {
            self.selectedRing = selectedRing
            super.init(frame: .zero)
            wheel.type = .conic
            wheel.colors = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x00C7BE, 0x007AFF, 0xAF52DE, 0xFF2D55, 0xFF3B30]
                .map { PintivTheme.rgb($0).cgColor }
            wheel.startPoint = CGPoint(x: 0.5, y: 0.5)
            wheel.endPoint = CGPoint(x: 0.5, y: 0)
            wheel.mask = wheelMask
            layer.addSublayer(wheel)
            ring.fillColor = UIColor.clear.cgColor
            ring.lineWidth = 2.5
            ring.isHidden = true
            layer.addSublayer(ring)
            label.text = DrawingStrings.customColor
            label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15))
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .extraExtraLarge
            label.textColor = PintivTheme.rgb(0x1B1C33)
            label.isAccessibilityElement = false
            addSubview(label)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityLabel = DrawingStrings.customColor
            accessibilityHint = DrawingStrings.customColorHint
            accessibilityIdentifier = "pintiv.drawing.color.custom"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var isSelected: Bool {
            didSet {
                ring.isHidden = !isSelected
                accessibilityTraits = isSelected ? [.button, .selected] : .button
            }
        }

        override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

        override func layoutSubviews() {
            super.layoutSubviews()
            let side = DrawingColorMenuView.swatch
            let circle = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
            wheel.frame = circle
            wheelMask.path = UIBezierPath(ovalIn: CGRect(origin: .zero, size: circle.size)).cgPath
            ring.path = UIBezierPath(ovalIn: circle.insetBy(dx: -2, dy: -2)).cgPath
            ring.strokeColor = selectedRing.resolvedColor(with: traitCollection).cgColor
            label.frame = CGRect(x: side + 10, y: 0, width: max(0, bounds.width - side - 10), height: bounds.height)
        }
    }

    let titleLabel = UILabel()
    let swatches: [Swatch]
    let customRow: CustomRow
    private let divider = UIView()

    init(theme: PintivTheme) {
        swatches = DrawColor.defaults.map { Swatch(color: $0, selectedRing: theme.primary) }
        customRow = CustomRow(selectedRing: theme.primary)
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        // The card is white in light and dark alike, as the design draws it over the screenshot.
        backgroundColor = .white
        layer.cornerRadius = 16
        layer.borderWidth = 0.5
        layer.borderColor = PintivTheme.rgb(0xE3E5EE).cgColor
        layer.shadowColor = PintivTheme.rgb(0x080A2B).cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
        titleLabel.text = DrawingStrings.colorMenuTitle
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = PintivTheme.rgb(0x6B7087)
        titleLabel.accessibilityTraits = .header
        divider.backgroundColor = PintivTheme.rgb(0xE3E5EE)
        divider.isAccessibilityElement = false
        addSubview(titleLabel)
        swatches.forEach(addSubview)
        addSubview(divider)
        addSubview(customRow)
        accessibilityIdentifier = "pintiv.drawing.colors"
        accessibilityLabel = DrawingStrings.colorsLabel
        accessibilityContainerType = .semanticGroup
        accessibilityElements = [titleLabel] + swatches + [customRow]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Rings the color in use: its default's swatch, or "Custom color…" for any other.
    func select(_ color: DrawColor) {
        for swatch in swatches { swatch.isSelected = swatch.color == color }
        customRow.isSelected = color.defaultName == nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 16).cgPath
        let inset = Self.inset
        titleLabel.frame = CGRect(x: inset, y: 12.5, width: bounds.width - inset * 2, height: 17)
        // 26 pt swatches 38 pt apart; each touch target takes the whole step, 44 pt tall.
        let gap = Self.swatchStep - Self.swatch
        for (index, swatch) in swatches.enumerated() {
            let x = inset + CGFloat(index) * Self.swatchStep - gap / 2
            swatch.frame = CGRect(x: x, y: 41.5 + Self.swatch / 2 - 22, width: Self.swatchStep, height: 44)
        }
        divider.frame = CGRect(x: inset, y: 79.5, width: bounds.width - inset * 2, height: 1)
        customRow.frame = CGRect(x: inset, y: 92.5 + Self.swatch / 2 - 22, width: bounds.width - inset * 2, height: 44)
    }
}
