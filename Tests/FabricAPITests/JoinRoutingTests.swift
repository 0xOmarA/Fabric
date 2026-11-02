import FabricAPI
import FabricCore
import Testing

/// The parameter name a join's or knock's resident servers travel under (CR-W14-24, N05; `joining.yaml`,
/// `knocking.yaml`): `via` from v1.12, `server_name` before it and while the versions are unknown, never both, and
/// neither without servers.
struct JoinRoutingTests {
    /// The servers of every case.
    static let servers = [try! ServerName("a.example"), try! ServerName("b.example:8448")]

    /// One advertised list and the request target it gives a join of `!r:s` through `servers`.
    struct RoutingCase: Sendable, CustomTestStringConvertible {
        /// What the server advertised.
        let advertised: Knowledge<SupportedVersions>
        /// The join's request target.
        let target: String
        /// The case's name in the test report.
        let testDescription: String
    }

    /// A server advertising v1.11 at most gets `server_name`; one advertising v1.12 or later, among older versions or
    /// with a patch, gets `via`; unknown or absent versions get `server_name`.
    static let routingCases: [RoutingCase] = [
        RoutingCase(advertised: .known(SupportedVersions(versions: ["r0.6.1", "v1.1", "v1.11"])), target: Self.serverNameTarget, testDescription: "v1.11"),
        RoutingCase(advertised: .known(SupportedVersions(versions: ["v1.11.3"])), target: Self.serverNameTarget, testDescription: "v1.11.3"),
        RoutingCase(advertised: .known(SupportedVersions(versions: ["v1.12"])), target: Self.viaTarget, testDescription: "v1.12"),
        RoutingCase(advertised: .known(SupportedVersions(versions: ["v1.1", "v1.15", "v1.2"])), target: Self.viaTarget, testDescription: "v1.15 among older"),
        RoutingCase(advertised: .unknown(.notYetLoaded), target: Self.serverNameTarget, testDescription: "unknown"),
        RoutingCase(advertised: .confirmedAbsent, target: Self.serverNameTarget, testDescription: "absent"),
    ]

    /// The join through `server_name`.
    static let serverNameTarget = "/_matrix/client/v3/join/%21r%3As?server_name=a.example&server_name=b.example%3A8448"
    /// The join through `via`.
    static let viaTarget = "/_matrix/client/v3/join/%21r%3As?via=a.example&via=b.example%3A8448"

    /// Each advertised list routes the join's servers under one name, in order.
    @Test(arguments: routingCases)
    func joinServersTakeTheNameTheServerReads(_ routing: RoutingCase) throws {
        // Arrange
        let servers = JoinRouting(servers: Self.servers, advertised: routing.advertised)

        // Act
        let target = JoinRoom(roomIdOrAlias: .room(try RoomId("!r:s")), servers: servers).target

        // Assert
        #expect(target == routing.target)
    }

    /// A knock's servers follow the same rule: `server_name` before v1.12, `via` from it.
    @Test func knockServersTakeTheNameTheServerReads() throws {
        // Arrange
        let older = JoinRouting(servers: Self.servers, advertised: .known(SupportedVersions(versions: ["v1.11"])))
        let newer = JoinRouting(servers: Self.servers, advertised: .known(SupportedVersions(versions: ["v1.12"])))

        // Act
        let targets = [older, newer].map { KnockRoom(roomIdOrAlias: .room(try! RoomId("!r:s")), servers: $0).target }

        // Assert
        #expect(
            targets == [
                "/_matrix/client/v3/knock/%21r%3As?server_name=a.example&server_name=b.example%3A8448",
                "/_matrix/client/v3/knock/%21r%3As?via=a.example&via=b.example%3A8448",
            ])
    }

    /// Without servers neither parameter is sent, whatever the server advertises.
    @Test func noServersSendNeitherParameter() throws {
        // Arrange
        let advertised: [Knowledge<SupportedVersions>] = [.known(SupportedVersions(versions: ["v1.12"])), .known(SupportedVersions(versions: ["v1.11"])), .unknown(.notYetLoaded)]

        // Act
        let routings = advertised.map { JoinRouting(servers: [], advertised: $0) }
        let target = JoinRoom(roomIdOrAlias: .room(try RoomId("!r:s")), servers: routings[0]).target

        // Assert
        #expect(routings == [nil, nil, nil])
        #expect(target == "/_matrix/client/v3/join/%21r%3As")
    }
}
