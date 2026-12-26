import FeedbackNetwork
import UIKit

// pintiv's UI follows the project's Branding settings (the config's `branding`), read when
// feedback opens. `branding.theme` forces pintiv's own windows light or dark (never the app's);
// each theme's accent color replaces pintiv's blue in that style. Text on the accent is white or
// near-black, whichever reads better (WCAG contrast), and the accent drawn as text is moved toward
// white or black, as little as needed, until it reads at 4.5:1. Pure math, unit-tested; done once
// an open, on the main thread, in well under a millisecond.

enum PintivBranding {
    typealias RGB = StatusChipContrast.RGB

    /// The dark text on a light accent: the dashboard's Branding preview uses the same.
    static let nearBlack: UInt32 = 0x0A1A1A
    /// How strongly the accent tints `primaryContainer` over `surface`, light and dark (pintiv's
    /// own containers are close to these over its blue).
    static let containerAlphaLight: CGFloat = 0.12
    static let containerAlphaDark: CGFloat = 0.32

    static let lightTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .light),
                                                            UITraitCollection(userInterfaceLevel: .base)])
    static let darkTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                           UITraitCollection(userInterfaceLevel: .base)])
    static let darkElevatedTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                                   UITraitCollection(userInterfaceLevel: .elevated)])
    static let lightElevatedTraits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .light),
                                                                    UITraitCollection(userInterfaceLevel: .elevated)])

    /// The style pintiv's windows take for `theme`.
    static func interfaceStyle(_ theme: BrandingTheme) -> UIUserInterfaceStyle {
        switch theme {
        case .light: return .light
        case .dark: return .dark
        case .auto: return .unspecified
        }
    }

    /// White or near-black, whichever has the higher WCAG contrast on `accent` (white on a tie).
    static func onAccent(_ accent: RGB) -> RGB {
        let dark = RGB(PintivTheme.rgb(nearBlack), traits: lightTraits)
        return StatusChipContrast.contrast(.white, accent) >= StatusChipContrast.contrast(dark, accent) ? .white : dark
    }

    /// The app's theme (`Pintiv.theme`, or pintiv's defaults) with `branding` applied: the style
    /// to force, and, for each theme that has an accent color, the accent and the colors that go
    /// with it. A theme without one keeps the app's colors (pintiv's blue by default).
    static func apply(_ branding: BrandingConfig, to host: PintivTheme) -> PintivTheme {
        var theme = host
        theme.interfaceStyle = interfaceStyle(branding.theme)
        let lightAccent = BrandingConfig.rgb(branding.accentColor)
        let darkAccent = BrandingConfig.rgb(branding.accentColorDark)
        guard lightAccent != nil || darkAccent != nil else { return theme }
        let light = Tones(accent: lightAccent, host: host, traits: lightTraits, elevated: lightElevatedTraits,
                          containerAlpha: containerAlphaLight)
        let dark = Tones(accent: darkAccent, host: host, traits: darkTraits, elevated: darkElevatedTraits,
                         containerAlpha: containerAlphaDark)
        theme.primary = pair(light.primary, dark.primary)
        theme.onPrimary = pair(light.onPrimary, dark.onPrimary)
        theme.primaryContainer = pair(light.container, dark.container)
        theme.onPrimaryContainer = pair(light.onContainer, dark.onContainer)
        theme.accentOnSurface = pair(light.onSurface, dark.onSurface)
        theme.brandOnSurface = pair(light.brandText, dark.brandText)
        theme.selectedIconOnAccent = pair(light.selectedIcon, dark.selectedIcon)
        theme.accentOnInverse = pair(light.onInverse, dark.onInverse)
        theme.accentOnWhite = pair(light.onWhite, dark.onWhite)
        return theme
    }

    /// The current open's theme: the app's, with the cached config's branding; before any config
    /// in this launch, the branding kept from the last one (none without either). Reads memory
    /// and the SDK's defaults only.
    @MainActor static func current() -> PintivTheme {
        let host = PintivStore.shared.read(\.theme)
        guard let features = FeedbackSession.shared.servicesProvider().features else { return host }
        return apply(features.keptBranding() ?? features.featuresSetup().branding, to: host)
    }

    /// One style's colors: the app's own where the style has no accent.
    struct Tones {
        let primary: UIColor
        let onPrimary: UIColor
        let container: UIColor
        let onContainer: UIColor
        /// The accent as text on surface (`accentText`).
        let onSurface: UIColor
        /// `brandText`: the same with Branding; pintiv's readable tone in dark without.
        let brandText: UIColor
        /// The drawing tools' icon on the selected accent; clear (keep the icon's own colors)
        /// in a style without an accent.
        let selectedIcon: UIColor
        let onInverse: UIColor
        let onWhite: UIColor

        init(accent: UInt32?, host: PintivTheme, traits: UITraitCollection, elevated: UITraitCollection,
             containerAlpha: CGFloat) {
            guard let accent else {
                primary = host.primary.resolvedColor(with: traits)
                onPrimary = host.onPrimary.resolvedColor(with: traits)
                container = host.primaryContainer.resolvedColor(with: traits)
                onContainer = host.onPrimaryContainer.resolvedColor(with: traits)
                // As without Branding: `accentText` is the accent itself; `brandText` is the accent
                // in light and the readable tone in dark.
                onSurface = host.primary.resolvedColor(with: traits)
                brandText = (traits.userInterfaceStyle == .dark ? host.onPrimaryContainer : host.primary)
                    .resolvedColor(with: traits)
                selectedIcon = .clear
                onInverse = PintivTheme.dynamic(light: 0xBCBFFF, dark: 0x2504FD).resolvedColor(with: traits)
                onWhite = host.primary.resolvedColor(with: traits)
                return
            }
            let color = RGB(PintivTheme.rgb(accent), traits: traits)
            let surfaces = [RGB(host.surface, traits: traits), RGB(host.surface, traits: elevated)]
            let containerRGB = StatusChipContrast.blend(color, alpha: containerAlpha, over: surfaces[0])
            primary = color.uiColor
            onPrimary = PintivBranding.onAccent(color).uiColor
            container = containerRGB.uiColor
            onContainer = StatusChipContrast.readable(color, on: [containerRGB]).uiColor
            onSurface = StatusChipContrast.readable(color, on: surfaces + [containerRGB]).uiColor
            brandText = onSurface
            selectedIcon = onPrimary
            onInverse = StatusChipContrast.readable(color, on: [RGB(host.inverseSurface, traits: traits)]).uiColor
            onWhite = StatusChipContrast.readable(color, on: [.white]).uiColor
        }
    }

    /// A color that is `light` in light mode and `dark` in dark mode.
    static func pair(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }
}

