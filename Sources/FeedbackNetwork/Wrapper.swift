import Foundation

/// The SDK that wraps this one, when an app reaches pintiv through one (React Native, Flutter,
/// Capacitor, Kotlin Multiplatform; the API's "Wrappers"). Set once by
/// the wrapper's native module (`Pintiv.identifyWrapper`, an SPI, never public API); nil in a native
/// app, whose requests stay exactly as they were.
///
/// With a wrapper, every request names it first in the `User-Agent`, then this SDK
/// (`pintiv-react-native/0.1.0 pintiv-ios/0.4.0`), and the install report's requests (the config and
/// the events batches) say the same in headers: `X-Pintiv-Platform` the wrapper's key,
/// `X-Pintiv-Sdk-Version` its version, `X-Pintiv-Native-Sdk-Version` this SDK's and `X-Pintiv-Os`
/// `ios`. A submission's `meta.platform` stays `ios` (the OS it ran on) and its `meta.sdkVersion` is
/// the wrapper's version, as the spec's `SubmissionMeta` says.
package struct PintivWrapper: Sendable, Equatable {
    /// The spec's wrapper keys and their `User-Agent` products.
    package static let products: [String: String] = [
        "react_native": "pintiv-react-native",
        "flutter": "pintiv-flutter",
        "capacitor": "pintiv-capacitor",
        "kmp": "pintiv-kmp",
    ]
    /// The longest version taken (semantic versions are far shorter).
    package static let maxVersionLength = 32

    /// The spec's key (`react_native`, …).
    package let platform: String
    /// The wrapper's own version (`0.1.0`).
    package let version: String

    /// Nil unless `platform` is one of the spec's keys and `version` is a version the events route
    /// takes (the spec's `SdkEventsVersion`: up to four dotted numbers of 1 to 4 digits, then an
    /// optional `-` or `+` suffix of `A-Z a-z 0-9 . -`), 32 characters at most, as the Android SDK's
    /// `PintivWrapper.of` has it. So a header never carries a space, a control character or
    /// non-ASCII text, and no events batch is refused (`400`) for its version.
    package init?(platform: String, version: String) {
        guard PintivWrapper.products[platform] != nil, PintivWrapper.isValidVersion(version) else { return nil }
        self.platform = platform
        self.version = version
    }

    /// The events endpoint's version format: the spec's `SdkEventsVersion` pattern (a contract test checks both agree).
    package static let versionPattern = #"^[0-9]{1,4}(\.[0-9]{1,4}){0,3}([-+][A-Za-z0-9.-]{1,32})?$"#

    /// `versionPattern`, made once. Nil only if it didn't compile, and then no version is taken.
    private static let versionRegex: NSRegularExpression? = try? NSRegularExpression(pattern: versionPattern)

    /// Whether `value` is 1 to 32 characters and the whole of it matches `versionPattern` (a final
    /// line break never passes, as ICU's `$` would let it).
    package static func isValidVersion(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxVersionLength,
              scalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }),
              let regex = versionRegex else { return false }
        let whole = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: [.anchored], range: whole) else { return false }
        return match.range == whole
    }

    /// `pintiv-react-native/0.1.0 pintiv-ios/0.4.0`.
    package func userAgent(nativeVersion: String = PintivSDKInfo.version) -> String {
        "\(PintivWrapper.products[platform] ?? "pintiv")/\(version) \(PintivWrapper.nativeProduct)/\(nativeVersion)"
    }

    /// This SDK's `User-Agent` product.
    package static let nativeProduct = "pintiv-ios"
    package static let userAgentHeader = "User-Agent"

    // MARK: The app's wrapper

    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var wrapper: PintivWrapper?
    }

    private static let store = Store()

    /// The wrapper this app runs under, or nil (a native app). Safe from any thread.
    package static var current: PintivWrapper? {
        store.lock.pintivLocked { store.wrapper }
    }

    /// Sets (or, with nil, clears) the app's wrapper. Safe from any thread.
    package static func setCurrent(_ wrapper: PintivWrapper?) {
        store.lock.pintivLocked { store.wrapper = wrapper }
    }
}
