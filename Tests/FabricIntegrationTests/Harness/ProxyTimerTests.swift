import FabricCore
import FabricJSON
import Foundation
import Testing

import FabricTestHarness

/// Self-tests of the server timers a proxy listener runs on its clock (ES 1.13.3): virtual long polls on a tenant's
/// listener, token expiry, the rate-limit bucket and server time from the virtual clock. The long-poll tests use a farm
/// server, whose other tenants they need; the others use a `CannedUpstream`. No real-time wait: every wait is a proxy
/// answer to `await_parked`, or a client's own answer.
struct ProxyTimerTests {
    /// Two tenants share a server; tenant A's client long-polls through A's listener in a loop while tenant B, sharing
    /// no room with A, writes in every way the probe of ES 1.13.1 tried. A's listener counts exactly one `/sync` per
    /// virtual period: B's writes neither end A's parked poll nor add a request, each poll is answered only when the
    /// clock reaches its timeout, empty and with `next_batch` equal to its `since` although B's writes moved the
    /// server's stream.
    @Test func tenantListenerCountsExactlyOneSyncPerVirtualPeriodWhateverAnotherTenantDoes() async throws {
        // Arrange
        let mine = try await ServerFarm.shared.tenant()
        let theirs = try await ServerFarm.shared.tenant()
        let alice = try await mine.registerUser(prefix: "alice")
        let bob = try await theirs.registerUser(prefix: "bob")
        let carol = try await theirs.registerUser(prefix: "carol")
        let activity = try await TenantActivity.start(tenant: theirs, writer: bob, peer: carol)
        let proxy = try await mine.proxy(clock: .virtual)
        let start = try await mine.request(LongPollLoop.sync(since: nil, timeout: .zero), as: alice)
            .requiring(status: 200..<300, path: "sync").document().root.decode(String.self, at: "next_batch")
        let loop = LongPollLoop(client: HarnessHTTP(baseURL: proxy.url), token: alice.accessToken, since: start)
        var totalsAfterActivity: [Int?] = []
        var parkedAfterActivity: [Int] = []

        // Act
        for period in 1...3 {
            try await proxy.awaitParked(.exactly(1))
            try await activity.write(period: period)
            parkedAfterActivity.append(try await proxy.awaitParked(.everyOpenRequest).parked)
            totalsAfterActivity.append(try await proxy.counters().sync(token: alice.accessToken, since: .present)?.total)
            try await proxy.advanceClock(by: LongPollLoop.timeout)
        }
        try await proxy.awaitParked(.exactly(1))
        let counters = try await proxy.counters()
        let answers = await loop.recorded()
        await proxy.stop()
        await loop.end()

        // Assert
        #expect(parkedAfterActivity == [1, 1, 1])
        #expect(totalsAfterActivity == [1, 2, 3])
        #expect(counters.sync(token: alice.accessToken, since: .present)?.total == 4)
        #expect(counters.sync(token: alice.accessToken, since: .present)?.maxInFlight == 1)
        #expect(answers == Array(repeating: PollAnswer(since: start, status: 200, nextBatch: start), count: 3))
        #expect(counters.foreignToken == 0)
    }

    /// A tenant's listener that opted out of virtual long polls refuses its counters with `syncCountsRefused`, where a
    /// listener of the same tenant on the default answers them.
    @Test func realLongPollTenantListenerRefusesItsSyncCounts() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let real = try await tenant.proxy(clock: .virtual, longPoll: .realLongPoll(reason: "the refusal itself is under test"))
        let virtual = try await tenant.proxy(clock: .virtual)

        // Act
        let refused = await CountsOutcome.of(real)
        let counted = await CountsOutcome.of(virtual)
        await real.stop()
        await virtual.stop()

