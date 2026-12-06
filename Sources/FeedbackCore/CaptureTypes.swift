import CoreGraphics
import Foundation

/// How a window is drawn into the screenshot.
public enum CaptureMode: String, CaseIterable, Sendable {
    /// (a) `drawHierarchy(in:afterScreenUpdates: false)`: draws the last committed frame.
    case drawHierarchy
    /// (b) `drawHierarchy(in:afterScreenUpdates: true)`: commits pending changes first, then draws.
    case drawHierarchyAfterUpdates
    /// (c) `layer.render(in:)`: renders the layer tree on the CPU.
    case layerRender

    /// The modes in the order capture prefers them: (b), then (a), then (c). (b) never produced a
    /// blank or black capture in our measurements; (a) looks as good but has a crash report on recent
    /// iOS and drew a web view blank once; (c) misses most of what the system draws (blur, glass
    /// bars, video, maps), so it comes last.
    public static let preferenceOrder: [CaptureMode] = [.drawHierarchyAfterUpdates, .drawHierarchy, .layerRender]

    /// The order modes are tried in when `mode` fails: `mode` first, then the others in
    /// `preferenceOrder`. With the default mode (b) that is (b) → (a) → (c).
    public var fallbackOrder: [CaptureMode] {
        [self] + CaptureMode.preferenceOrder.filter { $0 != self }
    }
}

/// Options for one capture call.
public struct CaptureOptions: Sendable {
    /// The mode tried first.
    public var mode: CaptureMode
    /// When true (the default) a failing mode falls back to the next one; when false only `mode`
    /// is tried (used by the measurement tools, so a failure shows up as a failure).
    public var allowsFallback: Bool
    /// The long edge of the output, in pixels. Clamped to 64...1600.
    public var maxLongEdgePixels: CGFloat
    /// JPEG quality, clamped to 0.1...1.
    public var jpegQuality: CGFloat
    /// Whether the result also keeps the masked bitmap (`CaptureResult.maskedImage`). Only
    /// pintiv's own UI asks for it, to show the screenshot without decoding the JPEG; public
    /// callers get the JPEG alone, so a kept result costs only the JPEG's memory.
    package var keepsMaskedImage = false

    public init(mode: CaptureMode = PintivCapture.defaultMode,
                allowsFallback: Bool = true,
                maxLongEdgePixels: CGFloat = 1600,
                jpegQuality: CGFloat = 0.8) {
        self.mode = mode
        self.allowsFallback = allowsFallback
        self.maxLongEdgePixels = maxLongEdgePixels
        self.jpegQuality = jpegQuality
    }

    var clampedLongEdge: CGFloat {
        guard maxLongEdgePixels.isFinite else { return 1600 }
        return min(1600, max(64, maxLongEdgePixels))
    }

    var clampedQuality: CGFloat {
        guard jpegQuality.isFinite else { return 0.8 }
        return min(1, max(0.1, jpegQuality))
    }
}

/// A masked, encoded screenshot. The JPEG is the only form the image leaves the SDK in.
public struct CaptureResult: @unchecked Sendable {
    /// JPEG bytes, already masked.
    public let jpegData: Data
    /// Image width in pixels.
    public let width: Int
    /// Image height in pixels.
    public let height: Int
    /// `jpegData.count`.
    public var bytes: Int { jpegData.count }
    /// The mode that produced the image. UIKit's keyboard windows are always drawn with
    /// `layer.render`, whatever the mode (see `PintivCapture.drawMode(for:requested:)`).
    public let mode: CaptureMode
    /// Modes tried before `mode`, which failed.
    public let failedModes: [CaptureMode]
    /// Number of windows drawn.
    public let windowCount: Int
    /// Mask rects painted, in image pixels (top-left origin).
    public let maskRects: [CGRect]
    /// Time spent on the main thread (window walk, masks and drawing), in milliseconds.
    public let mainThreadMilliseconds: Double
    /// Time from the call to the encoded JPEG, in milliseconds.
    public let totalMilliseconds: Double
    /// The same masked image as `jpegData`, as the bitmap it was encoded from, so pintiv's own UI
    /// can show it without decoding the JPEG again. Package-only: it never leaves the SDK. Nil
    /// unless `CaptureOptions.keepsMaskedImage` asked for it.
    package let maskedImage: CGImage?
}

/// Why no screenshot was produced. The feedback flow continues text-only in every case.
public enum CaptureUnavailableReason: String, Sendable {
    /// Capture is turned off by `PintivSettings.isCaptureEnabled` (the remote-off flag).
    case disabled
    /// Another capture is still running.
    case busy
    /// The app has no foreground scene with a visible window (for example it is in the background).
    case noForegroundScene
    /// Every mode tried failed to draw.
    case renderFailed
    /// The masks could not be computed safely (for example the view tree exceeded the walk cap),
    /// so no image is returned rather than an image that might be unmasked.
    case maskingFailed
    /// The masked image could not be encoded.
    case encodingFailed
}

/// The outcome of a capture call.
public enum CaptureOutcome: Sendable {
    case captured(CaptureResult)
    case unavailable(CaptureUnavailableReason)

    /// The result, or nil when there is no screenshot.
    public var result: CaptureResult? {
        if case .captured(let result) = self { return result }
        return nil
    }
}
