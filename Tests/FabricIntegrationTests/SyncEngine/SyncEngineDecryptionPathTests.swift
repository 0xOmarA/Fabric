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

/// Every write that stores encrypted events hands them to EI's decryption in the same transaction (EI 1.20 "every
/// path"; DC 7.3 step 5, 8.7, 8.9; C90). Bob's nio builds every Megolm session and ciphertext and shares the keys over
/// Olm, so the plaintext checked here comes from an implementation Fabric shares no code with.
@Suite(.scratchDirectory)
struct SyncEngineDecryptionPathTests {
    /// PN-S33's 14 placeholders: Bob sends 40 encrypted messages while Alice's engine is stopped, so the next sync is
    /// limited and leaves a gap before its newest messages. A `/messages` page through a settlement over the engine
    /// owner's decryption service fills the gap, and every one of the 40 messages is decrypted: none is left a
    /// placeholder with neither a decrypted payload nor an undecryptable row, which late keys could never find again.
    /// The lease's own controller, which the app's timelines and the host's `paginate` line keep, is built by
    /// `AccountRuntime.paginationController`; `LeasePaginationDecryptionTests` checks that wiring's sources.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func encryptedMessagesPagedIntoALimitedSyncGapDecrypt() async throws {
        try await EngineFixture.with(suite: "fix-paged-decrypt") { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            var sent: [EventId] = []
            for index in 0..<40 {
                sent.append(try await bob.sendText("paged \(index)", to: room))
            }
            let events = sent
            let newest = try #require(events.last)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(newest, in: room, snapshot) }
            let order = StoredOrder(rows: try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) })
            let gap = try #require(order.mainGaps.last.flatMap(GapIDs.parse))
            let placedBeforePage = events.filter { order.mainEvents.contains($0.rawValue) }.count
            let settlement = FetchedEventSettlement(account: fixture.alice, payloads: DecryptionPayloads(decryption: owner.crypto.decryption))
            let exchange = PageExchange(
                sender: fixture.net.coordinator, account: fixture.net.account, writer: owner.writer, settlement: settlement,
                anomalies: RoomAnomalies(kinds: owner.kinds), time: .system)
            let focus = ContextLoader(
                sender: fixture.net.coordinator, account: fixture.net.account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: .system)
            let threads = ThreadLoader(
                sender: fixture.net.coordinator, account: fixture.net.account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: .system)
            let controller = PaginationController(exchange: exchange, readers: owner.readers, focus: focus, threads: threads)

            // Act
            _ = await controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(50)))
            let placed = try await owner.read { snapshot throws(StoreFailure) in
                var placed: [EventId] = []
                for event in events where try EngineProbes.placed(event, in: room, snapshot) {
                    placed.append(event)
                }
                return placed
            }
            let bodies = try await owner.read { snapshot throws(StoreFailure) in
                var bodies: [String?] = []
                for event in events {
                    bodies.append(try EngineProbes.decryptedBody(event, snapshot))
                }
                return bodies
            }
            await bob.stop()

            // Assert
            #expect(placedBeforePage < 40)
            #expect(placed == events)
            #expect(bodies == (0..<40).map { "paged \($0)" })
            await owner.release()
        }
    }

    /// DC 8.9 and C90 through the stream: the response that carries Bob's encrypted thread root and message serves his
    /// encrypted thread reply only bundled in the root (`m.thread.latest_event`, as MSC3856 servers serve a reply the
    /// timeline left out), and also carries a redaction of the message that the server served unredacted. The bundled
    /// reply decrypts in that response's transaction like a timeline event, and the redacted message is never
    /// decrypted: it has neither a decrypted payload nor an undecryptable row, so no plaintext of it was written.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func syncDecryptsBundledReplyAndNeverARedactedMessage() async throws {
        try await EngineFixture.with(suite: "fix-sync-decrypt") { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let since = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            let root = try await bob.sendText("thread root", to: room)
            let reply = try await bob.sendThreadReply("bundled reply", root: root, to: room)
            let message = try await bob.sendText("redacted in the same response", to: room)
            let body = try CraftedSyncBody(
                server: try await fixture.directSync(after: since), room: room, bundling: reply, into: root, redacting: message, by: bob.account.userID)
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .replace(ReplacementResponse(status: 200, body: .text(body.text)), forward: .never),
                times: 1)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) == body.nextBatch }
            let rootBody = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(root, snapshot) }
            let replyBody = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(reply, snapshot) }
            let replyPlaced = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(reply, in: room, snapshot) }
            let redacted = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.redacted(message, snapshot) }
            let messageRecord = try await owner.read { snapshot throws(StoreFailure) in try DecryptionRecord.of(message, snapshot) }
            await bob.stop()

            // Assert
            #expect(body.timelineEvents == [root.rawValue, message.rawValue, body.redaction.rawValue])
            #expect(rootBody == "thread root")
            #expect(replyBody == "bundled reply")
            #expect(!replyPlaced)
            #expect(redacted)
            #expect(messageRecord == .none)
            await owner.release()
        }
    }
}

