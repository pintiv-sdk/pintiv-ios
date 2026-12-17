import UIKit

/// What capture hides (the API's `ScreenshotHiding`: App settings › Privacy › Hide in screenshots
/// in pintiv's dashboard). Package-only: pintiv's feedback flow sets it from the project's config;
/// every other caller (the capture bench) gets `standard`.
package enum ScreenshotHiding: String, Sendable, CaseIterable {
    /// The default: sensitive inputs (see `SensitiveInput`), the views the app marks private
    /// (`pintivMasked`, `.pintivMask()`), and web views unless the app opted them out.
    case standard
    /// Sensitive inputs and web views (unless opted out) only: the app's own marks are ignored.
    case secureFieldsOnly = "secure_fields_only"
    /// Nothing is hidden by pintiv but passwords and one-time codes
    /// (`SensitiveInput.isAlwaysHidden`), which are hidden at every level.
    case none

    /// The level for a value the API sent: anything missing or unknown is `standard`.
    package init(serverValue: Any?) {
        self = (serverValue as? String).flatMap(ScreenshotHiding.init(rawValue:)) ?? .standard
    }
}

/// Inputs pintiv hides at `standard` and `secureFieldsOnly`: secure text entry, and any text input
/// whose `textContentType` is a password, a one-time code or a payment card's, such as a password
/// field with its "show password" toggle on. At every level, `none` included, it hides the
/// password and one-time-code ones (`isAlwaysHidden`). Main thread only (it reads UIKit views).
@MainActor
package enum SensitiveInput {
    /// The `UITextContentType` raw values pintiv hides: `.password`, `.newPassword`,
    /// `.oneTimeCode`, `.creditCardNumber`, and the other card types (iOS 17's
    /// `.creditCardSecurityCode`, `.creditCardExpiration…`, `.creditCardType` and the cardholder's
    /// name). Compared as strings, so an app on iOS 15 or 16 that sets the newer ones is covered too.
    package static let contentTypes: Set<String> = alwaysHiddenContentTypes.union([
        "cc-number", "cc-csc", "cc-exp", "cc-exp-month", "cc-exp-year", "cc-type",
        "cc-name", "cc-given-name", "cc-additional-name", "cc-family-name",
    ])

    /// The ones hidden at every level, `none` included: `.password`, `.newPassword` and
    /// `.oneTimeCode`.
    package static let alwaysHiddenContentTypes: Set<String> = ["password", "new-password", "one-time-code"]

    /// Whether `view` is a text input pintiv hides at `standard` and `secureFieldsOnly`.
    package static func isSensitive(_ view: UIView) -> Bool {
        matches(view, contentTypes: contentTypes)
    }

    /// Whether `view` is a text input pintiv hides at every level, `none` included: secure text
    /// entry, or a password or one-time-code `textContentType`. The same detection as
    /// `isSensitive`, without the card types.
    package static func isAlwaysHidden(_ view: UIView) -> Bool {
        matches(view, contentTypes: alwaysHiddenContentTypes)
    }

    /// Secure text entry, or a `textContentType` in `contentTypes`.
    private static func matches(_ view: UIView, contentTypes: Set<String>) -> Bool {
        guard let traits = view as? UITextInputTraits else { return false }
        if traits.isSecureTextEntry == true { return true }
        guard let type = traits.textContentType.flatMap({ $0 }) else { return false }
        return contentTypes.contains(type.rawValue)
    }
}
