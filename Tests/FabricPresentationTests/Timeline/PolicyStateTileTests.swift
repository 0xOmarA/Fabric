import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Moderation policy rules and the room's policy server show in the timeline as state tiles (ES 3.2 module table:
/// `moderation_policies.md` "Policy events rendered as state tiles", `policy_servers.md` "DC renders related state").
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct PolicyStateTileTests {
    /// The policy list room.
    static let room = try! RoomId("!policies:example.org")

    /// A user rule shows its entity, recommendation and reason; a server rule without an entity and a room rule that
    /// was redacted show as removed rules; `m.room.policy` shows the policy server it names.
    @Test func policyRulesAndThePolicyServerShowAsStateTiles() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Policies", members: [PresentationStore.alice])
        try await store.sync([
            .state(
                "$ban", type: "m.policy.rule.user", key: "rule:spam", in: Self.room,
                content: #"{"entity":"@spam*:evil.example","recommendation":"m.ban","reason":"spam waves"}"#, at: 1_700_000_100_000),
            .state("$gone", type: "m.policy.rule.server", key: "rule:gone", in: Self.room, content: "{}", at: 1_700_000_200_000),
            .state(
                "$doomed", type: "m.policy.rule.room", key: "rule:doomed", in: Self.room, content: ##"{"entity":"#bad:evil.example","recommendation":"m.ban"}"##,
                at: 1_700_000_300_000),
            .state(
                "$server", type: "m.room.policy", key: "", in: Self.room, content: #"{"via":"policy.example.org","public_keys":{"ed25519":"base64key"}}"#,
                at: 1_700_000_400_000),
            .redaction("$redact", of: "$doomed", in: Self.room, at: 1_700_000_500_000),
        ])
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let tiles = model.rows.compactMap { row -> StateChange? in
            guard case .stateChange(let item) = row.content else {
                return nil
            }
            switch item.change {
            case .policyRule, .policyServer: return item.change
            default: return nil
            }
        }

        // Assert
        #expect(
            tiles == [
                .policyRule(.user, .rule(ModerationPolicyTile(target: .user, entity: UserText("@spam*:evil.example"), recommendation: .ban, reason: UserText("spam waves")))),
                .policyRule(.server, .removed), .policyRule(.room, .removed), .policyServer(UserText("policy.example.org")),
            ])
        await store.release()
    }
}
