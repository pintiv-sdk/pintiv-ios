@_spi(PintivWrapper) import FeedbackCore
import FeedbackCoreObjC
import FeedbackNetwork
import UIKit

// pintiv's Kotlin Multiplatform SDK (pintiv-kmp) reaches this SDK through Objective-C: Kotlin/Native can't call
// Swift. This class is its whole bridge: internal (no public Swift API), registered with the Objective-C runtime as
// `PNTVKMPBridge`, and found by pintiv-kmp by name at run time (NSClassFromString), so the Kotlin framework never
// links against this package. Its selectors are the protocol in sdk-kmp's PintivBridge.h, spelled out here with
// @objc(...): both must change together (KMPBridgeTests sends each one by name).
//
// Every method returns at once, from any thread, and never throws: each one is a public call of this SDK (which
// stores values and moves UI work to the main queue's next turn), or a registration done on the main queue's next
// turn. Nothing here runs at app launch: the class does nothing until Kotlin makes one.

/// The Compose views' question: asked on the main thread; `reply` at most once, on the main thread.
typealias KMPReply = @convention(block) (NSDictionary?) -> Void
typealias KMPAsk = @convention(block) (UIView, NSString, @escaping KMPReply) -> Void
typealias KMPEventSink = @convention(block) (NSString, NSDictionary) -> Void

@objc(PNTVKMPBridge)
final class KMPBridge: NSObject {
    /// The bridge's version (PintivBridge.h's PNTV_KMP_BRIDGE_VERSION).
    @objc static let pintivBridgeVersion = 1
    /// The spec's wrapper key for pintiv-kmp.
    static let platform = "kmp"

    @objc(configureWithProjectKey:staging:haptics:usageAnalytics:diagnostics:wrapperVersion:)
    @_optimize(size)
    func configure(projectKey: String, staging: Bool, haptics: NSNumber?, usageAnalytics: NSNumber?,
                   diagnostics: NSNumber?, wrapperVersion: String) {
        // Named first, so the config request already says pintiv-kmp/<version> pintiv-ios/<version>.
        Pintiv.identifyWrapper(platform: Self.platform, version: wrapperVersion)
        Pintiv.configure(projectKey: projectKey, apiHost: staging ? .staging : .production,
                         haptics: haptics?.boolValue, usageAnalytics: usageAnalytics?.boolValue,
                         diagnostics: diagnostics?.boolValue)
        // Compose Multiplatform views are covered whole in screenshots until their answerer says what's in them.
        KMPComposeContent.install()
    }

    @objc(feedbackWithPlacement:)
    @_optimize(size)
    func feedback(placement: String?) { Pintiv.feedback(placement: placement) }

    @objc(open)
    @_optimize(size)
    func open() { Pintiv.open() }

    @objc(pinHere)
    @_optimize(size)
    func pinHere() { Pintiv.pinHere() }

    @objc(pointOut)
    @_optimize(size)
    func pointOut() { Pintiv.pointOut() }

    @objc(setFloatingButtonEnabled:)
    @_optimize(size)
    func setFloatingButtonEnabled(_ enabled: Bool) { Pintiv.showsFloatingButton = enabled }

    @objc(setPintivEnabled:)
    @_optimize(size)
    func setPintivEnabled(_ enabled: Bool) { Pintiv.isEnabled = enabled }

    /// `Pintiv.holdsPrompts`: memory only, false at each launch; it can be set before `configure`. Newer than the
    /// bridge's other selectors: pintiv-kmp checks that it's answered before each send.
    @objc(setHoldsPrompts:)
    @_optimize(size)
    func setHoldsPrompts(_ held: Bool) { Pintiv.holdsPrompts = held }

    @objc(setThemeValues:)
    @_optimize(size)
    func setThemeValues(_ values: NSDictionary) {
        PintivFailSafe.run(.start) { Pintiv.theme = KMPBridgeValues.theme(values) }
    }

    @objc(setExcludedScreens:)
    @_optimize(size)
    func setExcludedScreens(_ names: NSArray) {
        PintivFailSafe.run(.start) { Pintiv.excludedScreens = names.compactMap { $0 as? String } }
    }

    @objc(setScreenName:)
    @_optimize(size)
    func setScreenName(_ name: String?) { Pintiv.screen = name }

    @objc(identifyWithToken:)
    @_optimize(size)
    func identify(token: String?) { Pintiv.identify(token: token) }

