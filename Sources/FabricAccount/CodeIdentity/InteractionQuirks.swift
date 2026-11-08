/// Clients whose declared capabilities are known not to match what they do (agent access 7.4). Selects only the
/// interaction route; grants nothing.
package enum InteractionQuirks {
    /// Identities that declare elicitation without rendering it (Claude Desktop and Cowork today): they get the
    /// two-call token fallback.
    package static let ignoresElicitation: Set<String> = ["com.anthropic.claudefordesktop"]

    /// Identities that open custom-scheme (`x-fabric-open:`) URL elicitations. Empty until probe AA-P17 passes for a
    /// client; the fixture composition adds the kit's test identity (agent access 7.4).
    package static let opensCustomSchemeURLs: Set<String> = []

    /// Whether the measured client renders elicitation it declares.
    package static func rendersElicitation(_ code: ClientCode) -> Bool {
        switch code {
        case .signed(_, let identifier), .platform(let identifier): !ignoresElicitation.contains(identifier.rawValue)
        case .unstable: true
        }
    }

    /// Whether the measured client may be sent a custom-scheme URL, given extra identities a test composition adds.
    package static func opensCustomSchemeURL(_ code: ClientCode, adding extra: Set<String> = []) -> Bool {
        switch code {
        case .signed(_, let identifier), .platform(let identifier):
            opensCustomSchemeURLs.union(extra).contains(identifier.rawValue)
        case .unstable:
            false
        }
    }
}
