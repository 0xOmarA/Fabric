import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import Testing

/// The whois mapping (`admin.yaml` `getWhoIs`; R164): `devices` is keyed by device ID, each device holds sessions and
/// each session connections. The report attributes a session to the device of its key, flattens every session's
/// connections in the server's order, lists devices by ID with the sessions under a key that is no device ID last,
/// and keeps each connection's `ip`, `last_seen` and `user_agent` as given, absent ones absent.
@Suite
struct WhoIsReportTests {
    /// A session under the key `ABCDEFGH` is that device's.
    @Test func whoisKeyedByDeviceIdAttributesSessionsToThatDevice() throws {
        // Arrange
        let answer = try Self.answer(#"{"user_id":"@bob:example.org","devices":{"ABCDEFGH":{"sessions":[{"connections":[{"ip":"10.0.0.1"}]}]}}}"#)

        // Act
        let report = WhoIsReport(user: try UserId("@bob:example.org"), answer: answer)

        // Assert
        #expect(report.devices.map(\.device) == [.device(try DeviceId("ABCDEFGH"))])
        #expect(report.devices.map { $0.connections.map(\.ip) } == [["10.0.0.1"]])
    }

    /// Two sessions with two connections each become one device's four connections, session by session, each
    /// session's connections in the server's order.
    @Test func whoisFlattensEverySessionsConnectionsInOrder() throws {
        // Arrange
        let answer = try Self.answer(
            #"{"devices":{"PHONE":{"sessions":[{"connections":[{"ip":"1.1.1.1"},{"ip":"1.1.1.2"}]},{"connections":[{"ip":"2.2.2.1"},{"ip":"2.2.2.2"}]}]}}}"#)

        // Act
        let report = WhoIsReport(user: try UserId("@bob:example.org"), answer: answer)

        // Assert
        #expect(report.devices.count == 1)
        #expect(report.devices.first?.connections.map(\.ip) == ["1.1.1.1", "1.1.1.2", "2.2.2.1", "2.2.2.2"])
    }

    /// Devices are listed by device ID whatever the answer's order, and the sessions under the empty key come last.
    @Test func whoisSortsDevicesByIdWithUnattributedLast() throws {
        // Arrange
        let answer = try Self.answer(
            #"{"devices":{"":{"sessions":[]},"ZULU":{"sessions":[]},"ALPHA":{"sessions":[]},"MIKE":{"sessions":[]}}}"#)

        // Act
        let report = WhoIsReport(user: try UserId("@bob:example.org"), answer: answer)

        // Assert
        #expect(
            report.devices.map(\.device) == [.device(try DeviceId("ALPHA")), .device(try DeviceId("MIKE")), .device(try DeviceId("ZULU")), .unattributed])
    }

    /// `last_seen` becomes the server instant of those milliseconds and `user_agent` is kept as given; a connection
    /// without them has neither.
    @Test func whoisMapsLastSeenAndUserAgent() throws {
        // Arrange
        let answer = try Self.answer(
            #"{"devices":{"LAPTOP":{"sessions":[{"connections":[{"ip":"10.0.0.1","last_seen":1411996332123,"user_agent":"Fabric/1.0"},{}]}]}}}"#)

        // Act
        let connections = WhoIsReport(user: try UserId("@bob:example.org"), answer: answer).devices.first?.connections ?? []

        // Assert
        #expect(connections.map(\.lastSeen) == [ServerInstant(milliseconds: 1_411_996_332_123), nil])
        #expect(connections.map(\.userAgent) == ["Fabric/1.0", nil])
        #expect(connections.map(\.ip) == ["10.0.0.1", nil])
    }

    /// The empty key, which tuwunel uses for every session, names no device: its sessions are unattributed and keep
    /// their connections.
    @Test func whoisEmptyKeyIsUnattributed() throws {
        // Arrange
        let answer = try Self.answer(#"{"devices":{"":{"sessions":[{"connections":[{"ip":"127.0.0.1"}]}]}}}"#)

        // Act
        let report = WhoIsReport(user: try UserId("@bob:example.org"), answer: answer)

        // Assert
        #expect(report.devices.map(\.device) == [.unattributed])
        #expect(report.devices.first?.connections.map(\.ip) == ["127.0.0.1"])
    }

    /// The server's answer of the JSON text `text`.
    static func answer(_ text: String) throws -> GetWhoIsResponse {
        try GetWhoIsResponse(json: try JSONDocument.parse(Array(text.utf8)).root)
    }
}
