import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestTime
import Synchronization
import Testing

/// The directory's bridged networks (W12.2, R048; `third_party_networks.md`, `list_public_rooms.yaml`,
/// `third_party_lookup.yaml`): public rooms scoped to one network or to all of them through the filtered `POST`, the
/// network kept across pages, lookups whose 404 is an empty answer, and fields checked against the protocol before a
/// lookup is sent.
struct BridgedNetworksTests {
    /// The device the reader sends for.
    static let device = OwnDevice(
        user: try! UserId("@me:example.org"), device: try! DeviceId("BRIDGEDEVICE"), account: try! AccountKey("00112233445566778899aabbccddeeff"))
    /// The `irc` protocol with one instance whose channel must start with `#`.
    static let protocols = """
        {"irc":{"user_fields":["network","nickname"],"location_fields":["network","channel"],"icon":"mxc://example.org/irc",\
        "field_types":{"network":{"regexp":"([a-z0-9]+\\\\.)*[a-z0-9]+","placeholder":"irc.example.org"},\
        "channel":{"regexp":"#[^\\\\s]+","placeholder":"#foobar"},"nickname":{"regexp":"[^\\\\s#]+","placeholder":"username"}},\
        "instances":[{"desc":"Libera","icon":"mxc://example.org/libera","fields":{"network":"libera.chat"},"network_id":"libera","instance_id":"irc-libera"}]}}
        """
    /// One page of a directory.
    static let page = #"{"chunk":[{"room_id":"!bridged:example.org","num_joined_members":3,"world_readable":false,"guest_can_join":false}],"next_batch":"n2"}"#

    /// The model and its server.
    static func model(_ answers: [String: BridgedAnswer]) -> (BridgedNetworksModel, BridgedNetworkServer) {
        let server = BridgedNetworkServer(answers: answers)
        return (BridgedNetworksModel(directory: DirectoryReader(device: device, sender: server)), server)
    }

    /// The networks list the protocol with its instance, and browsing that instance posts its `instance_id` as
    /// `third_party_instance_id`; the next page keeps the network with the page's token.
    @Test func networkScopedQueryPostsThirdPartyInstanceIdAndTheNextPageKeepsIt() async throws {
        // Arrange
        let (model, server) = Self.model([
            "/_matrix/client/v3/thirdparty/protocols": .body(Self.protocols), "/_matrix/client/v3/publicRooms": .body(Self.page),
        ])

        // Act
        let networks = try await model.networks()
        let instance = try #require(networks.first?.instances.first)
        let first = try await model.rooms(of: instance, search: nil, since: nil)
        let query = PublicRoomsQuery(search: nil, server: nil, limit: 30, since: nil, network: .instance(instance.id))
        let next = try #require(query.next(after: first))
        _ = try await DirectoryReader(device: Self.device, sender: server).publicRooms(next)

        // Assert
        #expect(networks.map(\.id) == ["irc"])
        #expect(instance == BridgedInstance(id: "irc-libera", network: "libera", description: "Libera", icon: "mxc://example.org/libera"))
        #expect(first.rooms.map(\.id) == [try RoomId("!bridged:example.org")])
        #expect(next.network == .instance("irc-libera"))
        #expect(
            server.requests == [
                "GET /_matrix/client/v3/thirdparty/protocols", #"POST /_matrix/client/v3/publicRooms {"limit":30,"third_party_instance_id":"irc-libera"}"#,
                #"POST /_matrix/client/v3/publicRooms {"limit":30,"since":"n2","third_party_instance_id":"irc-libera"}"#,
            ])
    }

    /// Every network posts `include_all_networks`, and Matrix rooms alone keep the plain `GET`.
    @Test func allNetworksPostIncludeAllNetworksAndMatrixOnlyKeepsTheGet() async throws {
        // Arrange
        let (_, server) = Self.model(["/_matrix/client/v3/publicRooms": .body(Self.page)])
        let reader = DirectoryReader(device: Self.device, sender: server)

        // Act
        _ = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 30, since: nil, network: .allNetworks))
        _ = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 30, since: nil))

        // Assert
        #expect(
            server.requests == [
                #"POST /_matrix/client/v3/publicRooms {"limit":30,"include_all_networks":true}"#, "GET /_matrix/client/v3/publicRooms?limit=30",
            ])
    }

    /// A lookup the server answers 404 is an empty answer, while another refusal stays a failure.
    @Test func lookupNotFoundIsEmptyNotAFailure() async throws {
        // Arrange
        let (model, _) = Self.model([
            "/_matrix/client/v3/thirdparty/protocols": .body(Self.protocols), "/_matrix/client/v3/thirdparty/location/irc": .status(404),
            "/_matrix/client/v3/thirdparty/user/irc": .status(403),
        ])
        let network = try #require(try await model.networks().first)

        // Act
        let locations = await model.locations(in: network, matching: ["network": "libera.chat", "channel": "#swift"])
        let users = await model.users(in: network, matching: ["nickname": "bob"])

        // Assert
        #expect(locations == .found([]))
        #expect(users == .failed(.rejected(.forbidden, status: 403)))
    }

    /// A field outside the lookup's own fields, or a value not matching its whole expression, is refused before any
    /// request; a valid one is sent.
    @Test func fieldsFailingTheProtocolRegexpAreRefusedLocally() async throws {
        // Arrange
        let (model, server) = Self.model([
            "/_matrix/client/v3/thirdparty/protocols": .body(Self.protocols), "/_matrix/client/v3/thirdparty/location/irc": .body("[]"),
        ])
        let network = try #require(try await model.networks().first)

        // Act
        let unknown = await model.locations(in: network, matching: ["nickname": "bob"])
        let invalid = await model.locations(in: network, matching: ["channel": "swift"])
        let partial = await model.locations(in: network, matching: ["channel": "#swift now"])
        let valid = await model.locations(in: network, matching: ["channel": "#swift"])

        // Assert
        #expect(unknown == .refused(.unknownField("nickname")))
        #expect(invalid == .refused(.invalidField("channel")))
        #expect(partial == .refused(.invalidField("channel")))
        #expect(valid == .found([]))
        #expect(server.requests.filter { $0.contains("/thirdparty/location/") } == ["GET /_matrix/client/v3/thirdparty/location/irc?channel=%23swift"])
    }
}

/// What the bridged-network server answers on one path.
enum BridgedAnswer: Sendable {
    /// 200 with this body.
    case body(String)
    /// This error status.
    case status(Int)
}

/// A homeserver answering by request path (without the query) and recording each request as `METHOD target [body]`.
final class BridgedNetworkServer: RequestSender {
    /// The answers by path.
    private let answers: [String: BridgedAnswer]
    /// The requests so far.
    private let received = Mutex<[String]>([])
    /// The instant answers carry.
    private let clock = ManualClock()

    /// A server of `answers`.
    init(answers: [String: BridgedAnswer]) {
        self.answers = answers
    }

    /// The requests so far.
    var requests: [String] {
        received.withLock { $0 }
    }

    /// Answers by path.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let body: String =
            switch endpoint.body {
            case .json(let json): " " + String(decoding: json.bytes, as: UTF8.self)
            case .none, .form, .file: ""
            }
        received.withLock { $0.append("\(E.method.rawValue) \(endpoint.target)\(body)") }
        let path = String(endpoint.target.prefix { $0 != "?" })
        switch answers[path] {
        case .body(let text)?:
            do {
                let response = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
                return Received(
                    value: response, receivedAt: clock.continuousInstant, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        case .status(404)?:
            throw .rejected(.notFound, status: 404)
        case .status(let status)?:
            throw .rejected(.forbidden, status: status)
        case nil:
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
