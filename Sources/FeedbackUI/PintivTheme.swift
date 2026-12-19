import SwiftUI
import UIKit

/// The colors of pintiv's UI. The defaults come from the design's "pintiv SDK theme" variables
/// (light values from the design; the dark values keep the same roles readable in Dark Mode).
/// pintiv uses the system font, so text follows the app's Dynamic Type setting.
public struct PintivTheme: @unchecked Sendable {
    /// The brand color: the pin, the floating button, the main buttons and links.
    public var primary: UIColor
    /// Text and icons drawn on `primary`.
    public var onPrimary: UIColor
    /// The sheet and the overlay's buttons.
    public var surface: UIColor
    /// Text and icons drawn on `surface`.
    public var onSurface: UIColor
    /// How much the frozen screenshot is dimmed in feedback mode, from 0 (not at all) to 1 (black),
    /// when the project's settings give no tint (with one, a light pintiv tint shows instead).
    public var screenshotDim: CGFloat
    /// Tonal buttons, the selected chip and the success badge ("No screenshot", "Sending…").
    public var primaryContainer: UIColor
    /// Text and icons drawn on `primaryContainer`.
    public var onPrimaryContainer: UIColor
    /// Secondary text: hints, the footer, unselected chips.
    public var onSurfaceVariant: UIColor
    /// Text field borders.
    public var outline: UIColor
    /// Thin borders: chips, the thumbnail, outlined buttons, dividers.
    public var outlineVariant: UIColor
    /// Raised rows on the sheet ("Get updates on this").
    public var surfaceContainer: UIColor
    /// The hint pill in feedback mode ("Tap anywhere to leave feedback").
    public var inverseSurface: UIColor
    /// Text drawn on `inverseSurface`.
    public var onInverseSurface: UIColor
    /// The error banner's background.
    public var errorContainer: UIColor
    /// The error banner's text and icon.
    public var onErrorContainer: UIColor

    // Set from the project's Branding settings (the config's `branding`) when feedback
    // opens, never by the app. Nil or `.unspecified`: pintiv's own behavior, as before.

    /// The style pintiv's own windows take (`branding.theme`): `.light`, `.dark`, or
    /// `.unspecified` to follow the app.
    var interfaceStyle: UIUserInterfaceStyle = .unspecified
    /// The accent as text on `surface`, readable (WCAG 4.5:1) in each style that has a Branding
    /// accent; the app's accent in a style without one.
    var accentOnSurface: UIColor?
    /// `brandText` with Branding colors (the readable accent in a style with one; pintiv's own
    /// tones in a style without).
    var brandOnSurface: UIColor?
    /// The selected drawing tool's icon on the accent with Branding colors: `onPrimary` in a style
    /// with an accent, clear (the icon keeps its own colors) in a style without.
    var selectedIconOnAccent: UIColor?
    /// The accent as text on `inverseSurface` (the tips' action), readable in each style.
    var accentOnInverse: UIColor?
    /// The accent as text on white (the number of someone else's pin, whose disc is white).
    var accentOnWhite: UIColor?

    public init(primary: UIColor = PintivTheme.defaultPrimary,
                onPrimary: UIColor = .white,
                surface: UIColor = .systemBackground,
                onSurface: UIColor = PintivTheme.dynamic(light: 0x040838, dark: 0xE6E8F0),
                screenshotDim: CGFloat = 0.32,
                primaryContainer: UIColor = PintivTheme.dynamic(light: 0xEEEBFF, dark: 0x2A2370),
                onPrimaryContainer: UIColor = PintivTheme.dynamic(light: 0x1C00D6, dark: 0xD9D2FF),
                onSurfaceVariant: UIColor = PintivTheme.dynamic(light: 0x5A6079, dark: 0xB4B8CC),
                outline: UIColor = PintivTheme.dynamic(light: 0x8A8FA8, dark: 0x8A8FA8),
                outlineVariant: UIColor = PintivTheme.dynamic(light: 0xE6E8F0, dark: 0x3A3E52),
                surfaceContainer: UIColor = PintivTheme.dynamic(light: 0xF6F7FB, dark: 0x22242E),
                inverseSurface: UIColor = PintivTheme.dynamic(light: 0x070A2B, dark: 0xE6E8F0),
                onInverseSurface: UIColor = PintivTheme.dynamic(light: 0xF6F7FB, dark: 0x070A2B),
                errorContainer: UIColor = PintivTheme.dynamic(light: 0xF9DEDC, dark: 0x5C1A19),
                onErrorContainer: UIColor = PintivTheme.dynamic(light: 0x852221, dark: 0xF9DEDC)) {
        self.primary = primary
        self.onPrimary = onPrimary
        self.surface = surface
        self.onSurface = onSurface
        self.screenshotDim = screenshotDim
        self.primaryContainer = primaryContainer
        self.onPrimaryContainer = onPrimaryContainer
        self.onSurfaceVariant = onSurfaceVariant
        self.outline = outline
        self.outlineVariant = outlineVariant
        self.surfaceContainer = surfaceContainer
        self.inverseSurface = inverseSurface
        self.onInverseSurface = onInverseSurface
        self.errorContainer = errorContainer
        self.onErrorContainer = onErrorContainer
    }