        // Assert
        #expect(refused == .refused(.syncCountsRefused))
        #expect(counted == .counted(syncs: 0))
    }

    /// An access token set to expire after 60 virtual seconds reaches the server until the clock gets there, then is
    /// answered 401 `M_UNKNOWN_TOKEN` with `soft_logout: true` by the listener; a refresh that still carries it passes,
    /// since the spec does not authenticate `/refresh`.
    @Test func expiredAccessTokenIsAnsweredSoftLogoutFromItsVirtualInstantAndRefreshStillPasses() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            fixture.upstream.add(CannedRoute(method: .get, path: TimerRoutes.whoamiPath, response: .json(["user_id": "@a:x"])))
            fixture.upstream.add(CannedRoute(method: .post, path: TimerRoutes.refreshPath, response: .json(["access_token": "new"])))
            try await fixture.proxy.expireAccessToken("old", after: .seconds(60), logout: .soft)
            let fresh = try await fixture.client.send(TimerRoutes.whoami, bearer: "old")
            try await fixture.proxy.advanceClock(by: .milliseconds(59_999))
            let stillFresh = try await fixture.client.send(TimerRoutes.whoami, bearer: "old")

            // Act
            try await fixture.proxy.advanceClock(by: .milliseconds(1))
            let expired = try await fixture.client.send(TimerRoutes.whoami, bearer: "old")
            let refreshed = try await fixture.client.send(TimerRoutes.refresh(token: "r"), bearer: "old")

            // Assert
            #expect(fresh.status == 200)
            #expect(stillFresh.status == 200)
            #expect(expired.status == 401)
            #expect(try expired.document().root.decode(String.self, at: "errcode") == "M_UNKNOWN_TOKEN")
            #expect(try expired.document().root.decode(Bool.self, at: "soft_logout"))
            #expect(refreshed.status == 200)
            #expect(fixture.upstream.requests.map(\.path) == [TimerRoutes.whoamiPath, TimerRoutes.whoamiPath, TimerRoutes.refreshPath])
        }
    }

    /// A refresh token set to expire with a hard logout is answered 401 `M_UNKNOWN_TOKEN` with `soft_logout: false` by
    /// the listener, without reaching the server, while a refresh naming another token reaches it.
    @Test func expiredRefreshTokenIsAnsweredHardLogoutWithoutReachingTheServer() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            fixture.upstream.add(CannedRoute(method: .post, path: TimerRoutes.refreshPath, response: .json(["access_token": "new"])))
            try await fixture.proxy.expireRefreshToken("spent", logout: .hard)

            // Act
            let expired = try await fixture.client.send(TimerRoutes.refresh(token: "spent"))
            let other = try await fixture.client.send(TimerRoutes.refresh(token: "kept"))

            // Assert
            #expect(expired.status == 401)
            #expect(try expired.document().root.decode(String.self, at: "errcode") == "M_UNKNOWN_TOKEN")
            #expect(try !expired.document().root.decode(Bool.self, at: "soft_logout"))
            #expect(other.status == 200)
            #expect(fixture.upstream.requests.map { String(decoding: $0.body, as: UTF8.self).contains("\"kept\"") } == [true])
        }
    }

    /// A rate limit of one request per 10 virtual seconds forwards the first upload, answers the next 429 with
    /// `retry_after_ms` and `Retry-After` counting down on the virtual clock, and forwards again once the interval
    /// passed; the refused requests never reach the server.
    @Test func rateLimitAnswers429UntilTheVirtualIntervalPassed() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            fixture.upstream.add(CannedRoute(method: .post, path: TimerRoutes.uploadPath, response: .json(["content_uri": "mxc://x/y"])))
            try await fixture.proxy.addRule(.exactPath(TimerRoutes.uploadPath), .rateLimit(interval: .seconds(10), burst: 1))
            let first = try await fixture.client.send(TimerRoutes.upload)

            // Act
            let limited = try await fixture.client.send(TimerRoutes.upload)
            try await fixture.proxy.advanceClock(by: .seconds(4))
            let stillLimited = try await fixture.client.send(TimerRoutes.upload)
            try await fixture.proxy.advanceClock(by: .seconds(6))
            let admitted = try await fixture.client.send(TimerRoutes.upload)

            // Assert
            #expect(first.status == 200)
            #expect(limited.status == 429)
            #expect(try limited.document().root.decode(String.self, at: "errcode") == "M_LIMIT_EXCEEDED")
            #expect(try limited.document().root.decode(Int.self, at: "retry_after_ms") == 10_000)
            #expect(limited.headers["retry-after"] == "10")
            #expect(try stillLimited.document().root.decode(Int.self, at: "retry_after_ms") == 6_000)
            #expect(stillLimited.headers["retry-after"] == "6")
            #expect(admitted.status == 200)
            #expect(fixture.upstream.requests.count == 2)
        }
    }

    /// With server time from the virtual clock, an event's `unsigned.age` is the virtual time since it was sent (an event
    /// from before the listener opened counts from virtual zero) and the `Date` header, of forwarded and of made-up
    /// answers alike, moves by exactly the advance, whatever the upstream's own `Date` says.
    @Test func serverTimeFromTheVirtualClockAgesEventsAndDatesAnswersByTheAdvance() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let event: JSONValue = ["event_id": "$e", "origin_server_ts": 1, "unsigned": ["age": 5]]
            fixture.upstream.add(CannedRoute(method: .get, path: TimerRoutes.eventPath, response: .json(event)))
            try await fixture.proxy.setServerTime(age: .fromVirtualClock, date: .fromVirtualClock)
            try await fixture.proxy.expireAccessToken("gone", logout: .hard)
            let before = try await fixture.client.send(TimerRoutes.event)

            // Act
            try await fixture.proxy.advanceClock(by: .seconds(90))
            let after = try await fixture.client.send(TimerRoutes.event)
            let madeUp = try await fixture.client.send(TimerRoutes.event, bearer: "gone")

            // Assert
            #expect(try before.document().root.member("unsigned").decode(Int.self, at: "age") == 0)
            #expect(try after.document().root.member("unsigned").decode(Int.self, at: "age") == 90_000)
            let opened = try #require(TimerRoutes.date(of: before))
            let advanced = try #require(TimerRoutes.date(of: after))
            #expect(opened != TimerRoutes.date(fromHeader: CannedResponse.fixedDate))
            #expect(advanced.timeIntervalSince(opened) == 90)
            #expect(TimerRoutes.date(of: madeUp) == advanced)
            #expect(madeUp.status == 401)
        }
    }

    /// With server time as served and no profile, a forwarded answer carries exactly the server's own `Date`, sent in
    /// lowercase as tuwunel sends it, and only that one: the listener neither replaces it with its clock's date nor adds
    /// one of its own. (The proxy's HTTP client hands the header on as `Date`; `test_timers.py`'s `AnswerDateTests` check
    /// the rewrite against a lowercase name, the way aiohttp's pure-Python parser hands it on.)
    @Test func asServedAnswerCarriesTheServersLowercaseDateAlone() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            fixture.upstream.add(TimerRoutes.datedEventRoute)
            try await fixture.proxy.setServerTime(age: .asServed, date: .asServed)

            // Act
            let answer = try await fixture.client.send(TimerRoutes.event)

            // Assert
            #expect(answer.status == 200)
            #expect(answer.headers["date"] == TimerRoutes.serverDate)
        }
    }

    /// A `skewed-age` profile shifting the date by 70 s moves the server's own `Date`, sent in lowercase as tuwunel
    /// sends it, by exactly 70 s, and the client gets only the shifted one: the shift starts from the server's date,
    /// not from the listener's clock, and replaces it rather than adding a second header.
    @Test func skewedAgeDateShiftMovesTheServersLowercaseDateAndSendsItAlone() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            fixture.upstream.add(TimerRoutes.datedEventRoute)
            try await fixture.proxy.setProfiles([.skewedAge(age: .zero, timestamp: .zero, date: .seconds(70))])

            // Act
            let answer = try await fixture.client.send(TimerRoutes.event)

            // Assert
            #expect(answer.status == 200)
            #expect(answer.headers["date"] == TimerRoutes.serverDatePlusSeventySeconds)
        }
    }

    /// A listener on the real clock refuses server time from a virtual clock it does not have.
    @Test func realClockListenerRefusesServerTimeFromTheVirtualClock() async throws {
        try await ListenerFixture.with(clock: .real) { fixture in
            // Arrange
            let listener = fixture.proxy

            // Act
            let outcome: CounterpartFailure.Kind?
            do throws(HarnessFailure) {
                try await listener.setServerTime(age: .fromVirtualClock, date: .asServed)
                outcome = nil
            } catch {
                outcome = if case .counterpart(let failure) = error { failure.kind } else { nil }
            }

            // Assert
            #expect(outcome == .ruleError)
        }
    }
}