    @objc(setContextPairs:)
    @_optimize(size)
    func setContextPairs(_ pairs: NSDictionary) {
        PintivFailSafe.run(.start) { Pintiv.context = KMPBridgeValues.context(pairs) }
    }

    @objc(reset)
    @_optimize(size)
    func reset() { Pintiv.reset() }

    @objc(listenWithSink:)
    @_optimize(size)
    func listen(sink: KMPEventSink?) {
        guard let sink else { return Pintiv.onEventWithProperties(nil) }
        Pintiv.onEventWithProperties { event, properties in
            sink(event.rawValue as NSString, KMPBridgeValues.properties(properties))
        }
    }

    @objc(setComposeAsk:)
    @_optimize(size)
    func setComposeAsk(_ ask: KMPAsk?) {
        KMPComposeContent.setAsk(ask)
    }
}

/// The values Kotlin hands over, checked: anything of the wrong type is left out.
enum KMPBridgeValues {
    static let colorRoles: [(String, WritableKeyPath<PintivTheme, UIColor>)] = [
        ("primary", \.primary), ("onPrimary", \.onPrimary), ("primaryContainer", \.primaryContainer),
        ("onPrimaryContainer", \.onPrimaryContainer), ("surface", \.surface), ("onSurface", \.onSurface),
        ("onSurfaceVariant", \.onSurfaceVariant), ("surfaceContainer", \.surfaceContainer), ("outline", \.outline),
        ("outlineVariant", \.outlineVariant), ("inverseSurface", \.inverseSurface),
        ("onInverseSurface", \.onInverseSurface), ("errorContainer", \.errorContainer),
        ("onErrorContainer", \.onErrorContainer),
    ]

    /// The theme over this SDK's defaults: each role a 32-bit ARGB NSNumber; `screenshotDim` 0 to 1.
    @_optimize(size)
    static func theme(_ values: NSDictionary) -> PintivTheme {
        var theme = PintivTheme()
        for (name, path) in colorRoles {
            guard let number = values[name] as? NSNumber, let color = color(number.int64Value) else { continue }
            theme[keyPath: path] = color
        }
        if let dim = (values["screenshotDim"] as? NSNumber)?.doubleValue, dim.isFinite {
            theme.screenshotDim = CGFloat(min(1, max(0, dim)))
        }
        return theme
    }

    @_optimize(size)
    static func color(_ argb: Int64) -> UIColor? {
        guard argb >= 0, argb <= 0xFFFF_FFFF else { return nil }
        let bits = UInt32(argb)
        return UIColor(red: CGFloat((bits >> 16) & 0xFF) / 255, green: CGFloat((bits >> 8) & 0xFF) / 255,
                       blue: CGFloat(bits & 0xFF) / 255, alpha: CGFloat((bits >> 24) & 0xFF) / 255)
    }

    /// The string pairs only (the SDK bounds them further).
    @_optimize(size)
    static func context(_ pairs: NSDictionary) -> [String: String] {
        var context: [String: String] = [:]
        for (key, value) in pairs {
            guard let key = key as? String, let value = value as? String else { continue }
            context[key] = value
        }
        return context
    }

    /// An event's properties as Objective-C values, the ones it has only.
    @_optimize(size)
    static func properties(_ p: PintivEventProperties) -> NSDictionary {
        var out: [String: Any] = [:]
        let ints: [(String, Int?)] = [
            ("count", p.count), ("anchored", p.anchored), ("byScroll", p.byScroll), ("byScreen", p.byScreen),
            ("offscreen", p.offscreen), ("sent", p.sent), ("imagesCount", p.imagesCount), ("sample", p.sample), ("size", p.size),
            ("waitSeconds", p.waitSeconds),
        ]
        for (key, value) in ints { if let value { out[key] = NSNumber(value: value) } }
        let strings: [(String, String?)] = [
            ("scope", p.scope), ("tool", p.tool), ("side", p.side), ("entry", p.entry), ("tip", p.tip),
            ("reason", p.reason), ("charsBucket", p.charsBucket), ("screenshot", p.screenshot), ("emoji", p.emoji),
            ("from", p.from), ("source", p.source), ("via", p.via), ("target", p.target),
            ("answer", p.answer), ("axis", p.axis),
        ]
        for (key, value) in strings { if let value { out[key] = value } }
        let bools: [(String, Bool?)] = [
            ("haptics", p.haptics), ("drew", p.drew), ("updates", p.updates), ("on", p.on),
            ("placementNamed", p.placementNamed),
        ]
        for (key, value) in bools { if let value { out[key] = NSNumber(value: value) } }
        if let filters = p.filters { out["filters"] = filters }
        return out as NSDictionary
    }
}

