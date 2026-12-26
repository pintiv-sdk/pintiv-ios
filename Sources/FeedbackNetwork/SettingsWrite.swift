import Foundation

/// Writing to the app's user defaults with no pintiv lock held.
///
/// A write to `UserDefaults` posts `UserDefaults.didChangeNotification` on the writing thread,
/// during the write, so an app's observer runs inside it. Such an observer may call back into
/// pintiv (`reset()`, `open()`, the floating button): if pintiv held one of its locks while
/// writing, that call would wait for the lock its own thread holds, forever. So every store
/// changes its memory copy under its lock, releases it, and then writes what memory says.
package enum PintivSettingsWrite {
    /// How many times a write is repeated when memory changed while it was written.
    static let maxRounds = 8

    /// Writes `current()` (read under the store's lock, which `current` takes and releases) with
    /// `write`, no lock held. When memory changed while it was written (another thread saved a
    /// newer value, whose own write may have landed first), the newer value is written again, so
    /// what is stored ends up as what memory holds.
    package static func settle<T: Equatable>(_ current: () -> T, write: (T) -> Void) {
        var value = current()
        for _ in 0..<maxRounds {
            write(value)
            let now = current()
            if now == value { return }
            value = now
        }
    }
}
