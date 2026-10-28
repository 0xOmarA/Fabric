import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// State lines that read their content leniently or against the previous content (DESIGN C11): server ACL changes
/// (`server_acls.md` 34 to 35), third-party invitations (`third_party_invites.md`), a wiped policy server
/// (`policy_servers.md` 19 to 21, 77 to 79) and the tombstone (`room_upgrades.md` 13 to 15).
@MainActor
@Suite(.scratchDirectory)
struct StateLineTests {
    /// The room.
    static let room = try! RoomId("!state:example.org")

    /// `deny` gains evil.example over the previous ACL: the line names it as no longer allowed, and nothing else changed.
    @Test func serverACLChangeIsDescribed() async throws {
        // Arrange
        let event = Self.state(
            "$acl", type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["spam.example","evil.example"],"allow_ip_literals":false}"#,
            previous: #"{"allow":["*"],"deny":["spam.example"],"allow_ip_literals":false}"#)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(
            change
                == .serverACL(ServerACLChange(baseline: .previousRules, notAllowed: [UserText("evil.example")], allowedAgain: [], ipLiterals: .unchanged)))
    }

    /// An ACL without previous content is the summary form, listing the servers it keeps out and the IP-literal rule.
    @Test func firstServerACLIsASummaryLine() async throws {
        // Arrange
        let event = Self.state(
            "$acl", type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["evil.example"],"allow_ip_literals":false}"#, previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(
            change
                == .serverACL(
                    ServerACLChange(baseline: .noPreviousRules, notAllowed: [UserText("evil.example")], allowedAgain: [], ipLiterals: .notAllowed)))
    }

    /// A server taken back off `deny` is allowed again.
    @Test func serverTakenOffDenyIsAllowedAgain() async throws {
        // Arrange
        let event = Self.state(
            "$acl", type: "m.room.server_acl", content: #"{"allow":["*"],"deny":[]}"#, previous: #"{"allow":["*"],"deny":["evil.example"]}"#)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(
            change
                == .serverACL(ServerACLChange(baseline: .previousRules, notAllowed: [], allowedAgain: [UserText("evil.example")], ipLiterals: .unchanged)))
    }

    /// A third-party invitation reads by the name the inviter gave it.
    @Test func thirdPartyInviteShowsItsDisplayName() async throws {
        // Arrange
        let event = Self.state(
            "$tpi", type: "m.room.third_party_invite", key: "token1",
            content: Hoisted.literal1, previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .thirdPartyInvite(UserText("s...@example.com")))
    }

    /// A revoked third-party invitation (its content emptied) is a line named from the previous content.
    @Test func revokedThirdPartyInviteIsALine() async throws {
        // Arrange
        let event = Self.state(
            "$tpi", type: "m.room.third_party_invite", key: "token1", content: "{}",
            previous: Hoisted.literal2)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .thirdPartyInviteRevoked(UserText("s...@example.com")))
    }

    /// The tombstone is a visible line naming the replacement room.
    @Test func tombstoneIsAVisibleLineNamingTheReplacement() async throws {
        // Arrange
        let event = Self.state(
            "$tomb", type: "m.room.tombstone", content: #"{"body":"This room has been replaced","replacement_room":"!new:example.org"}"#, previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .tombstone(try RoomId("!new:example.org")))
    }

    /// An `m.room.policy` whose content is wiped turns the policy server off.
    @Test func wipedPolicyContentShowsRemoved() async throws {
        // Arrange
        let event = Self.state("$policy", type: "m.room.policy", content: "{}", previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .policyServer(nil))
    }

    /// An `m.room.policy` without its public keys turns the policy server off.
    @Test func policyWithoutPublicKeysShowsRemoved() async throws {
        // Arrange
        let event = Self.state("$policy", type: "m.room.policy", content: #"{"via":"policy.example.org"}"#, previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .policyServer(nil))
    }

    /// An `m.room.policy` without `via` turns the policy server off.
    @Test func policyWithoutViaShowsRemoved() async throws {
        // Arrange
        let event = Self.state("$policy", type: "m.room.policy", content: #"{"public_keys":{"ed25519":"base64key"}}"#, previous: nil)

        // Act
        let change = try await Self.change(of: event)

        // Assert
        #expect(change == .policyServer(nil))
    }

    /// A state event of `type` under `key` sent by Alice, with `previous` as its `unsigned.prev_content`.
    static func state(_ id: String, type: String, key: String = "", content: String, previous: String?) -> TestMessage {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return TestMessage(
            id, in: room, from: PresentationStore.alice, type: type, extra: #","state_key":"\#(key)""# + unsigned, content: content, at: 1_700_000_200_000)
    }

    /// The state change `event` shows alone in the room.
    static func change(of event: TestMessage) async throws -> StateChange? {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "State", members: [PresentationStore.alice])
        try await store.sync([event])
        let timeline = await TimelineProbe.open(store, room: room)
        let change = timeline.content(of: event.id)?.stateChange
        await store.release()
        return change
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// A fixture text.
    static let literal1 = #"{"display_name":"s...@example.com","key_validity_url":"https://id.example.org/v","public_key":"abc"}"#
    /// A fixture text.
    static let literal2 = #"{"display_name":"s...@example.com","key_validity_url":"https://id.example.org/v","public_key":"abc"}"#
}
