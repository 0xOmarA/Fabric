import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

import FabricCore
@testable import FabricTestHarness

/// The harness's clients share a few kept-alive connections per test server (`HarnessSessions`) instead of opening one
/// for each request: on 2026-11-16 one connection per request left every local port of the Mac in TIME_WAIT during two
/// system suites, and connections to the test server failed with "Can't assign requested address". A burst of requests
/// at tuwunel, faster than a test process sends them, opens at most the sessions' bound of connections and is answered
/// in full; and a session takes new requests only for its lifetime, so no request goes on a connection idle for longer.
@Suite(.scratchDirectory)
struct HarnessSessionsTests {
    /// 600 requests to tuwunel, 60 at a time, are all answered on a few connections: at most `connectionsPerServer` are
    /// open at once, and the few that tuwunel ends are opened again (18 in all on 2026-11-17), where a connection per
    /// request opened 600. The bound is twice the open ones.
    @Test func aBurstOfRequestsSharesAFewConnections() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero }
            let http = HarnessHTTP(baseURL: instance.baseURL, sessions: sessions)
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

            // Act
            var statuses: [Int] = []
            for _ in 0..<10 {
                statuses += try await withThrowingTaskGroup(of: Int.self) { group in
                    for _ in 0..<60 {
                        group.addTask { try await http.send(request).status }
                    }
                    return try await group.reduce(into: []) { $0.append($1) }
                }
            }

            // Assert
            #expect(statuses.count == 600 && statuses.allSatisfy { $0 == 200 })
            #expect(sessions.requestsSent == 600)
            #expect(sessions.connectionsOpened <= 2 * sessions.connectionsPerServer, "\(sessions.connectionsOpened) connections for 600 requests")
        }
    }

    /// A session takes new requests until it is `lifetime` old; the next request gets a new session, whose first request
    /// opens a new connection, and the old one ends.
    @Test func aSessionTakesRequestsOnlyForItsLifetime() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let time = SessionTime()
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { time.now }
            let http = HarnessHTTP(baseURL: instance.baseURL, sessions: sessions)
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

            // Act
            let first = sessions.session(for: instance.baseURL, userAgent: nil, timeout: .seconds(300))
            _ = try await http.send(request)
            time.now = .seconds(14)
            _ = try await http.send(request)
            let beforeTheEnd = (session: sessions.session(for: instance.baseURL, userAgent: nil, timeout: .seconds(300)), opened: sessions.connectionsOpened)
            time.now = .seconds(15)
            _ = try await http.send(request)
            let after = (session: sessions.session(for: instance.baseURL, userAgent: nil, timeout: .seconds(300)), opened: sessions.connectionsOpened)

            // Assert
            #expect(beforeTheEnd.session === first && beforeTheEnd.opened == 1)
            #expect(after.session !== first && after.opened == 2)
        }
    }
}

/// The time a test's sessions read, moved by the test.
private final class SessionTime: Sendable {
    /// The time.
    private let value = Mutex(Duration.zero)

    /// The time now; setting it moves it.
    var now: Duration {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}
