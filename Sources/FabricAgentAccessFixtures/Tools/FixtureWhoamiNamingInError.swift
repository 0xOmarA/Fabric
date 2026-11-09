internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricMCP

/// `fixture_whoami` with AA-G17's seeded fault (agent access 4.9, 17.5): listed exactly as `FixtureWhoami` and running
/// its body, it answers a display name it read from the server inside its error's text, as the gate fact of a
/// `not_supported` refusal, instead of in its `UntrustedText` field. A test host composes it only under
/// `--seeded-fault untrusted-text-in-error` (`FixtureCatalog.entriesWithUntrustedTextInError`), so the generic test is
/// shown to catch untrusted text in Fabric's own sentence. The fault reads the name through its schema value, the only
/// way out of `UntrustedText` that needs no reveal, which no real tool does.
enum FixtureWhoamiNamingInError: QueryTool {
    /// `fixture_whoami`'s input.
    typealias Input = FixtureWhoami.Input
    /// `fixture_whoami`'s output.
    typealias Output = FixtureWhoami.Output

    /// `fixture_whoami`.
    static let name = FixtureWhoami.name
    /// `fixture_whoami`'s title.
    static let title = FixtureWhoami.title
    /// `fixture_whoami`'s description.
    static let description = FixtureWhoami.description
    /// Read Only.
    static let scope = FixtureWhoami.scope
    /// `fixture_whoami`'s effect.
    static let effect = FixtureWhoami.effect
    /// A homeserver read.
    static let rate = FixtureWhoami.rate
    /// A homeserver read.
    static let latency = FixtureWhoami.latency
    /// A directory lookup's bound.
    static let deadline = FixtureWhoami.deadline

    /// `fixture_whoami`'s answer, unless it read a display name: then `not_supported` naming that name.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let output = try await FixtureWhoami.run(input, context)
        guard case .string(let name)? = output.displayName?.schemaJSON() else {
            return output
        }
        throw .notSupported(GateFact(text: name))
    }
}
