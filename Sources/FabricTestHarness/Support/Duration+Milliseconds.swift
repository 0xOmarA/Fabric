/// Conversions of a duration to the plain numbers the JSON-line protocols and URL sessions take.
extension Duration {
    /// The duration in whole milliseconds, truncated toward zero; negative durations stay negative (clock
    /// skew profiles shift timestamps backwards).
    var wholeMilliseconds: Int {
        let parts = components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    /// The duration in fractional seconds.
    var fractionalSeconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
