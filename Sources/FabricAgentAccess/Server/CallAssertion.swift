internal import FabricSync
internal import Synchronization

/// Step 12's activity assertion of one call (agent access 5.9 step 12, 12.2): held while the body runs and let go while
/// a query body waits (`read_messages` following its history fill, 6.4), so App Nap returns during a wait as it does
/// while a command's follow-up waits.
///
/// ```swift
/// invocation.assertion.begin(invocation.services.activity)
/// defer { invocation.assertion.end() }
/// let ended = try await assertion.outside { try await gateway.follow(started) }
/// ```
final class CallAssertion: Sendable {
    /// The process's assertions while the call holds one, and the one it holds now.
    private let state = Mutex<(assertions: (any ActivityAssertions)?, held: (any HeldActivity)?)>((nil, nil))

    /// A call holding no assertion yet.
    init() {}

    /// Begins the call's assertion through `assertions`.
    func begin(_ assertions: any ActivityAssertions) {
        let held = assertions.begin(.agentAccessCall)
        let previous = state.withLock { state in
            defer {
                state = (assertions, held)
            }
            return state.held
        }
        previous?.end()
    }

    /// Ends the call's assertion; a wait that ends after this begins none again.
    func end() {
        let held = state.withLock { state in
            defer {
                state = (nil, nil)
            }
            return state.held
        }
        held?.end()
    }

    /// Runs `wait` with the call's assertion let go, and begins it again afterwards when the call still holds one.
    func outside<Result: Sendable>(_ wait: () async throws(ToolError) -> Result) async throws(ToolError) -> Result {
        let held = state.withLock { state in
            defer {
                state.held = nil
            }
            return state.held
        }
        held?.end()
        defer {
            resume()
        }
        return try await wait()
    }

    /// Begins the assertion again after a wait, when the call has not ended meanwhile.
    private func resume() {
        guard let assertions = state.withLock({ $0.held == nil ? $0.assertions : nil }) else {
            return
        }
        let held = assertions.begin(.agentAccessCall)
        let stale = state.withLock { state -> (any HeldActivity)? in
            guard state.assertions != nil, state.held == nil else {
                return held
            }
            state.held = held
            return nil
        }
        stale?.end()
    }
}
