import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Encrypted rooms and member lists through the stream (DC 6.4 step 5g, 6.7, 8.7; EI 1.14; C17, C90; attack R1-P10).
/// The counterparts are nio peers sending Megolm traffic over tuwunel; the oracle is what nio sent and tuwunel's own
/// member list.
@Suite(.scratchDirectory)
struct SyncEngineEncryptionTests {
    /// C17: while Alice's engine is stopped, Carol joins an encrypted room and Bob sends enough messages to make the
    /// next batch limited; Carol then sends her first message. After reconnecting, Alice's engine tracks Carol and
    /// decrypts her first message whatever the face of the server (DC 6.10, docs/TESTING.md rule 7). As tuwunel sends
    /// it, and under every face that keeps member events, the store holds Carol's join too (state deltas are never
    /// lazy-loaded, so the member change survives the gap) and lists three members; under `lazyEverywhere` the face
    /// withholds a member event the stream would carry, so the list holds two, and Carol is still tracked and her
    /// message still decrypts.
    @Test(.tags(.serverQuirks), arguments: ServerFace.allCases)
    func carolJoinedDuringGapDecryptsFirstMessageAfterReconnect(face: ServerFace) async throws {
        try await EngineFixture.with(proxyClock: .virtual, face: face) { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            try await bob.invite(carol.account.userID, to: room)
            try await carol.join(room)
            try await carol.syncOnce()
            for index in 0..<25 {
                try await bob.sendText("gap \(index)", to: room)
            }
            let first = try await carol.sendText("carol's first message", to: room)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(first, snapshot) != nil }
            let body = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(first, snapshot) }
            let members = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.joinedMembers(of: room, snapshot) }
            let tracked = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(TrackedUserProbe.byId, carol.account.userID.rawValue) }
            await bob.stop()
            await carol.stop()

            // Assert
            #expect(body == "carol's first message")
            #expect(tracked == [carol.account.userID.rawValue])
            switch face {
            case .lazyEverywhere:
                #expect(members == 2)
            case .asIs, .specMinimum, .hostile, .skewedAge:
                #expect(members == 3)
            }
            await owner.release()
        }
    }

    /// C90: in an encrypted room Bob sends a message, edits it and redacts the original. The original is stored
    /// redacted, the edit has no effect anywhere (no effective edit, the summary does not show it), and the room stays
    /// encrypted.
    @Test
    func redactedOriginalHidesEditEverywhereAndKeepsEncryption() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let original = try await bob.sendText("original text", to: room)
            let edit = try await bob.edit(original, to: "edited text", in: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.effectiveEdit(of: original, snapshot) != nil }
            let redaction = try await bob.redact(original, in: room)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(redaction, in: room, snapshot) }
            let redacted = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.redacted(original, snapshot) }
            let effective = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.effectiveEdit(of: original, snapshot) }
            let encryption = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.encryptionState(of: room, snapshot) }
            let summary = try await owner.read { snapshot throws(StoreFailure) in try RoomSummaryRead.summary(of: room, in: snapshot) }
            await bob.stop()

            // Assert
            #expect(redacted)
            #expect(effective == nil)
            #expect(encryption == 2)
            guard case .summarised(let record) = summary else {
                Issue.record("the room has no summary")
                return
            }
            #expect(record.latest != .event(edit))
            #expect(record.encryption == .encrypted)
            await owner.release()
        }
    }
}

/// Whether EI tracks a user.
enum TrackedUserProbe: StoreQuery {
    /// By user ID.
    case byId

    /// The user ID.
    typealias Bindings = String
    /// The user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT u.user_id FROM tracked_user AS t JOIN user_ref AS u ON u.user_nid = t.user_nid WHERE u.user_id = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
