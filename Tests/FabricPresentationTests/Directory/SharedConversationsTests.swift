import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Observation
import Synchronization
import Testing

/// Shared Conversations over the production source (`DirectoryReaderMutualRooms`; R045, R091, CR-W14-21): the store's
/// rooms shared with Bob come from a real account store, the server's pages from a scripted homeserver behind a real
/// `DirectoryReader`, whose recorded versions decide whether `GET /mutual_rooms` is sent at all.
@MainActor
@Suite(.scratchDirectory)
struct SharedConversationsTests {
    /// Bob.
    nonisolated static let bob = PresentationStore.bob
    /// Rooms the store shows Bob joined to.
    nonisolated static let mine = [try! RoomId("!one:example.org"), try! RoomId("!two:example.org")]
    /// A room only the server lists.
    nonisolated static let remote = try! RoomId("!remote:example.org")

    /// A server advertising v1.18 is sent no `GET /mutual_rooms`: the list is the store's two rooms, its count 2, with no
    /// caption while every member list is complete.
    @Test func sharedConversationsAskNothingBeforeV119() async throws {
        // Arrange
        let store = try await Self.store()
        let server = MutualRoomsServer(pages: [nil: Self.page([Self.remote], count: 1, next: nil)])
        let model = Self.model(store: store, server: server, versions: ["v1.17", "v1.18"])

        // Act
        model.load()
        let list = await Self.settled(model)

        // Assert
        #expect(server.targets.isEmpty)
        #expect(list?.rooms.map(\.room) == Self.mine)
        #expect(list?.count == 2)
        #expect(list?.caption == MutualRoomsCaption.none)
        guard case .notServed = list?.server else {
            Issue.record("the server's list is not marked as not served: \(String(describing: list?.server))")
            return
        }
        await store.release()
    }

