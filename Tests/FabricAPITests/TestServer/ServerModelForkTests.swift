import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Forked worlds (`MemoryHomeserver.fork(time:)`, `ServerModel.fork(onto:)`): what a fork copies, kind by kind, and that
/// a write to the fork or to its parent after the fork never shows in the other, so a suite builds one world per test
/// process and every test clones it (DESIGN.md 5.2, `DesignCorpusTemplate`).
struct ServerModelForkTests {
    /// Accounts and tokens: Bob's token from before the fork acts as Bob on the fork; a user registered on the fork is
    /// unknown to the parent, which registers the same localpart itself; Bob signing in again on the fork revokes his old
    /// token there only.
    @Test func forkCopiesAccountsAndTokensAndEachWorldRegistersAndRevokesAlone() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let fork = ForkedWorld(of: world)

        // Act
        let bobOnFork = await fork.client(world.bobAccount).call(.get, "account/whoami")
        let carolOnFork = try fork.model.registerUser("carol")
        let carolOnParentBefore = world.model.devices(of: carolOnFork.userId)
        let carolOnParent = Result { () throws(ServerModelError) in try world.model.registerUser("carol") }
        let again = try fork.model.signInAgain(world.bobAccount)
        let oldTokenOnFork = await fork.client(world.bobAccount).call(.get, "account/whoami")
        let oldTokenOnParent = await world.bob.call(.get, "account/whoami")
        let newTokenOnParent = await ModelClient(server: world.server, account: again).call(.get, "account/whoami")

