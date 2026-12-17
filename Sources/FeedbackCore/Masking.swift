import ObjectiveC
import SwiftUI
import UIKit

private enum AssociatedKeys {
    static var masked: UInt8 = 0
    static var excluded: UInt8 = 0
}

public extension UIView {
    /// Whether pintiv paints a solid box over the view in every screenshot, before the image
    /// leaves the capture function.
    ///
    /// Defaults to `true` for every `WKWebView` (and its subclasses), which is masked as one box:
    /// the capture's view walk can't see inside web content, so it can't find an HTML password
    /// field. Set `pintivMasked = false` on a web view that never shows private data to opt it out
    /// (in SwiftUI, `.pintivMask(false)` on the view that shows it, on the same screen: see
    /// `View.pintivMask(_:)`). Defaults to `false` for every other view; set `true` to mark a view
    /// private.
    ///
    /// Secure text inputs (`isSecureTextEntry`) and password and one-time-code fields
    /// (`textContentType` `.password`, `.newPassword` or `.oneTimeCode`) are masked whatever this
    /// says, at every Hide in screenshots level. So are the password and one-time-code inputs of
    /// the page in a web view opted out with `false`: pintiv asks the page for them before each
    /// screenshot, and covers the whole web view when the page can't answer for sure.
    /// Set on the main thread, like any UIView property.
    var pintivMasked: Bool {
        get { pintivMaskSetting ?? PintivWebViews.isWebView(self) }
        set {
            objc_setAssociatedObject(self, &AssociatedKeys.masked, NSNumber(value: newValue),
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}

extension UIView {
    /// The value set with `pintivMasked`, or nil when the developer never set it.
    var pintivMaskSetting: Bool? {
        (objc_getAssociatedObject(self, &AssociatedKeys.masked) as? NSNumber)?.boolValue
    }
}

/// Finds web views without linking WebKit: an app that never loads WebKit has no web views, and
/// the SDK doesn't pull the framework in for it.
@MainActor
enum PintivWebViews {
    /// `WKWebView`, when WebKit is loaded. Looked up on each call (a dictionary lookup in the
    /// runtime), so a framework loaded after launch is still seen.
    static func isWebView(_ view: UIView) -> Bool {
        guard let webViewClass = NSClassFromString("WKWebView") else { return false }
        return view.isKind(of: webViewClass)
    }
}

public extension UIWindow {
    /// Leaves the window out of every screenshot. pintiv sets it on its own windows (the feedback
    /// UI); an app can set it on its own debug overlays too.
    var pintivExcludedFromCapture: Bool {
        get { (objc_getAssociatedObject(self, &AssociatedKeys.excluded) as? NSNumber)?.boolValue ?? false }
        set {
            objc_setAssociatedObject(self, &AssociatedKeys.excluded,
                                     newValue ? NSNumber(value: true) : nil,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}

public extension View {
    /// `.pintivMask()` (or `.pintivMask(true)`) marks this view as private: pintiv paints a solid
    /// box over its frame in every screenshot.
    ///
    /// `.pintivMask(false)` opts the web views inside this view's frame out of the default web-view
    /// mask (see `UIView.pintivMasked`): use it on a view that shows a web view, such as SwiftUI's
    /// `WebView` or a `UIViewRepresentable` wrapping `WKWebView`, when the page never shows private
    /// data. A web view is unmasked only when it lies entirely within this view's visible frame
    /// and belongs to the same view controller as this view. So put it on the web view itself or
    /// on a view in the same screen, not on a container that holds other screens
    /// (`NavigationStack`, `TabView`, a `UIViewControllerRepresentable`): those web views belong
    /// to their own controllers and stay masked. This keeps a sheet's or a cover's web view, drawn
    /// over the area, masked. It unmasks nothing else: secure fields and `pintivMasked` views stay
    /// masked, and so do the password and one-time-code inputs of the opted-out web view's page.
    ///
    /// Works by placing a transparent, non-interactive UIKit marker view over the view's layout
    /// frame, which the capture's view walk finds. The marker covers the layout frame, so:
    /// - apply it before render effects that move content (`.offset`, `.scaleEffect`,
    ///   `.rotationEffect`), so the marker moves with the content;
    /// - clip content that draws outside its frame (`.clipped()`, for example a `scaledToFill`
    ///   image), or mask a larger container.
    func pintivMask(_ masked: Bool = true) -> some View {
        overlay(PintivMaskMarker(masked: masked).allowsHitTesting(false).accessibilityHidden(true))
    }
}

/// The transparent marker behind `.pintivMask(_:)`.
struct PintivMaskMarker: UIViewRepresentable {
    let masked: Bool

    func makeUIView(context: Context) -> PintivMaskMarkerView {
        let view = PintivMaskMarkerView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.apply(masked: masked)
        return view
    }

    func updateUIView(_ uiView: PintivMaskMarkerView, context: Context) {
        uiView.apply(masked: masked)
    }
}

/// `.pintivMask(true)`: a masked view. `.pintivMask(false)`: an opt-out area for web views.
final class PintivMaskMarkerView: UIView {
    /// True for `.pintivMask(false)`: web views of the same view controller entirely inside this
    /// view's visible frame aren't masked by default.
    private(set) var unmasksWebViews = false

    func apply(masked: Bool) {
        pintivMasked = masked
        unmasksWebViews = !masked
    }
}