    /// Two pages whose `count` is 4 over the store's two rooms: while the second page remains the count is the server's 4
    /// (more than the 3 rows shown), and once the list is complete it is the 4 rows; the rows already shown keep their
    /// places and the second request asks for the same user `from` the first page's `next_batch`; the grouped order
    /// for the next opening puts the room both sources know first.
    @Test func sharedConversationsCountMatchesTheList() async throws {
        // Arrange
        let store = try await Self.store()
        let second = try RoomId("!remote2:example.org")
        let server = MutualRoomsServer(pages: [
            nil: Self.page([Self.mine[1], Self.remote], count: 4, next: "p2"), "p2": Self.page([second], count: 4, next: nil),
        ])
        let model = Self.model(store: store, server: server, versions: ["v1.19"])

        // Act
        model.load()
        let first = await Self.settled(model)
        model.loadMore()
        let complete = await Self.settled(model)

        // Assert
        #expect(first?.rooms == [MutualRoom(room: Self.mine[0], source: .local), MutualRoom(room: Self.mine[1], source: .both), MutualRoom(room: Self.remote, source: .server)])
        #expect(first?.count == 4)
        #expect(complete?.rooms.map(\.room) == Self.mine + [Self.remote, second])
        #expect(complete?.count == 4)
        #expect(complete?.grouped.map(\.room) == [Self.mine[1], Self.mine[0], Self.remote, second])
        #expect(complete?.caption == MutualRoomsCaption.none)
        await store.release()
        #expect(server.targets == [
            "/_matrix/client/v1/mutual_rooms?user_id=%40bob%3Aexample.org", "/_matrix/client/v1/mutual_rooms?user_id=%40bob%3Aexample.org&from=p2",
        ])
    }

    /// After the last page (no `next_batch`) asking for more sends nothing.
    @Test func loadMoreSendsTheNextBatchTokenWithTheSameUser() async throws {
        // Arrange
        let store = try await Self.store()
        let server = MutualRoomsServer(pages: [nil: Self.page([Self.remote], count: 3, next: "p2"), "p2": Self.page([], count: 3, next: nil)])
        let model = Self.model(store: store, server: server, versions: ["v1.19"])
        model.load()
        _ = await Self.settled(model)

        // Act
        model.loadMore()
        let last = await Self.settled(model)
        model.loadMore()

        // Assert
        #expect(server.targets.count == 2)
        #expect(server.targets.last == "/_matrix/client/v1/mutual_rooms?user_id=%40bob%3Aexample.org&from=p2")
        #expect(last?.count == 3)
        await store.release()
    }

    /// A v1.19 server that answers `M_UNRECOGNIZED` 404 does not list them: the store's rooms stay, the server's part reads
    /// unavailable and the caption says the server did not list them.
    @Test func serverWithoutMutualRoomsShowsLocalOnly() async throws {
        // Arrange
        let store = try await Self.store()
        let server = MutualRoomsServer(pages: [:])
        let model = Self.model(store: store, server: server, versions: ["v1.19"])

        // Act
        model.load()
        let list = await Self.settled(model)

        // Assert
        #expect(server.targets.count == 1)
        #expect(list?.rooms.map(\.room) == Self.mine)
        #expect(list?.caption == .serverDidNotList)
        guard case .unavailable = list?.server else {
            Issue.record("the server's list is not marked unavailable: \(String(describing: list?.server))")
            return
        }
        await store.release()
    }

    /// On a server without v1.19 the store's list stands alone, and a joined room whose member list is partial makes it
    /// possibly short: the list is captioned as this Mac's conversations.
    @Test func sharedConversationsCaptionTheStoreListWhileAMemberListIsPartial() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.join(try RoomId("!lazy:example.org"), name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        let server = MutualRoomsServer(pages: [:])
        let model = Self.model(store: store, server: server, versions: ["v1.18"])

        // Act
        model.load()
        let list = await Self.settled(model)

        // Assert
        #expect(list?.local == .partial)
        #expect(list?.caption == .thisMacOnly)
        #expect(list?.count == 2)
        #expect(server.targets.isEmpty)
        await store.release()
    }

    /// A guest account is sent nothing (ES 1.4.7: the list needs a full account), whatever the server's versions.
    @Test func guestAccountAsksNothing() async throws {
        // Arrange
        let store = try await Self.store()
        let server = MutualRoomsServer(pages: [nil: Self.page([Self.remote], count: 1, next: nil)])
        let model = Self.model(store: store, server: server, versions: ["v1.19"], access: .guest)

        // Act
        model.load()
        let list = await Self.settled(model)

        // Assert
        #expect(server.targets.isEmpty)
        #expect(list?.rooms.map(\.room) == Self.mine)
        await store.release()
    }

    /// A store where the user and Bob joined `mine`.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        for (index, room) in mine.enumerated() {
            try await store.join(room, name: "Shared \(index)", members: [bob])
        }
        return store
    }

    /// A model of Bob's shared rooms over `store` and `server`, whose recorded versions are `versions`.
    static func model(store: PresentationStore, server: MutualRoomsServer, versions: [String], access: AccountAccess = .member) -> MutualRoomsModel {
        let reader = DirectoryReader(device: PresentationStore.own, sender: server, versions: .recorded(RecordedVersions(versions: versions)))
        let capabilities = AccountCapabilities(access: access, versions: .known(SupportedVersions(versions: versions)))
        return MutualRoomsModel(
            user: bob, source: DirectoryReaderMutualRooms(reader: reader, readers: store.readers, account: PresentationStore.me, capabilities: capabilities))
    }

    /// A `/mutual_rooms` page.
    static func page(_ rooms: [RoomId], count: Int, next: String?) -> String {
        let joined = rooms.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let batch = next.map { #","next_batch":"\#($0)""# } ?? ""
        return #"{"joined":[\#(joined)],"count":\#(count)\#(batch)}"#
    }

    /// The list once no server page is on its way, waiting on the model's observation callbacks.
    static func settled(_ model: MutualRoomsModel) async -> MutualRoomsList? {
        while true {
            if case .shown(let list) = model.state {
                switch list.server {
                case .loading: break
                case .complete, .more, .unavailable, .notServed:
                    return list
                }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.state
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

/// Versions recorded for the account.
struct RecordedVersions: SupportedVersionsReading {
    /// The versions.
    let versions: [String]

    /// Known versions.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        .known(SupportedVersions(versions: versions))
    }
}

/// A homeserver answering `GET /mutual_rooms` from pages by `from` (an unscripted one answers `M_UNRECOGNIZED` 404) and
/// recording each request's target; any other request fails as a local fault.
final class MutualRoomsServer: RequestSender {
    /// The pages by `from`, `nil` for the first.
    private let pages: [String?: String]
    /// The targets received.
    private let received = Mutex<[String]>([])
    /// The instant answers carry.
    private let clock = ManualClock()

    /// A server of `pages`.
    init(pages: [String?: String]) {
        self.pages = pages
    }

    /// The targets so far.
    var targets: [String] {
        received.withLock { $0 }
    }

    /// Answers `/mutual_rooms`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard let request = endpoint as? GetMutualRooms else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        received.withLock { $0.append(endpoint.target) }
        guard let body = pages[request.from] else {
            throw .rejected(.unrecognized, status: 404)
        }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(Array(body.utf8))))
            return Received(value: response, receivedAt: clock.continuousInstant, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
