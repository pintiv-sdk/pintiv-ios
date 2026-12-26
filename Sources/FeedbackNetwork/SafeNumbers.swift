import Foundation

/// Whole numbers from floating-point values that may not be numbers.
///
/// `Int(_:)` and `UInt64(_:)` of a `Double`, `Float` or `CGFloat` stop the app when the value is
/// NaN, infinite or out of the integer's range. Values from layout, a view's alpha, an image's
/// size or a computed duration can be any of those (a division by zero, a view not laid out yet),
/// so pintiv converts them here: never a crash, a fallback instead.
package enum PintivNumber {
    /// `value` rounded by `rule` and clamped to `range`; `fallback` when it is NaN or infinite.
    package static func int<F: BinaryFloatingPoint>(_ value: F, rounding rule: FloatingPointRoundingRule = .towardZero,
                                                    in range: ClosedRange<Int> = Int.min...Int.max,
                                                    fallback: Int = 0) -> Int {
        guard value.isFinite else { return min(max(fallback, range.lowerBound), range.upperBound) }
        let rounded = Double(value.rounded(rule))
        // Compared as doubles: `Double(Int.max)` rounds up to 2^63, which `Int` can't hold, so
        // anything at or past a bound is the bound.
        if rounded <= Double(range.lowerBound) { return range.lowerBound }
        if rounded >= Double(range.upperBound) { return range.upperBound }
        return Int(rounded)
    }

    /// `seconds` as nanoseconds for `Task.sleep`: 0 for NaN, a negative or no wait; at most
    /// `maxSeconds` (30 days by default, so an infinite wait still ends).
    package static func nanoseconds(_ seconds: Double, maxSeconds: Double = 2_592_000) -> UInt64 {
        guard !seconds.isNaN, seconds > 0 else { return 0 }
        let capped = min(seconds, max(0, maxSeconds.isFinite ? maxSeconds : 2_592_000))
        return UInt64(int(capped * 1_000_000_000, rounding: .toNearestOrAwayFromZero, in: 0...Int.max))
    }

    /// A layer's or view's opacity (`alpha`) as a fraction in 0...1: 0 for NaN, 1 for anything
    /// over 1 (infinity too).
    package static func unitFraction<F: BinaryFloatingPoint>(_ value: F) -> F {
        guard !value.isNaN else { return 0 }
        return min(1, max(0, value))
    }
}
