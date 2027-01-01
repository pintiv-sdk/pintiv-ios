import CoreGraphics
import UIKit

/// Where the screenshot is drawn on the overlay, and the maths between a point on the overlay and
/// the pin's position in the image.
///
/// The pin's position is stored as x and y from 0 to 1 of the masked image's own pixels (top-left
/// origin), rounded to four decimals: `pixel = normalized × image size in pixels`. The screenshot
/// is aspect-fitted into the canvas at zoom 1, zoomed and panned by a scroll view, and the whole
/// canvas is moved up by `sheetShift` points while the sheet is up.
///
/// Pure value maths, no UIKit state: the unit tests cover it under zoom, pan, sheet shift, 2x and
/// 3x screens and landscape.
struct CanvasGeometry: Equatable {
    /// The image's size in pixels.
    var imagePixelSize: CGSize
    /// The canvas's size in points (the overlay's bounds).
    var viewportSize: CGSize
    /// The scroll view's zoom scale (1 = aspect fit).
    var zoomScale: CGFloat = 1
    /// The scroll view's content offset, in points (negative while the content is centered by
    /// insets, as UIScrollView reports it).
    var contentOffset: CGPoint = .zero
    /// How far the canvas is moved up while the sheet is up, in points.
    var sheetShift: CGFloat = 0

    /// Whether the sizes make a drawable image.
    var isUsable: Bool {
        Self.isUsable(imagePixelSize) && Self.isUsable(viewportSize) && zoomScale.isFinite && zoomScale > 0 &&
            contentOffset.x.isFinite && contentOffset.y.isFinite && sheetShift.isFinite
    }

    /// The image's size at zoom 1: aspect-fitted into the viewport.
    var fittedSize: CGSize { Self.fittedSize(image: imagePixelSize, in: viewportSize) }

    /// The image's frame in overlay coordinates, after zoom, pan and the sheet shift.
    var imageFrame: CGRect {
        let fitted = fittedSize
        return CGRect(x: -contentOffset.x, y: -contentOffset.y - sheetShift,
                      width: fitted.width * zoomScale, height: fitted.height * zoomScale)
    }

    /// The pin position (0...1, rounded to four decimals) for a point on the overlay, or nil when
    /// the point is outside the image (or the sizes are unusable).
    func normalizedPoint(forOverlayPoint point: CGPoint) -> CGPoint? {
        guard isUsable, point.x.isFinite, point.y.isFinite else { return nil }
        let frame = imageFrame
        guard frame.width > 0, frame.height > 0 else { return nil }
        // Half a point of slack, so a tap on the very edge still counts.
        guard frame.insetBy(dx: -0.5, dy: -0.5).contains(point) else { return nil }
        let x = (point.x - frame.minX) / frame.width
        let y = (point.y - frame.minY) / frame.height
        return CGPoint(x: Self.round4(Self.clamp01(x)), y: Self.round4(Self.clamp01(y)))
    }

    /// Like `normalizedPoint(forOverlayPoint:)`, but a point outside the image is clamped to its
    /// nearest edge (used while dragging the pin).
    func clampedNormalizedPoint(forOverlayPoint point: CGPoint) -> CGPoint? {
        guard isUsable, point.x.isFinite, point.y.isFinite else { return nil }
        let frame = imageFrame
        guard frame.width > 0, frame.height > 0 else { return nil }
        let x = (point.x - frame.minX) / frame.width
        let y = (point.y - frame.minY) / frame.height
        return CGPoint(x: Self.round4(Self.clamp01(x)), y: Self.round4(Self.clamp01(y)))
    }

    /// Where a pin position lies on the overlay (the pin's tip).
    func overlayPoint(forNormalized normalized: CGPoint) -> CGPoint {
        let frame = imageFrame
        return CGPoint(x: frame.minX + Self.clamp01(normalized.x) * frame.width,
                       y: frame.minY + Self.clamp01(normalized.y) * frame.height)
    }

    /// The pixel in the image a pin position names (top-left origin).
    func pixelPoint(forNormalized normalized: CGPoint) -> CGPoint {
        CGPoint(x: Self.clamp01(normalized.x) * imagePixelSize.width,
                y: Self.clamp01(normalized.y) * imagePixelSize.height)
    }