        // Assert
        #expect(bobOnFork.status == 200)
        #expect(bobOnFork.json?.field("user_id")?.textValue == world.bobAccount.userId.rawValue)
        #expect(carolOnParentBefore == [])
        #expect((try? carolOnParent.get()) != nil)
        #expect(oldTokenOnFork.status == 401)
        #expect(oldTokenOnParent.status == 200)
        #expect(newTokenOnParent.status == 401)
    }

    /// Device keys and one-time keys: Bob's three one-time keys uploaded before the fork are on both; Alice claims one on
    /// the fork and Bob uploads two more on the parent, and each world counts only its own change.
    @Test func forkCopiesDeviceAndOneTimeKeysAndClaimsAndUploadsStayInTheirWorld() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        _ = await world.bob.call(.post, "keys/upload", body: Self.keys(of: world.bobAccount, oneTimeKeys: 1...3))
        let fork = ForkedWorld(of: world)
        let copied = fork.model.oneTimeKeyCount(of: world.bobAccount)

        // Act
        let claim = await fork.client(try #require(world.alice.account)).call(.post, "keys/claim", body: Self.claim(of: world.bobAccount))
        _ = await world.bob.call(.post, "keys/upload", body: Self.keys(of: world.bobAccount, oneTimeKeys: 4...5))
        let query = await fork.client(try #require(world.alice.account)).call(
            .post, "keys/query", body: ["device_keys": .members([ModelMember(world.bobAccount.userId.rawValue, [])])])

        // Assert
        #expect(copied == 3)
        #expect(claim.status == 200)
        #expect(fork.model.oneTimeKeyCount(of: world.bobAccount) == 2)
        #expect(world.model.oneTimeKeyCount(of: world.bobAccount) == 5)
        #expect(fork.model.devices(of: world.bobAccount.userId).map(\.hasKeys) == [true])
        #expect(query.json?.field("device_keys")?.field(world.bobAccount.userId.rawValue)?.objectMembers?.count == 1)
    }

    /// Rooms, events and stream positions: a `since` Bob got from the parent reads the fork's stream from there, so
    /// Alice's message on the fork reaches Bob's fork `/sync` alone, without the parent's history; the parent's room
    /// never shows the fork's message, and a message on the parent never shows on the fork.
    @Test func forkCopiesRoomsEventsAndThePositionSoAParentSinceReadsOnlyTheForksNewEvents() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/p1", body: ["body": "before"])
        let since = try await world.bob.since()
        let fork = ForkedWorld(of: world)
        let alice = fork.client(try #require(world.alice.account))

        // Act
        _ = await alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/f1", body: ["body": "on the fork"])
        _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/p2", body: ["body": "on the parent"])
        let forkSync = await fork.client(world.bobAccount).call(.get, "sync", query: ["since": since, "timeout": "0"])
        let room = try RoomId(world.room)

        // Assert
        #expect(forkSync.window(world.room) == "on the fork; limited false; state none")
        #expect(fork.model.timeline(of: room).compactMap { $0.content.field("body")?.textValue } == ["before", "on the fork"])
        #expect(world.model.timeline(of: room).compactMap { $0.content.field("body")?.textValue } == ["before", "on the parent"])
        #expect(fork.model.membership(of: world.bobAccount.userId, in: room) == "join")
    }

    /// To-device queues: a message queued for Bob before the fork waits on both; Bob's fork `/sync` from a later position
    /// acknowledges it on the fork only, and a message delivered on the fork is queued there only.
    @Test func forkCopiesToDeviceQueuesAndAcknowledgementsStayInTheirWorld() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let since = try await world.bob.since()
        let alice = try #require(world.alice.account)
        world.model.deliverToDevice(type: "m.test", content: ["n": 1], from: alice.userId, to: world.bobAccount)
        let fork = ForkedWorld(of: world)
        let bob = fork.client(world.bobAccount)

        // Act
        let first = await bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        _ = await bob.call(.get, "sync", query: ["since": first.nextBatch, "timeout": "0"])
        fork.model.deliverToDevice(type: "m.test", content: ["n": 2], from: alice.userId, to: world.bobAccount)
        fork.model.deliverToDevice(type: "m.test", content: ["n": 3], from: alice.userId, to: world.bobAccount)

        // Assert
        #expect(first.json?.field("to_device")?.field("events")?.arrayElements?.count == 1)
        #expect(fork.model.queuedToDevice(for: world.bobAccount) == 2)
        #expect(world.model.queuedToDevice(for: world.bobAccount) == 1)
    }

    /// Account data, tags, receipts and typing: what Bob wrote before the fork reads the same on the fork; what each
    /// world writes afterwards is read in that world only.
    @Test func forkCopiesAccountDataTagsReceiptsAndTypingAndLaterWritesStayInTheirWorld() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let user = "user/\(Self.segment(world.bobAccount.userId.rawValue))"
        let tags = "\(user)/rooms/\(world.roomPath)/tags"
        _ = await world.bob.call(.put, "\(user)/account_data/m.x", body: ["v": 1])
        _ = await world.bob.call(.put, "\(tags)/m.favourite", body: [:])
        _ = await world.bob.call(.put, "rooms/\(world.roomPath)/typing/\(Self.segment(world.bobAccount.userId.rawValue))", body: ["typing": true, "timeout": 30000])
        let sent = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/r1", body: ["body": "read me"])
        let event = Self.segment(sent.json?.field("event_id")?.textValue ?? "")
        _ = await world.bob.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(event)", body: [:])
        let fork = ForkedWorld(of: world)
        let bob = fork.client(world.bobAccount)

        // Act
        let copied = await bob.call(.get, "\(user)/account_data/m.x")
        let copiedTags = await bob.call(.get, tags)
        let initial = await bob.call(.get, "sync", query: ["timeout": "0"])
        _ = await bob.call(.put, "\(user)/account_data/m.x", body: ["v": 2])
        _ = await bob.call(.delete, "\(tags)/m.favourite")
        _ = await world.bob.call(.put, "\(user)/account_data/m.y", body: ["w": 1])
        let parentRead = await world.bob.call(.get, "\(user)/account_data/m.x")
        let parentTags = await world.bob.call(.get, tags)
        let forkY = await bob.call(.get, "\(user)/account_data/m.y")

        // Assert
        #expect(copied.json == ["v": 1])
        #expect(copiedTags.json == ["tags": ["m.favourite": [:]]])
        #expect(initial.receipts(world.room) == ["\(sent.json?.field("event_id")?.textValue ?? "") m.read \(world.bobAccount.userId.rawValue)"])
        #expect(initial.typing(world.room) == [world.bobAccount.userId.rawValue])
        #expect(parentRead.json == ["v": 1])
        #expect(parentTags.json == ["tags": ["m.favourite": [:]]])
        #expect(forkY.status == 404)
    }

    /// The model's rules: a fork of a model with guests disabled, a timeline limit of two and its own registration token
    /// refuses guests, gives two events of a room and takes the parent's token at its registration stage.
    @Test func forkKeepsTheModelsRules() async throws {
        // Arrange
        let server = MemoryHomeserver(time: ManualTimeSource())
        let model = ServerModel(server: server, serverName: "rules.test", registrationToken: "rules-token", guests: .disabled, timelineLimit: 2)
        let alice = ModelClient(server: server, account: try model.registerUser("alice"))
        let created = await alice.call(.post, "createRoom", body: ["name": "n", "topic": "t"])
        let forkServer = server.fork(time: ManualTimeSource())
        _ = model.fork(onto: forkServer)

        // Act
        let guest = await ModelClient(server: forkServer, account: nil).call(.post, "register", query: ["kind": "guest"], body: [:])
        let initial = await ModelClient(server: forkServer, account: alice.account).call(.get, "sync", query: ["timeout": "0"])
        let room = created.json?.field("room_id")?.textValue ?? ""
        let challenge = await ModelClient(server: forkServer, account: nil).call(.post, "register", body: ["username": "carol", "password": "pw"])
        let session = challenge.json?.field("session") ?? .null
        let registered = await ModelClient(server: forkServer, account: nil).call(
            .post, "register",
            body: ["username": "carol", "password": "pw", "auth": ["type": "m.login.registration_token", "token": "rules-token", "session": session]])

        // Assert
        #expect(guest.status == 403)
        #expect(guest.json?.field("errcode")?.textValue == "M_GUEST_ACCESS_FORBIDDEN")
        #expect(initial.section(room)?.field("timeline")?.field("events")?.arrayElements?.count == 2)
        #expect(registered.status == 200)
        #expect(registered.json?.field("user_id")?.textValue == "@carol:rules.test")
    }

    /// The server's scripts and rules: a standing answer and the long-poll mode are copied (the fork's `/sync` with a
    /// timeout of 0 parks), and ending the standing answer on the fork leaves the parent's; the fork's wall clock reads
    /// the parent's `now` at the fork's start though its own clock reads zero; its request log starts empty and the
    /// parent's parked `/sync` stays the parent's.
    @Test func forkedHomeserverCopiesScriptsAndRulesButNotTheLogOrTheParkedRequests() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let versions = RequestPattern(.get, "/_matrix/client/versions")
        server.answerAlways(versions, with: .response(.ok(["versions": ["v1.12"]])))
        server.setLongPolls(.parkUntilAnswered)
        await time.advance(by: .seconds(90))
        let parked = time.activity.root("parked") {
            await server.exchange(ServerRequest(.get, "/_matrix/client/v3/sync", query: [QueryItem(name: "since", value: "s1")], body: .empty, caller: .anonymous))
        }
        _ = await server.awaitRequest(.sync)
        let forkTime = ManualTimeSource()
        let fork = server.fork(time: forkTime)

        // Act
        let forkAsk = forkTime.activity.root("forkVersions") {
            await fork.exchange(ServerRequest(.get, "/_matrix/client/versions", query: [], body: .empty, caller: .anonymous))
        }
        _ = await fork.awaitRequest(versions)
        let forkVersions = fork.exchanges(matching: versions).first?.disposition
        let forkLog = fork.exchanges.map(\.request.path)
        let forkParked = fork.parked.count
        let parentParked = server.parked.count
        fork.stopAnswering(versions)
        let parentAsk = time.activity.root("parentVersions") {
            await server.exchange(ServerRequest(.get, "/_matrix/client/versions", query: [], body: .empty, caller: .anonymous))
        }
        _ = await server.awaitRequest(versions)
        let parentVersions = server.exchanges(matching: versions).last?.disposition
        let forkPoll = forkTime.activity.root("forkPoll") {
            await fork.exchange(ServerRequest(.get, "/_matrix/client/v3/sync", query: [QueryItem(name: "since", value: "s1"), QueryItem(name: "timeout", value: "0")], body: .empty, caller: .anonymous))
        }
        _ = await fork.awaitRequest(.sync)
        let forkPollParked = fork.parked.count
        server.shutDown()
        fork.shutDown()
        _ = await parked.value
        _ = await forkAsk.value
        _ = await parentAsk.value
        _ = await forkPoll.value

        // Assert
        #expect(forkVersions == .answered(status: 200, by: .standing))
        #expect(parentVersions == .answered(status: 200, by: .standing))
        #expect(fork.now == server.now)
        #expect(fork.epoch == server.epoch.advanced(by: .seconds(90)))
        #expect(forkLog == ["/_matrix/client/versions"])
        #expect(forkParked == 0)
        #expect(parentParked == 1)
        #expect(forkPollParked == 1)
    }

    /// A fork onto a clock that has already moved continues the parent's wall clock all the same (DESIGN.md 5.2 forks onto
    /// a scene's clock): with the parent's clock at 90 s and the fork's at 30 s, the fork reads the parent's `now`, and
    /// 5 s more on the fork's clock are 5 s more on its wall clock while the parent's stays where it was.
    @Test func aForkOntoAClockThatHasMovedContinuesTheParentsWallClock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        await time.advance(by: .seconds(90))
        let forkTime = ManualTimeSource()
        await forkTime.advance(by: .seconds(30))

        // Act
        let fork = server.fork(time: forkTime)
        let atFork = fork.now
        await forkTime.advance(by: .seconds(5))
        let later = fork.now

        // Assert
        #expect(atFork == server.now)
        #expect(later == server.now.advanced(by: .seconds(5)))
        #expect(server.now == server.epoch.advanced(by: .seconds(90)))
    }

    /// The server's other scripts, each set on the parent before the fork, act on the fork too, and ending one on either
    /// side leaves the other's: the queued answer the fork uses up still answers the parent's next request; the shaping
    /// the parent ends still shapes the fork's answers; of a pacing with one answer left (the parent paced one of two),
    /// the fork paces its first answer and gives its second whole while the parent still paces its own next one; a held
    /// request the fork releases goes on there, while the parent's hold still holds its request.
    @Test func forkedHomeserverCopiesQueuedShapedPacedAndHeldScriptsAndEndingOneLeavesTheOtherServers() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        server.answerAlways(Self.path("queued"), with: .response(.ok(["from": "standing"])))
        server.enqueue(.response(.ok(["from": "queue"])), for: Self.path("queued"))
        server.answerAlways(Self.path("shaped"), with: .response(.ok(["extra": 1, "kept": 2])))
        server.shape(Self.path("shaped"), .removing(JSONPath(.key("extra"))))
        server.answerAlways(Self.path("paced"), with: .response(.ok(["paced": true])))
        server.pace(Self.path("paced"), try BodyPacing(firstByte: .seconds(90), bytesPerSecond: 1_000_000), times: 2)
        server.answerAlways(Self.path("held"), with: .response(.ok(["held": true])))
        server.hold(Self.path("held"))
        let replies = ReplyLines()
        replies.ask(server, "paced", as: "parent 1")
        let forkTime = ManualTimeSource()
        let fork = server.fork(time: forkTime)

        // Act
        let forkQueued = await fork.exchange(Self.request("queued"))
        let forkQueuedAgain = await fork.exchange(Self.request("queued"))
        let parentQueued = await server.exchange(Self.request("queued"))
        server.stopShaping(Self.path("shaped"))
        let forkShaped = await fork.exchange(Self.request("shaped"))
        let parentShaped = await server.exchange(Self.request("shaped"))
        replies.ask(fork, "paced", as: "fork 1")
        replies.ask(fork, "paced", as: "fork 2")
        replies.ask(server, "paced", as: "parent 2")
        replies.ask(server, "paced", as: "parent 3")
        let pacedBeforeTheEnd = replies.lines
        let forkHeldCall = forkTime.activity.root("forkHeld") { await fork.exchange(Self.request("held")) }
        _ = await fork.awaitRequest(Self.path("held"))
        let parentHeldCall = time.activity.root("parentHeld") { await server.exchange(Self.request("held")) }
        _ = await server.awaitRequest(Self.path("held"))
        let forkHeldBeforeRelease = fork.exchanges(matching: Self.path("held")).map(\.disposition)
        let released = fork.release(Self.path("held"))
        let forkHeld = await forkHeldCall.value
        let parentHeldAfterTheForksRelease = server.exchanges(matching: Self.path("held")).map(\.disposition)
        let forkPaced = fork.pacedBodies.count
        let parentPaced = server.pacedBodies.count
        server.shutDown()
        fork.shutDown()
        let parentHeld = await parentHeldCall.value
        await time.settle()
        await forkTime.settle()

        // Assert
        #expect(Self.text(of: forkQueued) == #"{"from":"queue"}"#)
        #expect(Self.text(of: forkQueuedAgain) == #"{"from":"standing"}"#)
        #expect(Self.text(of: parentQueued) == #"{"from":"queue"}"#)
        #expect(Self.text(of: forkShaped) == #"{"kept":2}"#)
        #expect(Self.text(of: parentShaped) == #"{"extra":1,"kept":2}"#)
        #expect(pacedBeforeTheEnd == [#"fork 2 {"paced":true}"#, #"parent 3 {"paced":true}"#])
        #expect(forkPaced == 1)
        #expect(parentPaced == 2)
        #expect(forkHeldBeforeRelease == [.parked])
        #expect(released == 1)
        #expect(Self.text(of: forkHeld) == #"{"held":true}"#)
        #expect(parentHeldAfterTheForksRelease == [.parked])
        #expect(parentHeld == .failed(.connectionLost))
    }

    /// Parked `/sync`s: Bob's long poll parked on the fork is answered by Alice's message on the fork, and Bob's long
    /// poll parked on the parent is not, since the fork's write is not the parent's.
    @Test func aForksWriteAnswersOnlyTheForksParkedSync() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let since = try await world.bob.since()
        let fork = ForkedWorld(of: world, time: time)
        let bobOnFork = fork.client(world.bobAccount)
        let parentPoll = time.activity.root("parent") {
            await world.bob.call(.get, "sync", query: ["since": since, "timeout": "30000"])
        }
        let forkPoll = time.activity.root("fork") { await bobOnFork.call(.get, "sync", query: ["since": since, "timeout": "30000"]) }
        _ = await world.server.awaitRequest(.sync, count: 2)
        _ = await fork.server.awaitRequest(.sync)
        await time.settle()

        // Act
        _ = await fork.client(try #require(world.alice.account)).call(.put, "rooms/\(world.roomPath)/send/m.room.message/f1", body: ["body": "fork"])
        let parentAtSend = world.server.exchanges(matching: .sync).last?.disposition
        world.server.shutDown()
        fork.server.shutDown()
        let forkAnswer = await forkPoll.value
        let parentAnswer = await parentPoll.value

        // Assert
        #expect(forkAnswer.window(world.room) == "fork; limited false; state none")
        #expect(parentAtSend == .parked)
        #expect(parentAnswer.status == 0)
    }

    /// A `keys/upload` body of `account`'s device keys and one-time keys `numbers` (`signed_curve25519:K<n>`).
    static func keys(of account: ModelAccount, oneTimeKeys numbers: ClosedRange<Int>) -> JSONValue {
        let device: JSONValue = [
            "user_id": .string(account.userId.rawValue), "device_id": .string(account.deviceId.rawValue),
            "algorithms": ["m.olm.v1.curve25519-aes-sha2"],
            "keys": .members([ModelMember("ed25519:\(account.deviceId.rawValue)", "ed")]),
        ]
        let oneTime = JSONValue.members(numbers.map { ModelMember("signed_curve25519:K\($0)", ["key": .string("k\($0)")]) })
        return ["device_keys": device, "one_time_keys": oneTime]
    }

    /// A `keys/claim` body for one `signed_curve25519` key of `account`'s device.
    static func claim(of account: ModelAccount) -> JSONValue {
        [
            "one_time_keys": .members([
                ModelMember(account.userId.rawValue, .members([ModelMember(account.deviceId.rawValue, "signed_curve25519")]))
            ])
        ]
    }

    /// The requests of `GET /_matrix/client/v3/<name>`.
    static func path(_ name: String) -> RequestPattern {
        RequestPattern(.get, "/_matrix/client/v3/\(name)")
    }

    /// A `GET /_matrix/client/v3/<name>` request.
    static func request(_ name: String) -> ServerRequest {
        ServerRequest(.get, "/_matrix/client/v3/\(name)")
    }

    /// The body text of an answered reply, absent for a failure or refusal.
    static func text(of reply: ServerReply) -> String? {
        guard case .answered(let answer) = reply else {
            return nil
        }
        return String(decoding: answer.body, as: UTF8.self)
    }

    /// `text` as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}

