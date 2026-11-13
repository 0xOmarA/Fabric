import CryptoKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation

/// One launch of the production `ProcessRuntime` that sends a file into a room through its real send path, for the
/// tests of what a cancel leaves on the server (DC 12.5, 12.7): the send is submitted through the account's inbox
/// submitter and imported by its importer as the composer's send is, run by its intent engine, and uploaded by the
/// account's transfers over FabricNet's real coordinator (`UploadWire`) to a `MemoryHomeserver` whose content repository
/// (`MediaRepository`) stores a file only when its whole body arrived. The upload's body reaches the server only as the
/// test moves it (`flowBodies(of:)`), so a test holds the transfer at any byte. Every other request goes to the same
/// server through its own sender and parks until the test or a standing answer answers it: the room's sync, the
/// event's `PUT`, the key shares of an encrypted room.
///
/// The room is joined from a complete snapshot, encrypted with the peer's device and an Olm session to it
/// (`PolicyLaunch.seed`), or unencrypted with the peer joined, so the send needs no request before its upload.
struct UploadLaunch: Sendable {
    /// The room the file goes to.
    static let room = try! RoomId("!upload:fabric.test")
    /// The peer in the room.
    static let carol = try! UserId("@carol:fabric.test")
    /// Carol's only device.
    static let carolPhone = try! DeviceId("CAROLPHONE")
    /// The room events the account sends (`PUT /rooms/{room}/send/...`).
    static let roomSends = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/")
    /// The to-device messages the account sends (the room key shares of an encrypted room).
    static let toDevice = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/")

    /// The homeserver.
    let server: MemoryHomeserver
    /// Its content repository.
    let media: MediaRepository
    /// The process runtime and the account's runtime.
    let launch: PolicyLaunch
    /// The clocks of the runtime, the coordinator and the server.
    let time: TimeSource
    /// The transfers the runtime uploads through.
    let coordinator: RequestCoordinator
    /// Where the runtime decrypts a file for an upload into an unencrypted room.
    let plaintext: URL

    /// Starts a process runtime that owns a signed-in account joined to `room`, encrypted as `encrypted` says.
    static func start(encrypted: Bool) async throws -> UploadLaunch {
        let clock = ManualTimeSource()
        let server = MemoryHomeserver(time: clock)
        let media = MediaRepository(serverName: "fabric.test")
        media.install(on: server)
        server.flowBodies(of: MediaRepository.reservedUploads)
        let coordinator = try UploadWire(server: server).coordinator(time: clock.timeSource)
        let unit = try await RuntimeUnit.make(time: clock.timeSource, sender: server.sender(time: clock.timeSource), transfers: coordinator)
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        if encrypted {
            try await launch.seed(rooms: [room], peer: carol, device: carolPhone)
        } else {
            try await joinUnencrypted(launch)
        }
        return UploadLaunch(
            server: server, media: media, launch: launch, time: clock.timeSource, coordinator: coordinator, plaintext: unit.environment.temporary.url)
    }

    /// Confirms the identity gate and joins `room`, unencrypted, with carol.
    private static func joinUnencrypted(_ launch: PolicyLaunch) async throws {
        let me = await launch.owner.context.user
        let tag = "upload"
        let state = [
            #"{"event_id":"$create-\#(tag)","type":"m.room.create","state_key":"","sender":"\#(carol.rawValue)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$member0-\#(tag)","type":"m.room.member","state_key":"\#(me.rawValue)","sender":"\#(me.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
            #"{"event_id":"$member1-\#(tag)","type":"m.room.member","state_key":"\#(carol.rawValue)","sender":"\#(carol.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
        ]
        let events = try state.map { json in TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try IdentityBindingStore.confirmGate(in: &txn)
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Stages `plaintext` as the composer's preparer stages it (ciphertext under the account's `staging/`) and submits
    /// it as a file message named `name`, as the composer's send does; the send's transaction.
    func sendFile(_ plaintext: Data, name: String) async throws -> StagedFileSend {
        let staging = await launch.owner.context.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let source = try TestScratch.newFolder(named: "chosen").appending(path: name, directoryHint: .notDirectory)
        try plaintext.write(to: source)
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let stagedName = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try Data(sink.bytes).write(to: staging.appending(path: stagedName, directoryHint: .notDirectory))
        let staged = try StagedUpload(name: stagedName, size: Int64(plaintext.count), mimeType: "application/octet-stream", encryption: encryption)
        let send = SendRoomEventCommand(
            room: Self.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: "m.file"), JSONObject.Member(key: "body", value: .string(name)),
                JSONObject.Member(key: "info", value: ["mimetype": "application/octet-stream", "size": .number(JSONNumber(plaintext.count))]),
            ]),
            kind: .media, attachment: .media(MediaFiles(file: staged, thumbnail: nil)))
        _ = try await SendSubmitter(submitter: launch.owner.submitter, submissions: OutgoingSubmissions()).submit(send, origin: .ui)
        _ = try await launch.owner.owner.importer.importPending()
        return StagedFileSend(transaction: send.transaction, ciphertext: sink.bytes, key: encryption.key.revealJWKKey())
    }

    /// The user's Cancel Upload: the command the window submits (`RoomActions.discardOutgoing`), imported by the owner.
    func cancel(_ item: TransactionId) async throws {
        try await submit(try Command(CancelOutgoingCommand(room: Self.room, item: item), lane: .independent, origin: .ui))
    }

    /// The user's Leave of the room, on the room's lane as the window submits it.
    func leave() async throws {
        try await submit(try Command(MembershipCommand(room: Self.room, action: .leave), lane: .serial(.room(Self.room)), origin: .ui))
    }

    /// Submits `command` through the account's inbox submitter and runs the owner's importer over the inbox.
    private func submit(_ command: Command) async throws {
        _ = try await launch.owner.submitter.submit(command)
        _ = try await launch.owner.owner.importer.importPending()
    }

    /// Returns once every tracked task of the launch has reached a wait: the server's parked requests, the board's
    /// streams, the sync loop's long poll.
    func settle() async {
        await time.activity.quiescent()
    }

    /// The item's outgoing row's phase; absent once the row is gone.
    func phase(of item: TransactionId) async throws -> OutgoingPhase? {
        try await launch.owner.readers.read { snapshot throws(StoreFailure) -> OutgoingPhase? in
            guard case .found(let record) = try OutgoingRows.record(of: item, in: snapshot) else {
                return nil
            }
            return record.phase
        }.value
    }

    /// The files under the runtime's temporary plaintext root now.
    func plaintextFiles() -> [URL] {
        let walker = FileManager.default.enumerator(at: plaintext, includingPropertiesForKeys: [.isRegularFileKey])
        return (walker?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    /// Whether any request the server received carried `text` in its body: the attachment's key in an event, for one.
    func anyBodyContains(_ text: String) -> Bool {
        server.exchanges.contains { exchange in
            guard case .bytes(let bytes) = exchange.request.body else {
                return false
            }
            return String(decoding: bytes, as: UTF8.self).contains(text)
        }
    }

    /// Quits the runtime, then stops the server, so no request stays parked.
    func quit() async {
        await launch.quit()
        server.shutDown()
    }
}

/// A file a launch sent: its transaction, the ciphertext staged for it and its attachment key (base64url).
struct StagedFileSend: Sendable {
    /// The item.
    let transaction: TransactionId
    /// The staged ciphertext, which an encrypted room's upload carries as-is.
    let ciphertext: [UInt8]
    /// The attachment key's `k`, which only the event would carry.
    let key: String
}
