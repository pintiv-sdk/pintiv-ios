import CoreGraphics
import Foundation

/// The capture bench of pintiv's own sample apps (their `CaptureBench`), which
/// compares the capture modes on a screen. Not API: an SPI (`@_spi(PintivInternal)`), invisible to
/// an app that imports pintiv the usual way, and free to change in any version. pintiv's capture
/// itself (`PintivCapture`, its options and results) is package-only.
@_spi(PintivInternal)
@MainActor
public enum PintivCaptureBench {
    /// One masked capture and what it cost.
    public struct Result: Sendable {
        /// JPEG bytes, already masked.
        public let jpegData: Data
        /// Image width and height in pixels.
        public let width: Int
        public let height: Int
        /// Windows drawn.
        public let windowCount: Int
        /// Mask rects painted, in image pixels (top-left origin).
        public let maskRects: [CGRect]
        /// Time on the main thread (window walk, masks and drawing), in milliseconds.
        public let mainThreadMilliseconds: Double
        /// Time from the call to the encoded JPEG, in milliseconds.
        public let totalMilliseconds: Double
    }

    /// The capture modes' names, in a stable order (the modes' declaration order). `drawHierarchy`
    /// among them is the bench's alone: no capture of pintiv's uses it (see `productionModes`).
    public nonisolated static var modes: [String] { PintivCaptureMode.allCases.map(\.rawValue) }

    /// The modes pintiv's own captures use, in the order they're tried (the fallback order).
    public nonisolated static var productionModes: [String] { PintivCaptureMode.preferenceOrder.map(\.rawValue) }

    /// Captures the foreground scene with `mode` alone (no fallback). Returns the result, or the
    /// reason there is none (`unknownMode` for a name that isn't one of `modes`). Never throws.
    public static func capture(mode: String) async -> (result: Result?, failure: String?) {
        guard let captureMode = PintivCaptureMode(rawValue: mode) else { return (nil, "unknownMode") }
        switch await PintivCapture.capture(PintivCaptureOptions(mode: captureMode, allowsFallback: false)) {
        case .captured(let result):
            return (Result(jpegData: result.jpegData, width: result.width, height: result.height,
                           windowCount: result.windowCount, maskRects: result.maskRects,
                           mainThreadMilliseconds: result.mainThreadMilliseconds,
                           totalMilliseconds: result.totalMilliseconds), nil)
        case .unavailable(let reason):
            return (nil, reason.rawValue)
        }
    }
}
