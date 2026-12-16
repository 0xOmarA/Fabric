import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The world of C10's crash matrix (EI 1.2 E2, 1.13, 1.15, 1.16; backbone 2.2, 2.4): bob's room keys arriving over
/// Olm in one to-device batch, a one-time-key count that asks for an upload, and two encrypted messages the account
/// sends to bob in a room that rotates its Megolm session after every message, so each send shares a new session's
/// key with bob over Olm before it goes out.
///
/// The account's `/sync` history, served by every incarnation's `EffectsServer`:
///
/// | From | Answer | Next |
/// |------|--------|------|
/// | no `since` | no room; 50 one-time keys | `c0` |
/// | `c0` | the account's joins of the inbound room (bob writes) and the outbound room (the account writes, `rotation_period_msgs` 1), both encrypted, with bob joined; their state carries `m.room.create`, so their member coverage is complete (DC D24) and a send needs no member fetch | `c1` |
/// | `c1` | the batch: bob's three room keys over Olm to-device; his three messages in the inbound room, each in a new Megolm session; a count of 10 one-time keys, below EI 1.13's 25 | `c2` |
/// | `c2` | nothing: the request parks | |
///
/// The ciphertexts are real: `make` publishes the account's device keys and one-time keys to a `ServerModel` with
/// Fabric's own key upload, and an `InProcessPeer` for bob claims one of them, shares each Megolm session over Olm and
/// encrypts each message. It also keeps what the model answers the account's key query and a claim of one of bob's
/// one-time keys, and bob himself as the seed left him: the oracle forks him for every case (`InProcessPeer.fork`) and
/// syncs the fork against what the case's server holds, so his decryptions are counted exactly.
struct CryptoEffectsScript: Sendable {
    /// A position the engine requests from.
    enum Token: String, Sendable, Hashable, CaseIterable {
        /// No position: the initial sync.
        case initial
        /// After the initial sync, which holds no room.
        case c0
        /// After the joins of both rooms.
        case c1
        /// After the batch; nothing follows.
        case c2

        /// The `since` value of a request from the position; none for the initial sync.
        var since: String? {
            switch self {
            case .initial: nil
            case .c0, .c1, .c2: rawValue
            }
        }
    }

    /// The bodies of bob's encrypted messages, one Megolm session each.
    static let inboundBodies = ["inbound-secret-1", "inbound-secret-2", "inbound-secret-3"]
    /// The bodies of the account's messages, in the order it sends them.
    static let outboundBodies = ["outbound-secret-1", "outbound-secret-2"]
    /// The one-time-key count the batch reports: below 25, so the account uploads up to 50.
    static let reportedOneTimeKeys = 10
    /// The one-time keys the account holds at the server once it has uploaded.
    static let targetOneTimeKeys = 50
    /// The server time of every scripted event.
    static let timestamp = MemoryHomeserver.defaultEpoch.milliseconds

    /// The segment budget of every incarnation: the whole batch fits one unit, so the three to-device events are applied
    /// in one transaction with the position (C40).
    static var budget: SegmentBudget {
        get throws {
            try SegmentBudget(toDeviceEvents: 100, rooms: 10, events: 100, bytes: 512 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500)
        }
    }

    /// The account's device, as the model registered it.
    let device: DeviceId
    /// Bob's device, as the model registered it.
    let bobDevice: ModelAccountRef
    /// The room bob writes in.
    let inboundRoom: String
    /// The room the account writes in.
    let outboundRoom: String
    /// Bob's encrypted events in the inbound room, in order.
    let inboundEvents: [ScriptedEvent]
    /// The to-device events the model queued for the account's device, as wire texts.
    let toDevice: [String]
    /// The model's answer to the account's query of bob's and its own device keys.
    let deviceKeys: String
    /// The model's answer to the account's claim of one of bob's one-time keys.
    let claimedKey: String
    /// Bob as the seed left him; never synced again, only forked.
    let bob: InProcessPeer

    /// The IDs of bob's encrypted events, in order.
    var inboundEventIds: [String] {
        inboundEvents.map(\.eventId)
    }

