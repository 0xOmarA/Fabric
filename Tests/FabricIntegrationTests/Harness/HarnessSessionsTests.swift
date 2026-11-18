import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

import FabricCore
import FabricJSON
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
            _ = try await http.send(request)
            let first = try #require(sessions.currentSession(for: instance.baseURL, userAgent: nil, timeout: .seconds(300)))
            time.now = .seconds(14)
            _ = try await http.send(request)
            let beforeTheEnd = (session: sessions.currentSession(for: instance.baseURL, userAgent: nil, timeout: .seconds(300)), opened: sessions.connectionsOpened)
            time.now = .seconds(15)
            _ = try await http.send(request)
            let after = (session: sessions.currentSession(for: instance.baseURL, userAgent: nil, timeout: .seconds(300)), opened: sessions.connectionsOpened)

            // Assert
            #expect(beforeTheEnd.session === first && beforeTheEnd.opened == 1)
            #expect(after.session !== first && after.opened == 2)
        }
    }
}

extension HarnessSessionsTests {
    /// Sessions whose lifetime has always run out retire one at every request: 400 requests, 80 at a time, are all
    /// answered, none made on a session already told to end. Making a request's task outside the lock that retires
    /// sessions let a request take a session another had just retired, and URLSession's exception for that ended the
    /// test process (2026-11-17); the same race, rarer, was open at every 15 s turn of the shared sessions.
    @Test func requestsAnsweredWhileTheirSessionsRetireEachOther() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let sessions = HarnessSessions(lifetime: .zero, connectionsPerServer: 16) { .zero }
            let http = HarnessHTTP(baseURL: instance.baseURL, sessions: sessions)
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

            // Act
            var statuses: [Int] = []
            for _ in 0..<5 {
                statuses += try await withThrowingTaskGroup(of: Int.self) { group in
                    for _ in 0..<80 {
                        group.addTask { try await http.send(request).status }
                    }
                    return try await group.reduce(into: []) { $0.append($1) }
                }
            }

            // Assert
            #expect(statuses.count == 400 && statuses.allSatisfy { $0 == 200 })
            #expect(sessions.requestsSent == 400)
        }
    }

    /// A request whose caller is cancelled ends with URLSession's cancelled error, not an answer, and the sessions go on
    /// taking requests. The caller is a child of a group cancelled before it was added, so it starts cancelled and the
    /// cancel always comes first.
    @Test func aCancelledRequestEndsAndTheSessionsGoOn() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero }
            let http = HarnessHTTP(baseURL: instance.baseURL, sessions: sessions)
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/versions")
            let server = instance.baseURL
            let versions = URLRequest(url: server.appending(path: "_matrix/client/versions"))

            // Act
            let ended = await withTaskGroup(of: String?.self) { group in
                group.cancelAll()
                group.addTask {
                    do {
                        _ = try await sessions.data(for: versions, to: server, userAgent: nil, timeout: .seconds(300))
                        return nil
                    } catch {
                        return (error as? URLError).map { "URLError \($0.code.rawValue)" } ?? "\(error)"
                    }
                }
                return await group.next() ?? "no child"
            }
            let next = try await http.send(request)

            // Assert
            #expect(ended == "URLError \(URLError.Code.cancelled.rawValue)")
            #expect(next.status == 200)
        }
    }
}

extension HarnessSessionsTests {
    /// Every request but a `GET` opens a connection of its own, one after the other on one client: ten each of `POST`,
    /// `PUT` and `DELETE` open thirty, and ten reads after them one more.
    @Test func everyRequestButAReadHasAConnectionOfItsOwn() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero }
            let http = HarnessHTTP(baseURL: instance.baseURL, sessions: sessions)
            let path = "/_matrix/client/v3/register"
            let writes = (0..<10).flatMap { _ in
                [RawAdminRequest(method: .post, path: path, body: [:]), RawAdminRequest(method: .put, path: path, body: [:]), RawAdminRequest(method: .delete, path: path, body: [:])]
            }

            // Act
            for write in writes {
                _ = try await http.send(write)
            }
            let afterTheWrites = sessions.connectionsOpened
            for _ in 0..<10 {
                _ = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
            }

            // Assert
            #expect(afterTheWrites == 30)
            #expect(sessions.connectionsOpened == 31)
            #expect(sessions.requestsSent == 40)
        }
    }
}

extension HarnessSessionsTests {
    /// A request on a connection of its own asks tuwunel to close it after the answer, and tuwunel does
    /// (`expectWritesAskToClose(at:)`).
    @Test func writesAskTuwunelToCloseTheirConnections() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            try await Self.expectWritesAskToClose(at: instance.baseURL)
        }
    }

    /// A request on a connection of its own asks Synapse to close it after the answer, and Synapse does
    /// (`expectWritesAskToClose(at:)`): the capability suites run on both servers.
    @Test func writesAskSynapseToCloseTheirConnections() async throws {
        let instance = try await SynapseInstance.start(using: await HarnessPool(capacity: 1, environment: .current).acquire())
        do {
            try await Self.expectWritesAskToClose(at: instance.baseURL)
        } catch {
            await instance.stop()
            throw error
        }
        await instance.stop()
    }

    /// Fifty `POST`s to the server at `baseURL`, one after the other, each answered with `Connection: close`; and since
    /// the server closed each connection first, few of the test process's short-lived ports are left waiting in
    /// TIME_WAIT towards it (fifty without the header: the client closed each one first).
    static func expectWritesAskToClose(at baseURL: URL) async throws {
        // Arrange
        let http = HarnessHTTP(baseURL: baseURL, sessions: HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero })
        let register = RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", body: [:])
        let port = try #require(baseURL.port)

        // Act
        var answered: [String] = []
        for _ in 0..<50 {
            answered.append(try await http.send(register).headers["connection"] ?? "no Connection header")
        }
        let table = try await CommandRunner.run("/usr/sbin/netstat", ["-anp", "tcp"])
        let waiting = table.standardOutput.split(separator: "\n").filter { line in
            let fields = line.split(separator: " ")
            return fields.count >= 6 && fields[5] == "TIME_WAIT" && fields[4].hasSuffix(".\(port)")
        }

        // Assert
        #expect(Set(answered) == ["close"], "\(Set(answered))")
        #expect(waiting.count < 25, "\(waiting.count) of the test process's ports wait towards port \(port) after 50 writes")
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
