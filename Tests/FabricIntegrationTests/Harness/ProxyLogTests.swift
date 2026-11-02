import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Tests of the proxy's request log while requests are in flight (ES 1.13.3), on a `CannedUpstream`: an entry the
/// proxy has not answered yet reads without a status, and `finishedLog` waits for the entries it picks. Every wait is
/// an answer of the proxy (`await_pending`, `await_finished`) or of the client.
struct ProxyLogTests {
    /// The versions endpoint, which needs no account and answers a small JSON body.
    private static let versions = ProxyFixture.versions

    /// Once the log has dropped its oldest entries, the mark taken before a request selects that request alone. The
    /// number of entries the log holds stops at its limit while indices go on, so a mark taken from that count (what
    /// the long crash soaks once used) also selected requests made before it.
    @Test func markAfterTheLogDropsItsOldestEntriesSelectsOnlyLaterRequests() async throws {
        try await ProxyFixture.with(logLimit: 2) { fixture in
            // Arrange
            for _ in 0..<3 {
                _ = try await fixture.viaProxy.send(Self.versions)
            }
            let held = try await fixture.proxy.finishedLog()

            // Act
            let mark = try await fixture.proxy.logMark()
            _ = try await fixture.viaProxy.send(Self.versions)
            let later = try await fixture.proxy.finishedLog(since: mark)

            // Assert
            #expect(held.map(\.index) == [1, 2])
            #expect(mark == 3)
            #expect(later.map(\.index) == [3])
        }
    }

    /// A held request is logged in flight and without a status; once released it is finished with the status the
    /// client received.
    @Test func heldRequestIsLoggedInFlightWithoutStatusUntilReleased() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .hold(name: "log", until: .release), times: 1)
            async let response = fixture.viaProxy.send(Self.versions)
            try await fixture.proxy.awaitPending(.holdsNamed("log"), .exactly(1))

            // Act
            let whileHeld = try await fixture.proxy.log()
            try await fixture.proxy.release(name: "log")
            let answered = try await response
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            #expect(whileHeld.map(\.status) == [nil])
            #expect(whileHeld.map(\.progress) == [.inFlight])
            #expect(answered.status == 200)
            #expect(finished.map(\.status) == [200])
            #expect(finished.map(\.progress) == [.finished])
        }
    }

    /// A request whose answer the proxy dropped after forwarding is finished without a status. The request is a
    /// `POST`, which URLSession never resends on its own after a lost connection: the upstream got it exactly once.
    @Test func droppedAnswerIsLoggedFinishedWithoutStatus() async throws {
        let loginPath = "/_matrix/client/v3/login"
        let route = CannedRoute(method: .post, path: loginPath, response: .json(["errcode": "M_UNKNOWN", "error": "no"], status: 400))
        try await ProxyFixture.with(routes: [route]) { fixture in
            // Arrange
            let login = RawAdminRequest(method: .post, path: loginPath, body: ["type": "m.login.dummy"])
            try await fixture.proxy.addRule(.exactPath(login.path, method: .post), .dropAfterForward, times: 1)
            let failure = await #expect(throws: HarnessFailure.self) { try await fixture.viaProxy.send(login) }

            // Act
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(fixture.upstreamRequests(for: loginPath).map(\.method) == ["POST"])
            #expect(finished.map(\.status) == [nil])
            #expect(finished.map(\.progress) == [.finished])
            #expect(finished.map(\.faults) == [["drop_after_forward"]])
        }
    }

    /// `finishedLog` returns the answered request it picks while a black-holed request it does not pick stays in
    /// flight.
    @Test func finishedLogWaitsOnlyForTheEntriesItPicks() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let swallowed = RawAdminRequest(method: .get, path: "/_matrix/client/v3/capabilities")
            try await fixture.proxy.addRule(.exactPath(swallowed.path), .blackHole)
            async let hole: Void = { _ = try? await fixture.viaProxy.send(swallowed) }()
            try await fixture.proxy.awaitPending(.blackHoles, .exactly(1))
            let answered = try await fixture.viaProxy.send(Self.versions)

            // Act
            let picked = try await fixture.proxy.finishedLog { $0.path == Self.versions.path }
            let all = try await fixture.proxy.log()
            await fixture.proxy.stop()
            await hole

            // Assert
            #expect(answered.status == 200)
            #expect(picked.map(\.status) == [200])
            #expect(all.map(\.path) == [swallowed.path, Self.versions.path])
            #expect(all.map(\.progress) == [.inFlight, .finished])
        }
    }

    /// The log names the access token each request carried, from the `Authorization` header or from the
    /// `access_token` query parameter (which the logged query leaves out), and none for a request without one, so a
    /// test can tell whose credentials reached the server; the upstream received the token both ways, so the proxy
    /// forwards what it leaves out of its log.
    @Test func logNamesTheAccessTokenEachRequestCarried() async throws {
        let whoamiPath = "/_matrix/client/v3/account/whoami"
        let route = CannedRoute(method: .get, path: whoamiPath, response: .json(["user_id": "@alice:fabric.test"]))
        try await ProxyFixture.with(routes: [route]) { fixture in
            // Arrange
            let token = "syt_logged_token"
            let whoami = RawAdminRequest(method: .get, path: whoamiPath)
            let queried = RawAdminRequest(method: .get, path: whoami.path, query: ["access_token": token])
            _ = try await fixture.viaProxy.send(whoami, bearer: token).requiring(status: 200..<300, path: "whoami")
            _ = try await fixture.viaProxy.send(queried).requiring(status: 200..<300, path: "whoami by query")
            _ = try await fixture.viaProxy.send(Self.versions)

            // Act
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            let received = fixture.upstreamRequests(for: whoamiPath)
            #expect(finished.map(\.accessToken) == [token, token, nil])
            #expect(finished.allSatisfy { $0.query["access_token"] == nil })
            #expect(received.map { $0.headers["authorization"] } == ["Bearer \(token)", nil])
            #expect(received.map { $0.query["access_token"] } == [nil, token])
        }
    }
}
