import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// Encrypted events that a response outside the stream stores reach EI's decryption in the storing transaction
/// (EI 1.20 "every path"; DC 7.3 step 5, 8.8, 8.9). Late keys find waiting events only through their undecryptable
/// rows, so an encrypted event stored without being handed over stays a placeholder for good (PN-S33's 14 events
/// placed by the notification gap fill). The scripted server is a weaker oracle; `SyncEngineDecryptionPathTests`
/// decrypts real Megolm events from nio through tuwunel on the same paths.
@Suite(.serialized, .scratchDirectory)
struct FetchedEventDecryptionTests {
    /// A `/messages` page into a gap carrying two encrypted messages, a plain one, a redaction of the first encrypted
    /// message and, bundled in the second, an encrypted thread reply: the second message and its bundled reply are
    /// handed to decryption in the page's commit, with the container room; the plain message is not encrypted and the
    /// redacted one never is decrypted.
    @Test func encryptedEventsOfAPageReachDecryptionExceptRedacted() async throws {
        // Arrange
        let payloads = RecordingPayloads()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fd", head: 31), payloads: payloads)
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let room = fixture.room.room
        let reply = FetchedEvents.encrypted("$fdreply", room: room, at: 6)
        let page: JSONValue = [
            "start": "t21", "end": "t1",
            "chunk": [
                FetchedEvents.encrypted("$fdsecond", room: room, at: 5, bundling: reply), FetchedEvents.redaction("$fdredact", of: "$fdfirst", room: room, at: 4),
                FetchedEvents.encrypted("$fdfirst", room: room, at: 3), FetchedEvents.plain("$fdplain", room: room, at: 2),
            ],
        ]
        await fixture.server.script(.messages, .body(page))

        // Act
        let result = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))

        // Assert
        guard case .paged(let report) = result else {
            Issue.record("unexpected result \(result)")
            return
        }
        #expect(report.placed == 4)
        #expect(payloads.handed == [HandedEvent(room: room, event: try EventId("$fdsecond")), HandedEvent(room: room, event: try EventId("$fdreply"))])
    }

    /// An encrypted event fetched by ID (a reply's quoted original, a thread root) is stored unplaced and handed to
    /// decryption in the same transaction.
    @Test func encryptedEventFetchedByIdReachesDecryption() async throws {
        // Arrange
        let payloads = RecordingPayloads()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fi", head: 21), payloads: payloads)
        try await fixture.createRoom()
        let room = fixture.room.room
        let quoted = try EventId("$fiquoted")
        await fixture.server.script(.event, .body(FetchedEvents.encrypted(quoted.rawValue, room: room, at: 7)))
        let loader = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: payloads), time: fixture.time)

        // Act
        let load = await loader.load(quoted, in: room, trace: .random())

        // Assert
        guard case .stored(let loaded) = load else {
            Issue.record("not stored: \(load)")
            return
        }
        #expect(loaded.placement == .unplaced)
        #expect(payloads.handed == [HandedEvent(room: room, event: quoted)])
    }
}

/// One event handed to decryption, with the container room it was handed with.
struct HandedEvent: Sendable, Equatable {
    /// The container room.
    let room: RoomId
    /// The event.
    let event: EventId
}

/// The payload side of a store that records which stored encrypted events reach decryption, in hand-over order.
final class RecordingPayloads: FetchedEventPayloads {
    /// The events handed over so far.
    private let recorded = Mutex<[HandedEvent]>([])

    /// An empty record.
    init() {}

    /// Nothing is stored, so nothing is erased.
    func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Records `events` with `room`.
    func decryptStored(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        recorded.withLock { $0 += events.map { HandedEvent(room: room, event: $0.id) } }
    }

    /// The events handed over so far.
    var handed: [HandedEvent] {
        recorded.withLock { $0 }
    }
}

/// Events of a scripted response outside the stream, all sent by the room's peer.
enum FetchedEvents {
    /// An `m.room.encrypted` Megolm event `id` at server time `at`, carrying `bundling` as its thread's latest reply.
    static func encrypted(_ id: String, room: RoomId, at time: Int64, bundling latest: JSONValue? = nil) -> JSONValue {
        let content: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEhAbsCipherText", "session_id": "c2Vzc2lvbmZvcmZldGNoZWRldmVudHM",
            "sender_key": "c2VuZGVya2V5Zm9yZmV0Y2hlZGV2ZW50cw", "device_id": "PEERDEVICE",
        ]
        guard let latest else {
            return envelope(id, type: "m.room.encrypted", room: room, at: time, content: content)
        }
        return envelope(
            id, type: "m.room.encrypted", room: room, at: time, content: content,
            extra: [JSONObject.Member(key: "unsigned", value: ["m.relations": ["m.thread": ["latest_event": latest, "count": 1, "current_user_participated": false]]])])
    }

    /// A plain `m.room.message` `id`.
    static func plain(_ id: String, room: RoomId, at time: Int64) -> JSONValue {
        envelope(id, type: "m.room.message", room: room, at: time, content: ["msgtype": "m.text", "body": "plain"])
    }

    /// A redaction `id` of `target` (room version 10: `redacts` at the top level).
    static func redaction(_ id: String, of target: String, room: RoomId, at time: Int64) -> JSONValue {
        envelope(id, type: "m.room.redaction", room: room, at: time, content: [:], extra: [JSONObject.Member(key: "redacts", value: .string(target))])
    }

    /// The envelope of one event with `extra` members.
    private static func envelope(
        _ id: String, type: String, room: RoomId, at time: Int64, content: JSONValue, extra: [JSONObject.Member] = []
    ) -> JSONValue {
        .object(
            JSONObject(
                members: [
                    JSONObject.Member(key: "event_id", value: .string(id)), JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                    JSONObject.Member(key: "sender", value: "@peer:server.example"), JSONObject.Member(key: "type", value: .string(type)),
                    JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(1_700_000_000_000 + time))),
                    JSONObject.Member(key: "content", value: content),
                ] + extra))
    }
}
