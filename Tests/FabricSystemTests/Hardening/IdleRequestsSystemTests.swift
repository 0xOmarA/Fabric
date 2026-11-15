import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Idle requests of the processes of a root (backbone 9.1 "Agent idle wakeups" and "Agent idle work"; PN 1.15; EI
/// 1.10; R2-PERFORMANCE-06): while the app owns an encrypted account that has caught up with a room and a peer, and the
/// agent stands by, ten idle simulated minutes cost exactly one long poll per poll period from the owner, the
/// access-token refresh at half its lifetime, and nothing from the agent: no member list, key query, receipt, to-device
/// or room-key request follows an empty long-poll answer. Nothing either process holds grows over them. A production
/// app and agent are composed in the test process on one root (`HostRig`) against `MemoryHomeserver`, whose long polls
/// are answered empty when its clock passes their timeout, with Bob as an `InProcessPeer` in an encrypted room with
/// Alice whose message the owner decrypted before the window. The window follows ten warm-up minutes, so every periodic
/// path (two refreshes, the safety passes, the agent's lease audit of the lease it handed over) ran once before the
/// first reading.
@Suite(.scratchDirectory)
struct IdleRequestsSystemTests {
    /// The idle window's requests, server face by server face: with long polls answered empty at their 30 s timeout,
    /// the owner sends exactly 20 `/sync` (every one `timeout=30000` from a `since`, the 20th still held at the end)
    /// and 4 refreshes of its 5-minute token, one every 150 s, and nothing else; with tuwunel's quirk of answering the
    /// poll after a timed-out one at once with presence only, each held poll costs exactly one immediate repoll and no
    /// other request. The server receives nothing else from either member or from Bob. Never more than one of the
    /// owner's `/sync` is in flight, the standing-by agent sends nothing, both members' censuses and the agent's armed
    /// timers are the same after the window as before it, and the owner's armed timers are exactly its idle wakeups.
    @Test(arguments: IdleFace.allCases)
    func idleRequestsAreExactlyOneLongPollPerPeriod(_ face: IdleFace) async throws {
        try await HostRig.with(named: "idle-requests-\(face.rawValue)") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let requests = MemberRequests()
            let agent = try await rig.launch(.agent, [], through: { requests.transport(over: $0) })
            let account = try await IdleTokens.signIn("alice", through: agent, rig: rig)
            IdleTokens.answerRefreshes(of: account, at: rig.server)
            let first = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let app = try await rig.launch(.app, [], through: { requests.transport(over: $0) })
            _ = try await app.waitForOwning(account.key, after: first)
            _ = try await agent.waitForLeaseEnd(account.key, generation: first)
            try await rig.time.settle()
            let room = try await IdleRoom.join(account, with: app, rig: rig)
            let caughtUp = try await app.timeline(of: room, account: account.key).compactMap(\.body)
            let quirk = face.apply(to: rig.server)
            try await rig.time.advance(by: .seconds(600))
            let before = IdleReading(app: app, agent: agent)
            let appMark = requests.sent(by: app.name).count
            let agentMark = requests.sent(by: agent.name).count
            let serverMark = rig.server.exchanges.count
            let quirkMark = quirk.earlyAnswers

            // Act
            try await rig.time.advance(by: .seconds(600))

            // Assert
            let after = IdleReading(app: app, agent: agent)
            let ownSync = RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(account.user.accessToken)))
            let polls = rig.server.exchanges.dropFirst(serverMark).filter { ownSync.matches($0.request) }
            let held = polls.filter { $0.disposition == .answered(status: 200, by: .longPollTimeout) || $0.disposition == .parked }
            let early = polls.filter { $0.disposition == .answered(status: 200, by: .route(IdleFace.quirkRoute)) }
            #expect(caughtUp == [IdleRoom.message])
            #expect(rig.server.exchanges.dropFirst(serverMark).filter { !ownSync.matches($0.request) }.map(\.request.path) == face.otherPaths)
            #expect(IdleTokens.tally(requests.sent(by: app.name).dropFirst(appMark)) == face.ownerRequests)
            #expect(requests.sent(by: agent.name).dropFirst(agentMark).isEmpty)
            #expect(polls.allSatisfy { $0.request.queryValue("timeout") == "30000" && $0.request.queryValue("since") != nil })
            #expect(held.count == face.heldPolls)
            #expect(early.count == face.earlyPolls)
            #expect(quirk.earlyAnswers - quirkMark == face.earlyPolls)
            #expect(IdleFace.alternates(polls.map(\.disposition)) == face.alternates)
            #expect(polls.last?.disposition == .parked)
            #expect(rig.server.peakInFlight(matching: ownSync) == 1)
            #expect(after.appCensus == before.appCensus)
            #expect(after.agentCensus == before.agentCensus)
            #expect(after.agentSleepers == before.agentSleepers)
            #expect(after.appSleepers.sorted() == face.ownerWakeups.sorted())
            #expect(rig.time.violations == [])
        }
    }
}

