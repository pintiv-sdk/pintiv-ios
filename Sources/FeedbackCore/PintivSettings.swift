import Foundation
import os

/// SDK-wide settings. Reading and writing are thread-safe and cheap: nothing here does work at
/// app launch beyond storing a value.
package enum PintivSettings {
    private static let lock = OSAllocatedUnfairLockShim()
    private static var _isCaptureEnabled = true

    /// The remote-off flag. When false, capture returns `.unavailable(.disabled)` without
    /// touching any window, and the feedback flow continues text-only.
    /// A plain setting for now; later it will be fed from the project's remote config.
    package static var isCaptureEnabled: Bool {
        get { lock.withLock { _isCaptureEnabled } }
        set { lock.withLock { _isCaptureEnabled = newValue } }
    }
}

/// A minimal unfair lock usable on iOS 15 (OSAllocatedUnfairLock needs iOS 16).
final class OSAllocatedUnfairLockShim: @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>

    init() {
        pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(pointer)
        defer { os_unfair_lock_unlock(pointer) }
        return body()
    }
}

/// Debug-only logging: IDs and counts, never image content or user data. Compiled out of Release.
enum PintivLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "pintiv", category: "capture")
    #endif

    static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        logger.debug("\(text, privacy: .public)")
        #endif
    }
}
