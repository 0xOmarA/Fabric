import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// `InProcessPeer` against Fabric's production runtime (docs/TESTING.md 2, "Servers"; DESIGN.md 5.2): SAS verification
/// with the v2 MAC in both directions, a message whose room key the peer holds back, and a reaction in an encrypted room.
/// The member of `PeerMemberWorld` is owned by the app's `ProcessRuntime` on a `ServerModel`; Alice is the peer. Every
/// Fabric step goes through the production commands and every read follows an idle settle; no step moves a clock.
@Suite(.scratchDirectory)
struct InProcessPeerRuntimeTests {
    /// Alice and the member share an encrypted room (not a direct chat), so the member holds Alice's device keys and
    /// master key. Either Alice requests verification and starts SAS once the member accepted (Alice the starter), or
    /// the member starts SAS on Alice's device without a request and Alice accepts (Alice the accepter); all goes by
    /// to-device message. Both show the same numbers and emoji. The member confirms first and Alice's sync reads its MAC
    /// before her user confirms, as a test that drives the window's sheet goes; then the member's flow ends verified
    /// with Alice's device and master key, its pin of Alice is verified, and Alice's flow ends verified with the
    /// member's device key and master key as her `/keys/query` reads them.
    @Test(arguments: [AliceSasRole.starter, .accepter])
    func peerAndFabricVerifyEachOtherBySasWithTheV2Mac(_ alice: AliceSasRole) async throws {
        // Arrange
        let world = try await PeerMemberWorld.start()
        _ = try await world.encryptedRoom()
        let aliceMaster = try #require(await world.alice.masterKey)

        // Act
        let end = try await world.verify(aliceAs: alice)
        let pin = try await world.pinOfAlice()
        let memberKeys = try await world.memberKeys()
        await world.end()

        // Assert
        #expect(end.fabricCodes?.decimals != nil)
        #expect(end.fabricCodes?.emoji != nil)
        #expect(end.fabricCodes?.decimals == end.peerCodes?.decimals)
        #expect(end.fabricCodes?.emoji == end.peerCodes?.emoji)
        let verifiedAlice = VerifiedSubjects(user: world.aliceAccount.userId, device: world.aliceAccount.deviceId, masterKey: try Ed25519PublicKey(base64: aliceMaster))
        #expect(end.fabric == .done(.verified(verifiedAlice)))
        #expect(pin == .verified)
        let expected = try #require(memberKeys)
        #expect(expected.masterKey != nil)
        #expect(end.peer == .verified(expected))
    }

    /// Alice sends two messages whose room key she holds back: the member stores both undecryptable and gets no
    /// `m.room_key`; when Alice shares the held key, one step later, the member decrypts both from it.
    @Test func messagesWhoseRoomKeyAliceHeldBackDecryptInFabricWhenSheSharesIt() async throws {
        // Arrange
        let world = try await PeerMemberWorld.start()
        let room = try await world.encryptedRoom()
        let first = try await world.alice.send(text: "first", in: room, roomKey: .held)
        let second = try await world.alice.send(text: "second", in: room, roomKey: .held)
        await world.settle()
        let before = [try await world.body(of: first), try await world.body(of: second)]

        // Act
        let shared = try await world.alice.shareHeldRoomKeys(in: room)
        await world.settle()
        let after = [try await world.body(of: first), try await world.body(of: second)]
        await world.end()

        // Assert
        #expect(before == [nil, nil])
        #expect(shared == 1)
        #expect(after == ["first", "second"])
    }

    /// Alice reacts with 👍 to her message in the encrypted room: the reaction's `m.relates_to` travels in the cleartext,
    /// so the member's store aggregates one group with one reacting user, none of them the member.
    @Test func aPeerReactionInAnEncryptedRoomIsAggregatedByFabric() async throws {
        // Arrange
        let world = try await PeerMemberWorld.start()
        let room = try await world.encryptedRoom()
        let message = try await world.alice.send(text: "ship it?", in: room)
        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(message.rawValue), "key": "👍"]

        // Act
        try await world.alice.send(["m.relates_to": relation], type: "m.reaction", in: room)
        await world.settle()
        let groups = try await world.reactions(on: message)
        await world.end()

        // Assert
        #expect(groups == [ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none)])
    }
}

/// Which side of SAS Alice takes.
enum AliceSasRole: Sendable, CustomTestStringConvertible {
    /// Alice requests verification and sends the start.
    case starter
    /// The member starts without a request and Alice accepts.
    case accepter

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// How one SAS flow between Alice and the member ended.
struct PeerSasEnd: Sendable {
    /// The member's codes while comparing.
    let fabricCodes: SasCodes?
    /// Alice's codes while comparing.
    let peerCodes: PeerSasCodes?
    /// Where the member's flow ended.
    let fabric: VerificationPhase
    /// Where Alice's flow ended.
    let peer: PeerSasPhase?
}

extension PeerMemberWorld {
    /// One SAS flow driven to its end with Alice as `role`, each user step through its side's call, each message
    /// delivered by Alice's sync or the member's settle. The member confirms first, and Alice's sync delivers its MAC
    /// before Alice confirms, so her confirm checks a MAC that came early.
    func verify(aliceAs role: AliceSasRole) async throws -> PeerSasEnd {
        let before = try await flows().map(\.id)
        let id: String
        let flow: FlowID
        switch role {
        case .starter:
            id = try await alice.requestVerification(of: member.userId, device: member.deviceId, at: server.now)
            await settle()
            flow = try await newFlow(excluding: before).id
            try await submit(VerificationCommand.act(flow, .accept))
            try await alice.sync()
            try await alice.startSas(id)
            await settle()
            try await alice.sync()
            await settle()
            try await alice.sync()
        case .accepter:
            try await submit(VerificationCommand.start(.legacyDevice(aliceAccount.userId, aliceAccount.deviceId)))
            flow = try await newFlow(excluding: before).id
            try await alice.sync()
            id = flow.rawValue
            try await alice.acceptVerification(id)
            await settle()
            try await alice.sync()
            await settle()
        }
        let fabricCodes = Self.codes(of: try await self.flow(flow).phase)
        let peerCodes = Self.codes(of: await alice.verification(id)?.phase)
        try await submit(VerificationCommand.act(flow, .confirmSas))
        try await alice.sync()
        try await alice.confirmSas(id)
        await settle()
        try await alice.sync()
        await settle()
        return PeerSasEnd(
            fabricCodes: fabricCodes, peerCodes: peerCodes, fabric: try await self.flow(flow).phase, peer: await alice.verification(id)?.phase)
    }

    /// The codes a comparing flow of the member shows.
    static func codes(of phase: VerificationPhase) -> SasCodes? {
        guard case .sasComparing(let display) = phase else {
            return nil
        }
        return display.codes
    }

    /// The codes a comparing flow of Alice shows.
    static func codes(of phase: PeerSasPhase?) -> PeerSasCodes? {
        guard case .comparing(let codes) = phase else {
            return nil
        }
        return codes
    }
}
