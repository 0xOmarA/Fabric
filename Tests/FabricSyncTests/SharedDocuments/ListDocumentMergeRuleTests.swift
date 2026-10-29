import FabricCore
import FabricJSON
import FabricSync
import Testing

/// DC 13.3's rules for the ignore list, the globally enabled image packs and the pinned events, merged onto chosen
/// latest copies through `SharedDocumentMerge.merge`: an account-data `PUT` or a state `PUT` replaces the whole document
/// (`account-data.yaml` setAccountData, `room_state.yaml`), so each edit must change only the entry it names and keep
/// every other entry, every unknown key and every opaque object as it was. Whole objects are compared, in member order.
struct ListDocumentMergeRuleTests {
    /// The room the pinned-event edits change.
    static let room = try! RoomId("!pins:x")
    /// A user whose ignore entry carries a member Fabric does not know.
    static let alice = try! UserId("@a:x")
    /// The user the ignore edits add and remove.
    static let bob = try! UserId("@b:x")

    /// Adding a user to `ignored_users` (`ignore_users.md`: "add the target user to the `m.ignored_user_list` event")
    /// writes `{}` under the new key and keeps the other user's object with its unknown member and the document's unknown
    /// top-level key.
    @Test func ignoreAddKeepsOtherUsersTheirObjectsAndUnknownKeys() throws {
        // Arrange
        let document = try Self.object(#"{"ignored_users":{"@a:x":{"org.example.note":1}},"org.example.k":true}"#)
        let add = try KeyedDocumentEdit(.ignoredUsers(.add(Self.bob)))

        // Act
        let outcome = SharedDocumentMerge.merge(add, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(outcome == .write(.content(try Self.object(#"{"ignored_users":{"@a:x":{"org.example.note":1},"@b:x":{}},"org.example.k":true}"#))))
    }

    /// Adding a user who is already ignored writes nothing, and the pending overlay leaves that user's object as it is.
    @Test func ignoreAddOfAnIgnoredUserWritesNothing() throws {
        // Arrange
        let document = try Self.object(#"{"ignored_users":{"@a:x":{"org.example.note":1}},"org.example.k":true}"#)
        let add = SharedDocumentEdit.ignoredUsers(.add(Self.alice))

        // Act
        let outcome = SharedDocumentMerge.merge(try KeyedDocumentEdit(add), onto: .present(document), policy: .waitForUser)
        let overlaid = SharedDocumentMerge.overlay([add], onto: .present(document))

        // Assert
        #expect(outcome == .alreadyApplied)
        #expect(overlaid == .present(document))
    }

    /// Removing a user (`ignore_users.md`: "remove them from the account data event") drops only that key and keeps the
    /// other user and the unknown top-level key; removing a user who is not listed, or removing from an absent document,
    /// writes nothing.
    @Test func ignoreRemoveKeepsTheRest() throws {
        // Arrange
        let document = try Self.object(#"{"ignored_users":{"@a:x":{"org.example.note":1},"@b:x":{}},"org.example.k":true}"#)
        let removeAlice = try KeyedDocumentEdit(.ignoredUsers(.remove(Self.alice)))
        let removeCarol = try KeyedDocumentEdit(.ignoredUsers(.remove(try UserId("@c:x"))))

        // Act
        let removed = SharedDocumentMerge.merge(removeAlice, onto: .present(document), policy: .waitForUser)
        let notListed = SharedDocumentMerge.merge(removeCarol, onto: .present(document), policy: .waitForUser)
        let fromAbsent = SharedDocumentMerge.merge(removeAlice, onto: .absent, policy: .waitForUser)

        // Assert
        #expect(removed == .write(.content(try Self.object(#"{"ignored_users":{"@b:x":{}},"org.example.k":true}"#))))
        #expect(notListed == .alreadyApplied)
        #expect(fromAbsent == .alreadyApplied)
    }

    /// The schema requires `ignored_users` (`m.ignored_user_list.yaml`), so an add to an account without the document
    /// creates it with the one user.
    @Test func ignoreAddToAnAbsentDocumentCreatesTheRequiredMap() throws {
        // Arrange
        let add = try KeyedDocumentEdit(.ignoredUsers(.add(Self.bob)))

        // Act
        let outcome = SharedDocumentMerge.merge(add, onto: .absent, policy: .waitForUser)

        // Assert
        #expect(outcome == .write(.content(try Self.object(#"{"ignored_users":{"@b:x":{}}}"#))))
    }

    /// An `ignored_users` that is not an object cannot be edited entry by entry: waiting for the user, both edits need
    /// attention on the document; told to replace it, an add writes a map of the one user and a remove an empty map, and
    /// the unknown top-level key stays in both.
    @Test func ignoreUndecodableListFollowsThePolicy() throws {
        // Arrange
        let document = try Self.object(#"{"ignored_users":"junk","org.example.k":true}"#)
        let add = try KeyedDocumentEdit(.ignoredUsers(.add(Self.bob)))
        let remove = try KeyedDocumentEdit(.ignoredUsers(.remove(Self.bob)))

        // Act
        let waitingAdd = SharedDocumentMerge.merge(add, onto: .present(document), policy: .waitForUser)
        let waitingRemove = SharedDocumentMerge.merge(remove, onto: .present(document), policy: .waitForUser)
        let replacedAdd = SharedDocumentMerge.merge(add, onto: .present(document), policy: .replace)
        let replacedRemove = SharedDocumentMerge.merge(remove, onto: .present(document), policy: .replace)

        // Assert
        #expect(waitingAdd == .needsAttention(add.key))
        #expect(waitingRemove == .needsAttention(remove.key))
        #expect(replacedAdd == .write(.content(try Self.object(#"{"ignored_users":{"@b:x":{}},"org.example.k":true}"#))))
        #expect(replacedRemove == .write(.content(try Self.object(#"{"ignored_users":{},"org.example.k":true}"#))))
    }

    /// Enabling a pack that is already enabled writes nothing and, overlaid as a pending edit, keeps its bottom-level
    /// object, which the schema reserves and asks clients to preserve (`m.image_pack.rooms.yaml`); enabling another pack
    /// of the same room adds `{}` beside it and keeps the other room and the unknown top-level key.
    @Test func imagePackEnableKeepsOpaqueObjectsOtherPacksAndRooms() throws {
        // Arrange
        let document = try Self.object(#"{"rooms":{"!a:x":{"p":{"x":1}},"!b:x":{"q":{}}},"org.example":1}"#)
        let enableP = SharedDocumentEdit.imagePackRooms(.enable(try RoomId("!a:x"), StateKey("p")))
        let enableP2 = try KeyedDocumentEdit(.imagePackRooms(.enable(try RoomId("!a:x"), StateKey("p2"))))

        // Act
        let again = SharedDocumentMerge.merge(try KeyedDocumentEdit(enableP), onto: .present(document), policy: .waitForUser)
        let overlaid = SharedDocumentMerge.overlay([enableP], onto: .present(document))
        let other = SharedDocumentMerge.merge(enableP2, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(again == .alreadyApplied)
        #expect(overlaid == .present(document))
        #expect(other == .write(.content(try Self.object(#"{"rooms":{"!a:x":{"p":{"x":1},"p2":{}},"!b:x":{"q":{}}},"org.example":1}"#))))
    }

    /// Disabling a pack removes only that pack's key; disabling the last pack of a room removes the room's key; disabling
    /// a pack of a room that is not listed writes nothing.
    @Test func imagePackDisableRemovesOnlyThatPackAndDropsAnEmptiedRoom() throws {
        // Arrange
        let document = try Self.object(#"{"rooms":{"!a:x":{"p":{"x":1},"p2":{}},"!b:x":{"q":{}}},"org.example":1}"#)
        let disableP = try KeyedDocumentEdit(.imagePackRooms(.disable(try RoomId("!a:x"), StateKey("p"))))
        let disableQ = try KeyedDocumentEdit(.imagePackRooms(.disable(try RoomId("!b:x"), StateKey("q"))))
        let disableUnlisted = try KeyedDocumentEdit(.imagePackRooms(.disable(try RoomId("!c:x"), StateKey("z"))))

        // Act
        let withoutP = SharedDocumentMerge.merge(disableP, onto: .present(document), policy: .waitForUser)
        let withoutB = SharedDocumentMerge.merge(disableQ, onto: .present(document), policy: .waitForUser)
        let unlisted = SharedDocumentMerge.merge(disableUnlisted, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(withoutP == .write(.content(try Self.object(#"{"rooms":{"!a:x":{"p2":{}},"!b:x":{"q":{}}},"org.example":1}"#))))
        #expect(withoutB == .write(.content(try Self.object(#"{"rooms":{"!a:x":{"p":{"x":1},"p2":{}}},"org.example":1}"#))))
        #expect(unlisted == .alreadyApplied)
    }

    /// A room entry that is not an object, or a `rooms` that is not one, needs the user's attention; told to replace it,
    /// the edit writes a fresh map there and keeps every other room and the unknown top-level key.
    @Test func imagePackUndecodableEntriesFollowThePolicy() throws {
        // Arrange
        let junkRoom = try Self.object(#"{"rooms":{"!a:x":"junk","!b:x":{"q":{}}},"org.example":1}"#)
        let junkRooms = try Self.object(#"{"rooms":"junk","org.example":1}"#)
        let enable = try KeyedDocumentEdit(.imagePackRooms(.enable(try RoomId("!a:x"), StateKey("p"))))

        // Act
        let waitingRoom = SharedDocumentMerge.merge(enable, onto: .present(junkRoom), policy: .waitForUser)
        let waitingRooms = SharedDocumentMerge.merge(enable, onto: .present(junkRooms), policy: .waitForUser)
        let replacedRoom = SharedDocumentMerge.merge(enable, onto: .present(junkRoom), policy: .replace)
        let replacedRooms = SharedDocumentMerge.merge(enable, onto: .present(junkRooms), policy: .replace)

        // Assert
        #expect(waitingRoom == .needsAttention(enable.key))
        #expect(waitingRooms == .needsAttention(enable.key))
        #expect(replacedRoom == .write(.content(try Self.object(#"{"rooms":{"!a:x":{"p":{}},"!b:x":{"q":{}}},"org.example":1}"#))))
        #expect(replacedRooms == .write(.content(try Self.object(#"{"rooms":{"!a:x":{"p":{}}},"org.example":1}"#))))
    }

    /// A pin goes at the end and keeps an entry that is not an event ID and the unknown top-level key, so the order the
    /// event guarantees (`m.room.pinned_events.yaml`) is the one written; pinning an event that is pinned writes nothing.
    @Test func pinnedPinAppendsAndKeepsUnknownEntries() throws {
        // Arrange
        let document = try Self.object(#"{"pinned":["$1",7,"$2"],"org.example":1}"#)
        let pinThree = try Self.pinned(.pin(try EventId("$3")))
        let pinOne = try Self.pinned(.pin(try EventId("$1")))

        // Act
        let appended = SharedDocumentMerge.merge(pinThree, onto: .present(document), policy: .waitForUser)
        let again = SharedDocumentMerge.merge(pinOne, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(appended == .write(.content(try Self.object(#"{"pinned":["$1",7,"$2","$3"],"org.example":1}"#))))
        #expect(again == .alreadyApplied)
    }

    /// Unpinning removes every copy of the event and keeps the other entries in their order.
    @Test func pinnedUnpinRemovesEveryCopyKeepingOrder() throws {
        // Arrange
        let document = try Self.object(#"{"pinned":["$1","$2","$1",7]}"#)
        let unpin = try Self.pinned(.unpin(try EventId("$1")))

        // Act
        let outcome = SharedDocumentMerge.merge(unpin, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(outcome == .write(.content(try Self.object(#"{"pinned":["$2",7]}"#))))
    }

    /// A move puts the event right before its target or at the end, keeping the others' order; a move already in place
    /// writes nothing.
    @Test func pinnedMoveBeforeAndToEnd() throws {
        // Arrange
        let document = try Self.object(#"{"pinned":["$1","$2","$3"]}"#)
        let threeFirst = try Self.pinned(.move(try EventId("$3"), .before(try EventId("$1"))))
        let oneLast = try Self.pinned(.move(try EventId("$1"), .end))
        let threeLast = try Self.pinned(.move(try EventId("$3"), .end))
        let oneBeforeTwo = try Self.pinned(.move(try EventId("$1"), .before(try EventId("$2"))))

        // Act
        let movedFirst = SharedDocumentMerge.merge(threeFirst, onto: .present(document), policy: .waitForUser)
        let movedLast = SharedDocumentMerge.merge(oneLast, onto: .present(document), policy: .waitForUser)
        let inPlaceLast = SharedDocumentMerge.merge(threeLast, onto: .present(document), policy: .waitForUser)
        let inPlaceBefore = SharedDocumentMerge.merge(oneBeforeTwo, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(movedFirst == .write(.content(try Self.object(#"{"pinned":["$3","$1","$2"]}"#))))
        #expect(movedLast == .write(.content(try Self.object(#"{"pinned":["$2","$3","$1"]}"#))))
        #expect(inPlaceLast == .alreadyApplied)
        #expect(inPlaceBefore == .alreadyApplied)
    }

    /// Moving an event that is not pinned, or before a target that is not pinned, fails the precondition and hands the
    /// latest copy back, without a write.
    @Test func pinnedMoveOfAMissingEventOrTargetFailsThePrecondition() throws {
        // Arrange
        let document = try Self.object(#"{"pinned":["$1","$2"]}"#)
        let missingEvent = try Self.pinned(.move(try EventId("$9"), .end))
        let missingTarget = try Self.pinned(.move(try EventId("$1"), .before(try EventId("$9"))))

        // Act
        let eventOutcome = SharedDocumentMerge.merge(missingEvent, onto: .present(document), policy: .waitForUser)
        let targetOutcome = SharedDocumentMerge.merge(missingTarget, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(eventOutcome == .preconditionFailed(.present(document)))
        #expect(targetOutcome == .preconditionFailed(.present(document)))
    }

    /// A `pinned` that is not an array needs the user's attention; told to replace it, a pin writes a list of the one
    /// event and keeps the unknown top-level key.
    @Test func pinnedUndecodableListFollowsThePolicy() throws {
        // Arrange
        let document = try Self.object(#"{"pinned":"junk","org.example":1}"#)
        let pin = try Self.pinned(.pin(try EventId("$1")))

        // Act
        let waiting = SharedDocumentMerge.merge(pin, onto: .present(document), policy: .waitForUser)
        let replaced = SharedDocumentMerge.merge(pin, onto: .present(document), policy: .replace)

        // Assert
        #expect(waiting == .needsAttention(pin.key))
        #expect(replaced == .write(.content(try Self.object(#"{"pinned":["$1"],"org.example":1}"#))))
    }

    /// The keyed edit of `patch` on the room's pinned events.
    static func pinned(_ patch: PinnedPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.pinnedEvents(room, patch))
    }

    /// The object a JSON text encodes, numbers and member order as written.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}
