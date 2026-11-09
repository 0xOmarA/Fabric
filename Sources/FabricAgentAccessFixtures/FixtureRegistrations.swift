package import FabricAgentAccess
package import FabricRuntime
internal import FabricWork

/// The fixture kinds a test host registers after production's with `FabricHost --registrations fixtures` (agent access
/// 7, 6.3; CR-W12-113, after the precedent of `--registrations next`): each account's runtime registers their intent
/// kinds and command handlers, every agent-access kind table of the host joins their registrations, the gateway's cancel
/// route knows their cancel values, and the kit's `.claudeCode` test identity takes custom-scheme URL elicitations
/// (7.4). Nothing in the agent or the app links this target.
package enum FixtureRegistrations {
    /// The kit's `.claudeCode` test identity: the signing identifier a kit client connects as to stand in for Claude Code,
    /// which the fixture composition records as opening custom-scheme URLs (`InteractionQuirks`, 7.4).
    package static let claudeCodeIdentity = "com.anthropic.claude-code"

    /// The additions of `--registrations fixtures`.
    package static let additions = RegistrationAdditions(
        name: "fixtures", accessKinds: accessKinds,
        kinds: { registry, lease throws(IntentRegistrationError) in
            try registry.register(FixtureStepKind(time: lease.time))
            try registry.register(FixtureCompareKind(time: lease.time))
            try registry.register(FixtureStageKind())
        },
        handlers: { handlers, kinds throws(CommandRegistrationError) in
            try handlers.register(FixtureStepHandler(creator: IntentCreator(kinds: kinds)))
            try handlers.register(FixtureCancelHandler(kinds: kinds))
            try handlers.register(FixtureCompareHandler(creator: IntentCreator(kinds: kinds)))
            try handlers.register(FixtureStageHandler(creator: IntentCreator(kinds: kinds)))
        })

    /// The fixture kinds' agent-access registrations.
    static let accessKinds: [KindRegistration] = [
        KindRegistration(FixtureStepCommand.self, intentKinds: [FixtureStepKind.id]),
        KindRegistration(FixtureCancelCommand.self, intentKinds: []),
        KindRegistration(FixtureCompareCommand.self, intentKinds: [FixtureCompareKind.id]),
        KindRegistration(FixtureStageCommand.self, intentKinds: [FixtureStageKind.id]),
    ]

    /// The fixture kinds' cancel values: a held `fixture.access.step` run is withdrawn by `fixture.access.cancelStep`
    /// naming it.
    package static let cancels: [CancelValueBuilder] = [
        CancelValueBuilder(FixtureStepCommand.self, naming: { _, operation in FixtureCancelCommand(target: operation) })
    ]

    /// The client identities that open custom-scheme URL elicitations in the fixture composition.
    package static let urlIdentities: Set<String> = [claudeCodeIdentity]
}
