import UIKit

/// The frozen screenshot: aspect-fitted, under a light tint (or the theme's dim), zoomed and
/// panned with two fingers.
/// A scroll view, so pinch-to-zoom and pan behave like the system's. The pin is drawn by the
/// overlay above this view (not inside it), so it keeps its size under zoom.
final class PinCanvasView: UIScrollView, UIScrollViewDelegate {
    static let maximumZoom: CGFloat = 4

    let imageView = UIImageView()
    private let dimView = UIView()
    private(set) var imagePixelSize: CGSize = .zero
    private var laidOutViewport: CGSize = .zero

    /// Called after every zoom, pan or layout change, so the overlay moves the pin with the image.
    var onViewportChange: (() -> Void)?
    /// Called when a zoom or pan comes to rest.
    var onViewportSettled: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = Self.maximumZoom
        bouncesZoom = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear
        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = false
        dimView.isUserInteractionEnabled = false
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.addSubview(dimView)
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// `tint`: the color laid over the image, with its opacity (display only).
    func setImage(_ image: UIImage?, pixelSize: CGSize, tint: UIColor) {
        imageView.image = image
        imagePixelSize = image == nil ? .zero : pixelSize
        dimView.backgroundColor = tint
        dimView.frame = imageView.bounds
        laidOutViewport = .zero
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// The geometry for the current zoom and pan (without the sheet shift, which the overlay adds).
    var geometry: CanvasGeometry {
        CanvasGeometry(imagePixelSize: imagePixelSize, viewportSize: bounds.size, zoomScale: zoomScale,
                       contentOffset: contentOffset, sheetShift: 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutViewport else { return }
        laidOutViewport = bounds.size
        resetZoom()
    }

    /// Back to zoom 1, the image aspect-fitted and centered.
    func resetZoom() {
        let fitted = CanvasGeometry.fittedSize(image: imagePixelSize, in: bounds.size)
        zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: fitted)
        dimView.frame = imageView.bounds
        contentSize = fitted
        let insets = CanvasGeometry.centeringInsets(contentSize: fitted, viewport: bounds.size)
        contentInset = insets
        contentOffset = CGPoint(x: -insets.left, y: -insets.top)
        onViewportChange?()
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    /// The tint laid over the image now. For tests.
    var tintColor_: UIColor? { dimView.backgroundColor }

    /// The view holding the tint (inside the image view): `pinHere`'s spread masks it.
    var tintView: UIView { dimView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        contentInset = CanvasGeometry.centeringInsets(contentSize: contentSize, viewport: bounds.size)
        onViewportChange?()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        onViewportChange?()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        onViewportSettled?()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onViewportSettled?() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onViewportSettled?()
    }
}

/// The pin (the design's "Feedback pin"): two layers, a backing in the pin's edge color (the
/// teardrop filled with it, with an edge of it outside) under the teardrop with the speech bubble
/// cut out of it, so the bubble shows the edge color, not the screenshot, on any background. The
/// edge color is white, or the dark ink on a light pin color (`PinEdge`). Its tip marks the tapped spot.
final class PinView: UIView {
    /// The pin's drawn size (the design's 27 × 32 pt); the view is larger, for a 44 pt touch
    /// target and room for the white edge and the shadow.
    static let bodyHeight: CGFloat = 32
    static let bodyWidth: CGFloat = (bodyHeight * PintivPinPath.designSize.width / PintivPinPath.designSize.height).rounded()
    static let viewSize = CGSize(width: 44, height: 48)
    /// The white edge outside the pin (the outline's stroke is twice this: its outer half shows).
    static let edgeWidth: CGFloat = 2

    private var color: UIColor
    /// The backing: the outline filled with the edge color, with an edge of it around. It fills the
    /// bubble, so the bubble reads on any screen.
    private let edge = CAShapeLayer()
    /// The brand-colored pin, the bubble cut out (even-odd), on top of the backing.
    private let fill = CAShapeLayer()

    init(color: UIColor) {
        self.color = color
        super.init(frame: CGRect(origin: .zero, size: Self.viewSize))
        backgroundColor = .clear
        edge.lineWidth = Self.edgeWidth * 2
        edge.lineJoin = .round
        PintivPinPath.applyShadow(to: edge)
        fill.fillRule = .evenOdd
        // The design gives the pin its own shadow too: it shades the backing's edge and the top
        // of the bubble a little.
        PintivPinPath.applyShadow(to: fill)
        layer.addSublayer(edge)
        layer.addSublayer(fill)
        applyColor()
        isAccessibilityElement = true
        accessibilityIdentifier = "pintiv.pin"
        accessibilityLabel = PintivStrings.pinLabel
        accessibilityHint = PintivStrings.pinHint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The tip, in the view's own coordinates: the bottom center of the drawn pin (the view leaves
    /// room below it for the edge and the shadow).
    static var tipInView: CGPoint { CGPoint(x: viewSize.width / 2, y: viewSize.height - 6) }

    /// The rect the pin is drawn in: `bodyWidth` × `bodyHeight`, its bottom center on the tip.
    static var bodyRect: CGRect {
        let tip = tipInView
        return CGRect(x: tip.x - bodyWidth / 2, y: tip.y - bodyHeight, width: bodyWidth, height: bodyHeight)
    }

    /// Positions the view so its tip is at `point` (superview coordinates).
    func placeTip(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        center = CGPoint(x: point.x - Self.tipInView.x + bounds.width / 2,
                         y: point.y - Self.tipInView.y + bounds.height / 2)
    }

    /// The pin's color and its edge color (white, or the ink on a light color), resolved for the
    /// view's appearance.
    private func applyColor() {
        let resolved = color.resolvedColor(with: traitCollection)
        fill.fillColor = resolved.cgColor
        let edgeColor = PinEdge.edge(PintivBranding.RGB(resolved, traits: traitCollection)).cgColor
        edge.fillColor = edgeColor
        edge.strokeColor = edgeColor
    }

    /// A new brand color (a fresh config's Branding, while the pin shows).
    func setColor(_ color: UIColor) {
        self.color = color
        applyColor()
    }

    /// The edge color as drawn (the backing's fill), for tests.
    var edgeColor: CGColor? { edge.fillColor }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        edge.frame = bounds
        edge.path = PintivPinPath.outline(in: Self.bodyRect)
        edge.shadowPath = PintivPinPath.backingShadowPath(in: Self.bodyRect, edgeWidth: Self.edgeWidth)
        fill.frame = bounds
        fill.path = PintivPinPath.path(in: Self.bodyRect)
        fill.shadowPath = PintivPinPath.shadowPath(in: Self.bodyRect)
    }
}
