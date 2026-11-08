import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// Where a room or event link leads, over `RoomLinks` alone (ES 1.8.2): the alias is resolved through a real
/// `DirectoryReader` over a scripted server, the membership read from a real account store, and a join recorded by a
/// submitter that imports it as the owner would. The window's asking and opening around it is
/// `TimelineActionsTests`' and `RoomLinksCompositionTests`' wiring.
@MainActor
@Suite(.scratchDirectory)
struct RoomLinksTests {
    /// A room the account is joined to.
    static let joined = try! RoomId("!room1:fabric.test")
    /// A room the account is not in.
    static let elsewhere = try! RoomId("!elsewhere:fabric.test")
    /// The account's server.
    static let home = try! ServerName("fabric.test")
    /// Another server.
    static let other = try! ServerName("other.test")

    /// An alias of a room the account is joined to leads straight to that room after one server query, asking nothing.
    @Test func anAliasOfAJoinedRoomLeadsToTheRoomAfterOneServerQuery() async throws {
        // Arrange
        let plans = try RoomAlias("#plans:fabric.test")
        let rig = try await LinksRig.make(answers: [plans: #"{"room_id":"!room1:fabric.test","servers":["fabric.test"]}"#])

        // Act
        let state = await rig.state(of: RoomLink(room: .alias(plans), event: nil, via: [], intent: .open))

        // Assert
        #expect(state == .joined(Self.joined))
        #expect(rig.server.asked == [plans])
        #expect(rig.submitter.commands.isEmpty)
    }

    /// An event link naming its room by alias leads to the joined room the alias resolves to, where the window opens
    /// the event.
    @Test func anEventLinkByAliasLeadsToTheResolvedJoinedRoom() async throws {
        // Arrange
        let team = try RoomAlias("#team:fabric.test")
        let rig = try await LinksRig.make(answers: [team: #"{"room_id":"!room1:fabric.test","servers":["fabric.test"]}"#])
        let link = RoomLink(room: .alias(team), event: try EventId("$m1-1:fabric.test"), via: [], intent: .open)

        // Act
        let state = await rig.state(of: link)

        // Assert
        #expect(state == .joined(Self.joined))
        #expect(rig.server.asked == [team])
    }

    /// An alias of a room the account is not in leads to that room, to be joined through the link's servers followed
    /// by the ones the server named that the link did not; joining it records exactly one `sync.membership` join of
    /// that room through those servers on the room's lane, and returns once the store records the join.
    @Test func anAliasOfARoomNotJoinedIsJoinedThroughOneMembershipCommandWithTheMergedServers() async throws {
        // Arrange
        let alias = try RoomAlias("#elsewhere:fabric.test")
        let rig = try await LinksRig.make(answers: [alias: #"{"room_id":"!elsewhere:fabric.test","servers":["fabric.test","other.test"]}"#])
        let state = await rig.state(of: RoomLink(room: .alias(alias), event: nil, via: [Self.other], intent: .open))
        let via = [Self.other, Self.home]

        // Act
        let joined = await rig.join(Self.elsewhere, via: via)

        // Assert
        #expect(state == .notJoined(Self.elsewhere, via: via))
        #expect(joined == .joined)
        #expect(try rig.submitter.memberships() == [MembershipCommand(room: Self.elsewhere, action: .join(via: via))])
        #expect(rig.submitter.commands.map(\.lane) == [.serial(.room(Self.elsewhere))])
    }

    /// An alias the server does not know leads nowhere, and nothing is read or joined.
    @Test func anAliasTheServerDoesNotKnowIsUnresolved() async throws {
        // Arrange
        let gone = try RoomAlias("#gone:fabric.test")
        let rig = try await LinksRig.make(answers: [:])

        // Act
        let state = await rig.state(of: RoomLink(room: .alias(gone), event: nil, via: [], intent: .open))

        // Assert
        #expect(state == .unresolved)
        #expect(rig.server.asked == [gone])
        #expect(rig.submitter.commands.isEmpty)
    }
}

/// `RoomLinks` of a signed-in account joined to `RoomLinksTests.joined`, resolving aliases through a scripted server and
/// recording joins through a submitter that imports each as the owner would. Each call runs as an operation of the
/// account's scene (`settled(_:)`), so a call whose end never comes (a join the store never records) fails at rest.
@MainActor
private struct LinksRig {
    /// The scene whose store the links read.
    let scene: AppScene
    /// The links under test.
    let links: RoomLinks
    /// The scripted directory.
    let server: DirectoryServer
    /// The joins recorded.
    let submitter: ImportingJoins

    /// A rig whose server answers each alias of `answers` with its JSON text and any other with `M_NOT_FOUND`.
    static func make(answers: [RoomAlias: String]) async throws -> LinksRig {
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: RoomLinksTests.joined, name: "Plans")], in: account.key)
        let server = DirectoryServer(answers: answers)
        let submitter = ImportingJoins { room in
            try await scene.join([SceneRoom(room: room, name: "Elsewhere")], in: account.key)
        }
        let device = OwnDevice(user: account.userId, device: account.deviceId, account: account.key)
        let links = RoomLinks(
            directory: DirectoryReader(device: device, sender: server), user: account.userId, readers: try scene.readers(of: account.key),
            feed: ChangeFeed(), commands: submitter)
        return LinksRig(scene: scene, links: links, server: server, submitter: submitter)
    }

    /// Where `link` leads, asked as an operation of the scene.
    func state(of link: RoomLink) async -> LinkedRoomState {
        let links = links
        return await scene.settled { await links.state(of: link) }
    }

    /// The join of `room` through `via` by a member, as an operation of the scene.
    func join(_ room: RoomId, via: [ServerName]) async -> LinkJoin {
        let links = links
        return await scene.settled { await links.join(room, via: via, access: .member) }
    }
}

/// A homeserver answering `GET /directory/room/{alias}` from a script, `M_NOT_FOUND` for an alias it does not hold, and
/// recording each alias asked; any other request fails as a local fault.
private final class DirectoryServer: RequestSender {
    /// The answers by alias, as JSON text.
    private let answers: [RoomAlias: String]
    /// The aliases asked, in order.
    private let received = Mutex<[RoomAlias]>([])
    /// The instant answers carry.
    private let clock = ManualClock()

    /// A server of `answers`.
    init(answers: [RoomAlias: String]) {
        self.answers = answers
    }

    /// The aliases asked so far.
    var asked: [RoomAlias] {
        received.withLock { $0 }
    }

    /// Answers an alias query.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard let request = endpoint as? GetRoomIdByAlias else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        received.withLock { $0.append(request.roomAlias) }
        guard let body = answers[request.roomAlias] else {
            throw .rejected(.notFound, status: 404)
        }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(Array(body.utf8))))
            return Received(
                value: response, receivedAt: clock.continuousInstant, serverDate: .unknown(.notReportedByServer),
                trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// Records every command and, for a membership join, has the store record the account joined to its room before the
/// receipt returns, as the owner's import and the server's answer would.
private final class ImportingJoins: CommandSubmitter {
    /// Writes the join of a room into the store.
    private let importJoin: @Sendable (RoomId) async throws -> Void
    /// The commands, in order.
    private let recorded = Mutex<[Command]>([])

    /// A submitter importing joins through `importJoin`.
    init(importJoin: @escaping @Sendable (RoomId) async throws -> Void) {
        self.importJoin = importJoin
    }

    /// The commands submitted so far.
    var commands: [Command] {
        recorded.withLock { $0 }
    }

    /// The payloads of the membership commands, in order.
    func memberships() throws -> [MembershipCommand] {
        try commands.filter { $0.kind == MembershipCommand.kind }.map { try MembershipCommand(json: try JSONDocument.parse($0.payload.encoded()).root) }
    }

    /// Records `command`, imports it when it is a join, and returns its receipt.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        recorded.withLock { $0.append(command) }
        if command.kind == MembershipCommand.kind, let payload = try? MembershipCommand(json: JSONDocument.parse(command.payload.encoded()).root),
            case .join = payload.action
        {
            do {
                try await importJoin(payload.room)
            } catch {
                Issue.record("the join could not be imported: \(error)")
            }
        }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }
}
