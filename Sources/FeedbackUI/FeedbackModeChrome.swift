import FeedbackNetwork
import UIKit

// Feedback mode's frame around the frozen screenshot and the pin's magnifier. Both are views in
// pintiv's overlay window, which is excluded from capture: neither is ever in the image that is
// sent.

/// The faded pintiv border around the screen (about 3 pt at 75%), with a soft inner glow.
final class ScreenBorderView: UIView {
    static let lineWidth: CGFloat = 3
    static let lineOpacity: Float = 0.75
    static let glowRadius: CGFloat = 14
    static let glowOpacity: Float = 0.45

    private let line = CAShapeLayer()
    private let glow = CAShapeLayer()
    private var color: UIColor
    /// The screen's corner radii, so the border follows the display's rounded corners (each its
    /// own, on a screen whose corners differ).
    var cornerRadii = CornerRadii(0) {
        didSet { if cornerRadii != oldValue { setNeedsLayout() } }
    }
    /// What the layers were last built for: they are rebuilt only when it changes, so the
    /// rasterized glow stays cached across the overlay's other layouts.
    private var builtFor: (size: CGSize, radii: CornerRadii, scale: CGFloat)?

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityIdentifier = "pintiv.screenBorder"
        backgroundColor = .clear
        clipsToBounds = true
        // The glow: a band just outside the screen whose shadow falls inward.
        glow.fillRule = .evenOdd
        glow.shadowOffset = .zero
        glow.shadowRadius = Self.glowRadius
        glow.shadowOpacity = Self.glowOpacity
        layer.addSublayer(glow)
        line.fillColor = UIColor.clear.cgColor
        line.lineWidth = Self.lineWidth
        line.opacity = Self.lineOpacity
        layer.addSublayer(line)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        if let built = builtFor, built.size == bounds.size, built.radii == cornerRadii, built.scale == scale { return }
        builtFor = (bounds.size, cornerRadii, scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = bounds
        line.path = Self.linePath(in: bounds, radii: cornerRadii)
        // The band lies wholly outside the bounds (clipped away): only its shadow falls inward.
        // No shadowPath: it would be filled with the nonzero rule (the whole screen). The shadow
        // follows the band's pixels and is rasterized; it is rebuilt only when the size, the
        // radius or the scale changes, so a pin drag never redraws a screen-sized blur.
        glow.frame = bounds
        glow.path = Self.glowBand(for: bounds)
        glow.shouldRasterize = true
        glow.rasterizationScale = scale
        CATransaction.commit()
    }

