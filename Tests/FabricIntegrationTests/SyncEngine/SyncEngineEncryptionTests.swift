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
    /// next batch limited; Carol then sends her first message. After reconnecting, Alice's store holds Carol's join
    /// (state deltas are never lazy-loaded, so the member change survives the gap), tracks Carol, and decrypts her
    /// first message.
    @Test(
        .engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.lazyEverywhere),
            "it counts the members the stream delivers, which a lazy server withholds; Fabric then fetches them on demand"))
    func carolJoinedDuringGapDecryptsFirstMessageAfterReconnect() async throws {
        try await EngineFixture.with(suite: "w61-carol") { fixture in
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
            try await owner.syncOnce(timeout: .seconds(90)) { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(first, snapshot) != nil }
            let body = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(first, snapshot) }
            let members = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.joinedMembers(of: room, snapshot) }
            let tracked = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(TrackedUserProbe.byId, carol.account.userID.rawValue) }
            await bob.stop()
            await carol.stop()

            // Assert
            #expect(body == "carol's first message")
            #expect(members == 3)
            #expect(tracked == [carol.account.userID.rawValue])
            await owner.release()
        }
    }

    /// R1-P10 (receive side): a room joined through the stream has a complete member list (the join's state block
    /// carries `m.room.create`, D24); after a gap long enough to make the next batch limited, during which Dave
    /// joined, the member list is still complete and equals tuwunel's joined members.
    @Test(
        .engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.lazyEverywhere),
            "it expects the stream's member list to stay complete, which a lazy server prevents; the list then reads partial"))
    func incrementalBatchAfterGapKeepsMemberCoverageComplete() async throws {
        try await EngineFixture.with(suite: "w61-coverage") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let dave = try await fixture.peer("dave")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) == "2|2" }
            try await bob.invite(dave.account.userID, to: room)
            try await dave.join(room)
            var sent: [EventId] = []
            for index in 0..<25 {
                sent.append(try await bob.sendText("gap \(index)", to: room))
            }
            let last = try #require(sent.last)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            let coverage = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) }
            let members = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.joinedMembers(of: room, snapshot) }
            let server = try await fixture.net.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/joined_members"), as: fixture.net.alice
            ).requiring(status: 200..<300, path: "joined_members").document().root.member("joined").members().count
            await bob.stop()
            await dave.stop()

            // Assert
            #expect(coverage?.hasPrefix("2|") == true)
            #expect(members == Int64(server))
            #expect(server == 3)
            await owner.release()
        }
    }

    /// C90: in an encrypted room Bob sends a message, edits it and redacts the original. The original is stored
    /// redacted, the edit has no effect anywhere (no effective edit, the summary does not show it), and the room stays
    /// encrypted.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func redactedOriginalHidesEditEverywhereAndKeepsEncryption() async throws {
        try await EngineFixture.with(suite: "w61-redacted-edit") { fixture in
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
