import FabricAPI
import FabricAppRole
import FabricCore
import FabricNet
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A join or knock by room ID with resident servers sends them as `server_name` to a server advertising nothing from
/// v1.12 and as `via` from v1.12, never both (CR-W14-24, N05; `joining.yaml`, `knocking.yaml`, the v1.12 and v1.14
/// changelogs), through the production composition: the server's `/versions` answer is recorded by the owner's own
/// facts refresh, the window's command is imported by the owner and `sync.membership` sends it. Weaker oracle: the
/// homeserver's answers are scripted as a spec-following server sends them.
///
/// No wait has a clock or a time limit: a test waits for the refresh's commit (`CommitWait`) and for the request on the
/// wire (`firstWrite(under:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JoinRoutingCompositionTests {
    /// The room joined or knocked on, on another server.
    nonisolated static let room = try! RoomId("!far:far.example")
    /// Its servers, in order.
    nonisolated static let servers = [try! ServerName("far.example"), try! ServerName("relay.example")]

    /// One `/versions` answer and the parameter name the servers must travel under.
    struct RoutingCase: Sendable, CustomTestStringConvertible {
        /// The advertised versions; nil when the server never answers `/versions`.
        let versions: [String]?
        /// The query parameter name of the servers.
        let parameter: String
        /// The case's name in the test report.
        let testDescription: String
    }

    /// v1.11 gets `server_name`; v1.12 and a server advertising every version up to v1.15 get `via`; versions never
    /// recorded get the spec-minimum `server_name`.
    nonisolated static let joinCases = [
        RoutingCase(versions: ["v1.11"], parameter: "server_name", testDescription: "v1.11"),
        RoutingCase(versions: ["v1.12"], parameter: "via", testDescription: "v1.12"),
        RoutingCase(
            versions: ["r0.6.1", "v1.1", "v1.2", "v1.3", "v1.4", "v1.5", "v1.6", "v1.7", "v1.8", "v1.9", "v1.10", "v1.11", "v1.12", "v1.13", "v1.14", "v1.15"],
            parameter: "via", testDescription: "every version to v1.15"),
        RoutingCase(versions: nil, parameter: "server_name", testDescription: "versions unknown"),
    ]

    /// A knock follows the same rule.
    nonisolated static let knockCases = [
        RoutingCase(versions: ["v1.11"], parameter: "server_name", testDescription: "v1.11"),
        RoutingCase(versions: ["v1.12"], parameter: "via", testDescription: "v1.12"),
    ]

    /// The window's join of a room by ID with two servers sends both under the one name the server reads.
    @Test(arguments: joinCases)
    func joinByRoomIdSendsItsServersUnderTheAdvertisedName(_ routing: RoutingCase) async throws {
        // Arrange
        let open = try await Self.launch(routing, answering: "/_matrix/client/v3/join/!far:far.example")

        // Act
        let write = try await Self.submit(.join(via: Self.servers), in: open, under: "/_matrix/client/v3/join/")
        await open.close()

        // Assert
        #expect(write?.path == "/_matrix/client/v3/join/!far:far.example")
        #expect(write.map { Self.items($0.seen) } == Self.servers.map { ServerItem(name: routing.parameter, value: $0.rawValue) })
    }

    /// The window's knock on a room by ID with two servers sends both under the one name the server reads.
    @Test(arguments: knockCases)
    func knockSendsItsServersUnderTheAdvertisedName(_ routing: RoutingCase) async throws {
        // Arrange
        let open = try await Self.launch(routing, answering: "/_matrix/client/v3/knock/!far:far.example")

        // Act
        let write = try await Self.submit(.knock(via: Self.servers), in: open, under: "/_matrix/client/v3/knock/")
        await open.close()

        // Assert
        #expect(write?.path == "/_matrix/client/v3/knock/!far:far.example")
        #expect(write.map { Self.items($0.seen) } == Self.servers.map { ServerItem(name: routing.parameter, value: $0.rawValue) })
    }

    /// Launches a window whose server answers `/versions` as `routing` says and `POST path` with the room, and returns
    /// once the owner's refresh recorded the versions (at once when the server never answers them).
    static func launch(_ routing: RoutingCase, answering path: String) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.post, path, status: 200, body: #"{"room_id":"!far:far.example"}"#)
            if let versions = routing.versions {
                let list = versions.map { #""\#($0)""# }.joined(separator: ",")
                scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":[\#(list)]}"#)
            }
        }
        await open.waitUntilOwned()
        guard routing.versions != nil else {
            return open
        }
        let readers = open.session.surface.readers
        _ = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            guard case .known? = stored?.values.versions else {
                return nil
            }
            return true
        }
        return open
    }

    /// Submits `action` on the room's lane as the window does and returns the first write under `prefix`.
    static func submit(_ action: MembershipAction, in open: OpenWindow, under prefix: String) async throws -> StartedWrite? {
        _ = try await open.session.surface.commands.submit(
            try Command(MembershipCommand(room: room, action: action), lane: .serial(.room(room)), origin: .ui))
        return await open.scene.transport.firstWrite(under: prefix)
    }

    /// The query items that name servers (`via` or `server_name`), in order.
    static func items(_ seen: SeenRequest) -> [ServerItem] {
        seen.query.filter { ["via", "server_name"].contains($0.name) }.map { ServerItem(name: $0.name, value: $0.value ?? "") }
    }
}

/// One server query item.
struct ServerItem: Sendable, Equatable {
    /// `via` or `server_name`.
    let name: String
    /// The server.
    let value: String
}
