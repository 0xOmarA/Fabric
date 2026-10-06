/// Polls `condition` every 5 ms until it returns a value, failing with `RigFailure.timedOut` after `timeout`.
///
/// The call tests wait on real signals (a peer's answer, a session phase, a decoded frame); this only bounds how
/// long a broken behaviour may keep a test waiting.
func eventually<T>(
    _ what: String, timeout: Duration, _ condition: () async throws -> T?
) async throws -> T {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while true {
        if let value = try await condition() {
            return value
        }
        guard clock.now < deadline else {
            throw RigFailure.timedOut(what)
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Why a call-test rig step failed.
enum RigFailure: Error, CustomStringConvertible {
    /// A condition did not hold in time.
    case timedOut(String)
    /// The call peer exited with this status.
    case peerExited(Int32)
    /// The call peer answered a command with an error.
    case peerRefused(String, String)
    /// An identifier or a peer line did not have the expected shape.
    case malformed(String)

    /// A readable description for test failures.
    var description: String {
        switch self {
        case .timedOut(let what): "timed out waiting for \(what)"
        case .peerExited(let status): "the call peer exited with status \(status)"
        case .peerRefused(let command, let error): "the call peer refused \(command): \(error)"
        case .malformed(let what): "malformed \(what)"
        }
    }
}
