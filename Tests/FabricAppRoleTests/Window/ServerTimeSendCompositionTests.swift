import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// An encrypted send in the production app whatever the homeserver's `Date` header says (EI 1.17, E9; backbone 3.7):
/// the window's account surface submits as the composer does, the composed owner prepares the room key and sends over
/// the in-process homeserver, whose answers pass the request coordinator's header reading, and the server's own record
/// of the requests shows the outcome. A proxy in front of a real server may drop the header, double it (Foundation
/// joins the repeated field into one value that is no date), garble it, or front machines whose clocks disagree; none
/// of these may keep the message at "Waiting for encryption keys".
///
/// Weaker oracle: the answers to the key requests are scripted as a spec-following server gives them (Alice's device
/// listed, no one-time key to claim), so the room key goes to Alice as `m.no_olm` and her device is not what is checked;
/// the check is that the encrypted event left at all.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerTimeSendCompositionTests {
    /// The encrypted room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// Where an encrypted event is sent.
    nonisolated static let encryptedSend = "/_matrix/client/v3/rooms/%21room0%3Afabric.test/send/m.room.encrypted/"
    /// Where a plaintext event would be sent.
    nonisolated static let plaintextSend = "/_matrix/client/v3/rooms/%21room0%3Afabric.test/send/m.room.message/"
    /// Where the identity gate's rollback marker is read and written, as the request path carries it.
    nonisolated static let markerPrefix = "/_matrix/client/v3/user/%40me%3Afabric.test/account_data/app.fabric.rollback_marker."
    /// The owner's key upload, the first answer of a launch.
    nonisolated static let keyUpload = "/_matrix/client/v3/keys/upload"
    /// One day.
    nonisolated static let day = Duration.seconds(86_400)

    /// What a proxy does to the `Date` of every answer, and the case's name.
    enum Header: String, CaseIterable, CustomTestStringConvertible, Sendable {
        /// No `Date` at all.
        case missing
        /// A proxy's `Date` in front of the server's, joined into one value.
        case doubled
        /// A value that is no HTTP date.
        case unparseable
        /// A server clock a day ahead of the Mac's.
        case dayAhead
        /// A server clock a day behind the Mac's.
        case dayBehind
        /// A first answer an hour ahead, every later one on time: the clock goes backwards between machines.
        case backwards

        var testDescription: String { rawValue }

        /// The shapings of the first answer (the key upload) and of every later one.
        var shapings: (first: [ResponseShaping], later: [ResponseShaping]) {
            switch self {
            case .missing: ([.withoutDate], [.withoutDate])
            case .doubled: ([.manglingDate(.doubled(proxyOffset: .seconds(1)))], [.manglingDate(.doubled(proxyOffset: .seconds(1)))])
            case .unparseable: ([.manglingDate(.replaced("not-a-date"))], [.manglingDate(.replaced("not-a-date"))])
            case .dayAhead: ([.shiftingDate(ServerTimeSendCompositionTests.day)], [.shiftingDate(ServerTimeSendCompositionTests.day)])
            case .dayBehind:
                ([.shiftingDate(.zero - ServerTimeSendCompositionTests.day)], [.shiftingDate(.zero - ServerTimeSendCompositionTests.day)])
            case .backwards: ([.shiftingDate(.seconds(3_600))], [])
            }
        }
    }

    /// The first message into a new encrypted room leaves as `m.room.encrypted`, never as plaintext, and its item
    /// is sent, whatever the answers' `Date` header is.
    @Test(arguments: Header.allCases)
    func encryptedSendLeavesWhateverTheDateHeaderSays(_ header: Header) async throws {
        // Arrange
        let open = try await Self.launch(header)
        let send = SendRoomEventCommand(
            room: Self.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "hello")]))

        // Act
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        let left = await Self.advanceUntil(open) { !open.scene.server.exchanges(matching: RequestPattern(.put, pathPrefix: Self.encryptedSend)).isEmpty }
        let phase = await Self.phase(of: send.transaction, in: open)
        let parked = WindowGuestScene.waiting(in: open)
        let seen = open.scene.server.exchanges.map { "\($0.request.method.rawValue) \($0.request.path) \($0.disposition)" }
        let plaintext = open.scene.server.exchanges(matching: RequestPattern(.put, pathPrefix: Self.plaintextSend))
        await open.close()

        // Assert
        #expect(left, "no encrypted send left; the item is \(String(describing: phase)), parked: \(parked), seen: \(seen), waits: \(open.scene.time.report)")
        #expect(plaintext.isEmpty)
        #expect(phase == .sent(try EventId(Self.eventId(of: Self.encryptedSend + send.transaction.rawValue))))
    }

    /// While the Mac's clock stands in, a session's age is counted from its creation in this run: a second send within
    /// the room's one-hour period (the shortest a room may set) reuses the first one's session, and a send after the period has passed on the Mac's
    /// continuous clock gets a new one (spec `rotation_period_ms`; EI 1.19, E9).
    @Test(arguments: [Header.missing, .dayBehind])
    func sessionRotatesAfterTheRoomsPeriodWhicheverClockTellsTheTime(_ header: Header) async throws {
        // Arrange
        let open = try await Self.launch(header, rotationMilliseconds: 3_600_000)
        _ = try await Self.send("first", in: open, expecting: 1)
        _ = try await Self.send("second", in: open, expecting: 2)

        // Act
        await open.scene.time.advance(by: .seconds(3_601))
        let third = try await Self.send("third", in: open, expecting: 3)
        let sessions = Self.sessions(in: open)
        await open.close()

        // Assert
        #expect(third)
        #expect(sessions.count == 3)
        #expect(sessions.count == 3 && sessions[0] == sessions[1])
        #expect(sessions.count == 3 && sessions[2] != sessions[1], "sessions \(sessions)")
    }

    /// The requests the scene's server answers and their `Date` is shaped on.
    nonisolated static let patterns: [RequestPattern] = [
        RequestPattern(.get, pathPrefix: markerPrefix), RequestPattern(.put, pathPrefix: markerPrefix),
        RequestPattern(.post, keyUpload), RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/"),
        RequestPattern(.post, "/_matrix/client/v3/keys/query"), RequestPattern(.post, "/_matrix/client/v3/keys/claim"),
        RequestPattern(.put, pathPrefix: encryptedSend), RequestPattern(.get, "/_matrix/client/v3/room_keys/version"),
        RequestPattern(.get, "/_matrix/client/v1/auth_metadata"),
    ]

    /// The window over an encrypted room the account shares with Alice, whose device its store knows, every answer's
    /// `Date` shaped as `header` says, launched and owned, the key upload answered. The room rotates its session after
    /// `rotationMilliseconds` when given, after the spec's week otherwise.
    static func launch(_ header: Header, rotationMilliseconds: Int? = nil) async throws -> OpenWindow {
        let alice = try await AliceDevice.make()
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let encryption = rotationMilliseconds.map {
            SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_ms":\#($0)}"#)
        } ?? ServerSearchListingCompositionTests.encryption
        try await scene.join([SceneRoom(room: room, name: "Room 0", state: [encryption])], in: account.key)
        try await alice.know(in: scene, account: account.key)
        let server = scene.server
        let markers = MarkerRoute()
        for pattern in patterns.prefix(2) {
            server.addRoute(MemoryRoute("test.rollbackMarker", serving: pattern) { request, _ in markers.respond(to: request) })
        }
        server.addRoute(
            MemoryRoute("test.send", serving: RequestPattern(.put, pathPrefix: encryptedSend)) { request, _ in
                .answer(.response(.ok(["event_id": .string(Self.eventId(of: request.path))])))
            })
        let outcomes: [ServerOutcome] = [
            .response(.ok(["one_time_key_counts": ["signed_curve25519": 50]])), .response(.ok([:])), .response(.ok(alice.queryAnswer)),
            .response(.ok(["one_time_keys": [:], "failures": [:]])),
            .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No current backup version")),
            .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")),
        ]
        for (pattern, outcome) in zip(patterns.dropFirst(2).filter({ $0 != RequestPattern(.put, pathPrefix: encryptedSend) }), outcomes) {
            server.answerAlways(pattern, with: outcome)
        }
        for pattern in patterns {
            let shapings = pattern == RequestPattern(.post, keyUpload) ? header.shapings.first : header.shapings.later
            shapings.forEach { server.shape(pattern, $0) }
        }
        let open = await start(scene, account: account)
        let upload = RequestPattern(.post, keyUpload)
        await scene.settle { !server.exchanges(matching: upload).contains { $0.disposition == .parked } && !server.exchanges(matching: upload).isEmpty }
        return open
    }

    /// The window of `account` launched on `scene` and owned.
    static func start(_ scene: AppScene, account: RegisteredAccount) async -> OpenWindow {
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let open = OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: [room])
        await open.waitUntilOwned()
        return open
    }

    /// Submits a text message as the composer does and reports whether the server then received `count` messages
    /// encrypted.
    static func send(_ body: String, in open: OpenWindow, expecting count: Int) async throws -> Bool {
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        return await advanceUntil(open) { sessions(in: open).count >= count }
    }

    /// The event ID the server gives the send at `path`: one per transaction, as a server gives it.
    nonisolated static func eventId(of path: String) -> String {
        "$" + (path.split(separator: "/").last.map(String.init) ?? "none") + ":fabric.test"
    }

    /// The `session_id` of each message the server received encrypted, one per transaction (a retry of a send is the
    /// same message), in arrival order.
    static func sessions(in open: OpenWindow) -> [String] {
        var seen: Set<String> = []
        return open.scene.server.exchanges(matching: RequestPattern(.put, pathPrefix: encryptedSend)).compactMap { exchange in
            guard seen.insert(exchange.request.path).inserted, case .bytes(let bytes) = exchange.request.body,
                let root = try? JSONDocument.parse(bytes).root
            else {
                return nil
            }
            return try? root.decode(String.self, at: "session_id")
        }
    }

    /// Whether `done` holds once the window is at rest, moving the clock a second at a time (the waits' rechecks) for at
    /// most a minute, the bound every key-share wait ends within.
    static func advanceUntil(_ open: OpenWindow, _ done: () -> Bool) async -> Bool {
        for _ in 0..<60 {
            _ = await open.scene.settleEnding(until: done)
            if done() {
                return true
            }
            await open.scene.time.advance(by: .seconds(1))
        }
        return done()
    }

    /// The phase of the outgoing item `transaction`, once its echo is read after the clock stopped.
    static func phase(of transaction: TransactionId, in open: OpenWindow) async -> OutgoingPhase? {
        let echoes = open.session.surface.echoes
        _ = await open.scene.settleEnding { false }
        return try? await echoes.echoes(in: room).first { $0.transaction == transaction }?.phase
    }
}

/// The identity gate's rollback marker as a server keeps account data (EI 1.7): absent until written, then what the last
/// write stored, so the gate's read-back shows its write and outbound work may go out.
final class MarkerRoute: Sendable {
    /// The documents kept, by request path.
    private let documents = Mutex<[String: JSONValue]>([:])

    /// The answer to `request`.
    func respond(to request: ServerRequest) -> RouteReply {
        switch request.method {
        case .put:
            guard case .bytes(let bytes) = request.body, let body = try? JSONDocument.parse(bytes).root.value() else {
                return .answer(.response(.matrixError(status: 400, errcode: "M_NOT_JSON", message: "Content not JSON.")))
            }
            documents.withLock { $0[request.path] = body }
            return .answer(.response(.ok([:])))
        default:
            guard let document = documents.withLock({ $0[request.path] }) else {
                return .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Account data not found")))
            }
            return .answer(.response(.ok(document)))
        }
    }
}
