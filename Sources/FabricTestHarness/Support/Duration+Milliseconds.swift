/// Conversions of a duration to the plain numbers the JSON-line protocols and URL sessions take.
extension Duration {
    /// The duration in whole milliseconds, truncated toward zero; negative durations stay negative (clock
    /// skew profiles shift timestamps backwards).
    ///
    /// Durations beyond what an `Int` of milliseconds holds, such as a `.seconds(.max)` hold that means
    /// "forever", saturate to `Int.max` or `Int.min` instead of trapping on overflow.
    var wholeMilliseconds: Int {
        let parts = components
        let seconds = Int(clamping: parts.seconds)
        let fraction = Int(parts.attoseconds / 1_000_000_000_000_000)
        let saturated = seconds < 0 ? Int.min : Int.max
        let scaled = seconds.multipliedReportingOverflow(by: 1000)
        guard !scaled.overflow else {
            return saturated
        }
        let total = scaled.partialValue.addingReportingOverflow(fraction)
        return total.overflow ? saturated : total.partialValue
    }

    /// The duration in fractional seconds.
    var fractionalSeconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
