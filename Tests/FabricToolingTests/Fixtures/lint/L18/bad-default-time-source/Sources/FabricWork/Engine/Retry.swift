/// Retries a failed attempt after a pause.
package struct Retry {
    /// The pause runs on `time`.
    package init(time: TimeSource = .system) {}
}