    /// The line's path, half its width inside `bounds`: one radius all round as before (UIKit's
    /// rounded rectangle), else each corner its own arc.
    static func linePath(in bounds: CGRect, radii: CornerRadii) -> CGPath {
        let inset = lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        guard !radii.isUniform else {
            return UIBezierPath(roundedRect: rect, cornerRadius: max(0, radii.topLeft - inset)).cgPath
        }
        let limit = max(0, min(rect.width, rect.height) / 2)
        func radius(_ corner: CGFloat) -> CGFloat { min(max(0, corner - inset), limit) }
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

    /// The band whose shadow is the glow: a frame around `bounds`, entirely outside it (even-odd),
    /// so nothing of its fill shows on screen.
    static func glowBand(for bounds: CGRect) -> CGPath {
        let band = UIBezierPath(rect: bounds.insetBy(dx: -40, dy: -40))
        band.append(UIBezierPath(rect: bounds))
        return band.cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    private func applyColors() {
        let resolved = color.resolvedColor(with: traitCollection).cgColor
        line.strokeColor = resolved
        glow.fillColor = resolved
        glow.shadowColor = resolved
    }

    /// A new brand color (a fresh config's Branding, while the border shows).
    func setColor(_ color: UIColor) {
        self.color = color
        applyColors()
    }

    /// The display's corner radii: the model's from `DisplayCornerGeometry`'s table, else its
    /// safe default.
    static func screenCornerRadii(model: String?, bounds: CGRect, safeAreaInsets: UIEdgeInsets, isPad: Bool,
                                  orientation: UIInterfaceOrientation = .unknown) -> CornerRadii {
        DisplayCornerGeometry.radii(model: model, bounds: bounds, safeAreaInsets: safeAreaInsets, isPad: isPad,
                                    orientation: orientation)
    }
}

/// Where the magnifier goes: centered about 118 pt above the pin's tip; near the top edge, beside
/// the finger (on the side with more room); always inside `area`.
enum MagnifierGeometry {
    static let diameter: CGFloat = 104
    static let lift: CGFloat = 118
    static let scale: CGFloat = 1.6
    static let margin: CGFloat = 8
    /// How far beside the tip the magnifier's center goes when there is no room above it.
    static let sideOffset: CGFloat = 52 + 40

    static func center(forTip tip: CGPoint, in area: CGRect) -> CGPoint {
        let radius = diameter / 2
        let minX = area.minX + margin + radius, maxX = area.maxX - margin - radius
        let minY = area.minY + margin + radius, maxY = area.maxY - margin - radius
        var center = CGPoint(x: tip.x, y: tip.y - lift)
        if center.y < minY {
            // No room above: beside the finger, level with the tip.
            let roomLeft = tip.x - area.minX, roomRight = area.maxX - tip.x
            center.x = roomRight >= roomLeft ? tip.x + sideOffset : tip.x - sideOffset
            center.y = tip.y
        }
        guard minX <= maxX, minY <= maxY else { return CGPoint(x: area.midX, y: area.midY) }
        return CGPoint(x: min(max(center.x, minX), maxX), y: min(max(center.y, minY), maxY))
    }

    /// The image's frame inside the magnifier: the displayed image (`imageFrame`, overlay
    /// coordinates) scaled by `scale` around the tip, with the tip at the magnifier's center.
    static func magnifiedImageFrame(imageFrame: CGRect, tip: CGPoint) -> CGRect {
        let radius = diameter / 2
        return CGRect(x: (imageFrame.minX - tip.x) * scale + radius, y: (imageFrame.minY - tip.y) * scale + radius,
                      width: imageFrame.width * scale, height: imageFrame.height * scale)
    }
}

/// The magnifier shown while the pin is dragged: a 104 pt circle with the screenshot
/// (masks included: they are in the bitmap) and the pin at 1.6×, the tip at its center, a thin
/// ring in the pin's color with a line in its edge color just inside it (white, or the dark ink on
/// a light color: `PinEdge`), and a soft shadow.
final class PinMagnifierView: UIView {
    private let clip = UIView()
    let imageView = UIImageView()
    private let pin: PinView
    private let ring = CAShapeLayer()
    private let edgeRing = CAShapeLayer()

    init(color: UIColor) {
        pin = PinView(color: color)
        ringColor = color
        let side = MagnifierGeometry.diameter
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        accessibilityIdentifier = "pintiv.magnifier"
        backgroundColor = .clear
        layer.shadowColor = UIColor(red: 0x04 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        clip.frame = bounds
        clip.layer.cornerRadius = side / 2
        clip.clipsToBounds = true
        clip.backgroundColor = .black
        imageView.contentMode = .scaleToFill
        clip.addSubview(imageView)
        pin.isAccessibilityElement = false
        pin.transform = CGAffineTransform(scaleX: MagnifierGeometry.scale, y: MagnifierGeometry.scale)
        clip.addSubview(pin)
        addSubview(clip)
        ring.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75)).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.lineWidth = 1.5
        layer.addSublayer(ring)
        edgeRing.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 2.25, dy: 2.25)).cgPath
        edgeRing.fillColor = UIColor.clear.cgColor
        edgeRing.lineWidth = 1.5
        layer.addSublayer(edgeRing)
        applyRingColors()
        isHidden = true
    }

    private var ringColor: UIColor

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyRingColors()
    }

    private func applyRingColors() {
        let resolved = ringColor.resolvedColor(with: traitCollection)
        ring.strokeColor = resolved.cgColor
        edgeRing.strokeColor = PinEdge.edge(PintivBranding.RGB(resolved, traits: traitCollection)).cgColor
    }

    /// The edge line's color as drawn, for tests.
    var edgeRingColor: CGColor? { edgeRing.strokeColor }

    /// A new brand color for the ring and the pin inside (a fresh config's Branding).
    func setColor(_ color: UIColor) {
        ringColor = color
        pin.setColor(color)
        applyRingColors()
    }

    /// Shows `image` (displayed at `imageFrame` in the overlay) magnified around `tip`, with the
    /// magnifier centered at `center` (all in the superview's coordinates).
    func show(image: UIImage?, imageFrame: CGRect, tip: CGPoint, center: CGPoint) {
        guard tip.x.isFinite, tip.y.isFinite, center.x.isFinite, center.y.isFinite else { return }
        if imageView.image !== image { imageView.image = image }
        imageView.frame = MagnifierGeometry.magnifiedImageFrame(imageFrame: imageFrame, tip: tip)
        // The pin at 1.6×, its tip on the magnifier's center.
        let radius = MagnifierGeometry.diameter / 2
        let tipOffset = CGPoint(x: (PinView.tipInView.x - PinView.viewSize.width / 2) * MagnifierGeometry.scale,
                                y: (PinView.tipInView.y - PinView.viewSize.height / 2) * MagnifierGeometry.scale)
        pin.center = CGPoint(x: radius - tipOffset.x, y: radius - tipOffset.y)
        self.center = center
        isHidden = false
    }

    /// Puts the screenshot in ahead of any drag, so a drag's first frames already show it (never
    /// the empty, black disk while a new image is readied).
    func prime(_ image: UIImage?) {
        if imageView.image !== image { imageView.image = image }
    }

    /// Hidden, its screenshot kept for the next drag (the canvas holds the same image).
    func hide() {
        isHidden = true
    }

    /// Hidden, its screenshot let go (the screenshot is freed or covered).
    func clear() {
        isHidden = true
        imageView.image = nil
    }
}

