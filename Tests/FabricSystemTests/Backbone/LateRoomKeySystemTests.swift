import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The first encrypted message of a chat and its room key in every order the server can deliver them (EI 1.20 late
/// keys; C14), on a `ProcessRig` with real tuwunel and nio: bob starts a Megolm session that nio counts as shared with
/// no one (`ext_ei_hold_key`), so his message goes to the server without its key, and sends the key at index 0 to the
/// account's device over a new Olm session (`ext_ei_send_held_key`) exactly when the test says. Whatever the order,
/// the owner shows the message's text without a relaunch and without anyone doing anything, and the inbound Olm
/// session the key opened is in the store, so the next owner of the account answers bob over it without claiming a
/// one-time key of his device.
@Suite(.scratchDirectory)
struct LateRoomKeySystemTests {
    /// The first message and its key in `order`, received by an owner of `role`; the other role then owns the account
    /// and sends bob a message, which he decrypts, with no one-time key claimed by either owner.
    @Test(arguments: [HostRoleArgument.agent, .app], KeyOrder.allCases)
    func firstMessageOpensOnceItsKeyArrivesInEveryOrder(role: HostRoleArgument, order: KeyOrder) async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let owner = try await rig.launch(role)
                let account = try await rig.signIn("late", through: owner)
                let first = try await owner.waitForOwning(account.key)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)
                let session = try await bob.holdKey(of: room)

                // Act
                let delivery = try await order.deliver(session: session, in: room, to: account, through: owner, bob: bob, rig: rig)
                let opened = try await rig.readable(delivery.message, account: account, through: owner)
                let successor = try await rig.nextOwner(after: owner, generation: first, account: account)
                try await successor.submitText("reply", to: room, account: account.key)
                try await rig.settle()
                try await bob.syncOnce()
                let reply = bob.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "reply" }
                let claims = try await owner.listener.log().filter { $0.path == HandoverCryptoPeer.claimPath }
                    + (try await successor.listener.log().filter { $0.path == HandoverCryptoPeer.claimPath })

                // Assert
                #expect((delivery.waiting != nil) == order.waits)
                #expect(delivery.waiting?.body == nil)
                #expect((delivery.waiting?.undecryptable != nil) == order.waits)
                #expect(delivery.oneAnswer == (order.sharesOneAnswer ? OneAnswer(carriesTheMessage: true, carriesToDevice: true, listedFirst: order.listedFirst) : nil))
                #expect(opened.body == "from bob")
                #expect(opened.undecryptable == nil)
                #expect(reply.map { try? $0.data.decode(Bool.self, at: "decrypted") } == [true])
                #expect(claims.isEmpty)
            }
        }
    }

    /// The agent places bob's first message before its key; the app takes the account over while the key is still
    /// on its way, shows the message as undecryptable as the agent did, receives the key itself and shows the text;
    /// it then answers bob over the Olm session the key opened, claiming no one-time key.
    @Test func keyArrivingAfterTheHandoverOpensTheAgentsMessageInTheApp() async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let agent = try await rig.launch(.agent)
                let account = try await rig.signIn("handover", through: agent)
                let first = try await agent.waitForOwning(account.key)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)
                _ = try await bob.holdKey(of: room)
                let opening = try await bob.sendText("from bob", to: room)
                let placedByTheAgent = try await rig.applied(opening, account: account, through: agent)
                let app = try await rig.launch(.app)
                try await rig.settle()
                let next = try await app.waitForOwning(account.key, after: first)
                let inheritedByTheApp = try #require(try await app.eventStates([opening], account: account.key).first)

                // Act
                try await bob.sendHeldKey(of: room, to: account)
                let opened = try await rig.readable(opening, account: account, through: app)
                try await app.submitText("reply", to: room, account: account.key)
                try await rig.settle()
                try await bob.syncOnce()
                let reply = bob.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "reply" }
                let claims = try await app.listener.log().filter { $0.path == HandoverCryptoPeer.claimPath }

                // Assert
                #expect(placedByTheAgent.body == nil)
                #expect(placedByTheAgent.undecryptable != nil)
                #expect(next == first + 1)
                #expect(inheritedByTheApp.body == nil)
                #expect(inheritedByTheApp.undecryptable != nil)
                #expect(opened.body == "from bob")
                #expect(reply.map { try? $0.data.decode(Bool.self, at: "decrypted") } == [true])
                #expect(claims.isEmpty)
            }
        }
    }
}

