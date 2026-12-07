import FeedbackNetwork
import UIKit

// Feedback mode's frame around the frozen screenshot (frame 6b) and the pin's magnifier
// (frame 7). Both are views in pintiv's overlay window, which is excluded from capture: neither is
// ever in the image that is sent.

/// The faded pintiv border around the screen (about 3 pt at 75%), with a soft inner glow.
final class ScreenBorderView: UIView {
    static let lineWidth: CGFloat = 3
    static let lineOpacity: Float = 0.75
    static let glowRadius: CGFloat = 14
    static let glowOpacity: Float = 0.45

    private let line = CAShapeLayer()
    private let glow = CAShapeLayer()
    private var color: UIColor
    /// The screen's corner radius, so the border follows the display's rounded corners.
    var cornerRadius: CGFloat = 0 {
        didSet { if cornerRadius != oldValue { setNeedsLayout() } }
    }
    /// What the layers were last built for: they are rebuilt only when it changes, so the
    /// rasterized glow stays cached across the overlay's other layouts.
    private var builtFor: (size: CGSize, radius: CGFloat, scale: CGFloat)?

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
        if let built = builtFor, built.size == bounds.size, built.radius == cornerRadius, built.scale == scale { return }
        builtFor = (bounds.size, cornerRadius, scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = Self.lineWidth / 2
        let radius = max(0, cornerRadius - inset)
        line.frame = bounds
        line.path = UIBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), cornerRadius: radius).cgPath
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

    /// A best guess at the display's corner radius (no public API gives it), erring high: a guess
    /// too small would put the line where the rounded glass hides it, one too large only moves it
    /// slightly inward. Dynamic Island iPhones (top inset 51 pt or more) about 55 to 62 pt, notch
    /// iPhones about 39 to 47 pt, iPads with a home indicator about 18 pt, others square.
    static func screenCornerRadius(safeAreaInsets: UIEdgeInsets, isPad: Bool) -> CGFloat {
        guard safeAreaInsets.bottom > 0 || max(safeAreaInsets.left, safeAreaInsets.right) > 0 else { return 0 }
        if isPad { return 18 }
        return max(safeAreaInsets.top, safeAreaInsets.left, safeAreaInsets.right) >= 51 ? 58 : 47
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

/// The magnifier shown while the pin is dragged (frame 7): a 104 pt circle with the screenshot
/// (masks included: they are in the bitmap) and the pin at 1.6×, the tip at its center, a thin
/// pintiv ring and a soft shadow.
final class PinMagnifierView: UIView {
    private let clip = UIView()
    let imageView = UIImageView()
    private let pin: PinView
    private let ring = CAShapeLayer()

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
        ring.strokeColor = color.cgColor
        layer.addSublayer(ring)
        isHidden = true
    }

    private var ringColor: UIColor

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        ring.strokeColor = ringColor.resolvedColor(with: traitCollection).cgColor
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

    func hide() {
        isHidden = true
        imageView.image = nil
    }
}

/// Where × and "No screenshot" go in the status bar's strip (frame 6b) once it is hidden: × a
/// 36 pt circle 16 pt in and 8 pt down, "No screenshot" 36 pt tall 16 pt in and 8 pt down. Each is
/// placed on its own: only a control that can't keep 8 pt clear of the camera cutout drops to just
/// below it, so the app's own top stays clear.
enum TopStripGeometry {
    static let inset: CGFloat = 16
    static let top: CGFloat = 8
    static let closeSide: CGFloat = 36
    static let controlHeight: CGFloat = 36
    /// Space kept between a control and the cutout.
    static let cutoutGap: CGFloat = 8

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

    /// The smallest "No screenshot" text size used to fit beside the cutout (13 pt is the design's;
    /// measured on an iPhone 17, the island leaves about 110 pt on 393 pt phones and 114 pt on 402
    /// pt ones, where 13 pt needs 116);
    /// below it, the button drops below the cutout instead.
    static let minimumCompactFontSize: CGFloat = 11.5

    /// The width left right of the cutout for "No screenshot" (8 pt clear of the cutout, 16 pt
    /// from the edge); nil without a cutout.
    static func roomRightOfCutout(bounds: CGRect, safeAreaInsets: UIEdgeInsets) -> CGFloat? {
        let isPortrait = bounds.height >= bounds.width
        guard let cutout = estimatedCutout(boundsWidth: bounds.width, safeAreaTop: safeAreaInsets.top,
                                           isPortrait: isPortrait) else { return nil }
        let trailing = bounds.maxX - max(inset, safeAreaInsets.right)
        return trailing - (cutout.maxX + cutoutGap)
    }

    /// The frames of × and "No screenshot" (`noScreenshotWidth` wide), in `bounds`.
    static func frames(bounds: CGRect, safeAreaInsets: UIEdgeInsets, noScreenshotWidth: CGFloat)
        -> (close: CGRect, noScreenshot: CGRect) {
        let isPortrait = bounds.height >= bounds.width
        let leading = bounds.minX + max(inset, safeAreaInsets.left)
        let trailing = bounds.maxX - max(inset, safeAreaInsets.right)
        var y = bounds.minY + top
        if !isPortrait { y = max(y, bounds.minY + safeAreaInsets.top) }
        var close = CGRect(x: leading, y: y, width: closeSide, height: closeSide)
        var noShot = CGRect(x: trailing - noScreenshotWidth, y: y, width: noScreenshotWidth, height: controlHeight)
        if let cutout = estimatedCutout(boundsWidth: bounds.width, safeAreaTop: safeAreaInsets.top, isPortrait: isPortrait) {
            let keepOut = cutout.insetBy(dx: -cutoutGap, dy: -cutoutGap)
            let below = cutout.maxY + cutoutGap
            if close.intersects(keepOut) { close.origin.y = below }
            if noShot.intersects(keepOut) { noShot.origin.y = below }
        }
        return (close, noShot)
    }
}