/// What a client's poll got: the `since` it asked from, the status and the `next_batch` of the answer.
struct PollAnswer: Sendable, Equatable {
    /// The token the poll asked from.
    let since: String
    /// The answer's status.
    let status: Int
    /// The answer's `next_batch`, `nil` when it had none.
    let nextBatch: String?
}

/// A client's sync loop through a listener: each answer is recorded, then the next poll asks from its `next_batch`,
/// until the listener closes or the loop is ended.
final class LongPollLoop: Sendable {
    /// The long-poll timeout every poll asks for.
    static let timeout = Duration.seconds(30)

    /// The answers so far.
    private let record: PollRecord
    /// The loop.
    private let task: Task<Void, Never>

    /// Starts polling through `client` as `token` from `since`.
    init(client: HarnessHTTP, token: String, since: String) {
        let record = PollRecord()
        self.record = record
        task = Task {
            var since = since
            while !Task.isCancelled {
                do throws(HarnessFailure) {
                    let response = try await client.send(Self.sync(since: since, timeout: Self.timeout), bearer: token)
                    let next = try? response.document().root.decode(String.self, at: "next_batch")
                    await record.append(PollAnswer(since: since, status: response.status, nextBatch: next))
                    since = next ?? since
                } catch {
                    /* The listener closed with the poll in flight: the loop is over. */
                    return
                }
            }
        }
    }

