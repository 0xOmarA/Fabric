import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What an owner posts for a message mix, in either role (PN 1.7, 1.8; PN-S1, PN-S2; C1, C4): the presenter boundary
/// of the one shared center, against nio's sent list as the expected set.
@Suite(.serialized, .scratchDirectory)
struct PostingSystemTests {
    /// PN-S1: an app host alone owns the account; nio sends a plain message, an encrypted one, an intentional mention
    /// and a keyword message, after a message in a muted room: each of the four is posted once (one identifier, one
    /// add) and the muted room's message, whose decision was committed before the others were sent, is never posted.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func appOwnerPostsPlainEncryptedMentionKeywordAndSkipsMutedRoom() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let mix = try await PostingMix.prepare(scenario, through: app)
            let center = CenterRecords(file: scenario.center)

            // Act
            let texts = try await mix.send(scenario, through: app, tag: "s1")
            let posted = try await center.waitForEvents(texts.notifying)
            let mutedAdds = try center.eventAdds(containing: texts.muted)

            // Assert
            #expect(posted.values.allSatisfy { $0.count == 1 })
            #expect(posted.values.allSatisfy { $0.allSatisfy { $0.presenter.hasPrefix("app") } })
            #expect(mutedAdds.isEmpty)
            #expect(posted[texts.mention]?.first?.request.relevance == .highlight)
            #expect(posted[texts.keyword]?.first?.request.relevance == .highlight)
        }
    }

    /// PN-S2: the same mix with only an agent host owning the account (the app never runs) gives the same records as
    /// with only an app host: for each message one notification with the same category and relevance, a highlight
    /// sounding, and nothing for the muted room.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func agentOnlyPostsTheSameSetAsTheApp() async throws {
        // Arrange
        let appShapes = try await SystemScenario.with { scenario in
            let app = try await scenario.launch(.app)
            let mix = try await PostingMix.prepare(scenario, through: app)
            let texts = try await mix.send(scenario, through: app, tag: "s2-app")
            try await CenterRecords(file: scenario.center).waitForEvents(texts.notifying)
            return try PostedShape.of(texts, in: CenterRecords(file: scenario.center))
        }

        // Act
        let agentRun = try await SystemScenario.with { scenario in
            let agent = try await scenario.launch(.agent)
            let mix = try await PostingMix.prepare(scenario, through: agent)
            let texts = try await mix.send(scenario, through: agent, tag: "s2-agent")
            let center = CenterRecords(file: scenario.center)
            try await center.waitForEvents(texts.notifying)
            return AgentRun(
                shapes: try PostedShape.of(texts, in: center), mutedAdds: try center.eventAdds(containing: texts.muted).count,
                presenters: Set(try center.adds().map(\.presenter)), highlightSounded: try (center.eventAdds(containing: texts.mention) + center.eventAdds(containing: texts.keyword)).contains(where: \.sounds))
        }

        // Assert
        #expect(agentRun.shapes == appShapes)
        #expect(agentRun.shapes.count == 4)
        #expect(agentRun.mutedAdds == 0)
        #expect(agentRun.presenters.allSatisfy { $0.hasPrefix("agent") })
        #expect(agentRun.highlightSounded)
    }
}

/// What PN-S2's agent run observed.
private struct AgentRun: Sendable {
    /// The shapes of the mix's notifications.
    let shapes: Set<PostedShape>
    /// The adds for the muted room's message.
    let mutedAdds: Int
    /// The presenter labels that added anything.
    let presenters: Set<String>
    /// Whether the mention's or the keyword's notification played a sound.
    let highlightSounded: Bool
}