/// A fork of a `ModelWorld`: its server forked onto a clock and its model forked onto that server.
struct ForkedWorld {
    /// The forked server.
    let server: MemoryHomeserver
    /// The forked model.
    let model: ServerModel

    /// The fork of `world` on `time`, a clock of its own when absent.
    init(of world: ModelWorld, time: ManualTimeSource = ManualTimeSource()) {
        server = world.server.fork(time: time)
        model = world.model.fork(onto: server)
    }

    /// A client of the fork acting as `account`.
    func client(_ account: ModelAccount) -> ModelClient {
        ModelClient(server: server, account: account)
    }
}

extension ModelAnswer {
    /// The users of joined room `room`'s `m.typing` ephemeral event in a `/sync` answer, `nil` when it has none.
    func typing(_ room: String) -> [String]? {
        let events = section(room)?.field("ephemeral")?.field("events")?.arrayElements ?? []
        return events.first { $0.field("type")?.textValue == "m.typing" }?.field("content")?.field("user_ids")?.arrayElements?.compactMap(\.textValue)
    }
}

/// The answers a test's requests got, each as a line of its label and its body, in the order they came: an answer whole
/// on arrival is a line at once, a paced one only once its body flowed.
private final class ReplyLines: Sendable {
    /// The lines.
    private let state = Mutex<[String]>([])

    /// No lines yet.
    init() {}

    /// Sends `GET /_matrix/client/v3/<name>` to `server` as a caller that takes progress, so a pacing rule paces it,
    /// and records its answer under `label`.
    func ask(_ server: MemoryHomeserver, _ name: String, as label: String) {
        server.receive(
            ServerModelForkTests.request(name), ticket: server.issueTicket(), progress: { _ in },
            reply: { reply in self.state.withLock { $0.append("\(label) \(ServerModelForkTests.text(of: reply) ?? "\(reply)")") } })
    }

    /// The lines so far.
    var lines: [String] {
        state.withLock { $0 }
    }
}
