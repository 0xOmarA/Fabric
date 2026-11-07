import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The generic kit itself (agent access 17.4, 17.5): the generated index holds every scenario file's cases, every served
/// tool has one, a case's oracle fails when its effect probe reads the wrong thing, and a member no case registers and no
/// rule can synthesise stops the case instead of being guessed. So a broken kit piece fails here, not silently in the
/// generic tests.
@Suite(.scratchDirectory, .serialized)
struct GenericKitTests {
    /// Every provider of the generated index contributes its cases, its `toolCase` first and `fixture_moderate` one per
    /// moderation value, each provider one tool, so the generic tests run each registered case.
    @Test func indexYieldsEveryRegisteredCase() {
        // Arrange
        let providers = ToolCaseIndex.providers

        // Act
        let cases = GenericCases.all

        // Assert
        #expect(providers.allSatisfy { provider in provider.toolCases.first?.tool == provider.toolCase.tool })
        #expect(cases.filter { $0.tool == "fixture_moderate" }.count == 4)
        #expect(Set(cases.map(\.tool)).count == providers.count)
    }

    /// Every tool the fixture host serves, production's and the fixtures', has a registered case, and every case names a
    /// served tool, so a fixture added without its scenario file (or a scenario file for a tool nobody serves) fails here
    /// before the generic tests silently skip it; lint L31 checks only production's tools.
    @Test func everyServedToolHasACase() throws {
        // Arrange
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)

        // Act
        let cased = Set(GenericCases.all.map(\.tool))

        // Assert
        #expect(cased == Set(catalog.descriptors.map(\.name.rawValue)))
    }

    /// A case whose probe watches a state type the call never sets (the fixture state's call, probed for another type)
    /// is reported as an effect not seen once, so a broken probe cannot pass the generic tests.
    @Test func caseWithABrokenEffectProbeIsReported() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let broken = ToolCase(
                "fixture_room_gated", arguments: ["conversation": .room(.scratch), "gate": .literal("send_state")],
                effect: .stateEvent("app.fabric.fixture.other", in: .scratch))

            // Act
            let findings = try await kit.annotationFindings(of: broken, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [.effectNotSeenOnce(0)])
        }
    }

    /// A required member with no registered argument and no synthesis rule for its leaf stops the case with the tool and
    /// member named, never a guessed value.
    @Test func memberWithNoRuleStopsTheCase() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let unregistered = ToolCase("fixture_moderate")

            // Act
            let failure = await #expect(throws: CaseRunFailure.self) {
                _ = try await kit.annotationFindings(of: unregistered, client: client)
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(failure == .noSynthesisRule(tool: "fixture_moderate", member: "conversation"))
        }
    }
}