/// The order in which the owner receives bob's first message and its room key.
enum KeyOrder: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The key in one sync answer, applied before bob sends the message, which comes in a later one.
    case keyThenMessage
    /// The message in one sync answer, placed undecryptable, its key in a later one.
    case messageThenKey
    /// As `messageThenKey`, with two minutes of the rig's clocks between the message and its key: past the decryption
    /// grace (8 s), the key request's wait (10 s) and four long polls.
    case messageThenKeyMuchLater
    /// Both in one sync answer, the key first on the server, the answer as tuwunel writes it (`to_device` first).
    case oneAnswerKeyFirst
    /// Both in one sync answer, the message first on the server.
    case oneAnswerMessageFirst
    /// Both in one sync answer, the key first on the server, the answer's rooms moved before `to_device`.
    case oneAnswerKeyFirstRoomsListedFirst
    /// Both in one sync answer, the message first on the server, the answer's rooms moved before `to_device`.
    case oneAnswerMessageFirstRoomsListedFirst

    /// How long the owner's next sync request waits at its listener, on the listener's clock, while bob sends both. That
    /// request comes when the long poll before it ends, at any instant of the 30 s advance that ends it: at its last
    /// instant when the long poll ends empty on its timeout, earlier when it began before the rules were set or news
    /// ended it sooner (`earlyLongPollEnd` forces such an end). A pause longer than the advance keeps the request at the
    /// listener past the advance's end whenever it came, so it reaches the server only after bob's sends; a pause shorter
    /// than the owner's own first-byte deadline for a long poll (`TimeoutProfile.longPoll`: its 30 s and 15 more) keeps
    /// the owner from giving up on it and asking again without the rules.
    static let pause = Duration.seconds(35)

    /// How long the rig's clocks move before the rules are set, in the orders that put both in one answer: the long poll
    /// open then ends this much before the end of the 30 s advance, and the owner's next request comes that much early.
    static let earlyLongPollEnd = Duration.seconds(10)

    var testDescription: String {
        rawValue
    }

    /// Whether the owner placed the message before its key arrived.
    var waits: Bool {
        switch self {
        case .messageThenKey, .messageThenKeyMuchLater: true
        case .keyThenMessage, .oneAnswerKeyFirst, .oneAnswerMessageFirst, .oneAnswerKeyFirstRoomsListedFirst, .oneAnswerMessageFirstRoomsListedFirst: false
        }
    }

    /// Whether both arrive in one sync answer.
    var sharesOneAnswer: Bool {
        switch self {
        case .keyThenMessage, .messageThenKey, .messageThenKeyMuchLater: false
        case .oneAnswerKeyFirst, .oneAnswerMessageFirst, .oneAnswerKeyFirstRoomsListedFirst, .oneAnswerMessageFirstRoomsListedFirst: true
        }
    }

    /// Bob sends "from bob" to `room` and the held key of `session` to the account's device in this order, which the
    /// owner `host` receives as the order says; returns once the owner applied whatever the order delivers first.
    func deliver(
        session: String, in room: RoomId, to account: SystemAccount, through host: ProcessRigHost, bob: NioPeer, rig: ProcessRig
    ) async throws -> KeyDelivery {
        switch self {
        case .keyThenMessage:
            try await bob.sendHeldKey(of: room, to: account)
            _ = try await rig.awaitStore(through: host, "the held room key") {
                try await host.megolmSessions(account: account.key).contains(session) ? true : nil
            }
            return KeyDelivery(message: try await bob.sendText("from bob", to: room), waiting: nil, oneAnswer: nil)
        case .messageThenKey, .messageThenKeyMuchLater:
            let message = try await bob.sendText("from bob", to: room)
            let waiting = try await rig.applied(message, account: account, through: host)
            if case .messageThenKeyMuchLater = self {
                try await rig.advance(by: .seconds(120))
                try await rig.settle()
            }
            try await bob.sendHeldKey(of: room, to: account)
            return KeyDelivery(message: message, waiting: waiting, oneAnswer: nil)
        case .oneAnswerKeyFirst, .oneAnswerMessageFirst, .oneAnswerKeyFirstRoomsListedFirst, .oneAnswerMessageFirstRoomsListedFirst:
            // The rules take the next sync request only: the parked long poll ends empty within the 30 s advance (here
            // `earlyLongPollEnd` before its end, so the next request comes early, as it does when news or an older long
            // poll ends it sooner), and the request after it waits at the listener, past that advance, while bob sends
            // both; then it asks the server once and the owner receives that one answer (the recording shows what it
            // carried).
            try await rig.settle()
            try await rig.advance(by: Self.earlyLongPollEnd)
            try await rig.settle()
            try await host.listener.addRule(SystemSync.any, .delay(Self.pause, at: .request), times: 1)
            try await host.listener.addRule(SystemSync.any, .rewrite([.keysFirst([listedFirst])]), times: 1)
            try await host.listener.addRule(SystemSync.any, .record, times: 1)
            try await rig.advance(by: .seconds(30))
            let message: EventId
            if keyFirstOnServer {
                try await bob.sendHeldKey(of: room, to: account)
                message = try await bob.sendText("from bob", to: room)
            } else {
                message = try await bob.sendText("from bob", to: room)
                try await bob.sendHeldKey(of: room, to: account)
            }
            try await rig.advance(by: Self.pause)
            try await rig.settle()
            let recorded = try await host.listener.recordedResponses()
            let answer = try #require(recorded.last, "no sync answer was recorded")
            #expect(recorded.count == 1)
            return KeyDelivery(message: message, waiting: nil, oneAnswer: try OneAnswer(answer.body, message: message, room: room))
        }
    }

    /// Whether bob sends the key before the message, in the orders that put both in one answer.
    private var keyFirstOnServer: Bool {
        switch self {
        case .oneAnswerKeyFirst, .oneAnswerKeyFirstRoomsListedFirst: true
        default: false
        }
    }

    /// The top-level key the one shared answer lists first.
    var listedFirst: String {
        switch self {
        case .oneAnswerKeyFirstRoomsListedFirst, .oneAnswerMessageFirstRoomsListedFirst: "rooms"
        default: "to_device"
        }
    }
}

