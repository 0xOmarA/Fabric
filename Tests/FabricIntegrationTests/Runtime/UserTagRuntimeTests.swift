import FabricCore
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// User tags (`tags.md`; DC 10.5, 13.3) through the production `ProcessRuntime` over tuwunel: the shared-document edit
/// writes and removes a `u.*` tag with the per-tag endpoints, and the user-tag index follows the synced `m.tag`.
@Suite(.serialized, .scratchDirectory)
struct UserTagRuntimeTests {
    /// Adding `u.work` (named through `UserTagName`) and removing it again reach `PUT` and `DELETE
    /// /user/{userId}/rooms/{roomId}/tags/u.work` once each, answered 200, and the commit of each echo (the room's
    /// summary tags naming `u.work`, then not) updates the index: the account's tags become "work" with the room under
    /// it, then none.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func userTagEditRoundTrips() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("tagger")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let room = try await bob.createRoom(name: "Tagged", invite: [device.user.userID])
            try await scenario.join(room, as: device)
            await bob.stop()
            let run = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await run.until("the room joined") { snapshot throws(StoreFailure) in
                try HeldView.read([room], account: device.user.userID, in: snapshot).listed[room] == .member ? true : nil
            }
            let tag = try UserTagName(displayName: "work").tag
            let add = try KeyedDocumentEdit(.roomTags(room, .add(tag, nil)))
            let remove = try KeyedDocumentEdit(.roomTags(room, .remove(tag)))
            let mark = try await scenario.proxy.logMark()

            // Act
            try await run.submit(EditSharedDocumentCommand(add), lane: add.lane)
            let added = try await run.until("the tag's echo") { snapshot throws(StoreFailure) -> TagIndex? in
                try SummaryTagsProbe.mention("u.work", of: room, in: snapshot) ? try TagIndex.read(in: snapshot) : nil
            }
            try await run.submit(EditSharedDocumentCommand(remove), lane: remove.lane)
            let removed = try await run.until("the removal's echo") { snapshot throws(StoreFailure) -> TagIndex? in
                try SummaryTagsProbe.mention("u.work", of: room, in: snapshot) ? nil : try TagIndex.read(in: snapshot)
            }
            let writes = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/tags/") }
            await run.stop()

            // Assert
            #expect(added == TagIndex(names: ["work"], rooms: [room]))
            #expect(removed == TagIndex(names: [], rooms: []))
            #expect(writes.map(\.method) == ["PUT", "DELETE"])
            #expect(writes.allSatisfy { $0.path.hasSuffix("/tags/u.work") && $0.status == 200 }, "\(writes.map(\.path))")
        }
    }
}

/// The account's user tags by display name and the rooms under the first one.
private struct TagIndex: Sendable, Equatable {
    /// The display names.
    let names: [String]
    /// The rooms under the first tag, in its order.
    let rooms: [RoomId]

    /// Reads both in `snapshot`.
    static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TagIndex {
        let tags = try UserTagReads.tags(in: snapshot)
        guard let first = tags.first else {
            return TagIndex(names: [], rooms: [])
        }
        return TagIndex(names: tags.map(\.displayName), rooms: try UserTagReads.rooms(tagged: first.name, probe: 10, in: snapshot).map(\.room))
    }
}

/// Whether a room's summary tags (`room_summary.tags`, the synced `m.tag`) name a tag.
private enum SummaryTagsProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The encoded tags.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT s.tags FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// Whether the stored tags of `room` contain `name` as a JSON string.
    static func mention(_ name: String, of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let bytes = try snapshot.query(Self.ofRoom, room.rawValue).first else {
            return false
        }
        return String(decoding: bytes, as: UTF8.self).contains("\"\(name)\"")
    }
}
