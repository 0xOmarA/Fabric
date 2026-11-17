import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// A room's encryption comes only from its real state (hostile input audit A2): a member's ordinary message event whose
/// type is `m.room.encryption` (no state key) in the timeline leaves a room confirmed unencrypted as it was, while the
/// same content as a state event in the timeline turns encryption on (the control that shows the timeline's state is
/// applied at all).
@Suite(.serialized, .scratchDirectory)
struct ForgedEncryptionNoticeTests {
    /// A message event of the encryption type leaves the room unencrypted.
    @Test func aMessageEventOfTheEncryptionTypeLeavesTheRoomUnencrypted() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        _ = try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let forged = try RoomEvents.decode(
            #"{"event_id":"$forged","type":"m.room.encryption","sender":"@mallory:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
        )

        // Act
        _ = try await harness.apply(try RoomEvents.join(RoomEvents.legacy([]), timeline: [forged]))
        let encryption = try await Self.encryption(in: harness)

        // Assert
        #expect(encryption == "unencrypted", "\(encryption)")
    }

    /// The same content as a state event in the timeline turns encryption on.
    @Test func theEncryptionStateEventInTheTimelineTurnsEncryptionOn() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        _ = try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let real = try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$real")

        // Act
        _ = try await harness.apply(try RoomEvents.join(RoomEvents.legacy([]), timeline: [real]))
        let encryption = try await Self.encryption(in: harness)

        // Assert
        #expect(encryption == "encrypted", "\(encryption)")
    }

    /// The room's stored encryption in short: unknown, unencrypted or encrypted.
    static func encryption(in harness: RoomStateHarness) async throws -> String {
        try await harness.read { snapshot throws(StoreFailure) -> String in
            guard case .interned(let nid) = try snapshot.lookup(RoomEvents.room) else {
                return "no room"
            }
            switch try RoomEncryptionStore.encryption(of: nid, in: snapshot) {
            case .unknown: return "unknown"
            case .unencrypted: return "unencrypted"
            case .encrypted: return "encrypted"
            }
        }
    }
}