/// The top strip of pin mode and feedback mode: × and, with pins on, the filter button with its
/// badge. Only
/// these two 44 pt icon buttons go in it (each a 36 pt circle inside a 44 pt touch target).
///
/// Beside a camera cutout they are laid out against its widest state: a Dynamic Island can widen
/// to about 250 pt (screen recording, Live Activities), centered, so they keep clear of a 250 pt
/// island, not just of the island as it is now. On notch phones, against the notch. They stay on
/// the strip's row: never below the island or notch, and never down onto the app's own navigation
/// bar (below the safe area's top).
enum TopStripGeometry {
    /// From the screen's side edge to the visual button.
    static let inset: CGFloat = 16
    /// From the top to the visual button, where there is no cutout.
    static let top: CGFloat = 8
    /// The visual button (a circle) and its touch target.
    static let buttonSide: CGFloat = 36
    static let touchSide: CGFloat = 44
    /// The Dynamic Island's widest state, centered.
    static let widestIslandWidth: CGFloat = 250
    /// Space kept between a touch target and the (widest) cutout.
    static let cutoutGap: CGFloat = 4
    /// The least room kept between a touch target and the screen's side edge.
    static let minimumEdge: CGFloat = 4

    /// A best guess at the camera cutout in portrait, from the safe area's top (there is no public
    /// API for it): a Dynamic Island (top inset 51 pt or more), a notch (40 to 50 pt), or none.
    static func estimatedCutout(boundsWidth: CGFloat, safeAreaTop: CGFloat, isPortrait: Bool) -> CGRect? {
        guard isPortrait else { return nil }
        if safeAreaTop >= 51 {
            // Measured on an iPhone 17: x 138.3 to 263.7, y 14 to 50.7 (rounded outward).
            let size = CGSize(width: 126, height: 37)
            return CGRect(x: (boundsWidth - size.width) / 2, y: 14, width: size.width, height: size.height)
        }
        if safeAreaTop >= 40 {
            let size = CGSize(width: 210, height: 33)
            return CGRect(x: (boundsWidth - size.width) / 2, y: 0, width: size.width, height: size.height)
        }
        return nil
    }

    /// An island floats below the screen's top edge; a notch hangs from it.
    static func isIsland(_ cutout: CGRect, in bounds: CGRect) -> Bool {
        cutout.minY > bounds.minY + 0.5
    }

    /// The island's widest state: 250 pt wide (or the island's own width, if wider), centered on
    /// it, as tall as it is. A notch doesn't widen: it is itself.
    static func widestCutout(_ cutout: CGRect, in bounds: CGRect) -> CGRect {
        guard isIsland(cutout, in: bounds), cutout.width < widestIslandWidth else { return cutout }
        return CGRect(x: cutout.midX - widestIslandWidth / 2, y: cutout.minY, width: widestIslandWidth,
                      height: cutout.height)
    }