/// The content hook's answers for Compose Multiplatform views (pintiv-kmp-compose answers through Kotlin). Every
/// Compose view in the app's windows is a view of the hook (one provider, with a finder of all of them), so a Compose
/// view is never captured without a question: with no answerer, a late answer, a wrong one, or a dialog or popup layer
/// inside it, the SDK covers it whole.
@MainActor
final class KMPComposeContent: PintivContentProvider {
    /// At most this many views are looked at while finding the Compose views (far more than any screen holds).
    static let maxVisited = 50_000
    /// `ComposeContainerView` is a ComposeUIViewController's (and ComposeUIView's) view; the layer views hold its
    /// dialogs and popups when they're drawn apart from it. Kotlin/Native names the classes with the Kotlin
    /// framework's name first and a number last (`Sharedandroidx.compose.ui.window.ComposeContainerView3`).
    nonisolated static let composeClassMarkers = ["ComposeContainerView", "UIKitComposeSceneLayerView",
                                                  "ComposeLayersView"]
    /// The layer views: inside a Compose view, they hold trees its answer may not have (a dialog with no pintiv
    /// modifier), so the view is covered whole while one is there.
    nonisolated static let layerClassMarkers = ["UIKitComposeSceneLayerView", "ComposeLayersView"]

    private nonisolated static let lock = NSLock()
    private nonisolated(unsafe) static var askStore: KMPAsk?
    private static var shared: KMPComposeContent?

    nonisolated init() {}

    /// Sets (or removes) Kotlin's answerer. Safe from any thread.
    @_optimize(size)
    nonisolated static func setAsk(_ ask: KMPAsk?) {
        PintivFailSafe.run(.capture) {
            lock.pintivLocked { askStore = ask }
            install()
        }
    }

    nonisolated static var ask: KMPAsk? { lock.pintivLocked { askStore } }

    /// Registers the provider with the content hook, once (on the main queue's next turn). Safe from any thread.
    @_optimize(size)
    nonisolated static func install() {
        PintivFailSafe.onMain(.capture) {
            guard shared == nil else { return }
            let content = KMPComposeContent()
            shared = content
            PintivContentHook.register(content, viewsFinder: { KMPComposeContent.composeViews() })
        }
    }

    /// The Compose views in the app's windows (pintiv's own windows left out), in window and view order; a view
    /// inside one isn't one of its own.
    @_optimize(size)
    static func composeViews(in windows: [UIWindow]? = nil) -> [UIView] {
        var found: [UIView] = []
        var visited = 0
        for window in windows ?? appWindows() {
            var stack: [UIView] = [window]
            while let view = stack.popLast(), visited < maxVisited {
                visited += 1
                if isComposeView(view) {
                    found.append(view)
                    continue
                }
                stack.append(contentsOf: view.subviews.reversed())
            }
        }
        return found
    }

    /// Whether a layer view (a dialog's, a popup's) is inside `view`.
    @_optimize(size)
    static func holdsLayer(_ view: UIView) -> Bool {
        var stack = view.subviews
        var visited = 0
        while let next = stack.popLast(), visited < maxVisited {
            visited += 1
            if hasMarker(NSStringFromClass(type(of: next)), layerClassMarkers) { return true }
            stack.append(contentsOf: next.subviews)
        }
        return visited >= maxVisited
    }

    @_optimize(size)
    static func appWindows() -> [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .filter(isAppWindow)
    }

    /// Not one of pintiv's own windows (the overlay, the floating button's).
    @_optimize(size)
    static func isAppWindow(_ window: UIWindow) -> Bool {
        !(window is PintivOverlayWindow) && !(window is PintivPassThroughWindow)
    }

    @_optimize(size)
    nonisolated static func isComposeView(_ view: UIView) -> Bool {
        isComposeClassName(NSStringFromClass(type(of: view)))
    }

    @_optimize(size)
    nonisolated static func isComposeClassName(_ name: String) -> Bool {
        hasMarker(name, composeClassMarkers)
    }

    /// The class name's last part (after the Kotlin package's dots) is the marker, or starts with it (Kotlin/Native
    /// adds a number), or ends with `_` and it.
    @_optimize(size)
    nonisolated static func hasMarker(_ name: String, _ markers: [String]) -> Bool {
        let last = name.split(separator: ".").last.map(String.init) ?? name
        return markers.contains { last == $0 || last.hasSuffix("_" + $0) || last.hasPrefix($0) }
    }

