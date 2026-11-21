import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `m.recent_emoji` follows what the user sends, through the production runtime (`ProcessRuntime` over tuwunel,
/// `recent_emoji.md`, DC 13.3): a reaction or a message submitted to the account's inbox as the window submits it is
/// sent, and the runtime records each emoji it used in the server's document, which another client of the user reads,
/// except the emoji of text sent into an encrypted room, which are counted on this Mac alone (`OwnEmojiUses`).
@Suite(.serialized, .scratchDirectory)
struct RecentEmojiRuntimeTests {
    /// The proxy hold for the first send's answer in the reversed-answer scenario.
    private static let earlierAnswerHold = "earlier emoji send"

    /// The document the user's other client left: the party popper used three times, the thumbs up once, then an
    /// entry no schema allows.
    static let seeded: JSONValue = [
        "recent_emoji": [["emoji": "🎉", "total": 3], ["emoji": "👍", "total": 1], ["emoji": "💥", "total": -2]],
    ]

    /// A reaction moves its key to the front with its total incremented, and the entry that does not conform is
    /// dropped; a message then records each distinct emoji of its body, so the last new one ends up first.
    @Test
    func reactionsAndMessagesSentThroughTheRuntimeUpdateRecentEmoji() async throws {
        try await RuntimeScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("emoji")
            let room = try await scenario.emojiRoom(as: device)
            let target = try await scenario.sendText("lunch at noon?", in: room, as: device)
            try await scenario.putAccountData("m.recent_emoji", Self.seeded, as: device)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            _ = try await scenario.untilStored("the runtime to store the room", in: owner) { snapshot throws(StoreFailure) -> Bool? in
                try EmojiRoomProbe.isStored(room, in: snapshot) ? true : nil
            }
            let reaction = TransactionId.generate()
            let message = TransactionId.generate()

            // Act
            _ = try await owner.submitter.submit(try Command(try Self.reaction("👍", to: target, in: room, transaction: reaction), lane: .serial(.room(room)), origin: .ui))
            let afterReaction = try await scenario.recentEmoji(of: device, onceSent: reaction, by: owner)
            _ = try await owner.submitter.submit(try Command(try Self.text("🌮 for 🎉 and 🌮", in: room, transaction: message), lane: .serial(.room(room)), origin: .ui))
            let afterMessage = try await scenario.recentEmoji(of: device, onceSent: message, by: owner)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(afterReaction == [RecentUse(emoji: "👍", total: 2), RecentUse(emoji: "🎉", total: 3)])
            #expect(afterMessage == [RecentUse(emoji: "🎉", total: 4), RecentUse(emoji: "🌮", total: 1), RecentUse(emoji: "👍", total: 2)])
        }
    }

    /// The emoji of a message sent into an encrypted room never reach the server: after the message is sent the server's
    /// document is still the one the other client left, and the store counts the fox on this Mac, where the picker's
    /// recents and frequents list it. A reaction in the same room still moves its key to the front of the synced list.
    @Test
    func textInAnEncryptedRoomCountsItsEmojiOnThisMacOnly() async throws {
        try await RuntimeScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("emoji-encrypted")
            let room = try await scenario.emojiRoom(as: device, encrypted: true)
            let target = try await scenario.sendText("lunch at noon?", in: room, as: device)
            try await scenario.putAccountData("m.recent_emoji", Self.seeded, as: device)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            _ = try await scenario.untilStored("the runtime to store the room", in: owner) { snapshot throws(StoreFailure) -> Bool? in
                try EmojiRoomProbe.isStored(room, in: snapshot) ? true : nil
            }
            let message = TransactionId.generate()
            let reaction = TransactionId.generate()

            // Act
            _ = try await owner.submitter.submit(try Command(try Self.text("a 🦊 for you", in: room, transaction: message), lane: .serial(.room(room)), origin: .ui))
            let afterMessage = try await scenario.recentEmoji(of: device, onceSent: message, by: owner)
            _ = try await owner.submitter.submit(try Command(try Self.reaction("👍", to: target, in: room, transaction: reaction), lane: .serial(.room(room)), origin: .ui))
            let afterReaction = try await scenario.recentEmoji(of: device, onceSent: reaction, by: owner)
            let own = try await owner.readers.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }.value
            let order = try await scenario.localRecentEmoji(afterReaction, in: owner)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(afterMessage == [RecentUse(emoji: "🎉", total: 3), RecentUse(emoji: "👍", total: 1), RecentUse(emoji: "💥", total: -2)])
            #expect(afterReaction == [RecentUse(emoji: "👍", total: 2), RecentUse(emoji: "🎉", total: 3)])
            #expect(own.map(\.emoji) == ["👍", "🦊"])
            #expect(own.map(\.stayedTotal) == [0, 1])
            #expect(order.recent == ["👍", "🎉", "🦊"])
            #expect(order.frequent == ["🎉", "👍", "🦊"])
        }
    }

    /// Two rooms have independent send lanes. An older answer held at the proxy must count when released and keep
    /// the order set by the sends, including an emoji both messages used.
    @Test(arguments: [false, true])
    func reversedAnswersKeepSendingOrder(encrypted: Bool) async throws {
        try await RuntimeScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let device = try await scenario.signIn("emoji-order")
            let earlierRoom = try await scenario.emojiRoom(as: device, encrypted: encrypted)
            let laterRoom = try await scenario.emojiRoom(as: device, encrypted: encrypted)
            try await scenario.putAccountData("m.recent_emoji", ["recent_emoji": []], as: device)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            _ = try await scenario.untilStored("both rooms to be stored", in: owner) { snapshot throws(StoreFailure) -> Bool? in
                let storedEarlier = try EmojiRoomProbe.isStored(earlierRoom, in: snapshot)
                let storedLater = try EmojiRoomProbe.isStored(laterRoom, in: snapshot)
                return storedEarlier && storedLater ? true : nil
            }
            let earlier = TransactionId.generate()
            let later = TransactionId.generate()
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: "/send/[^/]+/\(earlier.rawValue)$"), .hold(name: Self.earlierAnswerHold, until: .release), times: 1)

            // Act
            let first = try Self.text("🎉 🦊", in: earlierRoom, transaction: earlier)
            let submission = try await owner.submitter.submit(try Command(first, lane: .serial(.room(earlierRoom)), origin: .ui))
            try await Self.waitForEarlierAnswer(earlier, intent: IntentID(submission.id), encrypted: encrypted, owner: owner, scenario: scenario)
            let second = try Self.text("👍 🦊", in: laterRoom, transaction: later)
            _ = try await owner.submitter.submit(try Command(second, lane: .serial(.room(laterRoom)), origin: .ui))
            _ = try await scenario.recentEmoji(of: device, onceSent: later, by: owner)
            let whileHeld = try await owner.readers.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }.value
            _ = try await scenario.proxy.release(name: Self.earlierAnswerHold)
            let serverUses = try await scenario.recentEmoji(of: device, onceSent: earlier, by: owner)
            let order = try await scenario.localRecentEmoji(serverUses, in: owner)
            let own = try await owner.readers.read { snapshot throws(StoreFailure) in try OwnEmojiUses.read(in: snapshot) }.value
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(whileHeld.map(\.emoji) == ["🦊", "👍"])
            #expect(own.map(\.emoji) == ["🦊", "👍", "🎉"])
            #expect(order.recent == ["🦊", "👍", "🎉"])
            #expect(order.frequent == ["🦊", "👍", "🎉"])
            #expect(own.map(\.stayedTotal) == (encrypted ? [2, 1, 1] : [0, 0, 0]))
            #expect(serverUses.count == (encrypted ? 0 : 3))
        }
    }

    /// Waits for the first answer's hold while recording the events that led to it for the runner's hang report.
    private static func waitForEarlierAnswer(
        _ transaction: TransactionId, intent: IntentID, encrypted: Bool, owner: AccountRuntime, scenario: RuntimeScenario
    ) async throws {
        let send = "\(encrypted ? "encrypted" : "plain") emoji send \(transaction.rawValue)"
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await recordSendCommits(send, transaction: transaction, intent: intent, owner: owner, scenario: scenario) }
            group.addTask { await recordSendTraffic(send, transaction: transaction, proxy: scenario.proxy) }
            defer { group.cancelAll() }
            _ = try await PendingWaits.shared.awaiting("the \(send) to reach its answer hold") {
                try await scenario.proxy.awaitPending(.holdsNamed(earlierAnswerHold), .exactly(1))
            }
        }
    }

    /// Records the outgoing row and intent as they change, including a send still waiting for import or a retry.
    private static func recordSendCommits(
        _ send: String, transaction: TransactionId, intent: IntentID, owner: AccountRuntime, scenario: RuntimeScenario
    ) async {
        let commits = owner.feed.subscribeToEveryCommit()
        var wakeups = commits.wakeups.makeAsyncIterator()
        var previous = ""
        do {
            repeat {
                _ = commits.drain()
                let state = try await owner.readers.read { snapshot throws(StoreFailure) in
                    var outgoing = "absent"
                    if case .found(let row) = try OutgoingRows.record(of: transaction, in: snapshot) {
                        outgoing = "\(row.phase)"
                    }
                    var standing = "absent"
                    if case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) {
                        standing = "\(header.state) at \(header.step) after \(header.attempts) attempts"
                    }
                    return "Outgoing phase: \(outgoing). Intent: \(standing)."
                }.value
                if state != previous {
                    writeHeldAnswerDiagnostic(send, "\(state)\n\(scenario.clocks.report)")
                    previous = state
                }
            } while await wakeups.next() != nil
        } catch {
            if !Task.isCancelled {
                writeHeldAnswerDiagnostic(send, "Could not read the store: \(error)")
            }
        }
    }

    /// Records the send and its encryption requests as the listener sees them, including attempts that never reach a hold.
    private static func recordSendTraffic(_ send: String, transaction: TransactionId, proxy: FaultProxy) async {
        var previous = ""
        do {
            while !Task.isCancelled {
                let (pending, mark) = try await proxy.pendingMarked()
                let traffic = try await proxy.log().filter { entry in
                    entry.path.hasSuffix("/\(transaction.rawValue)") || entry.path.contains("/keys/") || entry.path.contains("/sendToDevice/")
                }
                let requests = traffic.map { entry in
                    "\(entry.method) \(entry.path) \(entry.progress) status \(String(describing: entry.status)) faults \(entry.faults)"
                }.joined(separator: "\n")
                let record = "Proxy holds: \(pending.holds). Send and key traffic:\n\(requests)"
                if record != previous {
                    writeHeldAnswerDiagnostic(send, record)
                    previous = record
                }
                _ = try await proxy.awaitChange(since: mark)
            }
        } catch {
            if !Task.isCancelled {
                writeHeldAnswerDiagnostic(send, "Could not read proxy traffic: \(error)")
            }
        }
    }

    /// Writes before the suite watchdog stops a stalled process.
    private static func writeHeldAnswerDiagnostic(_ send: String, _ message: String) {
        FileHandle.standardError.write(Data("Waiting for \(send): \(message)\n".utf8))
    }

    /// The reaction of `key` to `target`, as Room › React builds it, under `transaction`.
    static func reaction(_ key: String, to target: EventId, in room: RoomId, transaction: TransactionId) throws -> SendRoomEventCommand {
        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]
        return SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: relation)]), kind: .reaction, target: .event(target))
    }

    /// A text message of `body`, as the composer sends it, under `transaction`.
    static func text(_ body: String, in room: RoomId, transaction: TransactionId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }
}

