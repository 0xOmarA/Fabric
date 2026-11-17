import FabricTestTime

/// Time moved in short steps, each followed by a settle with the server.
///
/// The test clock does not wait for a request on the wire: it counts a request's wait for its answer as a wait, so one
/// long `time.advance` that wakes a retry also passes that request's 30 s first-byte deadline before the request has
/// left the machine, and the retry fails as a timed-out connection the app never meets. A step under 30 s with a
/// settle after it lets every request started in the step reach the proxy and be answered (or parked by a rule) first.
extension EncryptionScenario {
    /// The longest step: under the 30 s first-byte deadline of a standard request.
    static let longestStep = Duration.seconds(20)

    /// Moves `time` forward by `duration` in steps of at most `step`, settling after each.
    func advance(by duration: Duration, inStepsOf step: Duration = longestStep) async throws {
        var left = duration
        while left > .zero {
            let next = min(step, left)
            await time.advance(by: next)
            try await settle()
            left -= next
        }
    }
}
