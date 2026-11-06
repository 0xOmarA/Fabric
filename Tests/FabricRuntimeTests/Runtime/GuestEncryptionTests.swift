import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// A guest's encrypted chats (EI 1.36, 1.22): everything works without cross-signing, backup or key requests. A guest
/// owned by the production runtime of the app or the agent (`GuestWorld`) shares an encrypted room with Bob, an
/// `InProcessPeer` with its own Olm and Megolm on FabricCrypto. Each read follows a settle; the clock moves only past
/// the bounds the tests name.
///
/// The replacement of the interop suite's guest encryption scenario, in process: a key request another person's device
/// sends the guest gets no to-device answer (`GuestSessionRequestsTests`), and the encrypted thread replies a guest
/// pages in through `/messages` are `GuestThreadGapTests`'.
@Suite(.scratchDirectory)
struct GuestEncryptionTests {
    /// Bob's message decrypts in the guest's store and the guest's message decrypts at Bob: Bob claimed one of the
    /// one-time keys the guest's device published and received its room key over Olm. Bob, like nio, publishes no
    /// cross-signing identity, so the guest shares with him under `crossSignedOrIdentityless` (the account default
    /// withholds from him, EI 1.18). No request of the guest's device touches cross-signing, signatures or key backup,
    /// and every one is on the spec's guest list for v1.19.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aGuestAndAMemberDecryptEachOthersMessagesWithoutIdentityOrBackupRequests(_ role: RuntimeRole) async throws {
        // Arrange
        let session = try await GuestChat.start(role: role, rooms: [.encrypted])
        let room = session.rooms[0]
        try await GuestEncryptionSteps.shareWithIdentitylessUsers(in: session)
        let start = session.world.server.exchanges.count

        // Act
        let incoming = try await session.bob.send(text: "from Bob", in: room)
        await session.world.time.settle()
        let decryptedIncoming = try await GuestSessionRequestsTests.body(of: incoming, in: session.launch)
        try await GuestEncryptionSteps.send("from the guest", in: room, of: session)
        let counts = try await session.bob.sync()
        let atBob = await session.bob.messages(in: room).filter { $0.sender == session.world.guest.userId.rawValue }.compactMap(\.body)
        let requests = session.world.guestRequests(from: start)
        await session.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))
        let identityOrBackup = requests.filter(GuestEncryptionSteps.isIdentityOrBackupRequest).map(\.path)

        // Assert
        #expect(decryptedIncoming == "from Bob")
        #expect(atBob == ["from the guest"])
        #expect(counts.oneTimeKeysClaimed == 1)
        #expect(counts.roomKeysReceived == 1)
        #expect(identityOrBackup == [])
        #expect(unlisted == [])
    }

    /// Bob's room key for his message is held back at the server: the event stays undecryptable for the reason a member
    /// would ask its other devices about (`keyNotYetReceived`, EI 1.20), yet the guest opens no key request, neither a
    /// `key_request` row nor an `e2ee.requestKey` intent, and sends no `m.room_key_request`, even after the clock passes
    /// the request's 10-second wait (EI 1.22, 1.36). When the key arrives, the event decrypts.
    ///
    /// The guest's store records its first sync instant before the launch (`identity_binding.device_since`, the epoch
    /// of the server's clock), which the classification needs to call the key not yet received.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aRoomKeyHeldBackLeavesTheEventUndecryptableWithNoKeyRequestUntilItArrives(_ role: RuntimeRole) async throws {
        // Arrange
        let session = try await GuestChat.start(role: role, rooms: [.encrypted]) { world in
            try await world.unit.writeAsOwner(of: world.key) { txn throws(StoreFailure) in
                try txn.execute(UnitDeviceSince.set, MemoryHomeserver.defaultEpoch.milliseconds, effect: .bookkeeping)
            }
        }
        let room = session.rooms[0]
        let start = session.world.server.exchanges.count
        session.world.server.enqueue(.response(.ok([:])), for: GuestEncryptionSteps.toDevice)

        // Act
        let withheld = try await session.bob.send(text: "kept back", in: room)
        await session.world.time.settle()
        await session.world.time.advance(by: .seconds(11))
        let before = try await GuestSessionRequestsTests.body(of: withheld, in: session.launch)
        let reasons = try await GuestEncryptionSteps.undecryptableReasons(in: session.launch)
        let requestsBefore = try await GuestEncryptionSteps.keyRequests(in: session.launch)
        let held = session.world.server.exchanges(matching: GuestEncryptionSteps.toDevice).map(\.request)
        for request in held {
            _ = await session.world.server.exchange(request)
        }
        await session.world.time.settle()
        let after = try await GuestSessionRequestsTests.body(of: withheld, in: session.launch)
        let requestsAfter = try await GuestEncryptionSteps.keyRequests(in: session.launch)
        let keyRequestSends = session.world.guestRequests(from: start).filter { $0.path.contains("/sendToDevice/m.room_key_request/") }.count
        await session.end()

        // Assert
        #expect(held.count == 1)
        #expect(before == nil)
        #expect(reasons == [GuestEncryptionSteps.keyNotYetReceived])
        #expect(requestsBefore == GuestKeyRequestReading(rows: 0, intents: 0))
        #expect(after == "kept back")
        #expect(requestsAfter == GuestKeyRequestReading(rows: 0, intents: 0))
        #expect(keyRequestSends == 0)
    }
}

