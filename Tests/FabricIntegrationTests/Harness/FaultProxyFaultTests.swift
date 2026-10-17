import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Tests of the proxy's faults: what a client sees and what the server saw.
struct FaultProxyFaultTests {
    /// The versions endpoint, which needs no account and answers a small JSON body.
    private static let versions = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

    /// A black-holed request is counted, held, and neither answered nor reset.
    @Test func blackHoleSwallowsTheRequestWithoutAnAnswerOrReset() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .blackHole)
            let finished = Flag()

            // Act
            async let swallowed: Void = {
                _ = try? await fixture.viaProxy.send(Self.versions)
                finished.raise()
            }()
            try await eventually("the proxy to swallow the request") { try await fixture.proxy.pending().blackHoles == 1 }
            try await Task.sleep(for: .milliseconds(500))
            let pending = try await fixture.proxy.pending()
            let finishedAfterHalfASecond = finished.isRaised
            await fixture.proxy.stop()
            await swallowed

            // Assert
            #expect(pending.blackHoles == 1)
            #expect(pending.inFlight == 1)
            #expect(finishedAfterHalfASecond == false)
        }
    }

    /// A replaced answer carries the made-up status, body and headers, and with `never` the server is not asked.
    @Test func replacedAnswerIsHtmlRateLimitAndTheServerNeverSeesTheRequest() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let page = ReplacementResponse(
                status: 429, body: .text("<html>slow down</html>"), contentType: "text/html", headers: ["Retry-After": "7"])
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .replace(page, forward: .never), times: 1)

            // Act
            let limited = try await fixture.viaProxy.send(Self.versions)
            let normal = try await fixture.viaProxy.send(Self.versions)
            let log = try await fixture.proxy.log()

            // Assert
            #expect(limited.status == 429)
            #expect(limited.text == "<html>slow down</html>")
            #expect(limited.headers["retry-after"] == "7")
            #expect(limited.headers["content-type"]?.hasPrefix("text/html") == true)
            #expect(normal.status == 200)
            #expect(log.map(\.faults) == [["replace"], []])
        }
    }

    /// A response dropped after forwarding leaves the client with an error while the server did the work: the
    /// event exists, which is the "outcome unknown" case.
    @Test func droppedResponseAfterForwardingLeavesTheEventOnTheServer() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "dropped")
            let transaction = "txn-dropped"
            let send = RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(transaction)",
                body: ["msgtype": "m.text", "body": "did it arrive"])
            try await fixture.proxy.addRule(ProxyMatch(method: .put, path: "/send/"), .dropAfterForward, times: 1)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(send, bearer: fixture.alice.accessToken)
            }
            let retried = try await fixture.viaProxy.send(send, bearer: fixture.alice.accessToken)
            let sync = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            let arrived = try SyncInspection(response: sync).events(of: room, withBody: "did it arrive")
            #expect(retried.status == 200)
            #expect(arrived.count == 1)
            #expect(try retried.document().root.decode(String.self, at: "event_id") == arrived.first?.eventID)
        }
    }

    /// JSON rewrites flip `limited`, delete ages and move timestamps, in the body the client receives.
    @Test func rewriteRulesFlipLimitedStripAgeAndShiftTimestamps() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "rewritten")
            try await fixture.send("rewrite me", to: room)
            let baseline = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            try await fixture.proxy.addRule(
                .exactPath("/_matrix/client/v3/sync"),
                .rewrite([
                    .flip(path: "rooms/join/*/timeline/limited"),
                    .delete(path: "rooms/join/*/timeline/events/*/unsigned/age"),
                    .add(path: "rooms/join/*/timeline/events/*/origin_server_ts", amount: 5000),
                ]))

            // Act
            let rewritten = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            let before = try #require(try SyncInspection(response: baseline).events(of: room, withBody: "rewrite me").first)
            let after = try #require(try SyncInspection(response: rewritten).events(of: room, withBody: "rewrite me").first)
            let limitedBefore = try baseline.document().root.member("rooms").member("join").member(JSONKey(room))
                .member("timeline").decodeIfPresent(Bool.self, at: "limited")
            let limitedAfter = try rewritten.document().root.member("rooms").member("join").member(JSONKey(room))
                .member("timeline").decodeIfPresent(Bool.self, at: "limited")
            #expect(before.age != nil)
            #expect(after.age == nil)
            #expect(after.originServerTimestamp == before.originServerTimestamp + 5000)
            #expect(limitedBefore != nil)
            #expect(limitedAfter == limitedBefore.map { !$0 })
        }
    }

    /// An append that creates its array adds the section a response left out to a room the response carries, and
    /// makes up no room it does not carry; a plain append to the missing section adds nothing.
    @Test func creatingAppendAddsAMissingSectionOnlyToACarriedRoom() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "created section")
            try await fixture.send("carried", to: room)
            let absent = "!absent:fabric.test"
            let member: JSONValue = ["type": "m.room.member", "state_key": "@made-up:fabric.test", "content": ["membership": "join"]]
            try await fixture.proxy.addRule(
                .exactPath("/_matrix/client/v3/sync"),
                .rewrite([
                    .delete(path: "rooms/join/\(room)/state"),
                    .append(path: "rooms/join/\(room)/ephemeral_made_up/events", values: [member]),
                    .appendCreating(path: "rooms/join/\(room)/state/events", values: [member]),
                    .appendCreating(path: "rooms/join/\(absent)/state/events", values: [member]),
                ]))

            // Act
            let rewritten = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            let joined = try rewritten.document().root.member("rooms").member("join")
            let state = try joined.member(JSONKey(room)).member("state").member("events").elements()
            #expect(state.count == 1)
            #expect(try state.first?.decode(String.self, at: "state_key") == "@made-up:fabric.test")
            #expect(joined[JSONKey(absent)] == nil)
            #expect(try joined.member(JSONKey(room))[JSONKey("ephemeral_made_up")] == nil)
        }
    }

    /// A held response waits for the release call, and only for the named hold.
    @Test func heldResponseIsReleasedByNameAndNotBefore() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .hold(name: "keys", until: .release), times: 1)
            let answered = Flag()

            // Act
            async let response: RawJSONResponse = {
                let response = try await fixture.viaProxy.send(Self.versions)
                answered.raise()
                return response
            }()
            try await eventually("the response to be held") { try await fixture.proxy.pending().holds == ["keys"] }
            try await Task.sleep(for: .milliseconds(300))
            let answeredWhileHeld = answered.isRaised
            let releasedOther = try await fixture.proxy.release(name: "other")
            let releasedNamed = try await fixture.proxy.release(name: "keys")
            let released = try await response

            // Assert
            #expect(answeredWhileHeld == false)
            #expect(releasedOther == 0)
            #expect(releasedNamed == 1)
            #expect(released.status == 200)
        }
    }

    /// A response held until the server stores something is released by the server's own state: the room topic
    /// answers 404 until set, and the held request completes soon after the topic is set.
    @Test func responseHeldUntilServerStateExistsIsReleasedWhenItAppears() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "held until topic")
            let topicPath = "/_matrix/client/v3/rooms/\(room)/state/m.room.topic"
            try await fixture.proxy.addRule(
                .exactPath(Self.versions.path),
                .hold(name: "topic", until: .serverAnswers(path: topicPath, token: fixture.alice.accessToken)), times: 1)
            let answered = Flag()

            // Act
            async let response: RawJSONResponse = {
                let response = try await fixture.viaProxy.send(Self.versions)
                answered.raise()
                return response
            }()
            try await eventually("the response to be held") { try await fixture.proxy.pending().holds == ["topic"] }
            try await Task.sleep(for: .milliseconds(400))
            let answeredBeforeTopic = answered.isRaised
            _ = try await fixture.direct.send(
                RawAdminRequest(method: .put, path: topicPath, body: ["topic": "now"]), bearer: fixture.alice.accessToken
            ).requiring(status: 200..<300, path: "set topic")
            let released = try await response

            // Assert
            #expect(answeredBeforeTopic == false)
            #expect(released.status == 200)
        }
    }

    /// A body cut after 20 bytes reaches the client as a failed transfer, not as a short success.
    @Test func truncatedBodyFailsTheTransferInsteadOfEndingShort() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .truncate(atByte: 20), times: 1)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(Self.versions)
            }
            let intact = try await fixture.viaProxy.send(Self.versions)

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(intact.status == 200)
        }
    }

    /// Throttling to 1,000 bytes per second stretches a body of a few hundred bytes over at least 400 ms and
    /// still delivers it whole.
    @Test func throttledBodyArrivesWholeButSlowly() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let clock = ContinuousClock()
            let whole = try await fixture.direct.send(Self.versions)
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .throttle(bytesPerSecond: 1000), times: 1)

            // Act
            let begin = clock.now
            let slow = try await fixture.viaProxy.send(Self.versions)
            let elapsed = clock.now - begin

            // Assert
            #expect(whole.body.count > 400, "the versions body is \(whole.body.count) bytes")
            #expect(slow.body == whole.body)
            #expect(elapsed >= .milliseconds(400), "took \(elapsed)")
        }
    }

    /// A duplicated answer is the previous body again: the new message is missing though the request was served.
    @Test func duplicatedAnswerRepeatsThePreviousBodyOfThePath() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "duplicated")
            try await fixture.send("first", to: room)
            let first = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            try await fixture.send("second", to: room)
            try await fixture.proxy.addRule(.exactPath("/_matrix/client/v3/sync"), .duplicate, times: 1)

            // Act
            let repeated = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            let fresh = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            #expect(repeated.body == first.body)
            #expect(try SyncInspection(response: repeated).events(of: room, withBody: "second").isEmpty)
            #expect(try SyncInspection(response: fresh).events(of: room, withBody: "second").count == 1)
        }
    }

    /// Refusing closes the listening socket, so a new connection fails; accepting opens it again on the same port.
    @Test func refusedConnectionsFailUntilTheProxyAcceptsAgain() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.refuse()

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(Self.versions)
            }
            try await fixture.proxy.accept()
            let answered = try await fixture.viaProxy.send(Self.versions)

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(answered.status == 200)
        }
    }

    /// A rule with `times: 1` affects one request; the log names the faults that applied to each request.
    @Test func requestLogRecordsStatusBytesAndAppliedFaults() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let page = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN"]))
            try await fixture.proxy.addRule(.exactPath(Self.versions.path), .replace(page, forward: .never), times: 1)

            // Act
            let first = try await fixture.viaProxy.send(Self.versions)
            let second = try await fixture.viaProxy.send(Self.versions)
            let log = try await fixture.proxy.log()
            let newer = try await fixture.proxy.log(since: 1)

            // Assert
            #expect(first.status == 503)
            #expect(second.status == 200)
            #expect(log.map(\.status) == [503, 200])
            #expect(log.map(\.faults) == [["replace"], []])
            #expect(log.map(\.bytesOut) == [first.body.count, second.body.count])
            #expect(newer.map(\.index) == [1])
        }
    }

    /// A forwarded path reaches the named address with its query: the registration-token check behind `/relay`
    /// answers by the token the query carries, and the log keeps the path the client asked for.
    @Test func forwardedPathReachesTheNamedAddressWithItsQuery() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let configuration = try String(contentsOf: fixture.instance.directory.appending(path: "tuwunel.toml"), encoding: .utf8)
            let token = String(try #require(configuration.firstMatch(of: /registration_token = "([^"]+)"/)).output.1)
            let validity = fixture.instance.baseURL.appending(path: "/_matrix/client/v1/register/m.login.registration_token/validity")
            try await fixture.proxy.addRule(.exactPath("/relay"), .forward(to: validity))

            // Act
            let known = try await fixture.viaProxy.send(RawAdminRequest(method: .get, path: "/relay", query: ["token": token]))
            let unknown = try await fixture.viaProxy.send(RawAdminRequest(method: .get, path: "/relay", query: ["token": "not-a-token"]))
            let log = try await fixture.proxy.log()

            // Assert
            #expect(known.status == 200)
            #expect(try known.document().root.decode(Bool.self, at: "valid") == true)
            #expect(try unknown.document().root.decode(Bool.self, at: "valid") == false)
            #expect(log.map(\.path) == ["/relay", "/relay"])
            #expect(log.map(\.faults) == [["forward"], ["forward"]])
        }
    }

    /// A redirect from upstream passes through as it came, `Location` and `Set-Cookie` included, even to a custom
    /// scheme: the client follows it, never the proxy (a browser behind the proxy must keep the cookie and be sent
    /// to the app's callback).
    @Test func upstreamRedirectPassesThroughUnfollowed() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let redirecting = try await FaultProxy.start(upstream: fixture.instance.baseURL)
            let callback = "app.fabric.mac:/sso/callback?loginToken=token-1"
            let answer = ReplacementResponse(
                status: 302, body: .text(""), contentType: "text/plain", headers: ["Location": callback, "Set-Cookie": "grant=1; Path=/"])
            try await redirecting.addRule(.exactPath("/hop"), .replace(answer, forward: .never))
            try await fixture.proxy.addRule(.exactPath("/hop"), .forward(to: redirecting.url.appending(path: "/hop")))

            // Act
            let response = await Self.unfollowed(fixture.proxy.url.appending(path: "/hop"))
            await redirecting.stop()

            // Assert
            #expect(response?.statusCode == 302)
            #expect(response?.value(forHTTPHeaderField: "Location") == callback)
            #expect(response?.value(forHTTPHeaderField: "Set-Cookie") == "grant=1; Path=/")
        }
    }

    /// The answer to a `GET` of `url` as it came, without following a redirect; `nil` when the request failed.
    private static func unfollowed(_ url: URL) async -> HTTPURLResponse? {
        let session = URLSession(configuration: .ephemeral, delegate: RedirectRefusingDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return (try? await session.data(from: url))?.1 as? HTTPURLResponse
    }

    /// A rule whose path pattern does not compile is refused by the proxy with its own error.
    @Test func proxyRefusesAnInvalidPathPatternWithItsOwnError() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let match = ProxyMatch(path: "(unclosed")

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.proxy.addRule(match, .blackHole)
            }

            // Assert
            guard case .counterpart(let counterpart) = failure else {
                Issue.record("expected a counterpart failure, got \(String(describing: failure))")
                return
            }
            #expect(counterpart.kind == .ruleError)
        }
    }
}

/// Hands every redirect answer back instead of following it.
private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    /// Refuses the redirect.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