/// What the server does with a long poll after one it answered empty at its timeout.
enum IdleFace: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// It holds it until its timeout too, as the spec describes a long poll.
    case answersAtTimeout
    /// It answers it at once with a presence-only body and the same `next_batch`, as tuwunel re-sends presence after a
    /// poll timed out; the poll after that is held again.
    case presenceAfterTimeout

    /// The request log's name of the quirk's answers.
    static let quirkRoute = "quirk.presenceAfterTimeout"

    /// The case as the test list shows it.
    var testDescription: String {
        rawValue
    }

    /// The owner's armed timers at the end of the window, each as `label on clock in distance` (in any order: timers
    /// due at one instant wake in registration order, which the window does not fix): backbone 9.1's idle wakeups of
    /// an owner and nothing else. The owner loop's pause after the poll answered at the window's end, the held poll's
    /// 30 s timeout and the coordinator's first-byte deadline 15 s behind it, the token refresh at half its 5-minute
    /// lifetime, the process's safety pass and the importer's 5-minute safety net, the hourly restriction probe and the
    /// app's 6-hourly server facts refresh, each at its point in its own period; and the reconciler's pass 50 ms after
    /// the commit of that poll's answer, since Bob's message is a pending candidate (backbone 9.1 "Agent idle work": a
    /// response that changes nothing costs work bounded by the pending candidates), in place of its safety net. Under
    /// the quirk the server's presence-only answers show it keeps presence, so the app's presence attendance arms its
    /// one timer too: the instant the rig's last input turns ten minutes old (PN 1.3.6). A plain server reported no
    /// presence, and the attendance arms none.
    var ownerWakeups: [String] {
        switch self {
        case .answersAtTimeout: Self.ownerTimers
        case .presenceAfterTimeout: Self.ownerTimers + ["process.attendance.deadline on continuous in 58.0 seconds"]
        }
    }

    /// The owner's armed timers that do not depend on the server's presence.
    static let ownerTimers = [
        "ownerLoop on continuous in 0.1 seconds", "ownerLoop.deadline on suspending in 30.0 seconds",
        "net.exchange.deadlines on continuous in 45.0 seconds", "refreshTimer.loop.deadline on continuous in 150.0 seconds",
        "process.safetyPasses on suspending in 300.0 seconds", "work.import.safetyNet on continuous in 300.0 seconds",
        "notify.reconcile.loop.deadline on suspending in 0.05 seconds", "loop.restrictionRelease.deadline on continuous in 2400.0 seconds",
        "serverFacts.timer on suspending in 20400.0 seconds",
    ]

    /// The window's held polls: 20, one per 30 s period, 19 answered empty at their timeout and the one still held.
    var heldPolls: Int {
        20
    }

    /// The window's polls answered at once: under the quirk one right after each poll answered at its timeout, the one
    /// after the warm-up's last included, and none under a plain server.
    var earlyPolls: Int {
        switch self {
        case .answersAtTimeout: 0
        case .presenceAfterTimeout: 20
        }
    }

    /// Whether the window's polls alternate early and held, starting with an early one and ending with a held one.
    var alternates: Bool {
        switch self {
        case .answersAtTimeout: false
        case .presenceAfterTimeout: true
        }
    }

    /// The paths of the window's requests at the server that are not the owner's polls: its token's refreshes and
    /// nothing else (no member list, key query or claim, receipt, to-device or room-key request of either member, and
    /// nothing of Bob, who idles too).
    var otherPaths: [String] {
        Array(repeating: "/_matrix/client/v3/refresh", count: 4)
    }

    /// The owner's requests in the window: its polls and its token's refreshes, one per half lifetime.
    var ownerRequests: [String: Int] {
        ["GET /_matrix/client/v3/sync": heldPolls + earlyPolls, "POST /_matrix/client/v3/refresh": 4]
    }

    /// Makes `server` behave as the face says from now on; returns the quirk's count of early answers.
    func apply(to server: MemoryHomeserver) -> PresenceQuirk {
        let quirk = PresenceQuirk()
        if case .presenceAfterTimeout = self {
            server.addRoute(quirk.route)
        }
        return quirk
    }

    /// Whether `dispositions` alternate a poll answered at once by the quirk and one answered at its timeout (or still
    /// held), starting with an early one.
    static func alternates(_ dispositions: [ExchangeDisposition]) -> Bool {
        dispositions.enumerated().allSatisfy { index, disposition in
            switch (index % 2, disposition) {
            case (0, .answered(status: 200, by: .route(quirkRoute))): true
            case (1, .answered(status: 200, by: .longPollTimeout)), (1, .parked): true
            default: false
            }
        }
    }
}

