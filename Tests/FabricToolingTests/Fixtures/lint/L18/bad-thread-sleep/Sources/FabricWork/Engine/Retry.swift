/// Retries a failed attempt after a pause.
package struct Retry {
    /// Backs off.
    package func backOff() {
        Thread.sleep(forTimeInterval: 0.05)
    }
}
