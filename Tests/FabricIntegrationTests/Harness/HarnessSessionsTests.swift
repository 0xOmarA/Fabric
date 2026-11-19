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
/// at tuwunel gets its answers over one session and reuses its sockets. The session takes new requests only for its
/// lifetime, so no request goes on a connection idle for longer.
@Suite(.scratchDirectory)
struct HarnessSessionsTests {
    /// 600 requests to tuwunel, 60 at a time, share one session and reuse sockets. The session's limit applies to
    /// simultaneous connections. Under load URLSession can close a socket and open another before the burst ends.
    @Test func aBurstOfRequestsSharesAFewConnections() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let trace = ReadPoolTrace()
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16, observeConnection: trace.record) { .zero }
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
            let connections = trace.census()
            try trace.write()

            // Assert
            #expect(statuses.count == 600 && statuses.allSatisfy { $0 == 200 })
            #expect(sessions.requestsSent == 600)
            #expect(connections.sessions == 1)
            #expect(connections.measured == 600)
            #expect(connections.reused > 0)
            #expect(
                (1...sessions.connectionsPerServer).contains(connections.peak),
                "\(connections.peak) simultaneous connections observed, \(sessions.connectionsOpened) opened across the burst")
        }
    }

    /// A session takes new requests until it is `lifetime` old; the next request gets a new session, whose first request
    /// opens a new connection, and the old one ends. How many connections the first session opened is not asked: the
    /// system may open a second one for a request sent before the first connection went back to its pool (2026-11-18,
    /// under load).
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
            #expect(beforeTheEnd.session === first)
            #expect(after.session !== first && after.opened > beforeTheEnd.opened)
        }
    }
}

extension HarnessSessionsTests {
    /// The proxy has already forwarded sixteen writes upstream and holds all sixteen answers. A seventeenth write to
    /// the same listener completes before any held answer is released.
    @Test func heldWriteAnswersLeaveRoomForAnotherWrite() async throws {
        let held = "/test/held"
        let next = "/test/next"
        let routes = [held, next].map { CannedRoute(method: .post, path: $0, response: .json([:])) }
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero }
            let http = HarnessHTTP(baseURL: fixture.proxy.url, sessions: sessions)
            let request = RawAdminRequest(method: .post, path: held, body: [:])
            try await fixture.proxy.addRule(.exactPath(held, method: .post), .hold(name: "writes", until: .release))

            // Act
            let (probeStatus, heldCount, statuses) = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<sessions.connectionsPerServer {
                    group.addTask { try await http.send(request).status }
                }
                try await fixture.proxy.awaitPending(.holdsNamed("writes"), .exactly(sessions.connectionsPerServer))
                try #require(sessions.peakConcurrentWrites == 0, "The proxy has held every client write slot")
                let probe = try await http.send(RawAdminRequest(method: .post, path: next, body: [:]))
                let heldCount = try await fixture.proxy.pending().holds.count
                try await fixture.proxy.release(name: "writes")
                let statuses = try await group.reduce(into: [Int]()) { $0.append($1) }
                return (probe.status, heldCount, statuses)
            }

            // Assert
            #expect(probeStatus == 200)
            #expect(heldCount == sessions.connectionsPerServer)
            #expect(statuses == Array(repeating: 200, count: sessions.connectionsPerServer))
            #expect(fixture.upstreamRequests(for: next).count == 1)
        }
    }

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
    /// Fresh POST sessions share one limit even when their client shapes differ. The server joins the creator to
    /// exactly the rooms returned by the burst. Each creation event carries a distinct value because room v12 hashes
    /// that event into the room ID and writes the room name in a later event.
    @Test func roomCreationBurstSharesOneWriteLimit() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant(ServerConfiguration(serverName: "room-burst.test"))
        let creator = try await tenant.registerUser(prefix: "creator")
        let sessions = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 4) { .zero }
        let count = 32

        // Act
        let created = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<count {
                group.addTask {
                    let http = HarnessHTTP(
                        baseURL: tenant.serverURL, timeout: .seconds(10), userAgent: "room-burst-\(index)", sessions: sessions)
                    let path = "/_matrix/client/v3/createRoom"
                    let name = tenant.name("room-\(index)")
                    let request = RawAdminRequest(
                        method: .post, path: path, body: ["name": .string(name), "creation_content": ["app.fabric.test.room": .string(name)]])
                    return try await http.send(request, bearer: creator.accessToken)
                        .requiring(status: 200..<300, path: path).document().root.decode(String.self, at: "room_id")
                }
            }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }

        let peak = sessions.peakConcurrentWrites
        let joined = try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms"), as: creator)
            .document().root.decode([String].self, at: "joined_rooms")

        // Assert
        #expect(peak == 4)
        #expect(sessions.requestsSent == count)
        #expect(sessions.connectionsOpened == count)
        #expect(created.count == count)
        #expect(Set(joined) == created)
    }

    /// Every request but a `GET` opens a connection of its own, one after the other on one client: ten each of `POST`,
    /// `PUT` and `DELETE` open thirty, and ten reads after them one to three (one, unless the system opened another for
    /// a read sent before the last connection went back to its pool; never ten).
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
            #expect((1...3).contains(sessions.connectionsOpened - afterTheWrites), "\(sessions.connectionsOpened - afterTheWrites) connections for 10 reads")
            #expect(sessions.requestsSent == 40)
        }
    }
}

extension HarnessSessionsTests {
    /// A request on a connection of its own asks tuwunel to close it after the answer, and tuwunel agrees: fifty `POST`s,
    /// one after the other, are each answered with `Connection: close`. That the server then closes first and holds the
    /// TIME_WAIT is measured, not asked here: right after the writes the client's connections have not closed yet, so a
    /// count of waiting ports then is the same with the header or without it (2026-11-18).
    @Test func writesAskTuwunelToCloseTheirConnections() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "sessions"), using: await HarnessPool(capacity: 1, environment: .current).acquire()) {
            instance in
            // Arrange
            let server = instance.baseURL

            // Act
            let writes = try await Self.fiftyWrites(to: server)

            // Assert
            #expect(writes == ["close"], "\(writes) from \(server)")
        }
    }

    /// The same against Synapse, since the capability suites run on both servers: each answer says `Connection: close`.
    @Test func writesAskSynapseToCloseTheirConnections() async throws {
        // Arrange
        let instance = try await SynapseInstance.start(using: await HarnessPool(capacity: 1, environment: .current).acquire())

        // Act
        let outcome: Result<Set<String>, any Error>
        do {
            outcome = .success(try await Self.fiftyWrites(to: instance.baseURL))
        } catch {
            outcome = .failure(error)
        }
        await instance.stop()
        let writes = try outcome.get()

        // Assert
        #expect(writes == ["close"], "\(writes) from \(instance.baseURL)")
    }

    /// The `Connection` headers of the answers to fifty `POST`s to the server at `baseURL`, one after the other ("no
    /// Connection header" for an answer without one).
    static func fiftyWrites(to baseURL: URL) async throws -> Set<String> {
        let http = HarnessHTTP(baseURL: baseURL, sessions: HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero })
        let register = RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", body: [:])
        var answered: Set<String> = []
        for _ in 0..<50 {
            answered.insert(try await http.send(register).headers["connection"] ?? "no Connection header")
        }
        return answered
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
