/// Retries a failed attempt after a pause.
package struct Retry {
    /// When the attempt started.
    package let started = ContinuousClock.now
}
