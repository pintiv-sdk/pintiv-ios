import Foundation
import os

/// `configure`'s check of the key against the build: a Release build given a sandbox key
/// (`pk_test_…`) sends its feedback to the project's test data, which is easy to miss before an
/// App Store release. It logs one warning per launch, never the key. Debug builds are where a
/// sandbox key belongs: nothing is logged there.
enum ProjectKeyCheck {
    /// The sandbox (test mode) publishable key's prefix.
    static let sandboxPrefix = "pk_test_"

    /// Whether `key` (already trimmed) is a sandbox key running in a Release build: the case
    /// that warns. Pure, for the tests.
    static func shouldWarn(key: String, isDebugBuild: Bool) -> Bool {
        !isDebugBuild && key.hasPrefix(sandboxPrefix)
    }

    /// Logs the warning, once per launch, when `shouldWarn` holds for this build. A string
    /// comparison and, at most once, one log line: cheap at launch on any thread.
    static func warnIfSandboxKeyInRelease(_ key: String) {
        #if DEBUG
        checkedKeys.record(key)
        #endif
        guard shouldWarn(key: key, isDebugBuild: isDebugBuild), warned.claim() else { return }
        logger.warning("""
            pintiv: this Release build is configured with a sandbox key (pk_test_…), so its \
            feedback goes to the project's test data. Use the project's live key in App Store builds.
            """)
    }

    /// Whether the SDK was compiled with `DEBUG` (the app's Debug configuration).
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Logged at most once per launch. For tests: how many times it logged.
    static var warningsLoggedForTests: Int { warned.count }

    #if DEBUG
    /// For tests (Debug builds only): the last key `configure` had checked.
    static var lastCheckedKeyForTests: String? { checkedKeys.last }
    private static let checkedKeys = LastKey()

    private final class LastKey: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var last: String? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func record(_ key: String) {
            lock.lock()
            value = key
            lock.unlock()
        }
    }
    #endif

    private static let warned = Once()
    private static let logger = Logger(subsystem: "pintiv", category: "configure")

    /// A thread-safe "first time only" flag.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = 0

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return claimed
        }

        /// True the first time only.
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard claimed == 0 else { return false }
            claimed += 1
            return true
        }
    }
}