    /// #2504FD.
    public static let defaultPrimary = UIColor(red: 0x25 / 255.0, green: 0x04 / 255.0, blue: 0xFD / 255.0, alpha: 1)

    /// The design's defaults.
    public static let `default` = PintivTheme()

    /// A color with a light and a dark value, as 0xRRGGBB.
    public static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        let lightColor = rgb(light)
        let darkColor = rgb(dark)
        return UIColor { traits in traits.userInterfaceStyle == .dark ? darkColor : lightColor }
    }

    static func rgb(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// pintiv blue as text on `surface` or `primaryContainer` (My feedback's summary line and
    /// Fixed chip): `primary` in light mode, `onPrimaryContainer` (readable on the dark surface)
    /// in dark mode.
    var brandText: UIColor {
        if let brandOnSurface { return brandOnSurface }
        let primary = primary, readable = onPrimaryContainer
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? readable.resolvedColor(with: traits) : primary.resolvedColor(with: traits)
        }
    }

    /// The tips' action on their `inverseSurface` bubble: #BCBFFF on the dark bubble, pintiv blue
    /// on dark mode's light bubble; the brand's accent, made readable, with Branding colors.
    var tipAction: UIColor {
        accentOnInverse ?? PintivTheme.dynamic(light: 0xBCBFFF, dark: 0x2504FD)
    }

    /// The accent as text or an icon on `surface` (text buttons, a focused field's label): the
    /// accent itself without Branding colors (as before); with them, made readable.
    var accentText: UIColor { accentOnSurface ?? primary }

    /// The selected drawing tool's icon color with Branding colors (clear in a style without an
    /// accent); nil without Branding colors (pintiv's own drawing, as before).
    var brandedOnPrimary: UIColor? { selectedIconOnAccent }

    /// The number on someone else's pin (a white disc with an accent ring).
    var pinNumberOnWhite: UIColor { accentOnWhite ?? primary }

    /// The avatar of someone the app identified (their initial): the design's warm disc, apart
    /// from the accent the caller and the team use. Not branded.
    var identifiedAvatar: UIColor { PintivTheme.dynamic(light: 0xFDE2C8, dark: 0x5C3A1A) }
    /// The initial on `identifiedAvatar`.
    var onIdentifiedAvatar: UIColor { PintivTheme.dynamic(light: 0x040838, dark: 0xFDE2C8) }

    /// `screenshotDim`, kept within 0...0.8 so the screenshot always stays visible.
    var clampedDim: CGFloat {
        guard screenshotDim.isFinite else { return 0.32 }
        return min(0.8, max(0, screenshotDim))
    }
}

extension View {
    /// A SwiftUI text field's cursor (and selection) in the field's own text color, `onSurface`,
    /// in light and dark with any accent, as the web SDK's `caret-color: currentColor`; never the
    /// window's tint (the accent), which can all but vanish on the surface. `accentColor` too: iOS 15
    /// colors a `TextField`'s cursor from it, later versions from `tint`. Every text field pintiv
    /// draws takes its field's text color as its cursor (the UIKit ones as `tintColor`), and
    /// `CaretColorTests` fails for one that doesn't.
    func pintivCaret(_ theme: PintivTheme) -> some View {
        let color = Color(theme.onSurface)
        return accentColor(color).tint(color)
    }
}
