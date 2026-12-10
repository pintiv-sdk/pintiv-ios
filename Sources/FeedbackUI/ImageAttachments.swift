import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Images the person attaches to a comment: up to 3, picked with the system photo
// picker, which runs out of process and hands over only what was picked, so the app is never asked
// for photo library access. Each image is shrunk off the main thread to 2,048 px on its long side
// and re-encoded as a JPEG without any metadata (no EXIF, GPS, TIFF or maker notes), before it
// goes into the draft. Memory only: nothing is written to disk. Any failure drops that image.

/// Shrinks a picked image for upload: the long side at most `maxPixels`, EXIF orientation baked
/// in, re-encoded as a JPEG with no metadata, stepping the quality down until it is at most
/// `targetBytes`, and scaled down further if it is still over `hardCapBytes`.
enum ImageShrinker {
    /// The longest side sent, in pixels.
    static let maxPixels = 2048
    /// The size aimed for.
    static let targetBytes = 1_000_000
    /// The most bytes ever sent for one image.
    static let hardCapBytes = 2_097_152
    /// The largest picked file read at all.
    static let maxInputBytes = 50 * 1024 * 1024
    /// The most pixels an input may declare (a decompression bomb guard).
    static let maxInputPixels = 250_000_000
    /// The JPEG qualities tried, best first.
    static let qualities: [CGFloat] = [0.8, 0.7, 0.6, 0.5, 0.4]
    /// How many times the image is scaled down further when even the lowest quality is over the cap.
    static let maxDownscales = 4
    /// The smallest long side ever scaled down to.
    static let minPixels = 256

    /// The shrunk JPEG, or nil when `data` is empty, too large, not an image or anything fails.
    /// The work runs off the main thread.
    static func shrink(_ data: Data) async -> Data? {
        guard !data.isEmpty, data.count <= maxInputBytes else { return nil }
        return await Task.detached(priority: .userInitiated) {
            shrinkNow(data)
        }.value
    }

    /// `shrink` on the calling thread. Never call it on the main thread.
    static func shrinkNow(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= maxInputBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              var longSide = longSide(width: width, height: height, cap: maxPixels)
        else {
            PintivUILog.debug("images: an image couldn't be read")
            return nil
        }
        for _ in 0...maxDownscales {
            guard let image = thumbnail(source, maxPixel: longSide) else {
                PintivUILog.debug("images: an image couldn't be decoded")
                return nil
            }
            var smallest: Data?
            for quality in qualities {
                guard let jpeg = encodeJPEG(image, quality: quality) else { continue }
                if smallest.map({ jpeg.count < $0.count }) ?? true { smallest = jpeg }
                if jpeg.count <= targetBytes { return jpeg }
            }
            guard let best = smallest else {
                PintivUILog.debug("images: an image couldn't be encoded")
                return nil
            }
            if best.count <= hardCapBytes { return best }
            guard let next = downscaledLongSide(current: longSide, bytes: best.count, goal: targetBytes) else { break }
            longSide = next
        }
        PintivUILog.debug("images: an image stayed over the size cap")
        return nil
    }

    /// The long side to decode to: the image's own long side, at most `cap`. Nil for a size that
    /// isn't positive or is over `maxInputPixels`.
    static func longSide(width: Int, height: Int, cap: Int) -> Int? {
        guard width > 0, height > 0, cap > 0,
              width.multipliedReportingOverflow(by: height).overflow == false,
              width * height <= maxInputPixels
        else { return nil }
        return min(cap, max(width, height))
    }

    /// The size an image of `width` by `height` gets when its long side is fitted to `maxPixel`
    /// (never enlarged), rounded to whole pixels, at least 1 by 1. Zero for an invalid size.
    static func fittedSize(width: Int, height: Int, maxPixel: Int) -> CGSize {
        guard width > 0, height > 0, maxPixel > 0 else { return .zero }
        let long = max(width, height)
        guard long > maxPixel else { return CGSize(width: width, height: height) }
        let scale = Double(maxPixel) / Double(long)
        return CGSize(width: max(1, (Double(width) * scale).rounded()), height: max(1, (Double(height) * scale).rounded()))
    }

    /// The next, smaller long side when a JPEG of `bytes` is over the cap at `current`: bytes go
    /// roughly with the pixel count, so the side scales by the square root of `goal / bytes`, and
    /// by at least 20%. Nil when it would go below `minPixels`.
    static func downscaledLongSide(current: Int, bytes: Int, goal: Int) -> Int? {
        guard current > 0, bytes > 0, goal > 0 else { return nil }
        let ratio = min(0.8, (Double(goal) / Double(bytes)).squareRoot())
        let next = Int((Double(current) * ratio).rounded(.down))
        return next >= minPixels ? next : nil
    }

