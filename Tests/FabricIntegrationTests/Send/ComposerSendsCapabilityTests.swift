import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What the composer's sends look like on tuwunel, through the app's production composition (`AppSurfaceScenario`; R086,
/// R021, R009, R083, R084, R027): the server's copy of each event is the oracle, read by the account's other client or by
/// the member it mentions.
///
/// Nothing waits on a clock: each wait is for the account's next commit (`CommitWait`), until the store holds what the
/// next step needs (the room, a sent item's event ID, the remote echo placed in the thread's order).
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct ComposerSendsCapabilityTests {
    /// Two messages typed into a thread's composer: the second's fallback names the first, read from the thread's order
    /// once the first's remote echo arrived, not the root.
    @Test func secondThreadMessageFallsBackToTheFirst() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a91-fallback"), user: "alice") { scenario in
            // Arrange
            let room = try await Self.room(of: scenario, inviting: [])
            let root = try await Self.serverSide(scenario).send("where?", in: room)
            try await Self.untilStored(scenario.surface, "the root") { snapshot throws(StoreFailure) in
                try snapshot.lookup(root).isInterned ? true : nil
            }
            let composer = Self.composer(of: scenario, in: room, timeline: .thread(root: root))

            // Act
            let first = try await Self.send(RichContent.document(plainBody: "the cafe"), through: composer, scenario: scenario)
            try await Self.untilStored(scenario.surface, "the first message in the thread") { snapshot throws(StoreFailure) in
                try StoredThreadFallback.target(inThreadOf: root, in: snapshot) == .latest(first) ? true : nil
            }
            let second = try await Self.send(RichContent.document(plainBody: "at noon"), through: composer, scenario: scenario)
            let served = try await Self.event(second, in: room, scenario: scenario)

            // Assert
            #expect(served.relation?["rel_type"] == "m.thread")
            #expect(served.relation?["event_id"] == .string(root.rawValue))
            #expect(served.relation?["is_falling_back"] == true)
            #expect(served.relation?["m.in_reply_to"] == ["event_id": .string(first.rawValue)])
        }
    }

    /// A file sent into a thread is a thread message on the server: the root's `m.thread` relations list it.
    @Test func fileSentInAThreadIsListedByTheRootsThreadRelations() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a92-thread-file"), user: "alice") { scenario in
            // Arrange
            let room = try await Self.room(of: scenario, inviting: [])
            let root = try await Self.serverSide(scenario).send("photos here", in: room)
            let sends = MediaSends(media: scenario.surface.media, sends: scenario.surface.sends)
            let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))

            // Act
            let outcome = await sends.send(.bytes(png, name: "dot.png"), in: room, placement: .thread(root: root), caption: .none)
            let file = try await Self.untilDelivered(scenario, in: room)
            let listed = try await Self.threadRelations(of: root, in: room, scenario: scenario)

            // Assert
            #expect(outcome == .sent)
            #expect(listed.contains(file))
        }
    }

    /// A pill of the sender and one of Bob: the server's event, as Bob reads it, mentions Bob alone.
    @Test func sendingASelfPillOmitsOwnIdFromMentions() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a93-self-pill"), user: "alice") { scenario in
            // Arrange
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let room = try await Self.room(of: scenario, inviting: [bob.userID])
            try await ServerSide(bob, at: scenario.instance.baseURL).join(room)
            let composer = Self.composer(of: scenario, in: room, timeline: .main)
            let draft = RichDocument(blocks: [
                .paragraph([.mention(.user(scenario.user.userID), [.text("me")]), .text(" and "), .mention(.user(bob.userID), [.text("Bob")])])
            ])

            // Act
            let sent = try await Self.send(draft, through: composer, scenario: scenario)
            let served = try await Self.event(sent, in: room, as: bob, scenario: scenario)

            // Assert
            #expect(served.content["m.mentions"] == ["user_ids": [.string(bob.userID.rawValue)]])
        }
    }

    /// A sticker from the production path is an `m.sticker` on the server with the pack image's body, info and url.
    @Test func stickerSentThroughTheSendPathIsAStickerEvent() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a95-sticker"), user: "alice") { scenario in
            // Arrange
            let room = try await Self.room(of: scenario, inviting: [])
            let image = ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://fabric.test/wave"), body: "Waving hand")
            let sends = StickerSends(sends: scenario.surface.sends, fallback: RootThreadFallback(), capabilities: LiveCapabilities(.member))

            // Act
            let outcome = await sends.send(image, in: room, placement: .main)
            let sticker = try await Self.untilDelivered(scenario, in: room)
            let served = try await Self.event(sticker, in: room, scenario: scenario)

            // Assert
            #expect(outcome == .sent)
            #expect(served.type == "m.sticker")
            #expect(served.content["body"] == "Waving hand")
            #expect(served.content["url"] == "mxc://fabric.test/wave")
            #expect(served.content["info"] == .object(JSONObject()))
        }
    }

    /// A location from a fixed source is an `m.location` on the server with the exact `geo_uri`.
    @Test func locationSentThroughTheSendPathCarriesTheGeoURI() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a95-location"), user: "alice") { scenario in
            // Arrange
            let room = try await Self.room(of: scenario, inviting: [])
            let source = FixedLocationSource(.fix(LocationFix(latitude: 48.137_154, longitude: 11.576_124, altitude: .unknown, accuracy: 12)))
            let sends = LocationSends(sends: scenario.surface.sends, source: source, fallback: RootThreadFallback(), capabilities: LiveCapabilities(.member))

            // Act
            let outcome = await sends.send(in: room, placement: .main)
            let location = try await Self.untilDelivered(scenario, in: room)
            let served = try await Self.event(location, in: room, scenario: scenario)

            // Assert
            #expect(outcome == .sent)
            #expect(served.content["msgtype"] == "m.location")
            #expect(served.content["geo_uri"] == "geo:48.137154,11.576124;u=12")
        }
    }

    /// A sticker and a location sent through the production path into an encrypted room reach the server only as
    /// `m.room.encrypted`, and the account's own store decrypts them to an `m.sticker` event and an `m.location` message.
    @Test func stickerAndLocationInAnEncryptedRoomGoEncrypted() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a95-encrypted"), user: "alice") { scenario in
            // Arrange
            let room = try await Self.room(of: scenario, inviting: [])
            try await Self.encrypt(room, scenario: scenario)
            let account = scenario.user.userID
            try await Self.untilStored(scenario.surface, "the room's encryption") { snapshot throws(StoreFailure) -> Bool? in
                if case .encrypted = try RoomFacts(account: account).encryption(of: room, in: snapshot) { true } else { nil }
            }
            let image = ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://fabric.test/wave"), body: "Waving hand")
            let stickers = StickerSends(sends: scenario.surface.sends, fallback: RootThreadFallback(), capabilities: LiveCapabilities(.member))
            let source = FixedLocationSource(.fix(LocationFix(latitude: 48.137_154, longitude: 11.576_124, altitude: .unknown, accuracy: 12)))
            let locations = LocationSends(
                sends: scenario.surface.sends, source: source, fallback: RootThreadFallback(), capabilities: LiveCapabilities(.member))

            // Act
            let stickerOutcome = await stickers.send(image, in: room, placement: .main)
            let sticker = try await Self.untilDelivered(scenario, in: room)
            let locationOutcome = await locations.send(in: room, placement: .main)
            let location = try await Self.untilDelivered(scenario, in: room, excluding: [sticker])
            let served = [try await Self.event(sticker, in: room, scenario: scenario).type, try await Self.event(location, in: room, scenario: scenario).type]
            let decrypted = try await Self.untilStored(scenario.surface, "both decryptions") { snapshot throws(StoreFailure) -> [String]? in
                guard let stickerType = try Self.decryptedKind(of: sticker, in: snapshot), let locationType = try Self.decryptedKind(of: location, in: snapshot)
                else {
                    return nil
                }
                return [stickerType, locationType]
            }

            // Assert
            #expect(stickerOutcome == .sent)
            #expect(locationOutcome == .sent)
            #expect(served == ["m.room.encrypted", "m.room.encrypted"])
            #expect(decrypted == ["m.sticker", "m.room.message m.location"])
        }
    }

    /// A pill of Bob notifies Bob: his `/notifications` lists the event as a highlight (`.m.rule.is_user_mention`).
    @Test func mentionOfBobIsAHighlightInBobsNotifications() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a97-highlight"), user: "alice") { scenario in
            // Arrange
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let room = try await Self.room(of: scenario, inviting: [bob.userID])
            try await ServerSide(bob, at: scenario.instance.baseURL).join(room)
            let composer = Self.composer(of: scenario, in: room, timeline: .main)
            let draft = RichDocument(blocks: [.paragraph([.text("hi "), .mention(.user(bob.userID), [.text("Bob")])])])

            // Act
            let sent = try await Self.send(draft, through: composer, scenario: scenario)
            let notifications = try await Self.notifications(of: bob, scenario: scenario)

            // Assert
            #expect(notifications[sent] == true)
        }
    }

    // MARK: Support

    /// A room the account's other client creates, inviting `users`, once the app's store holds it.
    static func room(of scenario: AppSurfaceScenario, inviting users: [UserId]) async throws -> RoomId {
        let room = try await serverSide(scenario).createRoom(inviting: users)
        try await untilStored(scenario.surface, "the room") { snapshot throws(StoreFailure) in
            try snapshot.lookup(room).isInterned ? true : nil
        }
        return room
    }

    /// The account's other client.
    static func serverSide(_ scenario: AppSurfaceScenario) -> ServerSide {
        ServerSide(scenario.user, at: scenario.instance.baseURL)
    }

    /// The production composer of `room` on the scenario's surface, writing in `timeline`.
    static func composer(of scenario: AppSurfaceScenario, in room: RoomId, timeline: ThreadSelection) -> ComposerModel {
        ComposerModel(
            room: room, own: scenario.user.userID, timeline: timeline, sender: scenario.surface.sends,
            fallback: StoredThreadFallback(readers: scenario.surface.readers))
    }

    /// Sends `draft` through `composer` and returns the event the server gave it.
    static func send(_ draft: RichDocument, through composer: ComposerModel, scenario: AppSurfaceScenario) async throws -> EventId {
        guard case .sent(let transaction) = await composer.send(draft) else {
            throw ComposerCapabilityError.notSent
        }
        return try await untilStored(scenario.surface, "the sent event") { snapshot throws(StoreFailure) -> EventId? in
            guard let event = try snapshot.query(DeliveredTransactionQuery.event, transaction.rawValue).first else {
                return nil
            }
            return try snapshot.identifier(of: event).interned
        }
    }

    /// The event of this device's one send in `room` that is not among `excluding`, once the server answered it or its
    /// remote echo was stored.
    static func untilDelivered(_ scenario: AppSurfaceScenario, in room: RoomId, excluding: Set<EventId> = []) async throws -> EventId {
        try await untilStored(scenario.surface, "the delivered send") { snapshot throws(StoreFailure) -> EventId? in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            for delivered in try snapshot.query(DeliveredInRoomQuery.events, nid.value) {
                if let event = try snapshot.identifier(of: delivered).interned, !excluding.contains(event) {
                    return event
                }
            }
            return nil
        }
    }

    /// Turns encryption on in `room` as the account's other client, with the spec's Megolm algorithm.
    static func encrypt(_ room: RoomId, scenario: AppSurfaceScenario) async throws {
        let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/state/m.room.encryption/"
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: path, body: ["algorithm": "m.megolm.v1.aes-sha2"]), as: scenario.user
        ).requiring(status: 200..<300, path: "encryption")
    }

    /// The type of `event` as the store decrypted it, with the `msgtype` of a message; `nil` until EI stored a
    /// decryption.
    nonisolated static func decryptedKind(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .interned(let reference) = try snapshot.lookup(event),
            case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot),
            let contents = try? decrypted.payload.contents()
        else {
            return nil
        }
        let type = contents.type.rawValue
        guard type == "m.room.message", let msgtype = try? contents.content.document().root.decode(String.self, at: "msgtype") else {
            return type
        }
        return type + " " + msgtype
    }

    /// The first value `read` finds, read now and after each of the account's commits.
    @discardableResult
    static func untilStored<Value: Sendable>(
        _ surface: AccountSurface, _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = surface.readers
        guard let found = await CommitWait.until(feed: surface.feed, { () async -> Value? in (try? await readers.read(read).value) ?? nil }) else {
            throw CapabilityWaitError.stoppedWaiting(what)
        }
        return found
    }

    /// `event` of `room` as the server serves it to `reader` (the account's other client unless said otherwise).
    static func event(_ event: EventId, in room: RoomId, as reader: TestAccount? = nil, scenario: AppSurfaceScenario) async throws -> ServedEvent {
        let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/event/\(segment(event.rawValue))"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader ?? scenario.user)
            .requiring(status: 200..<300, path: "event")
        guard case .object(let served) = try response.document().root.value(), case .string(let type)? = served["type"],
            case .object(let content)? = served["content"]
        else {
            throw ComposerCapabilityError.malformed
        }
        return ServedEvent(type: type, content: content)
    }

    /// The event IDs the server relates to `root` with `m.thread`.
    static func threadRelations(of root: EventId, in room: RoomId, scenario: AppSurfaceScenario) async throws -> [EventId] {
        let path = "/_matrix/client/v1/rooms/\(segment(room.rawValue))/relations/\(segment(root.rawValue))/m.thread"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: scenario.user)
            .requiring(status: 200..<300, path: "relations")
        return try response.document().root.member("chunk").elements().map { try EventId(try $0.decode(String.self, at: "event_id")) }
    }

    /// Each event `account`'s `/notifications` lists, with whether it is a highlight.
    static func notifications(of account: TestAccount, scenario: AppSurfaceScenario) async throws -> [EventId: Bool] {
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/notifications"), as: account)
            .requiring(status: 200..<300, path: "notifications")
        var found: [EventId: Bool] = [:]
        for notification in try response.document().root.member("notifications").elements() {
            let event = try EventId(try notification.member("event").decode(String.self, at: "event_id"))
            let actions = try notification.member("actions").elements()
            found[event] = actions.contains { action in
                (try? action.decode(String.self, at: "set_tweak")) == "highlight" && (try? action.decode(Bool.self, at: "value")) != false
            }
        }
        return found
    }

    /// `text` as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? text
    }
}

