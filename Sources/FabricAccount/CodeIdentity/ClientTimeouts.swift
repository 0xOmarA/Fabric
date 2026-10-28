/// How long a `wait_for_events` call may wait for a measured client (agent access 8.5): Claude Code moves a call
/// running past two minutes to the background, so its row stays under that until probe AA-P9 says otherwise.
package enum ClientTimeouts {
    /// The longest wait for a client, in seconds.
    package static func longestWait(for code: ClientCode) -> Int {
        switch code {
        case .signed(_, let identifier), .platform(let identifier):
            ClientHostKinds.known[identifier.rawValue]?.kind == .commandLineAgent ? 110 : 55
        case .unstable:
            55
        }
    }
}