/// What EI stored for an event.
enum DecryptionRecord: Sendable, Equatable {
    /// A decrypted payload.
    case decrypted
    /// An undecryptable row.
    case undecryptable
    /// Neither.
    case none

    /// The record of `event`; an event that is not interned has none.
    static func of(_ event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> DecryptionRecord {
        guard case .interned(let reference) = try snapshot.lookup(event) else {
            return .none
        }
        switch try DecryptedPayloadReader().read(reference.nid, in: snapshot) {
        case .decrypted: return .decrypted
        case .undecryptable: return .undecryptable
        case .noRecord: return .none
        }
    }
}

/// Tuwunel's own `/sync` body for Alice, changed the way a server may serve it: Bob's thread reply leaves the
/// timeline and is bundled in its root as `m.thread.latest_event`, and a redaction of a message the body still serves
/// unredacted is appended to the timeline.
struct CraftedSyncBody: Sendable {
    /// The changed body.
    let text: String
    /// Its `next_batch`.
    let nextBatch: SyncToken
    /// The appended redaction.
    let redaction: EventId
    /// The room's timeline event IDs in the changed body, in order.
    let timelineEvents: [String]

    /// Changes `server`'s body for `room`: `reply` moves into `root`'s bundle, and a redaction of `target` by `sender`
    /// follows the timeline's events.
    init(server: JSONDocument, room: RoomId, bundling reply: EventId, into root: EventId, redacting target: EventId, by sender: UserId) throws {
        let path: [JSONKey] = ["rooms", "join", JSONKey(room.rawValue), "timeline", "events"]
        let original = try server.root.value()
        guard case .array(let events) = try Self.value(at: path, in: original) else {
            throw CraftedSyncError.missing("the room's timeline")
        }
        guard let replyEvent = events.first(where: { Self.id(of: $0) == reply.rawValue }),
            let targetEvent = events.first(where: { Self.id(of: $0) == target.rawValue }),
            case .object(let targetObject) = targetEvent, case .number(let sent)? = targetObject["origin_server_ts"]
        else {
            throw CraftedSyncError.missing("the reply or the redacted message")
        }
        let redaction = try EventId("$crafted-redaction-\(target.rawValue.dropFirst())")
        let redactionEvent: JSONValue = [
            "event_id": .string(redaction.rawValue), "sender": .string(sender.rawValue), "type": "m.room.redaction",
            "origin_server_ts": .number(sent), "redacts": .string(target.rawValue), "content": ["redacts": .string(target.rawValue)],
        ]
        var changed: [JSONValue] = []
        for event in events where Self.id(of: event) != reply.rawValue {
            guard Self.id(of: event) == root.rawValue, case .object(var object) = event else {
                changed.append(event)
                continue
            }
            var unsigned: JSONObject
            if case .object(let present)? = object["unsigned"] {
                unsigned = present
            } else {
                unsigned = JSONObject()
            }
            unsigned["m.relations"] = ["m.thread": ["latest_event": replyEvent, "count": 1, "current_user_participated": false]]
            object["unsigned"] = .object(unsigned)
            changed.append(.object(object))
        }
        changed.append(redactionEvent)
        let body = try Self.replacing(at: path, in: original, with: .array(changed))
        text = String(decoding: body.encoded(), as: UTF8.self)
        nextBatch = try SyncToken(try server.root.decode(String.self, at: "next_batch"))
        self.redaction = redaction
        timelineEvents = changed.compactMap(Self.id(of:))
    }

    /// The `event_id` of an event value.
    private static func id(of event: JSONValue) -> String? {
        guard case .object(let object) = event, case .string(let id)? = object["event_id"] else {
            return nil
        }
        return id
    }

    /// The value at `path` in `value`.
    private static func value(at path: [JSONKey], in value: JSONValue) throws -> JSONValue {
        guard let key = path.first else {
            return value
        }
        guard case .object(let object) = value, let member = object[key] else {
            throw CraftedSyncError.missing(key.rawValue)
        }
        return try Self.value(at: Array(path.dropFirst()), in: member)
    }

    /// `value` with the value at `path` replaced by `replacement`.
    private static func replacing(at path: [JSONKey], in value: JSONValue, with replacement: JSONValue) throws -> JSONValue {
        guard let key = path.first else {
            return replacement
        }
        guard case .object(var object) = value, let member = object[key] else {
            throw CraftedSyncError.missing(key.rawValue)
        }
        object[key] = try replacing(at: Array(path.dropFirst()), in: member, with: replacement)
        return .object(object)
    }
}

/// Why a `/sync` body could not be changed.
enum CraftedSyncError: Error {
    /// The body lacks this member or event.
    case missing(String)
}
