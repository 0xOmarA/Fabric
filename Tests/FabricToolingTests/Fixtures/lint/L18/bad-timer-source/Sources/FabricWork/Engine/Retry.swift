/// Retries a failed attempt after a pause.
package struct Retry {
    /// Ticks.
    package func tick(on queue: DispatchQueue) {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.resume()
    }
}