/// One entry of `m.recent_emoji` as the server holds it.
struct RecentUse: Sendable, Equatable {
    /// The emoji.
    let emoji: String
    /// Its total, absent when the entry has none that is a number.
    let total: Int64?

    /// The entries the server gave, retaining entries with a malformed total.
    static func entries(in root: JSONView) throws -> [RecentUse] {
        try root.member("recent_emoji").elements().map { entry in
            RecentUse(emoji: try entry.decode(String.self, at: "emoji"), total: try? entry.decode(Int64.self, at: "total"))
        }
    }
}

extension RuntimeScenario {
    /// Creates a private room as `device`'s user, directly at the server, encrypted from its creation when `encrypted`;
    /// returns its ID.
    func emojiRoom(as device: RuntimeDevice, encrypted: Bool = false) async throws -> RoomId {
        let encryption: JSONValue = ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]
        let body: JSONValue =
            encrypted
            ? ["name": "emoji", "preset": "private_chat", "initial_state": [encryption]] : ["name": "emoji", "preset": "private_chat"]
        let created = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try created.document().root.decode(String.self, at: "room_id"))
    }

    /// Sends a text message of `body` into `room` as `device`'s user, directly at the server; returns its event ID.
    func sendText(_ body: String, in room: RoomId, as device: RuntimeDevice) async throws -> EventId {
        let encodedRoom = room.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "!:"))) ?? room.rawValue
        let sent = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(encodedRoom)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(body)]),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "send")
        return try EventId(try sent.document().root.decode(String.self, at: "event_id"))
    }

    /// Replaces the global account data of `type` for `device`'s user, as another client of the user does.
    func putAccountData(_ type: String, _ content: JSONValue, as device: RuntimeDevice) async throws {
        _ = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .put, path: accountDataPath(type, of: device), body: content), bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "account_data")
    }

    /// The server's `m.recent_emoji` of `device`'s user, read once after `owner` sent the event of `transaction` and
    /// settled every `m.recent_emoji` edit. The send's recording queues the edits in the same transaction that records it
    /// sent (DC 13.3), so the wait first needs the positive fact that the event was sent (its row is `sent`, or
    /// reconciled into the `event_txn` link); only then does "no live edit and no live send of the transaction" mean
    /// that every edit the send made has reached the server, and a single GET is the oracle.
    func recentEmoji(of device: RuntimeDevice, onceSent transaction: TransactionId, by owner: AccountRuntime) async throws -> [RecentUse] {
        _ = try await untilStored("the send of \(transaction.rawValue) to reach the server", in: owner) { snapshot throws(StoreFailure) -> Bool? in
            try RecentEmojiSendProbe.wasSent(transaction, in: snapshot) ? true : nil
        }
        _ = try await untilStored("the recent-emoji edits of \(transaction.rawValue) to settle", in: owner) { snapshot throws(StoreFailure) -> Bool? in
            try RecentEmojiSendProbe.liveWork(of: transaction, in: snapshot) == 0 ? true : nil
        }
        let response = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .get, path: accountDataPath("m.recent_emoji", of: device)), bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "account_data")
        return try RecentUse.entries(in: response.document().root)
    }

    /// Waits for sync to commit the server document, then reads the picker's order in that snapshot.
    func localRecentEmoji(_ serverEntries: [RecentUse], in owner: AccountRuntime) async throws -> RecentEmojiOrder {
        try await untilStored("the recent-emoji account data from sync", in: owner) { snapshot throws(StoreFailure) -> RecentEmojiOrder? in
            guard let bytes = try snapshot.query(RecentEmojiDocument.content, NoBindings()).first,
                let document = try? JSONDocument.parse(bytes), (try? RecentUse.entries(in: document.root)) == serverEntries
            else {
                return nil
            }
            return try RecentEmojiOrder.read(in: snapshot)
        }
    }

    /// The path of `device`'s user's global account data of `type`.
    private func accountDataPath(_ type: String, of device: RuntimeDevice) -> String {
        let user = device.user.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "@:"))) ?? ""
        return "/_matrix/client/v3/user/\(user)/account_data/\(type)"
    }
}

