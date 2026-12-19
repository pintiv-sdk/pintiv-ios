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

    /// Nil unless `platform` is one of the spec's keys and `version` is 1 to 32 of `A-Z a-z 0-9 . + -`
    /// (so a header never carries a space, a control character or non-ASCII text).
    package init?(platform: String, version: String) {
        guard PintivWrapper.products[platform] != nil, PintivWrapper.isValidVersion(version) else { return nil }
        self.platform = platform
        self.version = version
    }

    package static func isValidVersion(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxVersionLength else { return false }
        return scalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "." || scalar == "+" || scalar == "-"
        }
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