    /// The visual button inside a touch target (and back).
    static func visual(_ touch: CGRect) -> CGRect {
        touch.insetBy(dx: (touchSide - buttonSide) / 2, dy: (touchSide - buttonSide) / 2)
    }

    static func touch(_ visual: CGRect) -> CGRect {
        visual.insetBy(dx: -(touchSide - buttonSide) / 2, dy: -(touchSide - buttonSide) / 2)
    }

    /// Sideways, with a side margin of at least 44 pt on each side the buttons use (a phone with a
    /// camera cutout): × at the top of the leading margin and the filter at the top of the trailing
    /// one, centered in it, inside the display's rounded corner and above the cutout's widest
    /// state, so they cover none of the app's title and buttons. Nil where there's no such margin
    /// (upright, an iPad, a phone without a cutout, or no room above the cutout): laid out as before.
    static func marginLayout(bounds: CGRect, safeAreaInsets: UIEdgeInsets, hasFilter: Bool, cornerRadius: CGFloat,
                             sideCutoutLength: CGFloat?) -> Layout? {
        guard bounds.width > bounds.height, bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let left = safeAreaInsets.left, right = safeAreaInsets.right
        guard left >= touchSide, !hasFilter || right >= touchSide else { return nil }
        let radius = cornerRadius.isFinite ? max(0, cornerRadius) : 0
        let half = buttonSide / 2
        /// The visual button's center height in a margin `width` wide: below the top inset, and
        /// inside the corner's curve (2 pt in from it).
        func centerY(margin width: CGFloat) -> CGFloat {
            let centerX = width / 2
            var y = top + half
            let reach = radius - half - 2
            if radius > 0, centerX < radius {
                let across = radius - centerX
                y = max(y, across < reach ? radius - (reach * reach - across * across).squareRoot() : radius)
            }
            return y.rounded(.up)
        }
        let closeY = centerY(margin: left)
        let filterY = hasFilter ? centerY(margin: right) : closeY
        // Clear of the cutout, centered on the side, at its widest (with the gap).
        let length = sideCutoutLength.map { $0.isFinite ? max(0, $0) : widestIslandWidth } ?? widestIslandWidth
        let keepOutTop = bounds.midY - length / 2 - cutoutGap
        guard max(closeY, filterY) + touchSide / 2 <= keepOutTop else { return nil }
        let close = CGRect(x: bounds.minX + (left - buttonSide) / 2, y: bounds.minY + closeY - half,
                           width: buttonSide, height: buttonSide)
        let filter = hasFilter
            ? CGRect(x: bounds.maxX - right + (right - buttonSide) / 2, y: bounds.minY + filterY - half,
                     width: buttonSide, height: buttonSide)
            : nil
        let edge = (touchSide - buttonSide) / 2
        let band = bounds.insetBy(dx: minimumEdge + edge, dy: 0)
        return Layout(close: close, filter: filter, keepOut: nil, band: band, clearsWidestIsland: true)
    }

    /// The top strip's layout. `close` and `filter` are the visual buttons (36 pt circles), their
    /// touch targets 4 pt around them.
    struct Layout: Equatable {
        var close: CGRect
        /// Nil with pins off.
        var filter: CGRect?
        /// What the touch targets keep clear of: the widest cutout (or, where it leaves no room,
        /// the cutout as it is), with the gap. Nil without a cutout.
        var keepOut: CGRect?
        /// Where the buttons may slide along their row (pins win), as visual frames.
        var band: CGRect
        /// Whether they clear a 250 pt island (always true for a notch or no cutout).
        var clearsWidestIsland: Bool

        var closeTouch: CGRect { TopStripGeometry.touch(close) }
        var filterTouch: CGRect? { filter.map(TopStripGeometry.touch) }
    }