/// The pin visibility rule (WCAG 2.2, 1.4.11 non-text contrast), for every pin and pin-colored mark
/// pintiv draws over the app's screen: when the pin's color has under 3:1 contrast with white (WCAG
/// relative luminance, compared unrounded; exactly 3:1 stays white), everything otherwise drawn in
/// white on it (its border or ring, the hole in the dropped pin, the text and icons on it) becomes
/// the dark ink #040838. The pin's color and its edge are then always opposites, so one of them
/// stands out on any screen: white, light, dark or a busy photo. The soft shadow under a pin is
/// unchanged. Pure math: the same on iOS, Android and the web.
enum PinEdge {
    /// The dark ink that replaces white on a light pin (pintiv's navy, the pins' shadow color).
    static let ink: UInt32 = 0x040838
    static let inkColor = PintivTheme.rgb(ink)
    /// The least contrast with white that keeps a pin's edge white.
    static let minimumContrast: CGFloat = 3

    /// Whether white drawn on `fill` would vanish on a white screen (under 3:1 with white).
    static func needsDarkEdge(_ fill: PintivBranding.RGB) -> Bool {
        needsDarkEdge(contrastWithWhite: StatusChipContrast.contrast(.white, fill))
    }

    /// The decision itself: strictly under 3:1, so exactly 3:1 keeps white.
    static func needsDarkEdge(contrastWithWhite contrast: CGFloat) -> Bool {
        contrast < minimumContrast
    }

    /// The edge color of a pin in `fill`, resolved: the ink on a light color, else white.
    static func edge(_ fill: PintivBranding.RGB) -> UIColor {
        needsDarkEdge(fill) ? inkColor : .white
    }

    /// The edge color for a pin in `fill`, which may be a dynamic color (a light and a dark accent):
    /// each appearance's edge follows that appearance's color. Layers take it resolved.
    static func color(on fill: UIColor) -> UIColor {
        UIColor { traits in edge(PintivBranding.RGB(fill, traits: traits)) }
    }

    /// A pin drawn white with a ring in the accent (someone else's pin, not open) is the rule turned
    /// around: its disc is the edge color, so a light accent gives a dark disc, its ring and number
    /// the accent.
    static func plainDisc(_ theme: PintivTheme) -> UIColor { color(on: theme.primary) }

