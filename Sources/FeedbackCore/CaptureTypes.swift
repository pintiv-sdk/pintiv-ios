import CoreGraphics
import Foundation

/// How a window is drawn into the screenshot.
package enum PintivCaptureMode: String, CaseIterable, Sendable {
    /// (a) `drawHierarchy(in:afterScreenUpdates: false)`: draws the last frame on screen. Not used
    /// by any capture of pintiv's: while the screen moves, that frame can be older than the geometry
    /// the masks come from, so the edge of a private view could show beside its mask (a mid-scroll
    /// and mid-animation capture test found it). Kept only for the capture bench
    /// (`PintivCaptureBench`), which asks for it with fallback off to show the difference; no
    /// fallback order holds it. No capture of pintiv's may set it as its mode with
    /// `allowsFallback: false`: that is the one way left to it.
    case drawHierarchy
    /// (b) `drawHierarchy(in:afterScreenUpdates: true)`: commits pending changes first, then draws.
    case drawHierarchyAfterUpdates
    /// (c) `layer.render(in:)`: renders the layer tree on the CPU.
    case layerRender

    /// The modes capture tries, in the order it prefers them: (b), then (c). (b) never produced a
    /// blank or black capture in our measurements and never showed a private view mid-scroll or
    /// mid-animation; (c) misses most of what the system draws (blur, glass bars, video, maps), so
    /// it comes last. (a) isn't here (see `drawHierarchy`).
    package static let preferenceOrder: [PintivCaptureMode] = [.drawHierarchyAfterUpdates, .layerRender]

    /// The order modes are tried in when fallback is on: `mode` first when it's in `preferenceOrder`,
    /// then the others in `preferenceOrder`. From the default mode (b) that is (b) → (c); (a) is
    /// never tried, even when asked for: (b) → (c) then.
    package var fallbackOrder: [PintivCaptureMode] {
        let order = PintivCaptureMode.preferenceOrder
        return order.contains(self) ? [self] + order.filter { $0 != self } : order
    }
}

/// Options for one capture call.
package struct PintivCaptureOptions: Sendable {
    /// The mode tried first.
    package var mode: PintivCaptureMode
    /// When true (the default) a failing mode falls back to the next one; when false only `mode`
    /// is tried (used by the measurement tools, so a failure shows up as a failure).
    package var allowsFallback: Bool
    /// The long edge of the output, in pixels. Clamped to 64...1600.
    package var maxLongEdgePixels: CGFloat
    /// JPEG quality, clamped to 0.1...1.
    package var jpegQuality: CGFloat
    /// Whether the result also keeps the masked bitmap (`PintivCaptureResult.maskedImage`). Only
    /// pintiv's own UI asks for it, to show the screenshot without decoding the JPEG; other
    /// callers (the capture bench) get the JPEG alone, so a kept result costs only the JPEG's memory.
    package var keepsMaskedImage = false
    /// What capture hides (the project's Hide in screenshots). `standard` unless pintiv's own
    /// feedback flow sets it from the project's config: every other caller gets `standard`.
    package var hiding: ScreenshotHiding = .standard
    /// Areas painted over whatever `hiding` says, in the scene's coordinates (points), such as
    /// the keyboard's frame for App Review. Empty for every other caller.
    package var extraMasks: [CGRect] = []
    /// Whether UIKit's keyboard windows are left out of the drawing (App Review: the keyboard
    /// is never in its images; `extraMasks` covers where it was).
    package var leavesOutKeyboard = false
    /// Whether this capture takes the one capture slot (`PintivCapture.isCapturing`): true for
    /// feedback's own. App Review's doesn't, and doesn't run while a feedback capture does, so a
    /// feedback opened during it still gets its screenshot.
    package var holdsCaptureSlot = true
    /// Why wrapper SDKs' views are asked for their content (`PintivContentHook`): `screenshot` for
    /// feedback's own, `tour` for the tour's spotlight.
    package var contentReason: PintivContentReason = .screenshot

    package init(mode: PintivCaptureMode = PintivCapture.defaultMode,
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
package struct PintivCaptureResult: @unchecked Sendable {
    /// JPEG bytes, already masked.
    package let jpegData: Data
    /// Image width in pixels.
    package let width: Int
    /// Image height in pixels.
    package let height: Int
    /// `jpegData.count`.
    package var bytes: Int { jpegData.count }
    /// The mode that produced the image. UIKit's keyboard windows are always drawn with
    /// `layer.render`, whatever the mode (see `PintivCapture.drawMode(for:requested:)`).
    package let mode: PintivCaptureMode
    /// Modes tried before `mode`, which failed.
    package let failedModes: [PintivCaptureMode]
    /// Number of windows drawn.
    package let windowCount: Int
    /// Mask rects painted, in image pixels (top-left origin).
    package let maskRects: [CGRect]
    /// Time spent on the main thread (window walk, masks and drawing), in milliseconds.
    package let mainThreadMilliseconds: Double
    /// Time from the call to the encoded JPEG, in milliseconds.
    package let totalMilliseconds: Double
    /// The same masked image as `jpegData`, as the bitmap it was encoded from, so pintiv's own UI
    /// can show it without decoding the JPEG again. Package-only: it never leaves the SDK. Nil
    /// unless `PintivCaptureOptions.keepsMaskedImage` asked for it.
    package let maskedImage: CGImage?
    /// The hiding level the masks were painted at (`PintivCaptureOptions.hiding`).
    package var hiding: ScreenshotHiding = .standard
    /// Web views whose pages were asked for their password and one-time-code inputs
    /// (`WebFieldProbe`).
    package var webViewsScanned = 0
    /// The main-thread time that asking added (finding the web views, sending the script, reading
    /// the answers), in milliseconds. Included in `mainThreadMilliseconds`.
    package var webFieldMainThreadMilliseconds: Double = 0
    /// How long capture waited for the pages' answers, in milliseconds (150 ms at most; the main
    /// thread is free meanwhile). Included in `totalMilliseconds`.
    package var webFieldWaitMilliseconds: Double = 0
    /// For each asked web view covered whole because of its page's answer (or its lack), the
    /// `reason` of the usage event `webViewCoveredWhole` (`WebFieldScan.Reason.usageReason`): at
    /// most one per web view, in the order they were asked. Reasons the event doesn't count are
    /// left out, and so is a web view covered whole only at the draw (its page started loading,
    /// navigated or moved after a usable answer). Never a URL or anything from the page.
    package var webViewCoverReasons: [String] = []
    /// Views a wrapper SDK answers for that were asked (`PintivContentHook`), and how long capture
    /// waited for them (150 ms at most; the main thread is free meanwhile; overlaps the pages' wait).
    package var contentViewsAsked = 0
    package var contentWaitMilliseconds: Double = 0
}

/// Why no screenshot was produced. The feedback flow continues text-only in every case.
package enum PintivCaptureUnavailableReason: String, Sendable {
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
package enum PintivCaptureOutcome: Sendable {
    case captured(PintivCaptureResult)
    case unavailable(PintivCaptureUnavailableReason)

    /// The result, or nil when there is no screenshot.
    package var result: PintivCaptureResult? {
        if case .captured(let result) = self { return result }
        return nil
    }
}