    /// Builds the account's crypto and the script under `root`, whose store `PipelineOwner.createStore` created: the
    /// account's device gets an Olm account and publishes its keys to a model server; bob creates both rooms with the
    /// account in them and sends the three messages, rotating his session before each but the first.
    static func make(root: URL) async throws -> CryptoEffectsScript {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server, timelineLimit: 50)
        let bobAccount = try model.registerUser("bob")
        let meAccount = try model.registerUser("me")
        model.bind(PipelineOwner.account, to: meAccount)
        let own = OwnDevice(user: PipelineOwner.me, device: meAccount.deviceId, account: PipelineOwner.account)
        try await SyncBatchScript.publishKeys(of: own, root: root, sender: server.sender(time: time.timeSource), time: time)
        let bob = try InProcessPeer(connection: server, account: bobAccount)
        try await bob.uploadKeys(oneTimeKeys: 5)
        let inbound = try await bob.createRoom(inviting: [PipelineOwner.me], encrypted: true)
        let outbound = try await bob.createRoom(inviting: [PipelineOwner.me], encrypted: true)
        let me = try InProcessPeer(connection: server, account: meAccount)
        try await me.join(inbound)
        try await me.join(outbound)
        try await bob.sync()
        for (index, body) in inboundBodies.enumerated() {
            if index > 0 {
                await bob.rotate(inbound)
            }
            try await bob.send(text: body, in: inbound)
        }
        let events = model.timeline(of: inbound).filter { $0.type == "m.room.encrypted" }.map {
            ScriptedEvent(eventId: $0.eventId, content: String(decoding: $0.content.encoded(), as: UTF8.self))
        }
        let caller = ServerCaller.bearer(meAccount.accessToken)
        let query = #"{"device_keys":{"\#(PipelineOwner.bob.rawValue)":[],"\#(PipelineOwner.me.rawValue)":[]}}"#
        let claim = #"{"one_time_keys":{"\#(PipelineOwner.bob.rawValue)":{"\#(bobAccount.deviceId.rawValue)":"signed_curve25519"}}}"#
        return CryptoEffectsScript(
            device: meAccount.deviceId, bobDevice: ModelAccountRef(user: bobAccount.userId.rawValue, device: bobAccount.deviceId.rawValue),
            inboundRoom: inbound.rawValue, outboundRoom: outbound.rawValue, inboundEvents: events,
            toDevice: try await SyncBatchScript.queuedToDevice(of: meAccount, on: server),
            deviceKeys: try await answer(.post, "keys/query", body: query, as: caller, on: server),
            claimedKey: try await answer(.post, "keys/claim", body: claim, as: caller, on: server), bob: bob)
    }

    /// The model's `200` answer to `body` at `path`, as text.
    private static func answer(_ method: HTTPMethod, _ path: String, body: String, as caller: ServerCaller, on server: MemoryHomeserver) async throws
        -> String
    {
        let request = ServerRequest(method, "/_matrix/client/v3/" + path, body: .bytes(Array(body.utf8)), caller: caller)
        guard case .answered(let answer) = await server.exchange(request), answer.status == 200 else {
            throw CryptoEffectsScriptFailure.refused(path)
        }
        return String(decoding: answer.body, as: UTF8.self)
    }

    /// A route answering the `/sync` requests from the positions in `answering` with the script's response on
    /// arrival, and parking the rest.
    func route(answering: Set<Token>) -> MemoryRoute {
        MemoryRoute("crypto-effects-script", serving: .sync) { [self] request, _ in
            let since = request.queryValue("since")
            guard let token = Token.allCases.first(where: { $0.since == since }), answering.contains(token), let body = response(after: token) else {
                return .park
            }
            return .answer(.response(EffectsServer.json(body)))
        }
    }

    /// The answer to a request from `token`; absent from `c2`, which nothing answers.
    func response(after token: Token) -> String? {
        switch token {
        case .initial:
            return Self.sync(next: .c0, toDevice: [], oneTimeKeys: Self.targetOneTimeKeys, rooms: [])
        case .c0:
            return Self.sync(
                next: .c1, toDevice: [], oneTimeKeys: Self.targetOneTimeKeys,
                rooms: [
                    Self.room(inboundRoom, state: Self.state(of: inboundRoom, encryption: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#), timeline: []),
                    Self.room(
                        outboundRoom, state: Self.state(of: outboundRoom, encryption: #"{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_msgs":1}"#),
                        timeline: []),
                ])
        case .c1:
            return Self.sync(
                next: .c2, toDevice: toDevice, oneTimeKeys: Self.reportedOneTimeKeys,
                rooms: [Self.room(inboundRoom, state: [], timeline: inboundEvents.map(Self.encrypted))])
        case .c2:
            return nil
        }
    }

    /// A room's creation by bob, the joins of bob and the account (so its member coverage is complete, D24), and its
    /// encryption with `encryption`.
    private static func state(of room: String, encryption: String) -> [String] {
        let tag = String(room.dropFirst().prefix { $0 != ":" })
        return [
            stateEvent("$create_\(tag)", type: "m.room.create", key: "", content: #"{"room_version":"11"}"#),
            stateEvent("$bob_\(tag)", type: "m.room.member", key: PipelineOwner.bob.rawValue, content: #"{"membership":"join","displayname":"Bob"}"#),
            stateEvent(
                "$me_\(tag)", type: "m.room.member", key: PipelineOwner.me.rawValue, content: #"{"membership":"join","displayname":"Me"}"#,
                sender: PipelineOwner.me.rawValue),
            stateEvent("$encryption_\(tag)", type: "m.room.encryption", key: "", content: encryption),
        ]
    }

    /// A whole response reporting `oneTimeKeys` signed one-time keys and an unused fallback key.
    private static func sync(next: Token, toDevice: [String], oneTimeKeys: Int, rooms: [String]) -> String {
        #"{"next_batch":"\#(next.rawValue)","to_device":{"events":[\#(toDevice.joined(separator: ","))]},"device_one_time_keys_count":{"signed_curve25519":\#(oneTimeKeys)},"device_unused_fallback_key_types":["signed_curve25519"],"account_data":{"events":[]},"rooms":{"join":{\#(rooms.joined(separator: ","))}}}"#
    }

    /// One joined room of a response, with bob and the account joined.
    private static func room(_ id: String, state: [String], timeline: [String]) -> String {
        let tag = String(id.dropFirst().prefix { $0 != ":" })
        return #""\#(id)":{"summary":{"m.joined_member_count":2,"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false,"prev_batch":"p_\#(tag)"},"ephemeral":{"events":[]}}"#
    }

    /// A state event, sent by bob unless `sender` says otherwise.
    private static func stateEvent(_ id: String, type: String, key: String, content: String, sender: String = PipelineOwner.bob.rawValue) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
    }

    /// Bob's encrypted event, received a second after it was sent.
    private static func encrypted(_ event: ScriptedEvent) -> String {
        #"{"event_id":"\#(event.eventId)","type":"m.room.encrypted","sender":"\#(PipelineOwner.bob.rawValue)","origin_server_ts":\#(timestamp),"content":\#(event.content),"unsigned":{"age":1000}}"#
    }
}

/// The seeded root and script every case of C10's matrix starts from, built once per test process in the process's
/// scratch folder: the account's store with its keys published, its identity gate confirmed, both rooms joined, the
/// devices queried and the two messages in the inbox, and bob as that left him. Seeding takes a key upload, bob's
/// shares and three store openings; a case's own seed clones this root instead (as `StoreTemplates` clones a store),
/// so the cases differ only in what they kill.
actor CryptoEffectsSeed {
    /// The process's seed.
    static let shared = CryptoEffectsSeed()

    /// The build, once started.
    private var building: Task<SeededEffects, any Error>?

    /// The seed, built by the first caller.
    func seeded() async throws -> SeededEffects {
        if let building {
            return try await building.value
        }
        let build = Task { try await Self.build() }
        building = build
        return try await build.value
    }

    /// Copies the seeded root's files into the empty folder `root`, leaving out `-shm` and `.lock` files as a kill's
    /// clone does, and returns the script.
    func copy(into root: URL) async throws -> CryptoEffectsScript {
        let seed = try await seeded()
        try Self.clone(seed.root, into: root)
        return seed.script
    }

    /// Copies `source`'s files into `root`, then deletes the copies' `-shm` and `.lock` files.
    private static func clone(_ source: URL, into root: URL) throws {
        let manager = FileManager.default
        for item in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            try manager.copyItem(at: item, to: root.appending(path: item.lastPathComponent))
        }
        guard let walker = manager.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        for case let file as URL in walker where file.pathExtension == "lock" || file.lastPathComponent.hasSuffix("-shm") {
            try manager.removeItem(at: file)
        }
    }

    /// The store, the account's keys and the script, the identity gate confirmed, then the first two responses, the
    /// device queries the joins start, and the account's two messages submitted to the inbox.
    private static func build() async throws -> SeededEffects {
        let root = try TestScratch.processFolder().appending(path: "crypto-effects-seed-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await PipelineOwner.createStore(at: root)
        let script = try await CryptoEffectsScript.make(root: root)
        let owner = try await EffectsOwner.open(root, script: script, answering: [.initial, .c0])
        do {
            try await owner.confirmIdentityGate()
            try await owner.pipeline.sync(untilSince: CryptoEffectsScript.Token.c1.since)
            try await owner.settle()
            try await owner.submitOutboundMessages(script)
            try await owner.pipeline.passesUntilQuiet()
        } catch {
            await owner.release()
            throw error
        }
        await owner.release()
        return SeededEffects(root: root, script: script)
    }
}

/// A seeded root and its script.
struct SeededEffects: Sendable {
    /// The root, never written after the seed.
    let root: URL
    /// The script it was seeded with.
    let script: CryptoEffectsScript
}

/// The script one matrix seeds and every incarnation serves: set once by the seed, read by each incarnation.
final class CryptoEffectsScriptSlot: Sendable {
    /// The script, once seeded.
    private let script = Mutex<CryptoEffectsScript?>(nil)

    /// An empty slot.
    init() {}

    /// Keeps `script`.
    func keep(_ script: CryptoEffectsScript) {
        self.script.withLock { $0 = script }
    }

    /// The seeded script; throws before the seed ran.
    func seeded() throws -> CryptoEffectsScript {
        guard let script = script.withLock({ $0 }) else {
            throw CryptoEffectsScriptFailure.notSeeded
        }
        return script
    }
}

/// Why building or reading the script failed.
enum CryptoEffectsScriptFailure: Error, Equatable {
    /// The model refused a key read the script keeps (its path).
    case refused(String)
    /// An incarnation ran before the seed made the script.
    case notSeeded
    /// The owner's intent engine stopped other than by a kill (described).
    case engineStopped(String)
}

/// One owner of C10's world in one crash-world incarnation: a `PipelineOwner` wired for effects (EI's outbound kinds
/// and DC's send pipeline, sending through `EffectsSender` to the `EffectsServer` of the root) and the account's inbox
/// with the importer. Each `settle()` runs an intent engine on the incarnation's manual clock until it waits for a
/// stimulus (`IntentEngine.runUntilQuiescent()`) and stops it, so the import between two phases never runs beside the
/// engine's reaction to it, and every run reaches its commits in the same order.
struct EffectsOwner: Sendable {
    /// The pipeline owner.
    let pipeline: PipelineOwner
    /// The account's inbox.
    let inbox: InboxWriter
    /// The importer of the inbox's commands.
    let importer: CommandImporter
    /// The server of the root.
    let server: EffectsServer

    /// Acquires the store under `root` for an owner serving the script's `/sync` answers from the positions in
    /// `answering`. The caller ends it with `release()`.
    static func open(_ root: URL, script: CryptoEffectsScript, answering: Set<CryptoEffectsScript.Token>) async throws -> EffectsOwner {
        let server = try EffectsServer(root: root)
        let pipeline = try await PipelineOwner.open(
            root, routes: server.routes(script: script, answering: answering), device: script.device, budget: try CryptoEffectsScript.budget,
            wiring: .effects(wrap: { EffectsSender(base: $0) }))
        let inbox = try await InboxWriter.open(pipeline.store.paths, profile: ConnectionProfile(.app), sealing: PosterKeys(), modules: .inbox)
        let time = pipeline.time.timeSource
        return EffectsOwner(
            pipeline: pipeline, inbox: inbox, importer: CommandImporter(inbox: inbox, writer: pipeline.writer, handlers: pipeline.handlers, time: time),
            server: server)
    }

    /// Runs an intent engine until it and everything it started wait for a stimulus, then stops it; throws when it
    /// stopped by itself, which only a kill makes it do.
    func settle() async throws {
        let engine = IntentEngine(
            writer: pipeline.writer, readers: pipeline.readers, feed: pipeline.feed, kinds: pipeline.parts.kinds, conditions: AlwaysOnline(),
            time: pipeline.time.timeSource, jitter: .none)
        let quiescence = try await engine.runUntilQuiescent()
        await engine.stop()
        if case .stopped(let stop) = quiescence {
            throw CryptoEffectsScriptFailure.engineStopped(String(describing: stop))
        }
    }

    /// Confirms this boot session's identity gate, as the gate does once the server's device list shows this device
    /// (EI 1.7): until then nothing outbound is encrypted.
    func confirmIdentityGate() async throws {
        let now = pipeline.time.timeSource.continuousNow
        _ = try await pipeline.writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try IdentityBindingStore.confirmGate(in: &txn)
        }
    }

    /// Imports the commands the inbox holds, as the owner does after a submission's signal.
    func importCommands() async throws {
        _ = try await importer.importPending()
    }

    /// Submits the account's messages to the outbound room as the UI does: each an echo, then an inbox command.
    func submitOutboundMessages(_ script: CryptoEffectsScript) async throws {
        let submitter = InboxCommandSubmitter(inbox: inbox, account: PipelineOwner.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let room = try RoomId(script.outboundRoom)
        for body in CryptoEffectsScript.outboundBodies {
            let content = JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))])
            let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: content)
            _ = try await SendSubmitter(submitter: submitter, submissions: OutgoingSubmissions()).submit(send, origin: .ui)
        }
    }

    /// Releases ownership.
    func release() async {
        await pipeline.release()
    }
}
