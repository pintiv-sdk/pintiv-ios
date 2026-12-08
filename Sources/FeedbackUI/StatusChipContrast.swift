import UIKit

// The status chip's text color (the pin's thread): the config's status color on a light wash of
// itself, over the popover's surface. In dark mode some colors read too faintly there (pintiv
// blue on the dark surface), so the text is moved toward white or black, as little as needed,
// until it meets WCAG's 4.5:1 against the wash. Light mode keeps the config's color, as the
// approved chip had it. The wash keeps the config's color. Pure math, unit-tested.

enum StatusChipContrast {
    /// The wash: the status color at this alpha over the surface.
    static let washAlpha: CGFloat = 0.14
    /// WCAG AA for normal text.
    static let minimumContrast: CGFloat = 4.5
    /// How finely the text is moved toward white or black (51 steps at most).
    private static let step: CGFloat = 0.02

    /// An sRGB color, each channel 0–1.
    struct RGB: Equatable {
        var red: CGFloat
        var green: CGFloat
        var blue: CGFloat

        static let white = RGB(red: 1, green: 1, blue: 1)
        static let black = RGB(red: 0, green: 0, blue: 0)

        /// `color` as resolved for `traits` (black when it has no RGB form).
        init(_ color: UIColor, traits: UITraitCollection) {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
                self.init(red: 0, green: 0, blue: 0)
                return
            }
            self.init(red: red, green: green, blue: blue)
        }

        init(red: CGFloat, green: CGFloat, blue: CGFloat) {
            self.red = Self.clamped(red)
            self.green = Self.clamped(green)
            self.blue = Self.clamped(blue)
        }

        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }

        /// Extended sRGB can fall outside 0–1 (and a bad value can be NaN): kept within it.
        private static func clamped(_ value: CGFloat) -> CGFloat {
            guard value.isFinite else { return 0 }
            return min(1, max(0, value))
        }
    }

    /// WCAG relative luminance.
    static func luminance(_ color: RGB) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// WCAG contrast ratio, 1–21.
    static func contrast(_ first: RGB, _ second: RGB) -> CGFloat {
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `top` at `alpha` over `bottom`, as the screen draws it (sRGB source-over).
    static func blend(_ top: RGB, alpha: CGFloat, over bottom: RGB) -> RGB {
        RGB(red: top.red * alpha + bottom.red * (1 - alpha),
            green: top.green * alpha + bottom.green * (1 - alpha),
            blue: top.blue * alpha + bottom.blue * (1 - alpha))
    }

    /// The chip's background: the status color's wash over `surface`.
    static func wash(_ status: RGB, over surface: RGB) -> RGB {
        blend(status, alpha: washAlpha, over: surface)
    }

    /// The text color for a chip of `status` over each of `surfaces` (the popover's surface as it
    /// may resolve): `status` itself when it reads at 4.5:1 on every wash; otherwise `status`
    /// moved toward white or black (whichever reads better), the least that reaches 4.5:1 on all.
    /// White or black at worst, when even that falls short (a host surface of mid gray).
    static func textColor(for status: RGB, surfaces: [RGB]) -> RGB {
        readable(status, on: surfaces.map { wash(status, over: $0) })
    }

    /// `text` itself when it reads at 4.5:1 on every one of `backgrounds`; otherwise `text` moved
    /// toward white or black (whichever reads better), the least that reaches 4.5:1 on all.
    static func readable(_ text: RGB, on backgrounds: [RGB]) -> RGB {
        guard !backgrounds.isEmpty else { return text }
        func lowestContrast(_ color: RGB) -> CGFloat { backgrounds.map { contrast(color, $0) }.min() ?? 0 }
        if lowestContrast(text) >= minimumContrast { return text }
        let target = lowestContrast(.white) >= lowestContrast(.black) ? RGB.white : RGB.black
        var amount: CGFloat = step
        while amount < 1 {
            let moved = blend(target, alpha: amount, over: text)
            if lowestContrast(moved) >= minimumContrast { return moved }
            amount += step
        }
        return target
    }

    /// The text color for a chip of `status` on `surface`, in `style`: in dark mode, the surface
    /// resolved at both of the system's levels (base and elevated), since the popover's may be
    /// either. In light mode, `status` itself, unchanged (only dark mode was to be fixed).
    static func textColor(status: UIColor, surface: UIColor, style: UIUserInterfaceStyle) -> UIColor {
        guard style == .dark else { return status }
        let (base, surfaces) = darkSurfaces(surface)
        return textColor(for: RGB(status, traits: base), surfaces: surfaces).uiColor
    }

    /// `text` drawn straight on `surface` (no wash), in `style`: a link in the brand color, such
    /// as "Review" and "Remove" under the thumbnail. In dark mode, moved toward white as little as
    /// needed to read at 4.5:1 on the surface at both levels; in light mode, `text` unchanged.
    static func linkColor(_ text: UIColor, surface: UIColor, style: UIUserInterfaceStyle) -> UIColor {
        guard style == .dark else { return text }
        let (base, surfaces) = darkSurfaces(surface)
        return readable(RGB(text, traits: base), on: surfaces).uiColor
    }

    /// The dark base traits, and `surface` resolved at the system's base and elevated levels.
    private static func darkSurfaces(_ surface: UIColor) -> (UITraitCollection, [RGB]) {
        let base = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                  UITraitCollection(userInterfaceLevel: .base)])
        let elevated = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                      UITraitCollection(userInterfaceLevel: .elevated)])
        return (base, [RGB(surface, traits: base), RGB(surface, traits: elevated)])
    }
}
