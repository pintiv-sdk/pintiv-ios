import FeedbackNetwork
import SwiftUI
import UIKit

// "Powered by pintiv" (§11): a small footer at the bottom of the chooser, the comment sheet and
// My feedback, shown when the config's `branding.poweredBy` is true or absent. Tapping it opens
// pintiv's site in Safari with fixed UTM values only: nothing identifying the app or the person.
// Never shown in pin mode, threads, filters, the screenshot prompt or a screenshot (the sheets it
// sits on live in windows excluded from capture).

enum PoweredBy {
    /// The only URL the footer opens. Fixed: no app, project, install or person in it.
    static let url = URL(string: "https://pintiv.com/?utm_source=powered_by&utm_medium=sdk")

    /// Whether the footer shows under `setup` (the config's `branding.poweredBy`; true without one).
    static func isShown(_ setup: FeaturesSetup?) -> Bool {
        setup?.poweredBy ?? true
    }

    /// Opens the site in Safari and counts the tap. Main thread (a tap); never throws.
    @MainActor
    static func open(using opener: @MainActor (URL) -> Void = { UIApplication.shared.open($0, options: [:], completionHandler: nil) }) {
        guard let url else { return }
        PintivStore.shared.emit(.poweredByTapped)
        opener(url)
    }
}

/// The footer: "Powered by" and pintiv's logo (the pin and the word), centered, one tap target.
struct PoweredByFooter: View {
    let theme: PintivTheme
    var onTap: @MainActor () -> Void = { PoweredBy.open() }

    var body: some View {
        Button(action: { onTap() }) {
            HStack(spacing: 4) {
                Text(PoweredByStrings.poweredBy)
                    .font(.caption)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                HStack(spacing: 2) {
                    PoweredByPinGlyph()
                        .fill(Color(theme.primary), style: FillStyle(eoFill: true))
                        .frame(width: 11, height: 13)
                    Text(verbatim: "pintiv")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundColor(Color(theme.onSurface))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PoweredByStrings.accessibilityLabel)
        .accessibilityHint(PoweredByStrings.accessibilityHint)
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("pintiv.poweredBy")
    }
}

/// pintiv's pin, as the logo's mark.
struct PoweredByPinGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        Path(PintivPinPath.path(in: rect))
    }
}

enum PoweredByStrings {
    static let poweredBy = "Powered by"
    static let accessibilityLabel = "Powered by pintiv"
    static let accessibilityHint = "Opens pintiv's website in Safari."
}