    /// The image decoded with its long side at most `maxPixel` and its EXIF orientation applied.
    private static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A JPEG of `image` with only the compression quality set: no metadata is copied, because
    /// the destination gets the decoded pixels, not the source.
    static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Shows the system photo picker and returns the picked images, shrunk. The picker runs out of
/// process with no photo library given, so no permission is asked and only the picked items are
/// read. Main thread. The picker owns the presenter (an associated object), so the caller needn't
/// keep it and it goes away with the picker, however the picker goes away.
@MainActor
final class ImagePickerPresenter: NSObject, PHPickerViewControllerDelegate {
    /// The most images a comment carries.
    nonisolated static let maxImages = 3

    private var limit = 1
    private var completion: (([Data]) -> Void)?
    /// The picker shown, not owned: it owns the presenter.
    private weak var picker: PHPickerViewController?

    /// The associated-object key of the presenter on its picker.
    private static var ownerKey: UInt8 = 0

    /// Ties the presenter's lifetime to `owner` (the picker): `owner` retains it and releases it
    /// when `owner` is deallocated.
    func attach(to owner: AnyObject) {
        objc_setAssociatedObject(owner, &Self.ownerKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// A thread's reply images (`PinThreadModel.onPickImages`): the picker over what
    /// `presenter` gives, for the room left. The completion runs on the main thread.
    static func threadPicker(_ presenter: @escaping @MainActor () -> UIViewController?)
        -> (Int, @escaping ([Data]) -> Void) -> Void {
        return { limit, completion in
            PintivMain.run {
                guard let from = presenter(), limit > 0 else {
                    completion([])
                    return
                }
                ImagePickerPresenter().present(from: from, limit: limit, completion: completion)
            }
        }
    }

    /// Shows the picker over `from` for up to `limit` images (clamped to 1...3). `completion` gets
    /// the shrunk JPEGs in pick order on the main thread, [] when cancelled or when nothing could
    /// be read. It is called once.
    func present(from: UIViewController, limit: Int, completion: @escaping ([Data]) -> Void) {
        #if DEBUG
        // UI tests can't drive the system picker (it runs in another process): with
        // `-pintivDebugStubPicker YES`, one generated image is "picked". Debug builds only.
        if UserDefaults.standard.bool(forKey: "pintivDebugStubPicker") {
            Task.detached(priority: .userInitiated) {
                let picked = await Self.process([{ Self.debugPickedImage() }], limit: limit)
                await MainActor.run { completion(picked) }
            }
            return
        }
        #endif
        guard self.completion == nil, from.presentedViewController == nil, from.viewIfLoaded?.window != nil else {
            completion([])
            return
        }
        let clamped = Self.clampedLimit(limit)
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = clamped
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        self.limit = clamped
        self.completion = completion
        self.picker = picker
        attach(to: picker)
        from.present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let providers = results.map(\.itemProvider)
        Task { @MainActor in
            picker.dismiss(animated: true)
            self.finish(providers)
        }
    }

    private func finish(_ providers: [NSItemProvider]) {
        guard let completion else { return }
        self.completion = nil
        let loaders = providers.prefix(limit).map { provider in { await Self.loadImageData(provider) } }
        let limit = limit
        Task { @MainActor in
            let images = await Self.process(loaders, limit: limit)
            PintivUILog.debug("images: \(images.count) of \(loaders.count) picked images kept")
            completion(images)
        }
    }

    /// `limit` clamped to 1...`maxImages`.
    nonisolated static func clampedLimit(_ limit: Int) -> Int {
        min(maxImages, max(1, limit))
    }

    /// Loads and shrinks at most `limit` (clamped to 1...3) images one at a time, so at most one
    /// full-size image is in memory, and returns those that worked, in order. Runs off the main
    /// thread except for the hops between items.
    nonisolated static func process(_ loaders: [() async -> Data?], limit: Int,
                                    shrink: @escaping (Data) async -> Data? = { await ImageShrinker.shrink($0) }) async -> [Data] {
        var images: [Data] = []
        for load in loaders.prefix(clampedLimit(limit)) {
            guard let data = await load(), let shrunk = await shrink(data) else { continue }
            images.append(shrunk)
        }
        return images
    }

    /// The bytes of one picked item, read by the item provider off the main thread; nil when it
    /// isn't an image or can't be read.
    nonisolated static func loadImageData(_ provider: NSItemProvider) async -> Data? {
        let type = UTType.image.identifier
        guard provider.hasItemConformingToTypeIdentifier(type) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                guard let data, data.count <= ImageShrinker.maxInputBytes else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
}

/// The attached images under the comment: 56 pt rounded thumbnails, each with a
/// remove badge, and a dashed add tile while another image fits.
struct ImageThumbnailStrip: View {
    let images: [UIImage]
    let canAdd: Bool
    let onRemove: (Int) -> Void
    let onAdd: () -> Void
    let theme: PintivTheme

    /// A thumbnail's side, in points.
    static let side: CGFloat = 56
    static let cornerRadius: CGFloat = 12

    @ScaledMetric(relativeTo: .body) private var scaledBadgeSide: CGFloat = 22
    /// The badge grows with Dynamic Type, up to 32 pt.
    private var badgeSide: CGFloat { min(32, scaledBadgeSide) }
    /// The badge's touch target.
    private var hitSide: CGFloat { max(44, badgeSide) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    thumbnail(image, index: index)
                }
                if canAdd {
                    addTile
                }
            }
            // Room for the badges, which overhang the thumbnails' corners.
            .padding(.top, badgeSide / 2 + 4)
            .padding(.trailing, badgeSide / 2 + 4)
        }
        .accessibilityIdentifier("pintiv.images")
    }

