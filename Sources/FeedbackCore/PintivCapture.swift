import FeedbackCoreObjC
import ImageIO
import QuartzCore
import UIKit
import UniformTypeIdentifiers

/// Captures the app's own screen: every visible window of the foreground scene, in z-order,
/// masked in memory, downscaled and encoded as JPEG.
///
/// Threading: window drawing and the mask walk must run on the main thread (UIKit); JPEG encoding
/// runs on a background queue. The capture never writes to disk, never throws, and returns
/// `.unavailable` on any failure so the feedback flow can continue text-only.
@MainActor
package enum PintivCapture {

    /// The mode used when a caller doesn't choose one, chosen from capture measurements on
    /// devices and simulators.
    package nonisolated static let defaultMode: PintivCaptureMode = .drawHierarchyAfterUpdates

    /// At most one capture runs at a time; a second call while one runs returns `.busy`.
    /// Internal (not private) so the tests can check the guard deterministically.
    static var isCapturing = false

    private static let encodeQueue = DispatchQueue(label: "pintiv.capture.encode", qos: .userInitiated)

    /// Runs `WebFieldProbe`'s script in web views. Tests replace it.
    static var webScriptEvaluator: WebScriptEvaluator = RuntimeWebScriptEvaluator()

    // MARK: Package API (pintiv's own feedback flow; not public: apps get capture through feedback)

    /// Captures a scene of the app: `scene` when given (pass the scene feedback was opened from),
    /// otherwise the foreground app scene that holds the key window. Call from the main thread (or
    /// any async context: the function hops to the main actor). Never throws; returns
    /// `.unavailable` with a reason when there is no screenshot.
    package static func capture(_ options: PintivCaptureOptions = PintivCaptureOptions(),
                                in scene: UIWindowScene? = nil) async -> PintivCaptureOutcome {
        await capture(options, in: scene, onMasked: nil)
    }

    /// `capture(_:in:)`, calling `onMasked` on the main thread with the masked bitmap as soon as
    /// it is drawn, before the JPEG is encoded, so pintiv's own UI can show it at once.
    /// Package-only: the bitmap never leaves the SDK.
    package static func capture(_ options: PintivCaptureOptions, in scene: UIWindowScene?,
                                onMasked: (@MainActor (CGImage) -> Void)?) async -> PintivCaptureOutcome {
        guard PintivSettings.isCaptureEnabled else { return .unavailable(.disabled) }
        guard let target = foregroundTarget(in: scene) else { return .unavailable(.noForegroundScene) }
        let windows = drawable(target.windows, options: options)
        guard !windows.isEmpty else { return .unavailable(.noForegroundScene) }
        return await capture(windows: windows, canvasBounds: target.canvas,
                             screenScale: target.screenScale, options: options, onMasked: onMasked)
    }

    // MARK: Internals (internal for tests)

    struct Target {
        let windows: [UIWindow]
        let canvas: CGRect
        let screenScale: CGFloat
    }

    /// The scene's visible windows, in z-order (lowest first), without SDK windows.
    static func foregroundTarget(in requested: UIWindowScene?) -> Target? {
        guard UIApplication.shared.applicationState != .background else { return nil }
        guard let scene = requested ?? preferredScene(), scene.activationState != .background,
              scene.activationState != .unattached else { return nil }
        let windows = orderedCapturableWindows(scene.windows)
        guard !windows.isEmpty else { return nil }
        let canvas = scene.coordinateSpace.bounds
        guard MaskGeometry.isUsable(canvas) else { return nil }
        return Target(windows: windows, canvas: canvas, screenScale: scene.screen.scale)
    }

    /// The app's own window scenes only (not an external display), preferring the one with the key
    /// window, then any foreground-active one, then any foreground-inactive one. `connectedScenes`
    /// is a Set, so without this order an iPad with two scenes could capture the wrong one.
    /// Package access so the feedback UI opens its overlay in the scene it captures.
    package static func preferredScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        let foreground = scenes.filter { $0.activationState == .foregroundActive }
        return foreground.first(where: { $0.windows.contains(where: \.isKeyWindow) })
            ?? foreground.first
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
    }

    /// Visible, non-SDK windows sorted by window level; windows on the same level keep the
    /// scene's order, which is back to front.
    static func orderedCapturableWindows(_ windows: [UIWindow]) -> [UIWindow] {
        windows.enumerated()
            .filter { _, window in
                !window.isHidden && window.alpha > 0.01 && !window.pintivExcludedFromCapture &&
                    MaskGeometry.isUsable(window.bounds)
            }
            .sorted { lhs, rhs in
                if lhs.element.windowLevel != rhs.element.windowLevel {
                    return lhs.element.windowLevel < rhs.element.windowLevel
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// The windows drawn for `options`: without UIKit's keyboard windows when it leaves them out.
    package static func drawable(_ windows: [UIWindow], options: PintivCaptureOptions) -> [UIWindow] {
        options.leavesOutKeyboard ? windows.filter { !isKeyboardWindow($0) } : windows
    }

    /// The mode a window is drawn with. The keyboard's system windows can't be snapshotted
    /// in-process: drawHierarchy on them painted the whole canvas black on iOS 26.5. layer.render
    /// draws their local parts (input accessory views) and leaves the remote keyboard transparent.
    static func drawMode(for window: UIWindow, requested: PintivCaptureMode) -> PintivCaptureMode {
        isKeyboardWindow(window) ? .layerRender : requested
    }

    /// Whether the window is one of UIKit's keyboard windows (text effects or remote keyboard).
    /// Matched by class name only: no private API is called.
    package static func isKeyboardWindow(_ window: UIWindow) -> Bool {
        let name = NSStringFromClass(type(of: window))
        return name.hasSuffix("TextEffectsWindow") || name.hasSuffix("RemoteKeyboardWindow")
    }

    /// Captures the given windows onto a canvas. Used by `capture(_:)` and by tests (which pass
    /// windows they made themselves).
    /// `renderer` draws one mode; tests replace it to check the fallback order. Nil: `render`, at
    /// `options.hiding`.
    static func capture(windows: [UIWindow], canvasBounds: CGRect, screenScale: CGFloat,
                        options: PintivCaptureOptions,
                        onMasked: (@MainActor (CGImage) -> Void)? = nil,
                        renderer: (@MainActor ([UIWindow], CGRect, CGFloat, PintivCaptureMode) -> RenderResult)? = nil)
        async -> PintivCaptureOutcome {
        guard PintivSettings.isCaptureEnabled else { return .unavailable(.disabled) }
        guard !isCapturing else { return .unavailable(.busy) }
        let holdsSlot = options.holdsCaptureSlot
        if holdsSlot { isCapturing = true }
        defer { if holdsSlot { isCapturing = false } }

        guard let scale = MaskGeometry.outputScale(canvasSize: canvasBounds.size, screenScale: screenScale,
                                                   maxLongEdge: options.clampedLongEdge) else {
            return .unavailable(.noForegroundScene)
        }

        let hiding = options.hiding
        // Web pages' password and one-time-code inputs: asked of each web view
        // the level doesn't cover whole, before drawing. The main thread is free while the pages
        // answer (150 ms at most); only the walk that finds the web views and the probe's own work
        // count as main-thread time.
        let discoveryStart = CACurrentMediaTime()
        // Views a wrapper SDK answers for (`PintivContentHook`): asked once the pages have answered, so
        // their answers are the newest thing the draw uses (the age rule is applied after every wait).
        let provided = PintivContentHook.registeredViews(in: windows)
        let toScan = webViewsToScan(windows: windows, hiding: hiding, provided: provided)
        let discoveryMilliseconds = (CACurrentMediaTime() - discoveryStart) * 1000
        let webFields = await WebFieldProbe.scan(toScan, evaluator: webScriptEvaluator)
        let content = await PintivContentHook.ask(provided, reason: options.contentReason)
            .droppingStale(before: CACurrentMediaTime() - PintivContentHook.maxAnswerAge)
        PintivContentHook.remember(content)
        guard PintivSettings.isCaptureEnabled else { return .unavailable(.disabled) }
        var windows = windows
        if !toScan.isEmpty || !provided.isEmpty {
            // The app may have gone to the background, or windows away, while the pages answered.
            guard UIApplication.shared.applicationState != .background else { return .unavailable(.noForegroundScene) }
            windows = orderedCapturableWindows(windows).filter { window in
                guard let scene = window.windowScene else { return true }
                return scene.activationState != .background && scene.activationState != .unattached
            }
            guard !windows.isEmpty else { return .unavailable(.noForegroundScene) }
        }

        let start = CACurrentMediaTime()
        let extraMasks = options.extraMasks
        let renderer = renderer ?? { windows, canvas, scale, mode in
            render(windows: windows, canvasBounds: canvas, scale: scale, mode: mode, hiding: hiding,
                   webFields: webFields, content: content, extraMasks: extraMasks)
        }
        let modes = options.allowsFallback ? options.mode.fallbackOrder : [options.mode]
        var failed: [PintivCaptureMode] = []
        var rendered: RenderedImage?
        var lastFailure: PintivCaptureUnavailableReason = .renderFailed
        for mode in modes {
            switch renderer(windows, canvasBounds, scale, mode) {
            case .success(let image):
                rendered = image
            case .failure(let reason):
                lastFailure = reason
                // A masking failure is about the view tree, not the mode: don't retry other modes.
                if reason == .maskingFailed { return .unavailable(.maskingFailed) }
                failed.append(mode)
                PintivLog.debug("capture mode \(mode.rawValue) failed")
                continue
            }
            break
        }
        guard let image = rendered, let usedMode = modes.dropFirst(failed.count).first else {
            return .unavailable(lastFailure)
        }
        let mainMilliseconds = (CACurrentMediaTime() - start) * 1000 + discoveryMilliseconds +
            webFields.mainThreadMilliseconds
        onMasked?(image.cgImage)

        let quality = options.clampedQuality
        let jpeg: Data? = await withCheckedContinuation { continuation in
            encodeQueue.async {
                continuation.resume(returning: JPEGEncoder.encode(image.cgImage, quality: quality))
            }
        }
        guard let jpeg else { return .unavailable(.encodingFailed) }
        let totalMilliseconds = (CACurrentMediaTime() - start) * 1000 + webFields.wallMilliseconds + discoveryMilliseconds
        var result = PintivCaptureResult(jpegData: jpeg, width: image.cgImage.width, height: image.cgImage.height,
                                         mode: usedMode, failedModes: failed, windowCount: windows.count,
                                         maskRects: image.maskRects, mainThreadMilliseconds: mainMilliseconds,
                                         totalMilliseconds: totalMilliseconds, maskedImage: options.keepsMaskedImage ? image.cgImage : nil,
                                         hiding: hiding)
        result.webViewsScanned = toScan.count
        result.webFieldMainThreadMilliseconds = discoveryMilliseconds + webFields.mainThreadMilliseconds
        result.webFieldWaitMilliseconds = webFields.wallMilliseconds
        result.webViewCoverReasons = webViewCoverReasons(toScan, webFields)
        result.contentViewsAsked = provided.count
        result.contentWaitMilliseconds = content.wallMilliseconds
        return .captured(result)
    }

    /// The usage reason (`WebFieldScan.Reason.usageReason`) of each web view in `asked` that the
    /// probe's answers cover whole: one per web view, a web view listed twice counted once.
    @_optimize(size)
    static func webViewCoverReasons(_ asked: [UIView], _ scans: WebFieldScans) -> [String] {
        var reasons: [String] = []
        // A handful of web views: a web view seen earlier in the list is found by a plain search,
        // which needs no set of identifiers.
        for index in asked.indices {
            let webView = asked[index]
            var seenEarlier = false
            for earlier in 0..<index where asked[earlier] === webView {
                seenEarlier = true
                break
            }
            if seenEarlier { continue }
            guard case .coverWhole(let reason) = scans.scan(for: webView), let usage = reason.usageReason else { continue }
            reasons.append(usage)
        }
        return reasons
    }

    /// The web views whose pages the probe asks (`MaskCollector.webViewsToScan`): one walk of the
    /// windows at `hiding`, skipped when WebKit isn't loaded (then there are no web views).
    static func webViewsToScan(windows: [UIWindow], hiding: ScreenshotHiding, provided: [UIView] = []) -> [UIView] {
        guard NSClassFromString("WKWebView") != nil else { return [] }
        var collector = MaskCollector(hiding: hiding, providedViews: provided)
        for window in windows {
            collector.collect(in: window, windowFrameOnCanvas: window.frame)
        }
        // A failed walk fails the render's own walks too: nothing to ask.
        return collector.failed ? [] : collector.webViewsToScan
    }

    struct RenderedImage: @unchecked Sendable {
        /// Already masked. CGImage is immutable and safe to hand to another thread.
        let cgImage: CGImage
        let maskRects: [CGRect]
    }

    enum RenderResult {
        case success(RenderedImage)
        case failure(PintivCaptureUnavailableReason)
    }

    /// Draws the windows and paints the masks in one bitmap context, so the pixels are masked
    /// before any image object exists. On any failure the whole bitmap is painted over before the
    /// context closes, so a failed render never yields unmasked pixels either. `hiding` sets what is
    /// masked (`MaskCollector`); `webFields`, what the probe found in web views (none: each web view
    /// the level doesn't cover whole is covered whole); `content`, what wrapper SDKs answered for
    /// their views (`PintivContentHook`: a view asked with no usable answer, or registered now and
    /// not asked, is covered whole).
    /// `extraMasks` (canvas points, like the collected masks) are painted too, whatever `hiding` says.
    static func render(windows: [UIWindow], canvasBounds: CGRect, scale: CGFloat, mode: PintivCaptureMode,
                       hiding: ScreenshotHiding = .standard, webFields: WebFieldScans = WebFieldScans(),
                       content: PintivContentAnswers = PintivContentAnswers(),
                       extraMasks: [CGRect] = []) -> RenderResult {
        let pixelSize = MaskGeometry.pixelSize(canvasSize: canvasBounds.size, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1 // the context is in image pixels; drawing is scaled explicitly below
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        let fullImage = CGRect(origin: .zero, size: pixelSize)

        var drawn = true
        // The views with a provider now: one that got it while the capture waited wasn't asked, and
        // is covered whole at every level (`MaskCollector`), as one that didn't answer in time.
        let providedNow = PintivContentHook.registeredViews(in: windows)
        let wrapper = PintivContentHook.selfDrawingWrapperPresent
        var collector = MaskCollector(hiding: hiding, webFields: webFields, content: content, providedViews: providedNow,
                                      selfDrawingWrapper: wrapper)
        var pixelMasks: [CGRect] = []

        // First mask pass, before drawing: where private views are on screen right now.
        var preDrawCollector = MaskCollector(hiding: hiding, webFields: webFields, content: content,
                                             providedViews: providedNow, selfDrawingWrapper: wrapper)
        for window in windows {
            preDrawCollector.collect(in: window, windowFrameOnCanvas: window.frame)
        }
        if preDrawCollector.failed { return .failure(.maskingFailed) }

        let image = renderer.image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(fullImage)

            cg.saveGState()
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -canvasBounds.minX, y: -canvasBounds.minY)
            for window in windows {
                let frame = window.frame
                let keyboard = isKeyboardWindow(window)
                let windowMode = drawMode(for: window, requested: mode)
                var windowDrawn = true
                // The graphics state is saved and restored outside the guarded block, so an
                // exception thrown mid-draw can't leave a transform behind.
                cg.saveGState()
                let finished = PNTVPerformGuarded {
                    switch windowMode {
                    case .drawHierarchy:
                        windowDrawn = window.drawHierarchy(in: frame, afterScreenUpdates: false)
                    case .drawHierarchyAfterUpdates:
                        windowDrawn = window.drawHierarchy(in: frame, afterScreenUpdates: true)
                    case .layerRender:
                        cg.translateBy(x: frame.minX, y: frame.minY)
                        window.layer.render(in: cg)
                    }
                }
                cg.restoreGState()
                // A keyboard window that fails is left out (transparent): the app's own windows
                // still make a valid screenshot. Any other window failing fails the mode.
                if !(finished && windowDrawn) && !keyboard {
                    drawn = false
                    break
                }
            }
            cg.restoreGState()

            // Masks are collected again after drawing (afterScreenUpdates may have committed new
            // layout, and animations moved on) and both sets are painted: a moving private view is
            // covered where it was before drawing, where it is after, and at its final position.
            if drawn {
                for window in windows {
                    collector.collect(in: window, windowFrameOnCanvas: window.frame)
                }
            }
            if !drawn || collector.failed || preDrawCollector.failed {
                cg.setFillColor(UIColor.black.cgColor)
                cg.fill(fullImage)
                return
            }
            cg.setFillColor(UIColor(white: 0.18, alpha: 1).cgColor)
            let usableExtras = extraMasks.filter { MaskGeometry.isUsable($0) }
            for rect in preDrawCollector.rects + collector.rects + usableExtras {
                let canvasRect = rect.offsetBy(dx: -canvasBounds.minX, dy: -canvasBounds.minY)
                if let pixelRect = MaskGeometry.imageRect(forCanvasRect: canvasRect, scale: scale,
                                                          imagePixelSize: pixelSize) {
                    cg.fill(pixelRect)
                    if !pixelMasks.contains(pixelRect) { pixelMasks.append(pixelRect) }
                }
            }
        }

        if !drawn { return .failure(.renderFailed) }
        if collector.failed || preDrawCollector.failed { return .failure(.maskingFailed) }
        guard let cgImage = image.cgImage else { return .failure(.renderFailed) }
        return .success(RenderedImage(cgImage: cgImage, maskRects: pixelMasks))
    }
}

/// JPEG encoding with ImageIO, safe off the main thread. Writes to memory only.
enum JPEGEncoder {
    static func encode(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,
                                                                 UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