/// The recent-emoji document in the store after sync.
private enum RecentEmojiDocument: StoreQuery {
    /// The account's global document.
    case content

    /// No request parameters.
    typealias Bindings = NoBindings
    /// The stored document bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = 'm.recent_emoji'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether the store knows a room.
private enum EmojiRoomProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The number of rows.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// Whether `room` has its `room_meta` row in `snapshot`.
    static func isStored(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        (try snapshot.query(EmojiRoomProbe.ofRoom, room.rawValue).first ?? 0) > 0
    }
}

/// Where a send of the test stands in the store.
private enum RecentEmojiSendProbe: StoreQuery {
    /// The transaction's outgoing row once `sent` (it holds the event), plus its `event_txn` link once reconciled.
    case sent
    /// The live (pending, awaiting observation or parked) send intents of the transaction, plus every live
    /// `m.recent_emoji` edit, which the test's sends are the only source of.
    case liveWork

    /// The transaction ID.
    typealias Bindings = String
    /// The number of rows.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .sent:
            """
            SELECT (SELECT COUNT(*) FROM outgoing WHERE txn_id = ?1 AND event_nid IS NOT NULL)
                 + (SELECT COUNT(*) FROM event_txn WHERE txn_id = ?1)
            """
        case .liveWork:
            """
            SELECT (SELECT COUNT(*) FROM intent WHERE kind = 'sync.sendRoomEvent' AND state IN (1, 2, 3)
                    AND intent_id IN (SELECT intent_id FROM outgoing WHERE txn_id = ?1
                                      UNION SELECT intent_id FROM event_txn WHERE txn_id = ?1))
                 + (SELECT COUNT(*) FROM intent WHERE kind = 'sync.sharedDocumentEdit' AND state IN (1, 2, 3))
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// Whether the event of `transaction` was sent, in `snapshot`.
    static func wasSent(_ transaction: TransactionId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        (try snapshot.query(RecentEmojiSendProbe.sent, transaction.rawValue).first ?? 0) > 0
    }

    /// The live send intents of `transaction` and live edit intents, in `snapshot`.
    static func liveWork(of transaction: TransactionId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(RecentEmojiSendProbe.liveWork, transaction.rawValue).first ?? 0
    }
}