/// An event as the server serves it.
struct ServedEvent: Sendable {
    /// Its type.
    let type: String
    /// Its content.
    let content: JSONObject

    /// Its `m.relates_to`, when it has one.
    var relation: JSONObject? {
        guard case .object(let relation)? = content["m.relates_to"] else {
            return nil
        }
        return relation
    }
}

/// Why a composer capability test could not go on.
enum ComposerCapabilityError: Error {
    /// The send was not recorded or never went out.
    case notSent
    /// The server's answer was not an event.
    case malformed
}

/// Whether an interning lookup found its identifier.
extension InternLookup {
    /// Whether the identifier is interned.
    var isInterned: Bool {
        if case .interned = self { true } else { false }
    }

    /// The identifier, when interned.
    var interned: Value? {
        if case .interned(let value) = self { value } else { nil }
    }
}

/// The event a send became (DC 12.3, 12.6): its `outgoing` row's event once the server answered (`event_nid` is present
/// exactly when the phase is `sent`), or the event the store linked to the transaction when the remote echo reconciled
/// the row. Reconciliation moves a send from the first to the second in one transaction, and may happen before the
/// server's answer is recorded, so only the union is a fact that, once read, stays true; reading `outgoing` alone can
/// miss a send for good.
enum DeliveredTransactionQuery: StoreQuery {
    /// The event of one transaction.
    case event

    /// The transaction ID.
    typealias Bindings = String
    /// The event's integer.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid FROM event_txn WHERE txn_id = ?1
        UNION SELECT event_nid FROM outgoing WHERE txn_id = ?1 AND event_nid IS NOT NULL
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The events this device's sends in one room became, as `DeliveredTransactionQuery` reads them for one transaction.
enum DeliveredInRoomQuery: StoreQuery {
    /// Every delivered send of the room.
    case events

    /// The room's integer.
    typealias Bindings = Int64
    /// The event's integer.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.event_nid FROM event_txn AS t JOIN event AS e ON e.event_nid = t.event_nid WHERE e.room_nid = ?1
        UNION SELECT event_nid FROM outgoing WHERE room_nid = ?1 AND event_nid IS NOT NULL
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
