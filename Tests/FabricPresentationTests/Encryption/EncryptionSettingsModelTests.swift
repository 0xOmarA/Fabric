import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The live reads the room details and the settings bind to (EI 1.18, 1.30; the repairs A44 and A82): the room's
/// history-sharing fact follows a synced history-visibility change in the commit that carries it, and the sharing-policy
/// setting shows in the commit that writes it.
@MainActor
@Suite(.scratchDirectory)
struct EncryptionSettingsModelTests {
    /// An encrypted room with shared history may share its messages with new members; the commit that makes the
    /// visibility `joined` makes it not shared, and the commit that makes it `world_readable` shares again. An
    /// unencrypted room never shares, and a room the store has never seen is unknown.
    @Test func historyVisibilityChangeUpdatesTheFactInTheSameCommit() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!history:example.org")
        let plain = try RoomId("!plain:example.org")
        let unseen = try RoomId("!unseen:example.org")
        try await store.join(room, name: "History", members: [PresentationStore.alice])
        try await store.applyState([try Self.encryption(in: room), try Self.visibility("shared", in: room)], in: room)
        try await store.join(plain, name: "Plain")
        try await store.applyState([try Self.visibility("shared", in: plain)], in: plain)
        let frames = TestFrames()
        let model = RoomHistorySharingModel(room: room, own: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames)
        let plainModel = RoomHistorySharingModel(room: plain, own: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames)
        let unseenModel = RoomHistorySharingModel(room: unseen, own: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { model.statistics.applications == 1 && plainModel.statistics.applications == 1 && unseenModel.statistics.applications == 1 }
        let shared = model.current

        // Act
        try await store.applyState([try Self.visibility("joined", in: room)], in: room)
        await frames.run { model.statistics.applications == 2 }
        let joined = model.current
        try await store.applyState([try Self.visibility("world_readable", in: room)], in: room)
        await frames.run { model.statistics.applications == 3 }
        let worldReadable = model.current
        await store.release()

        // Assert
        #expect(shared == .sharedWithNewMembers)
        #expect(joined == .notShared)
        #expect(worldReadable == .sharedWithNewMembers)
        #expect(plainModel.current == .notShared)
        #expect(unseenModel.current == .unknown)
    }

    /// A room's setting shows the account's choice and the room's override as each write commits, and clearing the
    /// override shows the room following the account again; the account's model shows only the account's choice.
    @Test func sharingPolicySettingShowsInTheCommitThatWritesIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!policy:example.org")
        try await store.join(room, name: "Policy")
        let frames = TestFrames()
        let roomModel = SharingPolicyModel(scope: .room(room), reader: store.readers, feed: store.feed, scheduler: frames)
        let accountModel = SharingPolicyModel(scope: .account, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { roomModel.statistics.applications == 1 && accountModel.statistics.applications == 1 }
        let initial = [roomModel.current, accountModel.current]

        // Act
        try await store.writePolicy { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOrIdentityless, in: &txn) }
        await frames.run { roomModel.statistics.applications == 2 && accountModel.statistics.applications == 2 }
        let chosen = [roomModel.current, accountModel.current]
        try await store.writePolicy { txn throws(StoreFailure) in try SharingPolicyStore.setOverride(.verifiedUsersOnly, room: room, in: &txn) }
        await frames.run { roomModel.statistics.applications == 3 }
        let overridden = roomModel.current
        try await store.writePolicy { txn throws(StoreFailure) in try SharingPolicyStore.clearOverride(room: room, in: &txn) }
        await frames.run { roomModel.statistics.applications == 4 }
        let cleared = roomModel.current
        let accountApplications = accountModel.statistics.applications
        await store.release()

        // Assert
        #expect(initial == [.room(SharingPolicySettings(account: .notChosen, room: .inheritsAccount)), .account(.notChosen)])
        #expect(
            chosen == [
                .room(SharingPolicySettings(account: .chosen(.crossSignedOrIdentityless), room: .inheritsAccount)),
                .account(.chosen(.crossSignedOrIdentityless)),
            ])
        #expect(overridden == .room(SharingPolicySettings(account: .chosen(.crossSignedOrIdentityless), room: .overrides(.verifiedUsersOnly))))
        #expect(cleared == .room(SharingPolicySettings(account: .chosen(.crossSignedOrIdentityless), room: .inheritsAccount)))
        #expect(accountApplications == 2)
    }

    /// A valid `m.room.encryption`.
    private static func encryption(in room: RoomId) throws -> Decoded<TimelineEvent> {
        try PresentationStore.event(
            #"{"event_id":"$encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
            in: room)
    }

    /// An `m.room.history_visibility` of `visibility`.
    private static func visibility(_ visibility: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try PresentationStore.event(
            #"{"event_id":"$visibility-\#(visibility)","type":"m.room.history_visibility","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000002,"content":{"history_visibility":"\#(visibility)"}}"#,
            in: room)
    }
}

/// Writes of the sharing-policy setting, as the `setSharingPolicy` handler makes them.
extension PresentationStore {
    /// Runs `body` in one owner transaction.
    func writePolicy(_ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context, body)
    }
}
