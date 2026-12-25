import CoreGraphics

/// Pure geometry for capture and masking. No UIKit state, so every rule here is unit tested.
///
/// Coordinate spaces:
/// - *canvas points*: the scene's coordinate space, which UIKit keeps in the current interface
///   orientation (in landscape it is wider than tall) and which includes the unsafe margins
///   (status bar, notch, home indicator). Origin top-left. Every window frame and every mask rect
///   is converted into this space first, so rotation and safe areas need no extra mapping.
/// - *image pixels*: the output bitmap, `canvas points × scale`, origin top-left.
package enum MaskGeometry {

    /// The scale that keeps the image's long edge at or under `maxLongEdge` pixels, never above
    /// the screen's own scale (no upscaling). Returns nil for an empty or invalid canvas.
    package static func outputScale(canvasSize: CGSize, screenScale: CGFloat, maxLongEdge: CGFloat) -> CGFloat? {
        guard canvasSize.width.isFinite, canvasSize.height.isFinite,
              canvasSize.width > 0, canvasSize.height > 0,
              screenScale.isFinite, screenScale > 0,
              maxLongEdge.isFinite, maxLongEdge >= 1 else { return nil }
        let longEdge = max(canvasSize.width, canvasSize.height)
        let fitted = maxLongEdge / longEdge
        return min(screenScale, fitted)
    }

    /// The output bitmap's size in whole pixels for a canvas drawn at `scale`.
    /// Rounded down, so the long edge never exceeds the cap the scale was computed from.
    package static func pixelSize(canvasSize: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: max(1, (canvasSize.width * scale + 0.0001).rounded(.down)),
               height: max(1, (canvasSize.height * scale + 0.0001).rounded(.down)))
    }

    /// Converts a rect in canvas points into the output image's pixel space.
    ///
    /// The result is expanded outward to whole pixels (a mask never leaves a partly covered
    /// pixel unmasked) and clipped to the image. Returns nil when nothing of the rect is on the
    /// image, or when the input is not a finite, non-empty rect.
    package static func imageRect(forCanvasRect rect: CGRect, scale: CGFloat, imagePixelSize: CGSize) -> CGRect? {
        guard isUsable(rect), scale.isFinite, scale > 0,
              imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let scaled = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                            width: rect.width * scale, height: rect.height * scale)
        let minX = scaled.minX.rounded(.down)
        let minY = scaled.minY.rounded(.down)
        let maxX = scaled.maxX.rounded(.up)
        let maxY = scaled.maxY.rounded(.up)
        let outward = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let bounds = CGRect(origin: .zero, size: imagePixelSize)
        let clipped = outward.intersection(bounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return clipped
    }

    /// Converts a rect in a window's own coordinates into canvas points, given the window's frame
    /// on the canvas. Windows of a scene usually sit at the origin, but a window can be offset
    /// (for example a floating window), so the origin is always applied.
    package static func canvasRect(forWindowRect rect: CGRect, windowFrameOnCanvas: CGRect) -> CGRect {
        rect.offsetBy(dx: windowFrameOnCanvas.minX, dy: windowFrameOnCanvas.minY)
    }

    /// What of `rect` lies outside `hole`: at most four rects (the band above the hole, the band
    /// below it, and the parts left and right of it between them) that together hold every point of
    /// `rect` not inside `hole`, and no point inside it. `[rect]` when they don't overlap, or when
    /// either isn't a finite, non-empty rect (nothing is taken away); empty when `hole` holds all of
    /// `rect`. Edges are kept as given: a part may share its edge with the hole, never less.
    static func subtract(_ hole: CGRect, from rect: CGRect) -> [CGRect] {
        guard isUsable(rect), isUsable(hole) else { return [rect] }
        let overlap = rect.intersection(hole)
        guard isUsable(overlap) else { return [rect] }
        var parts: [CGRect] = []
        if overlap.minY > rect.minY {
            parts.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: overlap.minY - rect.minY))
        }
        if overlap.maxY < rect.maxY {
            parts.append(CGRect(x: rect.minX, y: overlap.maxY, width: rect.width, height: rect.maxY - overlap.maxY))
        }
        if overlap.minX > rect.minX {
            parts.append(CGRect(x: rect.minX, y: overlap.minY, width: overlap.minX - rect.minX, height: overlap.height))
        }
        if overlap.maxX < rect.maxX {
            parts.append(CGRect(x: overlap.maxX, y: overlap.minY, width: rect.maxX - overlap.maxX, height: overlap.height))
        }
        return parts
    }

    /// Whether a rect is finite and non-empty (safe to scale and draw).
    static func isUsable(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite &&
            rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite &&
            rect.width > 0 && rect.height > 0
    }
}
