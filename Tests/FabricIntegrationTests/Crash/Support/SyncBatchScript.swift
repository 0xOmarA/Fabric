import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The `/sync` history of BB-A4's crash matrix (docs/architecture/00-backbone.md BB-A4), served to the account `@me`
/// by every incarnation's own scripted server:
///
/// | From | Answer | Next |
/// |------|--------|------|
/// | no `since` | the encrypted room with bob, its topic `before` | `b0` |
/// | `b0` | the account's join of the members room, whose state carries `m.room.create`, so its member coverage is complete (D24) | `b1` |
/// | `b1` | the batch: bob's three room keys over Olm to-device; in the encrypted room his new topic and three messages, each in a new Megolm session; three new members of the members room; the newly joined room's 20-event limited timeline (19 of bob's notices and the account's join) with its four members | `b2` |
/// | `b2` | nothing: the request parks | |
///
/// The ciphertexts are real: `make` publishes the account's device keys and one-time keys to a `ServerModel` with
/// Fabric's own key upload, and an `InProcessPeer` for bob claims a key, shares each Megolm session over Olm and
/// encrypts each message. The script then holds those bytes, so every incarnation is served the same response from
/// the same `since`, and a successor that requests the batch again gets what the killed owner got.
///
/// Under `budget` (2 to-device events per head unit, 2 rooms or 5 events per room unit, 3 state events per part)
/// the batch is applied in seven units of every kind: the first head portion; the second with the encrypted room; the
/// members room's delta in a state part and its final part (its member coverage kept before the part and restored by
/// the final part, DC 6.7); the joined room's snapshot in two state parts (its creation, then its other members) and
/// its final part.
struct SyncBatchScript: Sendable {
    /// A position the engine requests from.
    enum Token: String, Sendable, Hashable, CaseIterable {
        /// No position: the initial sync.
        case initial
        /// After the encrypted room's state.
        case b0
        /// After the members room's join.
        case b1
        /// After the batch; nothing follows.
        case b2

        /// The `since` value of a request from the position; none for the initial sync.
        var since: String? {
            switch self {
            case .initial: nil
            case .b0, .b1, .b2: rawValue
            }
        }
    }

    /// The bodies of bob's encrypted messages, one Megolm session each.
    static let encryptedBodies = ["batch-secret-1", "batch-secret-2", "batch-secret-3"]
    /// The members room.
    static let membersRoom = "!members:example.org"
    /// The joined room.
    static let joinedRoom = "!joined:example.org"
    /// The encrypted room's topic event of the batch.
    static let topicEvent = "$topic_after"
    /// The new topic.
    static let newTopic = "after the batch"
    /// The members the batch adds to the members room.
    static let newMembers = (1...3).map { "@new\($0):example.org" }
    /// The join events of the new members.
    static let newMemberJoins = (1...3).map { "$new_join\($0)" }
    /// The joined room's member besides bob and the account.
    static let joinedOthers = ["@member1:example.org"]
    /// The joined room's timeline: 19 of bob's notices, then the account's join.
    static let joinedHistory = (1...19).map { "$joined_msg\($0 < 10 ? "0" : "")\($0)" }
    /// The account's join event in the joined room.
    static let joinedOwnJoin = "$joined_me"
    /// The server time of every scripted event.
    static let timestamp = MemoryHomeserver.defaultEpoch.milliseconds

    /// The segment budget of every incarnation: small enough that the batch takes units of every kind.
    static var budget: SegmentBudget {
        get throws {
            try SegmentBudget(toDeviceEvents: 2, rooms: 2, events: 5, bytes: 128 * 1_024, partEvents: 3, partBytes: 512 * 1_024, receiptGroup: 500)
        }
    }

    /// The account's device, as the model registered it.
    let device: DeviceId
    /// The encrypted room, as the model created it.
    let encryptedRoom: String
    /// Bob's encrypted events, in order, as `{event_id, type, content}` texts of the model's timeline.
    let encryptedEvents: [ScriptedEvent]
    /// The to-device events the model queued for the account's device, as wire texts.
    let toDevice: [String]

    /// The IDs of bob's encrypted events, in order.
    var encryptedEventIds: [String] {
        encryptedEvents.map(\.eventId)
    }

