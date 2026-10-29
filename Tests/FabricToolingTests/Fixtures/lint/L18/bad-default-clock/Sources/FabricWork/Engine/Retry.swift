/// Retries a failed attempt after a pause.
package struct Retry {
    /// The pause runs on `clock`.
    package init(clock: any Clock<Duration> = ContinuousClock()) {}
}