    // MARK: Static helpers

    static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    /// `image` scaled to fit inside `viewport`, keeping its aspect ratio.
    static func fittedSize(image: CGSize, in viewport: CGSize) -> CGSize {
        guard isUsable(image), isUsable(viewport) else { return .zero }
        let scale = min(viewport.width / image.width, viewport.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// The scroll view insets that center content smaller than the viewport.
    static func centeringInsets(contentSize: CGSize, viewport: CGSize) -> UIEdgeInsets {
        guard isUsable(viewport), contentSize.width.isFinite, contentSize.height.isFinite else { return .zero }
        let horizontal = max(0, (viewport.width - contentSize.width) / 2)
        let vertical = max(0, (viewport.height - contentSize.height) / 2)
        return UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    /// The shift while a pin is held: never less than it was (the screen never slides back under
    /// the finger), more only to reach what the sheet covers. Not held: the shift wanted.
    static func heldShift(current: CGFloat, wanted: CGFloat, holding: Bool) -> CGFloat {
        guard holding, current.isFinite else { return wanted }
        return max(current, wanted)
    }

    /// How far to move the canvas up so a pin tip at `tipY` (overlay coordinates, unshifted) sits
    /// at least `margin` points above a sheet `sheetHeight` points tall. Between 0 and
    /// `sheetHeight + margin`: never more than the sheet covers (so the image's bottom edge can
    /// still sit just above the sheet).
    ///
    /// With `pinHeight` (how far the pin reaches above its tip) and `topLimit` (the highest its top
    /// may go: the screen's top, or the bottom of × or the filter button above it), the whole pin
    /// stays in view: where the room above the sheet is short (a phone turned sideways with the
    /// keyboard up), the margin gives way first, down to the pin's top on `topLimit`. With less room
    /// than the pin's height, its top stays on `topLimit` and the sheet's edge covers its tip: the
    /// most of the pin that can show, never cut by the screen's edge.
    static func sheetShift(forUnshiftedTipY tipY: CGFloat, viewportHeight: CGFloat, sheetHeight: CGFloat,
                           margin: CGFloat, pinHeight: CGFloat = 0, topLimit: CGFloat? = nil) -> CGFloat {
        guard tipY.isFinite, viewportHeight.isFinite, sheetHeight.isFinite, margin.isFinite,
              sheetHeight > 0 else { return 0 }
        let visibleBottom = viewportHeight - sheetHeight - margin
        let wanted = min(sheetHeight + max(0, margin), max(0, tipY - visibleBottom))
        guard let topLimit, topLimit.isFinite, pinHeight.isFinite else { return wanted }
        // The most the canvas may move before the pin's top passes `topLimit`.
        let mostKeepingTop = tipY - max(0, pinHeight) - topLimit
        return max(0, min(wanted, mostKeepingTop))
    }

    /// Rounded to four decimals.
    static func round4(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return (value * 10_000).rounded() / 10_000
    }

    static func clamp01(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}

/// The highest the pin's top may go when the screen moves up for the sheet. Pure maths.
enum PinTopLimit {
    /// `gap` below the safe area's top (`safeTop`), and `gap` below each of `buttons` (× and the
    /// filter button) that the pin, `halfWidth` either side of `tipX`, would pass under.
    /// When the pin, `pinHeight` tall, can't fit between those buttons and the sheet's top
    /// (`sheetTop`), it goes to the safe area's top instead if more of it shows there (beside the
    /// button, or above the sheet), as the sheet and the buttons cover it.
    @_optimize(size)
    static func limit(tipX: CGFloat, safeTop: CGFloat, buttons: [CGRect], halfWidth: CGFloat, gap: CGFloat,
                      pinHeight: CGFloat = 0, sheetTop: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let top = (safeTop.isFinite ? max(0, safeTop) : 0) + gap
        guard tipX.isFinite, halfWidth.isFinite else { return top }
        let over = buttons.filter {
            $0.minX.isFinite && $0.maxX.isFinite && $0.minY.isFinite && $0.maxY.isFinite && !$0.isEmpty
                && tipX + halfWidth > $0.minX && tipX - halfWidth < $0.maxX
        }
        let below = over.reduce(top) { max($0, $1.maxY + gap) }
        guard below > top, pinHeight.isFinite, pinHeight > 0, sheetTop.isFinite else { return below }
        // How much of the pin shows with its top at `y`: less what the sheet and the buttons cover.
        func shown(_ y: CGFloat) -> CGFloat {
            var covered = max(0, min(pinHeight, y + pinHeight - sheetTop))
            for button in over { covered += max(0, min(y + pinHeight, button.maxY) - max(y, button.minY)) }
            return pinHeight - min(pinHeight, covered)
        }
        return shown(top) > shown(below) ? top : below
    }
}

/// The pin: at most one, at a position from 0 to 1 of the image (see `CanvasGeometry`).
struct PinModel: Equatable {
    private(set) var position: CGPoint?

    var isPlaced: Bool { position != nil }

    /// Places the pin, or moves it when it is already placed. Returns true when the pin was newly
    /// placed (not moved).
    @discardableResult
    mutating func place(at normalized: CGPoint) -> Bool {
        let wasPlaced = isPlaced
        position = Self.clean(normalized)
        return !wasPlaced
    }

    /// Moves a placed pin. Does nothing when there is no pin.
    mutating func move(to normalized: CGPoint) {
        guard isPlaced else { return }
        position = Self.clean(normalized)
    }

    /// Moves a placed pin by a step (the accessibility actions), staying inside the image.
    mutating func nudge(dx: CGFloat, dy: CGFloat) {
        guard let position else { return }
        move(to: CGPoint(x: position.x + dx, y: position.y + dy))
    }

    mutating func remove() { position = nil }

    /// The accessibility actions move the pin by 5% of the image per step.
    static let accessibilityStep: CGFloat = 0.05

    /// Clamped to 0...1 and rounded to four decimals.
    static func clean(_ point: CGPoint) -> CGPoint {
        CGPoint(x: CanvasGeometry.round4(CanvasGeometry.clamp01(point.x)),
                y: CanvasGeometry.round4(CanvasGeometry.clamp01(point.y)))
    }
}

/// Where the floating button settles after a drag: against the nearest edge of the safe area.
enum FloatingButtonGeometry {
    /// The button's side (the design's FAB: a 56 pt rounded square).
    static let size: CGFloat = 56
    static let cornerRadius: CGFloat = 16
    /// The ring in the edge color, inside the button's edge.
    static let ringWidth: CGFloat = 2
    /// The pin mark inside it.
    static let markSize = CGSize(width: 20, height: 20 * PintivPinPath.designSize.height / PintivPinPath.designSize.width)
    static let margin: CGFloat = 8

    /// The button's center snapped to the nearest edge of `area` (the window's safe area), with
    /// the other coordinate kept inside it.
    static func snappedCenter(for center: CGPoint, in area: CGRect, size: CGFloat = size,
                              margin: CGFloat = margin) -> CGPoint {
        guard area.width.isFinite, area.height.isFinite, area.width > 0, area.height > 0,
              center.x.isFinite, center.y.isFinite else {
            return CGPoint(x: area.midX.isFinite ? area.midX : 0, y: area.midY.isFinite ? area.midY : 0)
        }
        let half = size / 2 + margin
        let minX = area.minX + half, maxX = max(minX, area.maxX - half)
        let minY = area.minY + half, maxY = max(minY, area.maxY - half)
        let x = min(maxX, max(minX, center.x))
        let y = min(maxY, max(minY, center.y))
        let distances: [(CGFloat, CGPoint)] = [
            (abs(center.x - area.minX), CGPoint(x: minX, y: y)),
            (abs(area.maxX - center.x), CGPoint(x: maxX, y: y)),
            (abs(center.y - area.minY), CGPoint(x: x, y: minY)),
            (abs(area.maxY - center.y), CGPoint(x: x, y: maxY)),
        ]
        return distances.min { $0.0 < $1.0 }?.1 ?? CGPoint(x: x, y: y)
    }
}