/// tuwunel's presence re-send as a `MemoryHomeserver` route: of the long polls that reach it (a `/sync` with `since`
/// and a timeout that the model has nothing for), the first passes on to the server's long-poll rule, which holds it
/// until its timeout, the next is answered at once with one presence event and `next_batch` unchanged, and so on.
final class PresenceQuirk: Sendable {
    /// Whether the next long poll is answered at once, and how many were.
    private let state = Mutex(QuirkState())

    /// A quirk whose first long poll is held.
    init() {}

    /// The polls it answered at once.
    var earlyAnswers: Int {
        state.withLock { $0.answered }
    }

    /// The route.
    var route: MemoryRoute {
        MemoryRoute(IdleFace.quirkRoute, serving: .sync) { request, _ in
            guard let since = request.queryValue("since"), request.queryValue("timeout") != "0" else {
                return .pass
            }
            let early = self.state.withLock { state -> Bool in
                defer { state.answerNext.toggle() }
                if state.answerNext {
                    state.answered += 1
                }
                return state.answerNext
            }
            guard early else {
                return .pass
            }
            let presence: JSONValue = [
                "type": "m.presence", "sender": "@peer:fabric.test", "content": ["presence": "online", "currently_active": true],
            ]
            return .answer(.response(.ok(["next_batch": .string(since), "presence": ["events": [presence]]])))
        }
    }
}

/// The quirk's alternation.
private struct QuirkState {
    /// Whether the next long poll is answered at once.
    var answerNext = false
    /// The polls answered at once.
    var answered = 0
}

/// An account with a 5-minute access token and a refresh token, and the server's refresh endpoint (EI 1.10): a
/// refresh answers the same access token, which the server model knows, a new refresh token and the same lifetime.
enum IdleTokens {
    /// The tokens' lifetime.
    static let lifetime = Duration.seconds(300)

    /// `POST /_matrix/client/v3/refresh` at `server`, answered as above for every request of `account`.
    static func answerRefreshes(of account: RigAccount, at server: MemoryHomeserver) {
        server.answerAlways(
            RequestPattern(.post, "/_matrix/client/v3/refresh"),
            with: .response(
                .ok([
                    "access_token": .string(account.user.accessToken.revealForAuthorizationHeader()), "refresh_token": "refresh-again",
                    "expires_in_ms": .number(JSONNumber(Int64(lifetime.components.seconds * 1000))),
                ])))
    }

    /// Registers `localpart` and provisions it through `host` with the 5-minute token issued now by the server's
    /// clock and a refresh token.
    static func signIn(_ localpart: String, through host: RigHost, rig: HostRig) async throws -> RigAccount {
        let user = try rig.model.registerUser(localpart)
        let result = try await host.command(
            "provision",
            [
                "user": .string(user.userId.rawValue), "device": .string(user.deviceId.rawValue),
                "accessToken": .string(user.accessToken.revealForAuthorizationHeader()), "homeserver": .string(HostRig.homeserver),
                "refreshToken": "refresh-first", "expiresInMilliseconds": .number(JSONNumber(Int64(lifetime.components.seconds * 1000))),
                "issuedAt": .string(HTTPDateText.format(rig.server.now)),
            ])
        return RigAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
    }

    /// `requests` with how often each was made.
    static func tally(_ requests: some Sequence<String>) -> [String: Int] {
        requests.reduce(into: [:]) { tally, request in
            tally[request, default: 0] += 1
        }
    }
}

/// The room the idle owner has caught up with before the window: Bob, an `InProcessPeer` with keys, creates an
/// encrypted room and invites Alice, her owner joins it, and Bob's message reaches the owner, which decrypts it.
enum IdleRoom {
    /// Bob's message.
    static let message = "before the window"

    /// Builds the room with `owner` owning `account`; returns it once the rig settled after the owner received the message.
    static func join(_ account: RigAccount, with owner: RigHost, rig: HostRig) async throws -> RoomId {
        let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
        try await bob.uploadKeys()
        let room = try await bob.createRoom(inviting: [account.user.userId], encrypted: true)
        try await rig.time.settle()
        try await owner.command(
            "submit", ["account": .string(account.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await rig.time.settle()
        _ = try await bob.sync()
        _ = try await bob.send(text: message, in: room)
        try await rig.time.settle()
        return room
    }
}

/// The census and armed timers of the app and the agent at one settled moment.
struct IdleReading: Equatable {
    /// The app's census, by measure, its cached statements read as `MemberResidue.census(of:)` reads them.
    let appCensus: [String: Int]
    /// The agent's census, by measure, read the same way.
    let agentCensus: [String: Int]
    /// The app's sleepers, as `MemberResidue.sleepers(of:)` writes them.
    let appSleepers: [String]
    /// The agent's sleepers.
    let agentSleepers: [String]

    /// The reading of `app` and `agent` now.
    init(app: RigHost, agent: RigHost) {
        appCensus = MemberResidue.census(of: app)
        agentCensus = MemberResidue.census(of: agent)
        appSleepers = MemberResidue.sleepers(of: app.time)
        agentSleepers = MemberResidue.sleepers(of: agent.time)
    }
}
