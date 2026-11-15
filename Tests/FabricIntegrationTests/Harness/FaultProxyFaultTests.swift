import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Tests of the proxy's faults (ES 1.13.3): what a client sees and what the server saw. The server is a
/// `CannedUpstream` whose request log is the server's view, and every wait is an answer of the proxy (`await_pending`,
/// `await_parked`, `await_finished`) or of the client, never a sleep: what the proxy has not answered yet is read from
/// its own state on the virtual clock.
@Suite(.scratchDirectory) struct FaultProxyFaultTests {
    /// A replaced answer carries the made-up status, body and headers, and with `never` the server is not asked: the
    /// upstream received only the second request.
    @Test func replacedAnswerIsHtmlRateLimitAndTheServerNeverSeesTheRequest() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let page = ReplacementResponse(
                status: 429, body: .text("<html>slow down</html>"), contentType: "text/html", headers: ["Retry-After": "7"])
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.versionsPath), .replace(page, forward: .never), times: 1)

            // Act
            let limited = try await fixture.viaProxy.send(ProxyFixture.versions)
            let normal = try await fixture.viaProxy.send(ProxyFixture.versions)
            let log = try await fixture.proxy.log()

            // Assert
            #expect(limited.status == 429)
            #expect(limited.text == "<html>slow down</html>")
            #expect(limited.headers["retry-after"] == "7")
            #expect(limited.headers["content-type"]?.hasPrefix("text/html") == true)
            #expect(normal.status == 200)
            #expect(log.map(\.faults) == [["replace"], []])
            #expect(fixture.upstreamRequests(for: ProxyFixture.versionsPath).count == 1)
        }
    }

    /// A response dropped after forwarding leaves the client with an error while the server did the work (the
    /// "outcome unknown" case): the upstream received the send once with its body, and the retry reaches it again and
    /// answers the event ID.
    @Test func droppedResponseAfterForwardingLeavesTheEventOnTheServer() async throws {
        let path = "/_matrix/client/v3/rooms/!dropped:fabric.test/send/m.room.message/txn-dropped"
        let route = CannedRoute(method: .put, path: path, response: .json(["event_id": "$sent"]))
        try await ProxyFixture.with(routes: [route]) { fixture in
            // Arrange
            let content: JSONValue = ["msgtype": "m.text", "body": "did it arrive"]
            let send = RawAdminRequest(method: .put, path: path, body: content)
            try await fixture.proxy.addRule(ProxyMatch(method: .put, path: "/send/"), .dropAfterForward, times: 1)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(send, bearer: "token-dropped")
            }
            let receivedBeforeRetry = fixture.upstreamRequests(for: path)
            let retried = try await fixture.viaProxy.send(send, bearer: "token-dropped")

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(receivedBeforeRetry.map(\.method) == ["PUT"])
            #expect(receivedBeforeRetry.map(\.body) == [content.encoded()])
            #expect(retried.status == 200)
            #expect(try retried.document().root.decode(String.self, at: "event_id") == "$sent")
            #expect(fixture.upstreamRequests(for: path).count == 2)
        }
    }

    /// JSON rewrites flip `limited`, delete ages and move timestamps in the body the client receives: exactly the
    /// upstream's values changed by the rules.
    @Test func rewriteRulesFlipLimitedStripAgeAndShiftTimestamps() async throws {
        let room = "!rewritten:fabric.test"
        let sync = ProxyFixture.syncBody(
            room: room, timeline: [ProxyFixture.message(id: "$rewrite", body: "rewrite me", timestamp: 1000, age: 1234)], limited: false)
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let baseline = try await fixture.direct.send(ProxyFixture.syncRequest())
            try await fixture.proxy.addRule(
                .exactPath(ProxyFixture.syncPath),
                .rewrite([
                    .flip(path: "rooms/join/*/timeline/limited"),
                    .delete(path: "rooms/join/*/timeline/events/*/unsigned/age"),
                    .add(path: "rooms/join/*/timeline/events/*/origin_server_ts", amount: 5000),
                ]))

            // Act
            let rewritten = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let before = try #require(try SyncInspection(response: baseline).events(of: room, withBody: "rewrite me").first)
            let after = try #require(try SyncInspection(response: rewritten).events(of: room, withBody: "rewrite me").first)
            let timeline = try rewritten.document().root.member("rooms").member("join").member(JSONKey(room)).member("timeline")
            #expect(before == ObservedEvent(eventID: "$rewrite", age: 1234, originServerTimestamp: 1000))
            #expect(after == ObservedEvent(eventID: "$rewrite", age: nil, originServerTimestamp: 6000))
            #expect(try timeline.decode(Bool.self, at: "limited") == true)
        }
    }

    /// The `keysFirst` rewrite moves the named top-level keys of a `/sync` body to its front, in the order named, and
    /// keeps the others in the server's order, so a catch-up can be delivered with `rooms` ahead of `to_device` and
    /// `account_data` (BB-A22); the server's own answer keeps its order. Replaces the system suite's
    /// `ProxyOracleSystemTests/keysFirstRewriteMovesTheNamedSectionsToTheFrontOfASyncBody`, which read tuwunel's body
    /// with `curl`.
    @Test func keysFirstRewriteMovesTheNamedKeysAheadOfTheOthersInTheirOrder() async throws {
        let sync: JSONValue = [
            "next_batch": "s1", "account_data": ["events": []], "to_device": ["events": []], "device_lists": ["changed": []],
            "rooms": ["join": [:]],
        ]
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let plain = try await fixture.direct.send(ProxyFixture.syncRequest()).document().root.members().map(\.key.rawValue)
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.syncPath), .rewrite([.keysFirst(["rooms", "device_lists"])]), times: 1)

            // Act
            let rewritten = try await fixture.viaProxy.send(ProxyFixture.syncRequest()).document().root.members().map(\.key.rawValue)
            let after = try await fixture.viaProxy.send(ProxyFixture.syncRequest()).document().root.members().map(\.key.rawValue)

            // Assert
            #expect(plain == ["next_batch", "account_data", "to_device", "device_lists", "rooms"])
            #expect(rewritten == ["rooms", "device_lists", "next_batch", "account_data", "to_device"])
            #expect(after == plain)
        }
    }

    /// An append that creates its array adds the section a response left out to a room the response carries, and
    /// makes up no room it does not carry; a plain append to the missing section adds nothing.
    @Test func creatingAppendAddsAMissingSectionOnlyToACarriedRoom() async throws {
        let room = "!carried:fabric.test"
        let sync = ProxyFixture.syncBody(
            room: room, state: [ProxyFixture.member("@alice:fabric.test", id: "$member", timestamp: 900)],
            timeline: [ProxyFixture.message(id: "$carried", body: "carried", timestamp: 1000)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let absent = "!absent:fabric.test"
            let member: JSONValue = ["type": "m.room.member", "state_key": "@made-up:fabric.test", "content": ["membership": "join"]]
            try await fixture.proxy.addRule(
                .exactPath(ProxyFixture.syncPath),
                .rewrite([
                    .delete(path: "rooms/join/\(room)/state"),
                    .append(path: "rooms/join/\(room)/ephemeral_made_up/events", values: [member]),
                    .appendCreating(path: "rooms/join/\(room)/state/events", values: [member]),
                    .appendCreating(path: "rooms/join/\(absent)/state/events", values: [member]),
                ]))

            // Act
            let rewritten = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let joined = try rewritten.document().root.member("rooms").member("join")
            let state = try joined.member(JSONKey(room)).member("state").member("events").elements()
            #expect(state.count == 1)
            #expect(try state.first?.decode(String.self, at: "state_key") == "@made-up:fabric.test")
            #expect(try joined.members().map(\.key.rawValue) == [room])
            #expect(try joined.member(JSONKey(room))[JSONKey("ephemeral_made_up")] == nil)
        }
    }

    /// A body cut after 20 bytes reaches the client as a failed transfer, not as a short success; the log counts the
    /// 20 bytes the proxy wrote, and the next request is answered whole.
    @Test func truncatedBodyFailsTheTransferInsteadOfEndingShort() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.versionsPath), .truncate(atByte: 20), times: 1)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(ProxyFixture.versions)
            }
            let intact = try await fixture.viaProxy.send(ProxyFixture.versions)
            let log = try await fixture.proxy.finishedLog()

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(intact.status == 200)
            #expect(intact.body == Data(ProxyFixture.versionsBody.encoded()))
            #expect(log.map(\.bytesOut) == [20, intact.body.count])
        }
    }

    /// A body throttled to 1,000 bytes a second is written 100 bytes per 100 ms of the listener's clock: each advance
    /// of 100 ms releases exactly one more step, the entry stays unfinished until the last step's interval passed, and
    /// the client then holds the upstream's body byte for byte.
    @Test func throttledBodyArrivesWholeButSlowly() async throws {
        let body = (0..<450).map { UInt8(ascii: "a") + UInt8($0 % 26) }
        let route = CannedRoute(method: .get, path: "/media", response: CannedResponse(status: 200, body: body))
        try await ProxyFixture.with(routes: [route]) { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath("/media"), .throttle(bytesPerSecond: 1000), times: 1)
            async let slow = fixture.viaProxy.send(RawAdminRequest(method: .get, path: "/media"))
            let started = try await fixture.proxy.awaitParked(.exactly(1))
            var written = [try await fixture.proxy.log().map(\.bytesOut)]
            var progress = [try await fixture.proxy.log().map(\.progress)]

            // Act
            for _ in 0..<4 {
                try await fixture.proxy.advanceClock(by: .milliseconds(100))
                _ = try await fixture.proxy.awaitParked(.everyOpenRequest)
                let log = try await fixture.proxy.log()
                written.append(log.map(\.bytesOut))
                progress.append(log.map(\.progress))
            }
            try await fixture.proxy.advanceClock(by: .milliseconds(100))
            let whole = try await slow
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            #expect(started.waitingMilliseconds == [100])
            #expect(written == [[100], [200], [300], [400], [450]])
            #expect(progress == Array(repeating: [.inFlight], count: 5))
            #expect(whole.body == Data(body))
            #expect(finished.map(\.progress) == [.finished])
        }
    }

    /// A duplicated answer is the previous body of the path again, though the request was forwarded; the request after
    /// it gets the upstream's new answer.
    @Test func duplicatedAnswerRepeatsThePreviousBodyOfThePath() async throws {
        let first = ProxyFixture.syncBody(room: "!r:fabric.test", timeline: [ProxyFixture.message(id: "$first", body: "first", timestamp: 1)])
        let second = ProxyFixture.syncBody(room: "!r:fabric.test", timeline: [ProxyFixture.message(id: "$second", body: "second", timestamp: 2)])
        let routes = [
            CannedRoute(method: .get, path: ProxyFixture.syncPath, query: ["since": "s1"], response: .json(first)),
            ProxyFixture.syncRoute(second),
        ]
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            let original = try await fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s1"))
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.syncPath), .duplicate, times: 1)

            // Act
            let repeated = try await fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s2"))
            let fresh = try await fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s2"))

            // Assert
            #expect(original.body == Data(first.encoded()))
            #expect(repeated.body == original.body)
            #expect(fresh.body == Data(second.encoded()))
            #expect(fixture.upstreamRequests(for: ProxyFixture.syncPath).map { $0.query["since"] } == ["s1", "s2", "s2"])
        }
    }

    /// Refusing closes the listening socket, so a new connection is refused before the request is sent, and keeps the
    /// port taken; accepting listens again on that port, which no other listener could take in between.
    @Test func refusedConnectionsFailUntilTheProxyAcceptsAgain() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.refuse()

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await HarnessHTTP(baseURL: fixture.proxy.url).send(ProxyFixture.versions)
            }
            try await fixture.proxy.accept()
            let answered = try await HarnessHTTP(baseURL: fixture.proxy.url).send(ProxyFixture.versions)
            let log = try await fixture.proxy.finishedLog()

            // Assert
            guard case .transport(let reason) = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(reason.contains("Code=-1004"), "a refused connection is URLError.cannotConnectToHost: \(reason)")
            #expect(answered.status == 200)
            #expect(log.map(\.status) == [200])
            #expect(fixture.upstreamRequests(for: ProxyFixture.versionsPath).count == 1)
        }
    }

    /// Refusing also closes the connection a client keeps alive: the client's next request is refused before it is
    /// written, so the server sees only the request made before the refusal.
    @Test func refusingClosesTheConnectionAClientKeepsAlive() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let before = try await fixture.viaProxy.send(ProxyFixture.versions)
            try await fixture.proxy.refuse()

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await fixture.viaProxy.send(ProxyFixture.versions)
            }
            try await fixture.proxy.accept()

            // Assert
            guard case .transport = failure else {
                Issue.record("expected a transport failure, got \(String(describing: failure))")
                return
            }
            #expect(before.status == 200)
            #expect(fixture.upstreamRequests(for: ProxyFixture.versionsPath).count == 1)
        }
    }

    /// A rule with `times: 1` affects one request; the log names the faults that applied to each request.
    @Test func requestLogRecordsStatusBytesAndAppliedFaults() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let page = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN"]))
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.versionsPath), .replace(page, forward: .never), times: 1)

            // Act
            let first = try await fixture.viaProxy.send(ProxyFixture.versions)
            let second = try await fixture.viaProxy.send(ProxyFixture.versions)
            let log = try await fixture.proxy.finishedLog()
            let newer = try await fixture.proxy.log(since: 1)

            // Assert
            #expect(first.status == 503)
            #expect(second.status == 200)
            #expect(log.map(\.status) == [503, 200])
            #expect(log.map(\.faults) == [["replace"], []])
            #expect(log.map(\.bytesOut) == [first.body.count, second.body.count])
            #expect(newer.map(\.index) == [1])
            #expect(fixture.upstreamRequests(for: ProxyFixture.versionsPath).count == 1)
        }
    }

    /// A forwarded path reaches the named address with its query: the token check behind `/relay` answers by the
    /// token the query carries, the upstream saw its own path with each query, and the log keeps the path the client
    /// asked for.
    @Test func forwardedPathReachesTheNamedAddressWithItsQuery() async throws {
        let routes = [
            CannedRoute(method: .get, path: "/target", query: ["token": "t"], response: .json(["valid": true])),
            CannedRoute(method: .get, path: "/target", response: .json(["valid": false])),
        ]
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath("/relay"), .forward(to: fixture.upstream.url.appending(path: "/target")))

            // Act
            let known = try await fixture.viaProxy.send(RawAdminRequest(method: .get, path: "/relay", query: ["token": "t"]))
            let unknown = try await fixture.viaProxy.send(RawAdminRequest(method: .get, path: "/relay", query: ["token": "not-a-token"]))
            let log = try await fixture.proxy.log()

            // Assert
            #expect(known.status == 200)
            #expect(try known.document().root.decode(Bool.self, at: "valid") == true)
            #expect(try unknown.document().root.decode(Bool.self, at: "valid") == false)
            #expect(fixture.upstreamRequests(for: "/target").map { $0.query["token"] } == ["t", "not-a-token"])
            #expect(fixture.upstreamRequests(for: "/relay").isEmpty)
            #expect(log.map(\.path) == ["/relay", "/relay"])
            #expect(log.map(\.faults) == [["forward"], ["forward"]])
        }
    }

    /// A redirect from upstream passes through as it came, `Location` and `Set-Cookie` included, even to a custom
    /// scheme: the client follows it, never the proxy (a browser behind the proxy must keep the cookie and be sent
    /// to the app's callback). The redirecting listener sits in front of an address nothing listens on, so the answer
    /// is its own.
    @Test func upstreamRedirectPassesThroughUnfollowed() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let redirecting = try await FaultProxy.start(upstream: try #require(URL(string: "http://127.0.0.1:1")), clock: .virtual)
            let callback = "\(Channel.tests.bundleIdentifier):/sso/callback?loginToken=token-1"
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

    /// A black-holed request is neither forwarded, answered nor reset: it stays open and parked with no deadline, so
    /// an hour of the listener's clock and a later request on another path change nothing, the upstream never sees it
    /// and its entry has no status and no byte. Only closing the listener ends it, and then without an answer. The
    /// client's wait is pending for as long as the request is swallowed, and over once closing ended it.
    @Test func blackHoledRequestStaysOpenAndParkedOnTheVirtualClock() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let url = fixture.proxy.url
            let authority = "127.0.0.1:\(url.port ?? 0)"
            try await fixture.proxy.addRule(.exactPath("/hole"), .blackHole)
            let hole = Task { await StrayRequest.send(path: "/hole", authority: authority, to: url) }
            let swallowed = try await fixture.proxy.awaitPending(.blackHoles, .exactly(1))

            // Act
            try await fixture.proxy.advanceClock(by: .seconds(3600))
            let barrier = try await fixture.viaProxy.send(ProxyFixture.versions)
            let afterAnHour = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let log = try await fixture.proxy.log()
            let waitsWhileSwallowed = LoopbackWaits.naming(port: url.port ?? 0)
            let cancelled = try await fixture.proxy.close()
            let outcome = await hole.value
            let waitsAfter = LoopbackWaits.naming(port: url.port ?? 0)

            // Assert
            #expect(swallowed.inFlight == 1)
            #expect(swallowed.parked == 1)
            #expect(swallowed.nextDeadline == nil)
            #expect(barrier.status == 200)
            #expect(afterAnHour.blackHoles == 1)
            #expect(afterAnHour.inFlight == 1)
            #expect(afterAnHour.waitingMilliseconds.isEmpty)
            let entry = try #require(log.first { $0.path == "/hole" })
            #expect(entry.status == nil)
            #expect(entry.progress == .inFlight)
            #expect(entry.bytesOut == 0)
            #expect(entry.faults == ["black_hole"])
            #expect(fixture.upstream.requests.map(\.path) == [ProxyFixture.versionsPath])
            #expect(cancelled == 1)
            #expect(outcome == .noAnswer)
            #expect(waitsWhileSwallowed == ["\(authority) to answer the stray GET /hole"])
            #expect(waitsAfter.isEmpty)
        }
    }

    /// A held answer waits for a release of its own name: releasing another name releases nothing and leaves it held
    /// and parked, its entry in flight without a status or a byte though the upstream already answered it; releasing
    /// its name answers the client with the upstream's answer.
    @Test func heldAnswerIsReleasedOnlyByItsOwnNameAfterTheServerAnswered() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.versionsPath), .hold(name: "keys", until: .release), times: 1)
            async let response = fixture.viaProxy.send(ProxyFixture.versions)
            let held = try await fixture.proxy.awaitPending(.holdsNamed("keys"), .exactly(1))

            // Act
            let releasedOther = try await fixture.proxy.release(name: "other")
            let stillHeld = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let whileHeld = try await fixture.proxy.log()
            let forwarded = fixture.upstreamRequests(for: ProxyFixture.versionsPath).count
            let releasedNamed = try await fixture.proxy.release(name: "keys")
            let answered = try await response
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            #expect(held.holds == ["keys"])
            #expect(releasedOther == 0)
            #expect(stillHeld.holds == ["keys"])
            #expect(stillHeld.inFlight == 1)
            #expect(whileHeld.map(\.status) == [nil])
            #expect(whileHeld.map(\.bytesOut) == [0])
            #expect(whileHeld.map(\.progress) == [.inFlight])
            #expect(forwarded == 1)
            #expect(releasedNamed == 1)
            #expect(answered.status == 200)
            #expect(answered.body == Data(ProxyFixture.versionsBody.encoded()))
            #expect(finished.map(\.progress) == [.finished])
        }
    }

    /// An answer held until the server has some state asks the server once and then once per 100 ms of the listener's
    /// clock, staying held while the server answers 404; once the state exists, the next interval's question finds it
    /// and the client gets its answer.
    @Test func answerHeldUntilTheServerHasTheStateAsksEachIntervalAndAnswersOnceItExists() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let statePath = "/_matrix/client/v3/rooms/!held:fabric.test/state/m.room.topic"
            try await fixture.proxy.addRule(
                .exactPath(ProxyFixture.versionsPath), .hold(name: "topic", until: .serverAnswers(path: statePath, token: "token-held")),
                times: 1)
            async let response = fixture.viaProxy.send(ProxyFixture.versions)
            _ = try await fixture.proxy.awaitPending(.waiting, .exactly(1))
            var probes = [fixture.upstreamRequests(for: statePath).count]

            // Act
            for _ in 0..<3 {
                try await fixture.proxy.advanceClock(by: .milliseconds(100))
                _ = try await fixture.proxy.awaitPending(.waiting, .exactly(1))
                probes.append(fixture.upstreamRequests(for: statePath).count)
            }
            let beforeTheState = try await fixture.proxy.log()
            fixture.upstream.add(CannedRoute(method: .get, path: statePath, response: .json(["topic": "now"])))
            try await fixture.proxy.advanceClock(by: .milliseconds(100))
            let answered = try await response
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)

            // Assert
            #expect(probes == [1, 2, 3, 4])
            #expect(beforeTheState.map(\.status) == [nil])
            #expect(beforeTheState.map(\.progress) == [.inFlight])
            #expect(answered.status == 200)
            #expect(fixture.upstreamRequests(for: statePath).count == 5)
            #expect(fixture.upstreamRequests(for: statePath).map { $0.headers["authorization"] } == Array(repeating: "Bearer token-held", count: 5))
            #expect(settled.inFlight == 0)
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