/// What the one sync answer of a shared delivery carried, and which of its two sections it lists first.
struct OneAnswer: Sendable, Equatable {
    /// Whether the room's timeline holds the message.
    let carriesTheMessage: Bool
    /// Whether `to_device` holds at least one event.
    let carriesToDevice: Bool
    /// `rooms` or `to_device`, whichever the body names first; `none` when it names neither.
    let listedFirst: String

    /// An answer from its parts.
    init(carriesTheMessage: Bool, carriesToDevice: Bool, listedFirst: String) {
        self.carriesTheMessage = carriesTheMessage
        self.carriesToDevice = carriesToDevice
        self.listedFirst = listedFirst
    }

    /// What the answer `body` carried of `message` in `room` and of to-device events.
    init(_ body: String, message: EventId, room: RoomId) throws {
        let document = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let toDevice = ((document["to_device"] as? [String: Any])?["events"] as? [Any]) ?? []
        let joined = ((document["rooms"] as? [String: Any])?["join"] as? [String: Any])?[room.rawValue] as? [String: Any]
        let timeline = ((joined?["timeline"] as? [String: Any])?["events"] as? [[String: Any]]) ?? []
        carriesTheMessage = timeline.contains { $0["event_id"] as? String == message.rawValue }
        carriesToDevice = !toDevice.isEmpty
        let rooms = body.range(of: "\"rooms\"")?.lowerBound
        let device = body.range(of: "\"to_device\"")?.lowerBound
        listedFirst =
            switch (rooms, device) {
            case (let rooms?, let device?): rooms < device ? "rooms" : "to_device"
            case (.some, nil): "rooms"
            case (nil, .some): "to_device"
            case (nil, nil): "none"
            }
    }
}

/// What `KeyOrder.deliver` did.
struct KeyDelivery: Sendable {
    /// Bob's message.
    let message: EventId
    /// The message's state once the owner placed it without its key, when the order delivers the message first.
    let waiting: EventState?
    /// What the one recorded sync answer carried, when the order delivers both together.
    let oneAnswer: OneAnswer?
}

extension NioPeer {
    /// Starts bob's new Megolm session of `room` with its key sent to no one (`ext_ei_hold_key`); returns its ID.
    func holdKey(of room: RoomId) async throws -> String {
        try await peer.send("ext_ei_hold_key", ["room": .string(room.rawValue)]).decode(String.self, at: "session_id")
    }

    /// Sends the held key of `room` at index 0 to `account`'s device over Olm (`ext_ei_send_held_key`).
    func sendHeldKey(of room: RoomId, to account: SystemAccount) async throws {
        _ = try await peer.send(
            "ext_ei_send_held_key",
            [
                "room": .string(room.rawValue), "user_id": .string(account.user.userID.rawValue),
                "device_id": .string(account.user.deviceID.rawValue),
            ])
    }
}

extension ProcessRigHost {
    /// The IDs of the inbound Megolm sessions in `account`'s store.
    func megolmSessions(account: AccountKey) async throws -> [String] {
        try await probe("megolmSessions", account: account).member("sessions").elements().map { try $0.decode(String.self, at: "session") }
    }
}

extension ProcessRig {
    /// `event`'s state in `account`'s store once `host` shows its decrypted body: `awaitStore` on the body.
    func readable(_ event: EventId, account: SystemAccount, through host: ProcessRigHost) async throws -> EventState {
        try await awaitStore(through: host, "the decrypted body of \(event.rawValue)") {
            try await host.eventStates([event], account: account.key).first.flatMap { $0.body == nil ? nil : $0 }
        }
    }

    /// The account's next owner after `owner`, which owned it at `generation`: the app launched beside an agent, or an
    /// agent launched once the app quit; returns it once it owns the account and the rig settled.
    func nextOwner(after owner: ProcessRigHost, generation: Int64, account: SystemAccount) async throws -> ProcessRigHost {
        switch owner.role {
        case .agent:
            let app = try await launch(.app)
            try await settle()
            _ = try await app.waitForOwning(account.key, after: generation)
            return app
        case .app:
            try await owner.quit()
            let agent = try await launch(.agent)
            try await settle()
            _ = try await agent.waitForOwning(account.key, after: generation)
            return agent
        }
    }
}
