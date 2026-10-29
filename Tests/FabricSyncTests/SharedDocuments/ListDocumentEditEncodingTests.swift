import FabricCore
import FabricJSON
import FabricSync
import FabricWork
import Testing

/// The stored form of the ignore, image-pack and pinned-event edits (DC 13.2: a command's payload and an intent's
/// payload are these JSON arrays, so an edit queued by one build is read back by the next): each encodes as its tagged
/// array and decodes from it to the same edit with the same document key.
struct ListDocumentEditEncodingTests {
    /// `.ignoredUsers(.add)`, `.ignoredUsers(.remove)`, `.imagePackRooms(.enable)`, `.imagePackRooms(.disable)` and
    /// `.pinnedEvents(room, .move(e, .before(t)))` encode as their tagged arrays and decode back to the same keyed edit.
    @Test func listEditsRoundTripThroughTheirTaggedJSON() throws {
        // Arrange
        let room = try RoomId("!r:x")
        let edits: [SharedDocumentEdit] = [
            .ignoredUsers(.add(try UserId("@b:x"))), .ignoredUsers(.remove(try UserId("@b:x"))),
            .imagePackRooms(.enable(room, StateKey("p"))), .imagePackRooms(.disable(room, StateKey(""))),
            .pinnedEvents(room, .move(try EventId("$e"), .before(try EventId("$t")))), .pinnedEvents(room, .move(try EventId("$e"), .end)),
        ]
        let keyed = try edits.map { try KeyedDocumentEdit($0) }

        // Act
        let texts = keyed.map { String(decoding: $0.jsonValue().encoded(), as: UTF8.self) }
        let decoded = try texts.map { try KeyedDocumentEdit(json: JSONDocument.parse(Array($0.utf8)).root) }

        // Assert
        #expect(
            texts == [
                #"["ignoredUsers",["add","@b:x"]]"#, #"["ignoredUsers",["remove","@b:x"]]"#, #"["imagePackRooms",["enable","!r:x","p"]]"#,
                #"["imagePackRooms",["disable","!r:x",""]]"#, #"["pinnedEvents","!r:x",["move","$e",["before","$t"]]]"#,
                #"["pinnedEvents","!r:x",["move","$e",["end"]]]"#,
            ])
        #expect(decoded == keyed)
        #expect(
            decoded.map(\.key) == [
                .globalAccountData(try EventType("m.ignored_user_list")), .globalAccountData(try EventType("m.ignored_user_list")),
                .globalAccountData(try EventType("m.image_pack.rooms")), .globalAccountData(try EventType("m.image_pack.rooms")),
                .state(room, try EventType("m.room.pinned_events"), StateKey("")), .state(room, try EventType("m.room.pinned_events"), StateKey("")),
            ])
    }
}