    /// Lays out × (leading) and, with `hasFilter`, the filter button (trailing) in `bounds`.
    /// `inStrip`: the status bar is hidden, so they go in its strip (beside `cutout` on portrait
    /// phones); otherwise below the status bar, inside the safe area.
    /// `cornerRadius`: the display's corner (the largest), which a button in a side margin stays
    /// inside. `sideCutoutLength`: in landscape, how far along the side the camera cutout reaches at
    /// its widest (nil: a 250 pt island is assumed).
    static func layout(bounds: CGRect, safeAreaInsets: UIEdgeInsets, cutout: CGRect?, inStrip: Bool,
                       hasFilter: Bool, cornerRadius: CGFloat = 0, sideCutoutLength: CGFloat? = nil) -> Layout {
        if let margins = marginLayout(bounds: bounds, safeAreaInsets: safeAreaInsets, hasFilter: hasFilter,
                                      cornerRadius: cornerRadius, sideCutoutLength: sideCutoutLength) {
            return margins
        }
        let side = buttonSide
        let leading = bounds.minX + max(inset, safeAreaInsets.left)
        let trailing = bounds.maxX - max(inset, safeAreaInsets.right)
        let edge = (touchSide - buttonSide) / 2
        let band = CGRect(x: bounds.minX + max(minimumEdge + edge, safeAreaInsets.left),
                          y: bounds.minY,
                          width: max(0, bounds.width - max(minimumEdge + edge, safeAreaInsets.left)
                              - max(minimumEdge + edge, safeAreaInsets.right)),
                          height: bounds.height)
        guard inStrip else {
            let y = bounds.minY + safeAreaInsets.top + top
            return Layout(close: CGRect(x: leading, y: y, width: side, height: side),
                          filter: hasFilter ? CGRect(x: trailing - side, y: y, width: side, height: side) : nil,
                          keepOut: nil, band: band, clearsWidestIsland: true)
        }
        let isPortrait = bounds.height >= bounds.width
        guard let cutout, isPortrait else {
            // No cutout (or landscape: the sensor housing is in the side safe area).
            var y = bounds.minY + top
            if !isPortrait { y = max(y, bounds.minY + safeAreaInsets.top) }
            return Layout(close: CGRect(x: leading, y: y, width: side, height: side),
                          filter: hasFilter ? CGRect(x: trailing - side, y: y, width: side, height: side) : nil,
                          keepOut: nil, band: band, clearsWidestIsland: true)
        }
        // On the cutout's row: centered on it, but the touch target neither above the screen nor
        // below the safe area's top (the app's navigation bar starts there).
        var centerY = max(cutout.midY, bounds.minY + touchSide / 2)
        if safeAreaInsets.top >= touchSide { centerY = min(centerY, bounds.minY + safeAreaInsets.top - touchSide / 2) }
        let touchY = centerY - touchSide / 2

        // Each touch target as near the design's 16 pt as the keep-out allows, but no nearer the
        // edge than `minimumEdge`.
        let leadingTouch = leading - edge, trailingTouch = trailing + edge
        let minLeading = bounds.minX + max(minimumEdge, safeAreaInsets.left)
        let maxTrailing = bounds.maxX - max(minimumEdge, safeAreaInsets.right)
        func place(keepOut: CGRect) -> (close: CGRect, filter: CGRect?, fits: Bool) {
            let closeX = max(minLeading, min(leadingTouch, keepOut.minX - touchSide))
            var fits = closeX + touchSide <= keepOut.minX + 0.001
            let close = CGRect(x: closeX, y: touchY, width: touchSide, height: touchSide)
            var filter: CGRect?
            if hasFilter {
                let filterX = min(maxTrailing - touchSide, max(trailingTouch - touchSide, keepOut.maxX))
                fits = fits && filterX >= keepOut.maxX - 0.001
                filter = CGRect(x: filterX, y: touchY, width: touchSide, height: touchSide)
            }
            return (close, filter, fits)
        }
        let widest = widestCutout(cutout, in: bounds).insetBy(dx: -cutoutGap, dy: 0)
        var keepOut = widest
        var placed = place(keepOut: widest)
        var clears = placed.fits
        if !placed.fits {
            // A narrow screen (Display Zoom) with no room beside a 250 pt island: clear of the
            // island as it is now, still on the row.
            keepOut = cutout.insetBy(dx: -cutoutGap, dy: 0)
            placed = place(keepOut: keepOut)
            clears = false
        }
        return Layout(close: visual(placed.close), filter: placed.filter.map(visual), keepOut: keepOut, band: band,
                      clearsWidestIsland: clears || !isIsland(cutout, in: bounds))
    }
}