    /// The answers recorded so far, in order.
    func recorded() async -> [PollAnswer] {
        await record.answers
    }

    /// Ends the loop and waits until it stopped.
    func end() async {
        task.cancel()
        await task.value
    }

    /// A `/sync` from `since` (an initial sync when `nil`) that the server may hold for `timeout`.
    static func sync(since: String?, timeout: Duration) -> RawAdminRequest {
        var query = ["timeout": String(timeout.components.seconds * 1000)]
        query["since"] = since
        return RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: query)
    }
}

/// The answers of a `LongPollLoop`.
private actor PollRecord {
    /// The answers, in order.
    private(set) var answers: [PollAnswer] = []

    /// Records one answer.
    func append(_ answer: PollAnswer) {
        answers.append(answer)
    }
}

/// What asking a listener for its counters gave.
enum CountsOutcome: Sendable, Equatable {
    /// The counters, with this many `/sync` entries.
    case counted(syncs: Int)
    /// A failure the proxy answered with, of this kind.
    case refused(CounterpartFailure.Kind)
    /// Any other failure.
    case failed(String)

    /// Asks `proxy` for its counters.
    static func of(_ proxy: FaultProxy) async -> CountsOutcome {
        do throws(HarnessFailure) {
            return .counted(syncs: try await proxy.counters().syncs.count)
        } catch {
            if case .counterpart(let failure) = error {
                return .refused(failure.kind)
            }
            return .failed("\(error)")
        }
    }
}

/// Another tenant's writes of every kind the long-poll probe of ES 1.13.1 tried, in a room of its own.
struct TenantActivity: Sendable {
    /// The tenant.
    let tenant: TestTenant
    /// The user who writes.
    let writer: TestAccount
    /// Another user of the tenant, who gets to-device messages.
    let peer: TestAccount
    /// The writer's room.
    let room: String