    /// Builds the account's crypto and the script under `root`, whose store `PipelineOwner.createStore` created: the
    /// account's device gets an Olm account and publishes its keys to a model server; bob creates the encrypted room
    /// with the account in it and sends the three messages, rotating his session before each but the first.
    static func make(root: URL) async throws -> SyncBatchScript {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server, timelineLimit: 50)
        let bobAccount = try model.registerUser("bob")
        let meAccount = try model.registerUser("me")
        model.bind(PipelineOwner.account, to: meAccount)
        let own = OwnDevice(user: PipelineOwner.me, device: meAccount.deviceId, account: PipelineOwner.account)
        try await publishKeys(of: own, root: root, sender: server.sender(time: time.timeSource), time: time)
        let bob = try InProcessPeer(connection: server, account: bobAccount)
        try await bob.uploadKeys(oneTimeKeys: 5)
        let room = try await bob.createRoom(inviting: [PipelineOwner.me], encrypted: true)
        try await InProcessPeer(connection: server, account: meAccount).join(room)
        try await bob.sync()
        for (index, body) in encryptedBodies.enumerated() {
            if index > 0 {
                await bob.rotate(room)
            }
            try await bob.send(text: body, in: room)
        }
        let events = model.timeline(of: room).filter { $0.type == "m.room.encrypted" }.map {
            ScriptedEvent(eventId: $0.eventId, content: String(decoding: $0.content.encoded(), as: UTF8.self))
        }
        return SyncBatchScript(
            device: meAccount.deviceId, encryptedRoom: room.rawValue, encryptedEvents: events,
            toDevice: try await queuedToDevice(of: meAccount, on: server))
    }

    /// Creates the device's identity binding (whose custody watermark the key upload advances) and Olm account in the
    /// store under `root` and runs Fabric's key upload (`UploadKeysKind`'s
    /// generate, upload and record steps) against `sender`, so the server holds its device keys and signed one-time
    /// keys and the store their private halves.
    private static func publishKeys(of own: OwnDevice, root: URL, sender: any RequestSender, time: ManualTimeSource) async throws {
        let owner = try await PipelineOwner.open(root, route: parkingRoute, device: own.device, budget: try budget)
        let now = time.timeSource.continuousNow
        let context = CommitContext(attention: .none, now: now, receivedAt: now)
        let account = try DeviceIdentity.generate(for: own)
        let host = try HostUUID(bytes: Array(repeating: 3, count: 16))
        let boot = try BootSessionUUID(bytes: PipelineOwner.bootSession)
        let check = try KeyCheck(bytes: Array(repeating: 5, count: 32))
        _ = try await owner.writer.write(.commandImport(.random()), context: context) { txn throws(StoreFailure) in
            let binding = NewIdentityBinding(
                storeID: try txn.storeMeta().storeID, userId: own.user, deviceId: own.device, hostUUID: host, keyCheck: check, bootSession: boot,
                build: BuildIdentity.buildNumber)
            try IdentityBindingRecord.create(binding, in: &txn)
            try OlmAccountStore.create(account, in: &txn)
        }
        let kind = UploadKeysKind(device: own, sender: sender, custody: ImmediateCustody())
        let planned = UploadKeysPayload(purpose: .replenish(.asNeeded), stage: .planned)
        let generated = try await owner.writer.write(.intent(.random(), .random()), context: context) { txn throws(StoreFailure) in
            try kind.runLocal(.generate, planned, in: &txn)
        }.value
        guard case .next(.upload, let frozen) = generated else {
            throw SyncBatchScriptFailure.keysNotGenerated(String(describing: generated))
        }
        let outcome = try await kind.runRemote(.upload, frozen, trace: .random())
        let recorded = try await owner.writer.write(.intent(.random(), .random()), context: context) { txn throws(StoreFailure) in
            try kind.record(.upload, outcome, frozen, in: &txn)
        }.value
        guard case .succeeded = recorded else {
            throw SyncBatchScriptFailure.keysNotRecorded(String(describing: recorded))
        }
        await owner.release()
    }

    /// The to-device events the model holds for `account`'s device: one `/sync` of the device, read raw.
    private static func queuedToDevice(of account: ModelAccount, on server: MemoryHomeserver) async throws -> [String] {
        let request = ServerRequest(
            .get, "/_matrix/client/v3/sync", query: [QueryItem(name: "timeout", value: "0")], caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await server.exchange(request), answer.status == 200 else {
            throw SyncBatchScriptFailure.syncRefused
        }
        let events = try JSONDocument.parse(answer.body).root.value().field("to_device")?.field("events")?.arrayElements ?? []
        return events.map { String(decoding: $0.encoded(), as: UTF8.self) }
    }

    /// A route that parks every `/sync`: the incarnation that only publishes keys never syncs.
    private static var parkingRoute: MemoryRoute {
        MemoryRoute("sync-park", serving: .sync) { _, _ in .park }
    }

    /// A route answering the `/sync` requests from the positions in `answering` with the script's response on
    /// arrival, and parking the rest.
    func route(answering: Set<Token>) -> MemoryRoute {
        MemoryRoute("sync-batch-script", serving: .sync) { [self] request, _ in
            let since = request.queryValue("since")
            guard let token = Token.allCases.first(where: { $0.since == since }), answering.contains(token), let body = response(after: token) else {
                return .park
            }
            return .answer(.response(ServerResponse(status: 200, body: .bytes(Array(body.utf8), contentType: "application/json"))))
        }
    }

    /// The answer to a request from `token`; absent from `b2`, which nothing answers.
    func response(after token: Token) -> String? {
        switch token {
        case .initial:
            return Self.sync(next: .b0, toDevice: [], rooms: [Self.room(encryptedRoom, joined: 2, state: encryptedState, timeline: [])])
        case .b0:
            return Self.sync(next: .b1, toDevice: [], rooms: [Self.room(Self.membersRoom, joined: 2, state: Self.baseState(Self.membersRoom), timeline: [])])
        case .b1:
            return Self.sync(
                next: .b2, toDevice: toDevice,
                rooms: [
                    Self.room(encryptedRoom, joined: 2, state: [Self.newTopicEvent], timeline: encryptedEvents.map(Self.encrypted)),
                    Self.room(Self.membersRoom, joined: 5, state: Self.membersDelta, timeline: Self.membersDelta),
                    Self.room(Self.joinedRoom, joined: 3, state: Self.joinedState, timeline: Self.joinedTimeline, limited: true),
                ])
        case .b2:
            return nil
        }
    }

    /// The encrypted room's state: bob's creation, encryption and first topic, both joins.
    private var encryptedState: [String] {
        let tag = Self.tag(encryptedRoom)
        return Self.baseState(encryptedRoom) + [
            Self.stateEvent("$encryption_\(tag)", type: "m.room.encryption", key: "", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
            Self.stateEvent("$topic_before", type: "m.room.topic", key: "", content: #"{"topic":"before"}"#),
        ]
    }

    /// Bob's new topic of the encrypted room, in the batch's `state_after` alone (four events with the messages, so the
    /// room shares the second head portion's unit).
    private static var newTopicEvent: String {
        stateEvent(topicEvent, type: "m.room.topic", key: "", content: #"{"topic":"\#(newTopic)"}"#)
    }

    /// The members room's delta: three joins, in its timeline and its `state_after` (six events, more than a room unit
    /// holds, so the room is applied in parts).
    private static var membersDelta: [String] {
        newMembers.enumerated().map { index, user in
            stateEvent(newMemberJoins[index], type: "m.room.member", key: user, content: #"{"membership":"join"}"#, sender: user)
        }
    }

    /// The joined room's state after the batch: bob's creation, his join, one other member's and the account's.
    private static var joinedState: [String] {
        [
            stateEvent("$create_joined", type: "m.room.create", key: "", content: #"{"room_version":"11"}"#),
            stateEvent("$bob_joined", type: "m.room.member", key: PipelineOwner.bob.rawValue, content: #"{"membership":"join","displayname":"Bob"}"#),
        ]
            + joinedOthers.enumerated().map { index, user in
                stateEvent("$member_joined\(index + 1)", type: "m.room.member", key: user, content: #"{"membership":"join"}"#, sender: user)
            } + [ownJoin(joinedOwnJoin)]
    }

    /// The joined room's limited timeline: 19 of bob's notices (which the default push rules never notify, so the
    /// batch presents bob's three encrypted messages alone), then the account's join.
    private static var joinedTimeline: [String] {
        joinedHistory.map { notice($0, body: "joined history \($0)") } + [ownJoin(joinedOwnJoin)]
    }

    /// A room's creation by bob and the joins of bob and the account.
    private static func baseState(_ room: String) -> [String] {
        let tag = tag(room)
        return [
            stateEvent("$create_\(tag)", type: "m.room.create", key: "", content: #"{"room_version":"11"}"#),
            stateEvent("$bob_\(tag)", type: "m.room.member", key: PipelineOwner.bob.rawValue, content: #"{"membership":"join","displayname":"Bob"}"#),
            ownJoin("$me_\(tag)"),
        ]
    }

    /// The room ID's localpart, for event IDs.
    private static func tag(_ room: String) -> String {
        String(room.dropFirst().prefix { $0 != ":" })
    }

    /// The account's join with ID `id`.
    private static func ownJoin(_ id: String) -> String {
        stateEvent(id, type: "m.room.member", key: PipelineOwner.me.rawValue, content: #"{"membership":"join","displayname":"Me"}"#, sender: PipelineOwner.me.rawValue)
    }

    /// A whole response; the account's one-time key counts are reported as plenty, so no upload is asked for.
    private static func sync(next: Token, toDevice: [String], rooms: [String]) -> String {
        #"{"next_batch":"\#(next.rawValue)","to_device":{"events":[\#(toDevice.joined(separator: ","))]},"device_one_time_keys_count":{"signed_curve25519":50},"device_unused_fallback_key_types":["signed_curve25519"],"account_data":{"events":[]},"rooms":{"join":{\#(rooms.joined(separator: ","))}}}"#
    }

    /// One joined room of a response.
    private static func room(_ id: String, joined: Int, state: [String], timeline: [String], limited: Bool = false) -> String {
        #""\#(id)":{"summary":{"m.joined_member_count":\#(joined),"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":\#(limited),"prev_batch":"p_\#(tag(id))"},"ephemeral":{"events":[]}}"#
    }

    /// A state event, sent by bob unless `sender` says otherwise.
    private static func stateEvent(_ id: String, type: String, key: String, content: String, sender: String = PipelineOwner.bob.rawValue) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
    }

    /// Bob's notice `body`, received a second after it was sent.
    private static func notice(_ id: String, body: String) -> String {
        #"{"event_id":"\#(id)","type":"m.room.message","sender":"\#(PipelineOwner.bob.rawValue)","origin_server_ts":\#(timestamp),"content":{"msgtype":"m.notice","body":"\#(body)"},"unsigned":{"age":1000}}"#
    }

    /// Bob's encrypted event, received a second after it was sent.
    private static func encrypted(_ event: ScriptedEvent) -> String {
        #"{"event_id":"\#(event.eventId)","type":"m.room.encrypted","sender":"\#(PipelineOwner.bob.rawValue)","origin_server_ts":\#(timestamp),"content":\#(event.content),"unsigned":{"age":1000}}"#
    }
}

/// One event the model holds, as the script serves it.
struct ScriptedEvent: Sendable, Equatable {
    /// The event ID.
    let eventId: String
    /// The content as JSON text.
    let content: String
}

/// The script one matrix seeds and every incarnation serves: set once by the seed, read by each incarnation.
final class SyncBatchScriptSlot: Sendable {
    /// The script, once seeded.
    private let script = Mutex<SyncBatchScript?>(nil)

    /// An empty slot.
    init() {}

    /// Keeps `script`.
    func keep(_ script: SyncBatchScript) {
        self.script.withLock { $0 = script }
    }

    /// The seeded script; throws before the seed ran.
    func seeded() throws -> SyncBatchScript {
        guard let script = script.withLock({ $0 }) else {
            throw SyncBatchScriptFailure.notSeeded
        }
        return script
    }
}

/// Why building the script failed.
enum SyncBatchScriptFailure: Error, Equatable {
    /// The key upload's generate step did not freeze a body (described).
    case keysNotGenerated(String)
    /// The key upload's record step did not succeed (described).
    case keysNotRecorded(String)
    /// The model refused the account's `/sync`.
    case syncRefused
    /// An incarnation ran before the seed made the script.
    case notSeeded
}