    /// The number on that disc: on the ink (a light accent), the accent itself (over 4.5:1 there);
    /// on white, the accent made readable on white, as before.
    static func numberOnPlainDisc(_ theme: PintivTheme) -> UIColor {
        let primary = theme.primary, onWhite = theme.pinNumberOnWhite
        return UIColor { traits in
            let fill = PintivBranding.RGB(primary, traits: traits)
            return needsDarkEdge(fill) ? fill.uiColor : onWhite.resolvedColor(with: traits)
        }
    }
}

/// The button visibility rule, inside pintiv's own UI: a button filled with the accent (Send, Save,
/// Keep it, "Show N pins") keeps an edge where its fill can hardly be told from the surface it sits
/// on (WCAG contrast, compared unrounded), 1.5 pt wide, inside the button's own shape:
/// - on a light surface, the dark ink #040838 when the fill has under 3:1 with it;
/// - on a dark surface (light or dark mode alike, the navy banner too), never the ink, which can't
///   be seen there: white at 40% when the fill has under 1.5:1 with it, else none, so pintiv's own
///   blue looks as it always has.
/// A surface is dark when white has more contrast with it than the ink. No edge otherwise. Each
/// appearance (light, dark, and the surface's base and elevated levels) is decided on its own. Pure
/// math, unit-tested.
enum AccentButtonEdge {
    typealias RGB = StatusChipContrast.RGB
    /// The edge's width, in points.
    static let width: CGFloat = 1.5
    /// On a light surface: the least contrast between the fill and the surface that needs no edge.
    static let minimumContrast: CGFloat = 3
    /// On a dark surface: the same, for the soft white edge.
    static let minimumContrastOnDark: CGFloat = 1.5
    /// The soft white edge's opacity on a dark surface.
    static let whiteEdgeAlpha: CGFloat = 0.4

    /// What edge a button gets.
    enum Edge: Equatable {
        case none
        /// The ink #040838, on a light surface.
        case ink
        /// White at 40%, on a dark surface.
        case softWhite
    }

    /// Whether `surface` is dark: white has more contrast with it than the ink.
    static func isDark(_ surface: RGB) -> Bool {
        let ink = RGB(PinEdge.inkColor, traits: PintivBranding.lightTraits)
        return StatusChipContrast.contrast(.white, surface) > StatusChipContrast.contrast(ink, surface)
    }

    /// The edge for a button in `fill` on `surface`.
    static func edge(fill: RGB, surface: RGB) -> Edge {
        let contrast = StatusChipContrast.contrast(fill, surface)
        if isDark(surface) { return contrast < minimumContrastOnDark ? .softWhite : .none }
        return contrast < minimumContrast ? .ink : .none
    }

    /// Whether a button in `fill` on `surface` gets an edge at all.
    static func needsEdge(fill: RGB, surface: RGB) -> Bool { edge(fill: fill, surface: surface) != .none }

    /// An edge's color (clear for none).
    static func color(of edge: Edge) -> UIColor {
        switch edge {
        case .none: return .clear
        case .ink: return PinEdge.inkColor
        case .softWhite: return UIColor.white.withAlphaComponent(whiteEdgeAlpha)
        }
    }

    /// The edge color for a button in `fill` on `surface` (either may be dynamic), per appearance.
    static func color(fill: UIColor, surface: UIColor) -> UIColor {
        UIColor { traits in color(of: edge(fill: RGB(fill, traits: traits), surface: RGB(surface, traits: traits))) }
    }

    /// The edge's width for `fill` on `surface` resolved for `traits`: `width`, or 0 without one.
    static func width(fill: UIColor, surface: UIColor, traits: UITraitCollection) -> CGFloat {
        needsEdge(fill: RGB(fill, traits: traits), surface: RGB(surface, traits: traits)) ? width : 0
    }

    /// Gives a UIKit button its edge for `fill` on `surface`, as the button's own layer border (so
    /// it follows the button's corner exactly), kept in step with the appearance by an invisible
    /// `AccentEdgeView` inside it (made once, then updated). Call it again with new colors (a fresh
    /// config). Only for buttons that draw no border of their own while filled.
    @discardableResult
    static func attach(to button: UIView, fill: UIColor, surface: UIColor, shown: Bool = true) -> AccentEdgeView {
        let edge = button.subviews.lazy.compactMap { $0 as? AccentEdgeView }.first ?? {
            let view = AccentEdgeView(frame: .zero)
            button.addSubview(view)
            return view
        }()
        edge.set(fill: fill, surface: surface, shown: shown)
        return edge
    }
}

