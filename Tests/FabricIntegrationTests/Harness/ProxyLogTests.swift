import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Tests of the proxy's request log while requests are in flight: an entry the proxy has not answered yet reads
/// without a status, and `finishedLog` waits for the entries it picks.
struct ProxyLogTests {
    /// The versions endpoint, which needs no account and answers a small JSON body.
    private static let versions = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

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
            try await eventually("the response to be held") { try await fixture.proxy.pending().holds == ["log"] }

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
    /// `POST`, which URLSession never resends on its own after a lost connection.
    @Test func droppedAnswerIsLoggedFinishedWithoutStatus() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let login = RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: ["type": "m.login.dummy"])
            try await fixture.proxy.addRule(.exactPath(login.path, method: .post), .dropAfterForward, times: 1)
            _ = try? await fixture.viaProxy.send(login)

            // Act
            let finished = try await fixture.proxy.finishedLog()

            // Assert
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
            try await eventually("the proxy to swallow the request") { try await fixture.proxy.pending().blackHoles == 1 }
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
    /// test can tell whose credentials reached the server.
    @Test func logNamesTheAccessTokenEachRequestCarried() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
            let queried = RawAdminRequest(method: .get, path: whoami.path, query: ["access_token": fixture.alice.accessToken])
            _ = try await fixture.viaProxy.send(whoami, bearer: fixture.alice.accessToken).requiring(status: 200..<300, path: "whoami")
            _ = try await fixture.viaProxy.send(queried).requiring(status: 200..<300, path: "whoami by query")
            _ = try await fixture.viaProxy.send(Self.versions)

            // Act
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            #expect(finished.map(\.accessToken) == [fixture.alice.accessToken, fixture.alice.accessToken, nil])
            #expect(finished.allSatisfy { $0.query["access_token"] == nil })
        }
    }
}
