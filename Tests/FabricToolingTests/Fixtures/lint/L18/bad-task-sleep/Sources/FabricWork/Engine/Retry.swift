/// Retries a failed attempt after a pause.
package struct Retry {
    /// Pauses.
    package func pause() async throws {
        try await Task.sleep(for: .seconds(1))
    }
}