/// Keeps a UIKit button's edge (`AccentButtonEdge`) in step with its appearance: an empty view
/// inside the button that takes no touches and isn't read by VoiceOver; when the appearance changes
/// it paints the button's own layer border, so the edge follows the button's corner exactly.
final class AccentEdgeView: UIView {
    private(set) var fill: UIColor = .clear
    private(set) var surface: UIColor = .clear
    /// False while the button isn't filled with the accent (disabled, say): no edge.
    private(set) var shown = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func set(fill: UIColor, surface: UIColor, shown: Bool = true) {
        self.fill = fill
        self.surface = surface
        self.shown = shown
        applyColors()
    }

    /// Whether the button shows an edge now (for tests).
    var showsEdge: Bool { (superview?.layer.borderWidth ?? 0) > 0 }

    private func applyColors() {
        guard let button = superview else { return }
        let traits = button.traitCollection
        button.layer.borderWidth = shown ? AccentButtonEdge.width(fill: fill, surface: surface, traits: traits) : 0
        button.layer.borderColor = AccentButtonEdge.color(fill: fill, surface: surface).resolvedColor(with: traits).cgColor
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        applyColors()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyColors()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }
}

/// The avatar visibility rule: an avatar's circle in the accent or its tint (`primary`,
/// `primaryContainer`) that can't be told from the card it sits on (under 1.2:1 there, which a white
/// or very pale accent gives, or a near-black one on a black card) takes the neutral surface color
/// (`surfaceContainer`) instead, so the circle still shows; only where the neutral color stands out
/// more than the accent's own (pintiv's own pale tint keeps itself). Decided in each appearance on
/// its own.
enum AvatarCircle {
    typealias RGB = StatusChipContrast.RGB
    /// The least contrast with the card at which the circle still shows.
    static let minimumContrast: CGFloat = 1.2

    /// Whether a circle in `color` vanishes on `card`: strictly under 1.2:1.
    static func vanishes(_ color: RGB, on card: RGB) -> Bool {
        StatusChipContrast.contrast(color, card) < minimumContrast
    }

    /// The circle for `color` on `card`: `color`, or `neutral` where `color` vanishes and `neutral`
    /// has more contrast with the card.
    static func fill(_ color: RGB, on card: RGB, neutral: RGB) -> RGB {
        guard vanishes(color, on: card),
              StatusChipContrast.contrast(neutral, card) > StatusChipContrast.contrast(color, card) else { return color }
        return neutral
    }

    /// The circle's fill for an avatar in `color` (the accent or its tint) on `card`, in `theme`
    /// (dynamic colors, resolved per appearance).
    static func fill(_ color: UIColor, on card: UIColor, theme: PintivTheme) -> UIColor {
        let neutral = theme.surfaceContainer
        return UIColor { traits in
            let own = RGB(color, traits: traits)
            let chosen = fill(own, on: RGB(card, traits: traits), neutral: RGB(neutral, traits: traits))
            return chosen == own ? color.resolvedColor(with: traits) : neutral.resolvedColor(with: traits)
        }
    }
}

extension UIWindow {
    /// pintiv's own windows take the branding's style (`.unspecified` follows the app, as
    /// before) and its accent as their tint (system alerts, menus and text cursors in them). The
    /// root view controller gets the style too, so a host that styles every window can't undo it.
    /// Never called on the app's windows.
    func applyPintivAppearance(_ theme: PintivTheme) {
        let style = theme.interfaceStyle
        // "Match the app" leaves the window's style alone (whatever the app set on it stays), except
        // to undo a style Branding forced earlier (the reused floating button and outbox windows).
        let wasForced: Bool
        if let window = self as? PintivOverlayWindow {
            wasForced = window.pintivForcedStyle != .unspecified
            if style != .unspecified || wasForced { window.pintivForcedStyle = style }
        } else if let window = self as? PintivPassThroughWindow {
            wasForced = window.pintivForcedStyle != .unspecified
            if style != .unspecified || wasForced { window.pintivForcedStyle = style }
        } else {
            wasForced = false
            if style != .unspecified { overrideUserInterfaceStyle = style }
        }
        if style != .unspecified || wasForced { rootViewController?.overrideUserInterfaceStyle = style }
        // The tint colors system text (alert buttons, menus): the accent made readable.
        tintColor = theme.accentText
    }
}