/// What a guest's store holds of key requests.
struct GuestKeyRequestReading: Sendable, Equatable {
    /// `key_request` rows.
    let rows: Int64
    /// `e2ee.requestKey` intents, in any state.
    let intents: Int64
}

/// The steps of the guest encryption tests.
enum GuestEncryptionSteps {
    /// Every to-device send.
    static let toDevice = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/")

    /// Sends `body` from the guest in the encrypted `room` through the production send command, then moves the clock to
    /// each next deadline, at most `deadlineSteps` times, until the encrypted event left: the send waits when its
    /// encryption step ran before Bob's device list arrived, and then follows the list within the sharing step's bound
    /// on the clock (EI 1.17).
    static func send(_ body: String, in room: RoomId, of session: GuestChat) async throws {
        let command = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: ["msgtype": "m.text", "body": .string(body)])
        try await session.launch.submit(command, lane: command.queue)
        let path = "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/send/m.room.encrypted/"
        for _ in 0..<deadlineSteps {
            guard !session.world.guestRequests().contains(where: { $0.method == .put && $0.path.hasPrefix(path) }),
                let deadline = session.world.time.nextDeadline
            else {
                return
            }
            await session.world.time.advance(by: deadline.after)
        }
    }

    /// Loosens the guest's sharing policy to `crossSignedOrIdentityless` as the Settings pane does, so its room keys
    /// reach Bob, who publishes no cross-signing identity.
    static func shareWithIdentitylessUsers(in session: GuestChat) async throws {
        try await session.launch.submit(SharingPolicyCommand(.account(.crossSignedOrIdentityless)), lane: .independent)
    }

    /// The most deadlines `send(_:in:of:)` passes.
    static let deadlineSteps = 8

    /// Whether `request` belongs to cross-signing, signatures or key backup.
    static func isIdentityOrBackupRequest(_ request: ServerRequest) -> Bool {
        request.path.contains("/keys/device_signing/") || request.path.contains("/keys/signatures/") || request.path.contains("/room_keys/")
    }

    /// The key-request rows and intents of the guest's store.
    static func keyRequests(in launch: GuestLaunch) async throws -> GuestKeyRequestReading {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            GuestKeyRequestReading(
                rows: try snapshot.query(GuestCryptoCount.keyRequests, NoBindings()).first ?? 0,
                intents: try snapshot.query(GuestIntentCount.ofKind, RequestKeyKind.id.rawValue).first ?? 0)
        }.value
    }

    /// The stored code of `UndecryptableReason.keyNotYetReceived`.
    static let keyNotYetReceived: Int64 = 1

    /// The reason codes of the guest store's undecryptable events.
    static func undecryptableReasons(in launch: GuestLaunch) async throws -> [Int64] {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(GuestCryptoCount.undecryptableReasons, NoBindings())
        }.value
    }
}

/// What a store holds of key requests and undecryptable events.
private enum GuestCryptoCount: StoreQuery {
    /// The number of `key_request` rows.
    case keyRequests
    /// The reason code of each undecryptable event.
    case undecryptableReasons

    /// No parameters.
    typealias Bindings = NoBindings
    /// A count or a code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .keyRequests: "SELECT count(*) FROM key_request"
        case .undecryptableReasons: "SELECT reason FROM undecryptable ORDER BY event_nid"
        }
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The intents of one kind in a store, in any state.
private enum GuestIntentCount: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ?1" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

