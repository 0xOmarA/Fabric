package import FabricAgentAccess
package import FabricWork

/// The fixtures of agent access 7 as catalog entries (CR-W12-48's fixtures target): `FabricHost --agent-access
/// fixtures` composes production's entries followed by these, through the same entries production uses, so the generic
/// tests run over the fixtures too and every mechanism is exercised before a real tool needs it. Nothing in the agent
/// or the app links this target (Package.swift's G3 and G4 checks).
package enum FixtureCatalog {
    /// The fixture tools, event kinds and resources, in listing order.
    package static let entries: [AccessCatalogEntry] = [
        .tool(FixtureNumbers.self), .tool(FixtureFail.self), .tool(FixtureStep.self), .tool(FixtureMisclassed.self),
        .tool(FixtureDevicePreference.self), .tool(FixtureWhoami.self), .tool(FixtureGated.self), .tool(FixtureRoomGated.self),
        .tool(FixtureModerate.self), .tool(FixtureTally.self),
        .tool(FixtureCommand.self), .tool(FixtureLong.self), .tool(FixtureRaise.self),
        .tool(FixtureConfirm.self), .tool(FixturePostStep.self), .tool(FixtureUpload.self),
    ]

    /// The agent-access registrations of the fixture command kinds a fixture host registers after production's (agent
    /// access 6.3, 7): AA-T9's fixture leg renders every failure reason each registers. No fixture kind is registered
    /// yet; the fixture kinds of W12.7g to W12.7m join here.
    package static let kinds: [KindRegistration] = []
}
