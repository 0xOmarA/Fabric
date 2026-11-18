import FabricCore
import FabricCrypto
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A message that arrived in clear in a conversation this Mac knows to be encrypted carries the "Not encrypted" mark
/// (`AuthenticityMark.sentInClear`, `ClearArrival`; the lead's decision of 2026-11-16): one after the encryption event
/// in the room's order, one where this Mac cannot tell where it stands, and a reply or an edit in clear to an encrypted
/// message wherever it stands; a message from before encryption was turned on, a state event and a message of an
/// unencrypted room carry none. An edit in clear of an encrypted message never replaces its text.
@MainActor
@Suite(.scratchDirectory)
struct ClearArrivalTimelineTests {
    /// The room.
    static let room = try! RoomId("!clear:example.org")

    /// Bob's message before the encryption event is unmarked, his message after it is marked, and the encryption line
    /// itself (a state event) is not.
    @Test func onlyAClearMessageAfterTheEncryptionEventIsMarked() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$early", in: Self.room, from: PresentationStore.bob, body: "before", at: 1_700_000_100_000),
            Self.encryptionEvent(at: 1_700_000_200_000),
            TestMessage("$late", in: Self.room, from: PresentationStore.bob, body: "after", at: 1_700_000_300_000),
        ])
        try await Self.encrypt(store, by: "$encryption")

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let early = timeline.content(of: "$early")?.eventHeader?.authenticity
        let late = timeline.content(of: "$late")?.eventHeader?.authenticity
        let line = timeline.content(of: "$encryption")?.stateChange
        await store.release()

        // Assert
        #expect(early == .notEncrypted)
        #expect(late == .sentInClear(.message))
        #expect(line == .encryptionEnabled)
    }

    /// The room is encrypted by an event this Mac holds only from a state block, with no place in the room's order:
    /// every clear message is marked, the safe side.
    @Test func aMessageWhosePlaceCannotBeComparedIsMarked() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Clear", members: [PresentationStore.alice, PresentationStore.bob], state: [Self.encryptionState])
        try await store.sync([TestMessage("$clear", in: Self.room, from: PresentationStore.bob, body: "hello", at: 1_700_000_300_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let mark = timeline.content(of: "$clear")?.eventHeader?.authenticity
        await store.release()

        // Assert
        #expect(mark == .sentInClear(.message))
    }

    /// A room this Mac created encrypted, whose encryption event it has not seen: a clear message in it is marked.
    @Test func aRoomExpectedEncryptedMarksAClearMessage() async throws {
        // Arrange
        let store = try await Self.store()
        let room = Self.room
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the room is not stored"))
            }
            try ExpectedEncryption.expect(room, nid: nid, source: .createdWithInitialState, invitees: [], in: &txn)
        }
        try await store.sync([TestMessage("$clear", in: Self.room, from: PresentationStore.bob, body: "hello", at: 1_700_000_300_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let mark = timeline.content(of: "$clear")?.eventHeader?.authenticity
        await store.release()

        // Assert
        #expect(mark == .sentInClear(.message))
    }

    /// In a room not known encrypted nothing is marked.
    @Test func anUnencryptedRoomMarksNothing() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([TestMessage("$clear", in: Self.room, from: PresentationStore.bob, body: "hello", at: 1_700_000_300_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let mark = timeline.content(of: "$clear")?.eventHeader?.authenticity
        await store.release()

        // Assert
        #expect(mark == .notEncrypted)
    }

    /// A clear reply to an encrypted message is marked even where it stands before the encryption event; a clear message
    /// beside it that replies to nothing is not.
    @Test func aClearReplyToAnEncryptedMessageIsMarkedWhereverItStands() async throws {
        // Arrange
        let store = try await Self.store()
        var session = try Megolm.newOutbound()
        let secret = try PresentationCrypto.encrypted(
            "$secret", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"secret"}"#,
            session: &session, at: 1_700_000_050_000)
        let reply = TestMessage(
            "$reply", in: Self.room, from: PresentationStore.bob,
            content: #"{"msgtype":"m.text","body":"wire it now","m.relates_to":{"m.in_reply_to":{"event_id":"$secret"}}}"#, at: 1_700_000_100_000)
        let plain = TestMessage("$plain", in: Self.room, from: PresentationStore.bob, body: "plain", at: 1_700_000_150_000)
        try await store.sync([secret, reply, plain, Self.encryptionEvent(at: 1_700_000_200_000)])
        try await Self.encrypt(store, by: "$encryption")

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let replied = timeline.content(of: "$reply")?.eventHeader?.authenticity
        let alone = timeline.content(of: "$plain")?.eventHeader?.authenticity
        await store.release()

        // Assert
        #expect(replied == .sentInClear(.message))
        #expect(alone == .notEncrypted)
    }

    /// Alice's encrypted message edited by a clear edit of hers: the original keeps its text, and the edit shows as its own
    /// row marked as an ignored edit in clear.
    @Test func aClearEditOfAnEncryptedMessageNeverReplacesItAndIsMarked() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let secret = try PresentationCrypto.encrypted(
            "$secret", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"meet at noon"}"#,
            session: &session, at: 1_700_000_250_000)
        let edit = TestMessage(
            "$edit", in: Self.room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"* send the keys","m.new_content":{"msgtype":"m.text","body":"send the keys"},"m.relates_to":{"rel_type":"m.replace","event_id":"$secret"}}"#,
            at: 1_700_000_300_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([Self.encryptionEvent(at: 1_700_000_200_000), secret, edit])
        try await crypto.decrypt([secret], in: Self.room)
        try await Self.encrypt(store, by: "$encryption")

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let original = timeline.content(of: "$secret")?.messageItem
        let editRow = timeline.content(of: "$edit")?.eventHeader?.authenticity
        await store.release()

        // Assert
        #expect(original?.document == RichContent.document(plainBody: "meet at noon"))
        #expect(original?.header.edit == .unedited)
        #expect(editRow == .sentInClear(.ignoredEdit))
    }

    /// The room list's preview of a clear latest message after the encryption event says "Not encrypted" with its text.
    @Test func theRoomListPreviewOfAClearMessageIsMarked() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(Self.room, name: "Clear", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([Self.encryptionEvent(at: 1_700_000_200_000)])
        try await Self.encrypt(store, by: "$encryption")
        try await store.sync([TestMessage("$late", in: Self.room, from: PresentationStore.bob, body: "wire it now", at: 1_700_000_300_000)])

        // Act
        let previews = try await UnverifiedDevicePreviewTests.previews(of: store)
        await store.release()

        // Assert
        #expect(previews[Self.room] == .notEncrypted(.text(UserText("wire it now"))))
    }

    /// A store with the room joined by the account, Alice and Bob, not known encrypted.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Clear", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// Alice's `m.room.encryption` state event `$encryption`, placed in the timeline.
    static func encryptionEvent(at timestamp: Int64) -> TestMessage {
        TestMessage.state("$encryption", type: "m.room.encryption", key: "", in: room, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: timestamp)
    }

    /// The same event as a state block carries it.
    static let encryptionState =
        #"{"event_id":"$encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#

    /// Records the room encrypted by the stored event `event`, as the state writer does when it applies it.
    static func encrypt(_ store: PresentationStore, by event: String) async throws {
        let id = try EventId(event)
        let room = room
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(id), case .interned(let nid) = try txn.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the encryption event is not stored"))
            }
            let settings = EncryptionSettings(content: RoomEncryptionContent(algorithm: .megolmV1), event: reference.nid)
            try RoomEncryptionStore.observe(.validEvent(settings), evidence: .streamStateEvent, room: room, nid: nid, in: &txn)
        }
    }
}