    func pintivContent(of view: UIView, reason: PintivContentReason,
                       reply: @escaping @MainActor (PintivContentAnswer?) -> Void) {
        guard let ask = Self.ask, !Self.holdsLayer(view) else { return reply(nil) }
        let pending = KMPPendingReply(reply: reply, screen: Pintiv.screen)
        let once: KMPReply = { answer in
            let box = KMPUncheckedAnswer(answer)
            if Thread.isMainThread {
                MainActor.assumeIsolated { pending.finish(box.value) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { pending.finish(box.value) } }
            }
        }
        if !PNTVPerformGuarded({ ask(view, reason.rawValue as NSString, once) }) { once(nil) }
    }
}

/// One question's reply to the hook, given at most once (later ones are dropped). Main thread only.
final class KMPPendingReply: @unchecked Sendable {
    private var done = false
    private let reply: @MainActor (PintivContentAnswer?) -> Void
    private let screen: String?

    @_optimize(size)
    init(reply: @escaping @MainActor (PintivContentAnswer?) -> Void, screen: String?) {
        self.reply = reply
        self.screen = screen
    }

    @MainActor
    @_optimize(size)
    func finish(_ answer: NSDictionary?) {
        guard !done else { return }
        done = true
        reply(KMPComposeAnswer.answer(answer, screen: screen))
    }
}

/// Carries Kotlin's answer to the main thread (it's read there only).
struct KMPUncheckedAnswer: @unchecked Sendable {
    let value: NSDictionary?
    @_optimize(size)
    init(_ value: NSDictionary?) { self.value = value }
}

/// Kotlin's answer (PintivBridge.h's keys) as the content hook's: nil, so the view is covered whole, when a required
/// key is missing or of the wrong type, or there are more masks than the hook takes.
enum KMPComposeAnswer {
    @_optimize(size)
    static func answer(_ value: NSDictionary?, screen: String?) -> PintivContentAnswer? {
        guard let value,
              let version = (value["protocolVersion"] as? NSNumber)?.intValue,
              let complete = (value["complete"] as? NSNumber)?.boolValue,
              let settled = (value["settled"] as? NSNumber)?.boolValue,
              let width = (value["viewWidth"] as? NSNumber)?.doubleValue,
              let height = (value["viewHeight"] as? NSNumber)?.doubleValue,
              let ratio = (value["devicePixelRatio"] as? NSNumber)?.doubleValue else { return nil }
        let rawMasks = value["masks"] as? NSArray ?? []
        guard rawMasks.count <= PintivContentHook.maxMasks else { return nil }
        var masks: [PintivContentMask] = []
        masks.reserveCapacity(rawMasks.count)
        for item in rawMasks {
            guard let item = item as? NSDictionary, let box = box(item),
                  let kind = (item["kind"] as? String).flatMap(PintivContentMaskKind.init(rawValue:)) else { return nil }
            masks.append(PintivContentMask(box: box, kind: kind))
        }
        let route = screen.map { String($0.prefix(ContentAnchoring.maxSegment)) }
        var anchors: [PintivContentAnchor] = []
        for item in (value["anchors"] as? NSArray ?? []).prefix(PintivContentHook.maxAnchors) {
            guard let item = item as? NSDictionary, let id = item["id"] as? String, !id.isEmpty, let box = box(item)
            else { continue }
            let visible = (item["visible"] as? NSNumber)?.boolValue ?? false
            anchors.append(PintivContentAnchor(id: id, route: (item["route"] as? String) ?? route, box: box,
                                               visible: visible))
        }
        return PintivContentAnswer(protocolVersion: version, complete: complete, settled: settled, viewWidth: width,
                                   viewHeight: height, devicePixelRatio: ratio, masks: masks, anchors: anchors,
                                   screen: (value["screen"] as? String) ?? screen)
    }

    @_optimize(size)
    static func box(_ item: NSDictionary) -> PintivContentBox? {
        guard let left = (item["left"] as? NSNumber)?.doubleValue, let top = (item["top"] as? NSNumber)?.doubleValue,
              let width = (item["width"] as? NSNumber)?.doubleValue,
              let height = (item["height"] as? NSNumber)?.doubleValue else { return nil }
        let box = PintivContentBox(left: left, top: top, width: width, height: height)
        return box.rect == nil ? nil : box
    }
}
