import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The areas the customer hid in the screenshot review, painted into the JPEG itself before it
/// is kept in the draft (never sent as metadata, so the server never sees what was under them).
///
/// Everything here works in memory, off the main thread, and never throws: a failure is nil.
enum CustomerMaskPainter {
    /// At most this many customer masks (the oldest are dropped first).
    static let maxMasks = 50
    /// A mask smaller than this, as a fraction of the image's shorter side, is a stray tap.
    static let minimumSide: CGFloat = 0.01
    static let jpegQuality: CGFloat = 0.8

    private static let queue = DispatchQueue(label: "pintiv.feedback.masks", qos: .userInitiated)

    /// A normalized rect (0...1 of the image's width and height) as whole pixels, grown outward so
    /// every partly covered pixel is covered, and clipped to the image. Nil when nothing is left.
    static func pixelRect(forNormalized rect: CGRect, imageSize: CGSize) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        let standard = rect.standardized
        let scaled = CGRect(x: standard.minX * imageSize.width, y: standard.minY * imageSize.height,
                            width: standard.width * imageSize.width, height: standard.height * imageSize.height)
        let outward = CGRect(x: floor(scaled.minX), y: floor(scaled.minY),
                             width: ceil(scaled.maxX) - floor(scaled.minX), height: ceil(scaled.maxY) - floor(scaled.minY))
        let clipped = outward.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped
    }

    /// The rect from a drag's two corners, in normalized coordinates, clipped to 0...1. Nil when it
    /// is too small to be meant.
    static func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect? {
        guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return nil }
        let clamp = { (value: CGFloat) in min(1, max(0, value)) }
        let minX = clamp(min(start.x, end.x)), maxX = clamp(max(start.x, end.x))
        let minY = clamp(min(start.y, end.y)), maxY = clamp(max(start.y, end.y))
        guard maxX - minX >= minimumSide, maxY - minY >= minimumSide else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The masks to paint: each valid one, at most `maxMasks` (the review never makes more; any
    /// beyond are the newest and are dropped, never an older area the customer hid).
    static func capped(_ masks: [CGRect]) -> [CGRect] {
        Array(masks.filter {
            $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite && !$0.standardized.isEmpty
        }.prefix(maxMasks))
    }

    /// Paints `masks` (normalized) black into `jpeg` and encodes it again. Runs off the main
    /// thread. With no masks the original bytes come back unchanged.
    static func paint(jpeg: Data, masks: [CGRect]) async -> (jpeg: Data, image: CGImage)? {
        let kept = capped(masks)
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: paintNow(jpeg: jpeg, masks: kept))
            }
        }
    }

    /// The synchronous work of `paint`. Not on the main thread.
    static func paintNow(jpeg: Data, masks: [CGRect]) -> (jpeg: Data, image: CGImage)? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        if masks.isEmpty { return (jpeg, decoded) }
        let width = decoded.width, height = decoded.height
        guard width > 0, height > 0, width <= 10_000, height <= 10_000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let size = CGSize(width: width, height: height)
        for mask in masks {
            guard let pixels = pixelRect(forNormalized: mask, imageSize: size) else { continue }
            // Core Graphics' origin is bottom-left; the masks' is top-left.
            context.fill(CGRect(x: pixels.minX, y: CGFloat(height) - pixels.maxY, width: pixels.width, height: pixels.height))
        }
        guard let painted = context.makeImage(), let encoded = encode(painted) else { return nil }
        return (encoded, painted)
    }

    /// JPEG in memory, no metadata.
    static func encode(_ image: CGImage, quality: CGFloat = jpegQuality) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