    /// Creates the writer's room.
    static func start(tenant: TestTenant, writer: TestAccount, peer: TestAccount) async throws -> TenantActivity {
        let created = try await tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(tenant.name("activity"))]),
            as: writer
        ).requiring(status: 200..<300, path: "createRoom")
        return TenantActivity(
            tenant: tenant, writer: writer, peer: peer, room: try created.document().root.decode(String.self, at: "room_id"))
    }

    /// One round of writes: a message and a read receipt for it, typing, presence, account data, a to-device message
    /// to the peer, a display name, a private room and a public room with an alias.
    func write(period: Int) async throws {
        let user = writer.userID.rawValue
        let sent = try await send(.put, "/rooms/\(room)/send/m.room.message/m\(period)-\(UUID().uuidString)", ["msgtype": "m.text", "body": "busy"])
        let event = try sent.document().root.decode(String.self, at: "event_id")
        _ = try await send(.post, "/rooms/\(room)/receipt/m.read/\(event)", [:])
        _ = try await send(.put, "/rooms/\(room)/typing/\(user)", ["typing": true, "timeout": 30_000])
        _ = try await send(.put, "/presence/\(user)/status", ["presence": "online"])
        _ = try await send(.put, "/user/\(user)/account_data/org.fabric.activity", ["period": .number(JSONNumber(period))])
        _ = try await send(
            .put, "/sendToDevice/m.dummy/d\(period)-\(UUID().uuidString)",
            ["messages": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(peer.userID.rawValue), value: ["*": [:]])]))])
        _ = try await send(.put, "/profile/\(user)/displayname", ["displayname": .string("busy \(period)")])
        _ = try await send(.post, "/createRoom", ["name": .string(tenant.name("private-\(period)"))])
        _ = try await send(
            .post, "/createRoom",
            ["visibility": "public", "preset": "public_chat", "room_alias_name": .string(tenant.name("public-\(period)"))])
    }

    /// Sends one client-server request as the writer and requires success.
    private func send(_ method: HTTPMethod, _ path: String, _ body: JSONValue) async throws -> RawJSONResponse {
        try await tenant.request(RawAdminRequest(method: method, path: "/_matrix/client/v3" + path, body: body), as: writer)
            .requiring(status: 200..<300, path: path)
    }
}

/// The canned routes and requests of the timer tests.
enum TimerRoutes {
    /// `whoami`.
    static let whoamiPath = "/_matrix/client/v3/account/whoami"
    /// A request for it.
    static let whoami = RawAdminRequest(method: .get, path: whoamiPath)
    /// `refresh`.
    static let refreshPath = "/_matrix/client/v3/refresh"
    /// A media upload.
    static let uploadPath = "/_matrix/media/v3/upload"
    /// A request for it.
    static let upload = RawAdminRequest(method: .post, path: uploadPath, body: [:])
    /// One event.
    static let eventPath = "/_matrix/client/v3/rooms/!r:x/event/$e"
    /// A request for it.
    static let event = RawAdminRequest(method: .get, path: eventPath)

    /// The `Date` the server of `datedEventRoute` sends, unlike `CannedResponse.fixedDate` and the listener's clock.
    static let serverDate = "Fri, 02 Jan 2026 03:04:05 GMT"
    /// `serverDate` 70 s later.
    static let serverDatePlusSeventySeconds = "Fri, 02 Jan 2026 03:05:15 GMT"
    /// The event, answered with `serverDate` under the lowercase name tuwunel sends.
    static let datedEventRoute = CannedRoute(
        method: .get, path: eventPath,
        response: CannedResponse(
            status: 200, headers: ["Content-Type": "application/json", "date": serverDate],
            body: (["event_id": "$e"] as JSONValue).encoded()))

    /// A refresh naming `token`.
    static func refresh(token: String) -> RawAdminRequest {
        RawAdminRequest(method: .post, path: refreshPath, body: ["refresh_token": .string(token)])
    }

    /// The instant of an answer's `Date` header, `nil` when it has none or it does not parse.
    static func date(of response: RawJSONResponse) -> Date? {
        response.headers["date"].flatMap(date(fromHeader:))
    }

    /// The instant of an HTTP date.
    static func date(fromHeader text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}