    private func thumbnail(_ image: UIImage, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .stroke(Color(theme.outlineVariant), lineWidth: 1))
                .accessibilityElement()
                .accessibilityLabel(ImageAttachmentStrings.imageLabel(index: index, count: images.count))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("pintiv.images.thumbnail")
            Button(action: { remove(at: index) }) {
                Image(systemName: "xmark")
                    .font(.system(size: badgeSide * 0.45, weight: .bold))
                    .foregroundColor(Color(theme.onInverseSurface))
                    .frame(width: badgeSide, height: badgeSide)
                    .background(Circle().fill(Color(theme.inverseSurface)))
                    .overlay(Circle().stroke(Color(theme.surface), lineWidth: 2))
                    // A 44 pt target around the small badge.
                    .frame(width: hitSide, height: hitSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The badge's center sits just inside the thumbnail's top-right corner.
            .offset(x: hitSide / 2 - 4, y: -(hitSide / 2 - 4))
            .accessibilityLabel(ImageAttachmentStrings.removeLabel(index: index))
            .accessibilityIdentifier("pintiv.images.remove")
        }
        .frame(width: Self.side, height: Self.side)
    }

    private var addTile: some View {
        Button(action: add) {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color(theme.outline), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: Self.side, height: Self.side)
                .overlay(Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(Color(theme.onSurfaceVariant)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ImageAttachmentStrings.add)
        .accessibilityIdentifier("pintiv.images.add")
    }

    /// The remove badge of image `index`: calls `onRemove` for an image that is there.
    func remove(at index: Int) {
        guard images.indices.contains(index) else { return }
        onRemove(index)
    }

    /// The add tile: calls `onAdd` while another image fits.
    func add() {
        guard canAdd else { return }
        onAdd()
    }

    /// A thumbnail for display: `data` decoded off the main thread with its long side at most
    /// `maxPixel` pixels and its orientation applied. Nil for anything that isn't an image.
    static func thumbnail(from data: Data, maxPixel: CGFloat) async -> UIImage? {
        guard !data.isEmpty, data.count <= ImageShrinker.maxInputBytes, maxPixel.isFinite, maxPixel >= 1 else { return nil }
        let pixels = Int(min(maxPixel, CGFloat(ImageShrinker.maxPixels)))
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

/// The question asked before the screenshot is dropped, from the screenshot review's "Remove
/// screenshot" or the comment's Screenshot switch turned off. The three answers stack.
enum RemoveScreenshotConfirm {
    static let accessibilityIdentifier = "pintiv.removeConfirm"

    /// The question (RemoveScreenshotConfirmViewController): "Remove anyway" (red text), "Hide
    /// part" (tonal) and "Keep it" (filled, the default: Return, Escape and VoiceOver's escape keep
    /// it). Present it; it dismisses itself, then calls the answer's callback, once.
    @MainActor
    static func make(theme: PintivTheme, onRemove: @escaping () -> Void, onHidePart: @escaping () -> Void,
                     onKeep: @escaping () -> Void) -> RemoveScreenshotConfirmViewController {
        RemoveScreenshotConfirmViewController(theme: theme) { answer in
            switch answer {
            case .remove: onRemove()
            case .hidePart: onHidePart()
            case .keep: onKeep()
            }
        }
    }
}

/// The words of the remove question. English only for now.
enum RemoveConfirmStrings {
    static let title = "Send without the screenshot?"
    static let message = "The team won't see the screen you're commenting on, which makes it much harder to fix. To keep something private, hide just that part."
    static let remove = "Remove anyway"
    static let hidePart = "Hide part"
    static let keep = "Keep it"
}

/// The words of the attached images. English only for now.
enum ImageAttachmentStrings {
    static let add = "Add an image"

    /// "Image 1 of 2" (1-based).
    static func imageLabel(index: Int, count: Int) -> String {
        "Image \(index + 1) of \(count)"
    }

    /// "Remove image 1" (1-based).
    static func removeLabel(index: Int) -> String {
        "Remove image \(index + 1)"
    }
}

#if DEBUG
extension ImagePickerPresenter {
    /// A 1,200 × 900 gradient JPEG, made in memory (Debug only, for UI tests).
    nonisolated static func debugPickedImage() -> Data? {
        let width = 1200, height = 900
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gradient = CGGradient(colorsSpace: space,
                                        colors: [CGColor(srgbRed: 0.75, green: 0.78, blue: 1, alpha: 1),
                                                 CGColor(srgbRed: 0.53, green: 0.58, blue: 0.98, alpha: 1)] as CFArray,
                                        locations: [0, 1]) else { return nil }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        guard let image = context.makeImage() else { return nil }
        return ImageShrinker.encodeJPEG(image, quality: 0.9)
    }
}
#endif
