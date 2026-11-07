import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Delivery health and "notifications paused" (PN 1.8.1, 1.10; PN-S13, PN-S38, PN-S39; C2, C16, C52) on the in-process
/// `HostRig`: problems become visible exactly once, lose nothing, and clear on recovery. Awake-time thresholds are
/// crossed by advancing the rig's clocks, and every read of the shared center, the store or the server's request log
/// follows a settle.
@Suite(.scratchDirectory)
struct HealthSystemTests {
    /// PN-S13, one scenario per permission state. `denied`: neither the agent nor the app adds anything, a never-added
    /// row is rejected after 120 s of awake time in either role (one row each), a removal of an earlier notification
    /// still happens, both roles report `notificationsNotAuthorized`, and after the grant a new message posts while
    /// nothing rejected appears. `notDetermined`: the agent, with the user away, does not ask and reports the problem;
    /// 200 messages over two simulated days add nothing; the app asks at its start, and after a grant none of the 200
    /// appears and the next message posts with its sound. `presenterFailure`: adds fail for an hour, then recover: the
    /// decision of that hour still open is added once, passive and silent.
    @Test(arguments: PermissionCase.allCases)
    func missingPermissionStopsPostingInBothRigRolesAndIsVisible(permission: PermissionCase) async throws {
        try await HostRig.with(named: "s13-\(permission.rawValue)", timelineLimit: 250) { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]

            // Act
            let outcome = try await permission.run(catchUp, room: room)

            // Assert
            #expect(outcome.addsWhileBlocked == 0)
            #expect(outcome.problemReported)
            #expect(outcome.staleAddsAfterGrant == 0)
            #expect(outcome.postedAfterGrant)
            #expect(outcome.caseCheck)
        }
    }

    /// PN-S38: the agent's view of the keychain is locked (its secret store answers `unavailable`): while the app runs,
    /// the app owns and posts; once it quits, the agent neither owns nor posts that account (its ownership is
    /// `observing`, blocked by the custody check), reports `sealingKeyUnavailable`, shows one notice, and the shared
    /// keychain file is not written; when its view is unlocked, the agent owns, places the message sent meanwhile once
    /// and posts it. The agent learns of the app's quit when the app's role lock is released, so the test waits for
    /// the agent's `observing` event before it settles the rig.
    @Test func unavailableSealingKeyInTheAgentNeverWritesAndIsVisible() async throws {
        try await HostRig.with(named: "s38-locked") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let catchUp = try await CatchUpRig.make(in: rig, signingInThrough: app)
            let key = catchUp.account.key
            let room = try await catchUp.pairRooms(1)[0]
            try await catchUp.bob.send(text: "app-s38", in: room)
            try await catchUp.settlePresented()
            let appPost = try rig.center.eventAdds(byText: ["app-s38"])
            _ = try await app.quit()
            let keychain = try RootFiles.digests(of: ["host-keychain.json"], in: rig.root)

            // Act
            let blocked = try await agent.waitForBlocked(key, by: "custody")
            try await catchUp.settlePresented()
            let health = RigHealth.states(of: key, from: agent)
            let notices = try rig.center.healthNotices()
            let unowned = try await catchUp.bob.send(text: "unowned-s38", in: room)
            try await catchUp.settlePresented()
            let whileLocked = try rig.center.eventAdds(containing: "unowned-s38")
            let keychainAfter = try RootFiles.digests(of: ["host-keychain.json"], in: rig.root)
            let ownedWhileLocked = agent.everOwned(key)
            try await agent.command("keychain", ["state": "unlocked"])
            try await agent.command("unlock")
            _ = try await agent.waitForOwning(key)
            try await catchUp.settlePresented()
            let placed = try await agent.eventStates([unowned], account: key)
            let resumed = try rig.center.eventAdds(byText: ["unowned-s38"])

            // Assert
            #expect(appPost["app-s38"]?.first?.presenter == "app")
            #expect(RigHealth.anyContains(health, "sealingKeyUnavailable"))
            #expect(notices.count == 1)
            #expect(notices.first?.problem.hasPrefix("sealingKeyUnavailable") == true)
            #expect(notices.first?.add.presenter == "agent")
            #expect(blocked.state == "observing")
            #expect(whileLocked.isEmpty)
            #expect(!ownedWhileLocked)
            #expect(keychainAfter == keychain)
            #expect(placed.first?.placements == 1)
            #expect(resumed["unowned-s38"]?.count == 1)
            #expect(resumed["unowned-s38"]?.first?.presenter == "agent")
        }
    }

    /// PN-S39: an account whose registry entry has no store (its directory removed while no member ran): the agent never
    /// creates a store or a device for it, makes no request with that device's token, and the account's health is
    /// degraded, with one notice from the agent.
    @Test func agentNeverCreatesAStoreOrADevice() async throws {
        try await HostRig.with(named: "s39-storeless") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("alice", through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            _ = try await app.quit()
            let directory = RigFiles.directory(of: account.key, in: rig)
            try FileManager.default.removeItem(at: directory)
            let requestsBefore = rig.server.exchanges.count

            // Act
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            let health = RigHealth.states(of: account.key, from: agent)
            let notices = try rig.center.healthNotices()
            let requests = Array(rig.server.exchanges.dropFirst(requestsBefore))

            // Assert
            #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
            #expect(RigHealth.anyContains(health, "degraded"))
            #expect(RigRequests.made(by: account, in: requests).isEmpty)
            #expect(RigRequests.deviceCreations(in: requests).isEmpty)
            #expect(notices.count == 1)
            #expect(notices.first?.add.presenter == "agent")
        }
    }
}

/// PN-S59 on the in-process `HostRig`: the crash-loop guard of the agent role (PN 1.10.2, `CrashLoopTracking`).
@Suite(.scratchDirectory)
struct CrashLoopSystemTests {
    /// PN-S59: only agents run; a catch-up of 12 rooms (more than one room segment) waits for the account, and every
    /// agent that owns it fails at its first room segment (`sync.afterSegment`, index 0) and dies there, the next one
    /// launched at once, as launchd would: after the third death at that position the fourth agent stays `observing`,
    /// blocked by `catchUpKeepsFailing`, never reaches the crash point, shows one alerting `catchUpKeepsFailing` notice,
    /// and the server saw exactly three `/sync`s from that position. An app then syncs past it and places every message;
    /// once the agent's crash point is disarmed and the app quits, the agent owns again, and ten quick app launches and
    /// quits with no new events each hand the account back to it without blocking it.
    @Test func agentDyingOnOneCatchUpStopsAfterThreeOwnershipsAndAnAppSyncsPastIt() async throws {
        try await HostRig.with(named: "s59-dying") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let key = catchUp.account.key
            let rooms = try await catchUp.groupRooms(12)
            _ = try await catchUp.owner.quit()
            let position = try catchUp.store.values("SELECT token FROM sync_position").first
            let mark = rig.server.exchanges.count
            let sent = try await RigSends.send(perRoom: 10, rooms: rooms, prefix: "dying-s59", in: catchUp)
            let doomed = CrashScopeRule(name: "sync.afterSegment", match: .index(0), action: .halt)

            // Act
            var deaths: [Bool] = []
            for _ in 0..<3 {
                let next = try await LargeCatchUpRooms.nextAgent(in: catchUp, halting: doomed)
                deaths.append(Self.diedAtTheSegment(next.member))
                try await next.member.abandon()
            }
            rig.model.holdSyncs(of: catchUp.account.user)
            let blocked = try await rig.launch(.agent)
            blocked.scope.arm(doomed)
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let block = try #require(RigCrashLoop.lastOwnership(of: key, from: blocked))
            try #require(block.reason?.contains("catchUpKeepsFailing") == true)
            let notices = try rig.center.healthNotices().filter { $0.problem == "catchUpKeepsFailing" }
            let attempts = RigCrashLoop.syncs(of: catchUp, since: position, after: mark)
            let blockedReached = blocked.scope.occurrences(of: "sync.afterSegment")
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(key)
            try await catchUp.settlePresented()
            let placed = try await app.eventStates(sent.all, account: key)
            blocked.scope.disarm(name: "sync.afterSegment")
            _ = try await app.quit()
            var generation = try await blocked.waitForOwning(key)
            try await catchUp.settlePresented()
            var regained = [true]
            for _ in 0..<10 {
                let quick = try await rig.launch(.app)
                _ = try await quick.waitForOwning(key)
                try await rig.time.settle()
                _ = try await quick.quit()
                let next = try await blocked.waitForOwning(key, after: generation)
                regained.append(next > generation)
                generation = next
                try await rig.time.settle()
            }

            // Assert
            #expect(deaths == [true, true, true])
            #expect(block.state == "observing")
            #expect(blockedReached == 0)
            #expect(attempts == 3)
            #expect(notices.count == 1)
            #expect(notices.first?.add.presenter == "agent")
            #expect(notices.first?.add.alerts == true)
            #expect(placed.count == 120)
            #expect(placed.allSatisfy { $0.placements == 1 })
            #expect(regained == Array(repeating: true, count: 11))
            #expect(!blocked.hasRunEnded)
        }
    }

    /// Whether `member`'s crash world died at the room segment's crash point.
    private static func diedAtTheSegment(_ member: RigHost) -> Bool {
        guard case .halted(let boundary) = member.scope.life else {
            return false
        }
        return boundary.point.name == "sync.afterSegment"
    }
}

/// Readings of PN-S59.
enum RigCrashLoop {
    /// The last ownership event `host` reported for `account`, read after a settle.
    static func lastOwnership(of account: AccountKey, from host: RigHost) -> OwnershipEvent? {
        var last: OwnershipEvent?
        for event in host.events(named: "ownership") {
            if let ownership = OwnershipEvent(data: event.data), ownership.account == account {
                last = ownership
            }
        }
        return last
    }

    /// How many of the account's `/sync`s after the server's first `mark` exchanges asked from `position` (their
    /// `since`).
    static func syncs(of catchUp: CatchUpRig, since position: String?, after mark: Int) -> Int {
        var count = 0
        for exchange in catchUp.rig.server.exchanges.dropFirst(mark)
        where exchange.request.caller == .bearer(catchUp.account.user.accessToken) && RequestPattern.sync.matches(exchange.request)
            && exchange.request.queryValue("since") == position
        {
            count += 1
        }
        return count
    }
}

/// The permission states of PN-S13.
enum PermissionCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The user denied it.
    case denied
    /// Never decided, user away.
    case notDetermined
    /// Authorized, but the presenter fails for an hour.
    case presenterFailure

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Two days of awake time, which the user's away state of `notDetermined` lasts.
    static let twoDays = Duration.seconds(172_800)

    /// How long a never-added row waits before it is rejected (PN 1.8.1), and a little more.
    static let rejectionWait = Duration.seconds(130)

    /// Runs the case from an agent that owns the account and its direct room with bob, settled.
    func run(_ catchUp: CatchUpRig, room: RoomId) async throws -> PermissionOutcome {
        let rig = catchUp.rig
        let key = catchUp.account.key
        switch self {
        case .denied:
            let earlier = try await catchUp.bob.send(text: "earlier-s13", in: room)
            try await catchUp.settlePresented()
            let earlierPosted = try rig.center.isDelivered(containing: "earlier-s13")
            try rig.center.setAuthorization(.denied)
            try await Self.outlastPermissionReading(rig)
            let addsBefore = try rig.center.adds().count
            let blocked = try await catchUp.bob.send(text: "blocked-agent-s13", in: room)
            try await catchUp.settlePresented()
            let agentReported = RigHealth.anyContains(RigHealth.states(of: key, from: catchUp.owner), "notificationsNotAuthorized")
            try await catchUp.elsewhere.receipt(earlier, in: room)
            try await catchUp.settlePresented()
            let earlierRemoved = try !rig.center.isDelivered(containing: "earlier-s13")
            try await rig.time.advance(by: Self.rejectionWait)
            try await catchUp.settlePresented()
            let agentRejected = try catchUp.store.rejectedCount()
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(key)
            try await catchUp.settlePresented()
            let appBlocked = try await catchUp.bob.send(text: "blocked-app-s13", in: room)
            try await catchUp.settlePresented()
            let appReported = RigHealth.anyContains(RigHealth.states(of: key, from: app), "notificationsNotAuthorized")
            try await rig.time.advance(by: Self.rejectionWait)
            try await catchUp.settlePresented()
            let rejected = try catchUp.store.rejectedCount()
            let placed = try await app.eventStates([blocked, appBlocked], account: key)
            let addsWhileBlocked = try rig.center.adds().count - addsBefore
            try rig.center.setAuthorization(.authorized)
            try await Self.outlastPermissionReading(rig)
            try await catchUp.bob.send(text: "granted-s13", in: room)
            try await catchUp.settlePresented()
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: agentReported && appReported,
                staleAddsAfterGrant: try rig.center.eventAdds(byText: ["blocked-agent-s13", "blocked-app-s13"]).allAdds.count,
                postedAfterGrant: try rig.center.eventAdds(containing: "granted-s13").count == 1,
                caseCheck: earlierPosted && earlierRemoved && agentRejected == 1 && rejected == 2 && placed.map(\.placements) == [1, 1])
        case .notDetermined:
            try await catchUp.owner.command("idle", ["seconds": 400])
            try rig.center.setAuthorization(.notDetermined)
            try await Self.outlastPermissionReading(rig)
            let requestsBefore = try rig.center.state().requests
            let addsBefore = try rig.center.adds().count
            rig.model.holdSyncs(of: catchUp.account.user)
            let events = try await catchUp.bob.send(burst: 200, prefix: "pending-s13", in: room)
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let placed = try await catchUp.owner.eventStates(events, account: key)
            let reported = RigHealth.anyContains(RigHealth.states(of: key, from: catchUp.owner), "notificationsNotAuthorized")
            let agentRequests = try rig.center.state().requests - requestsBefore
            rig.server.setLongPolls(.parkUntilAnswered)
            try await rig.time.advance(by: Self.twoDays)
            rig.server.setLongPolls(.answerEmptyAtTimeout)
            try await catchUp.settlePresented()
            let addsWhileBlocked = try rig.center.adds().count - addsBefore
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(key)
            try await catchUp.settlePresented()
            let appAsked = try rig.center.journal().contains(.request(presenter: "app"))
            try rig.center.setAuthorization(.authorized)
            try await Self.outlastPermissionReading(rig)
            try await catchUp.bob.send(text: "granted-s13", in: room)
            try await catchUp.settlePresented()
            let granted = try rig.center.eventAdds(containing: "granted-s13")
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: reported,
                staleAddsAfterGrant: try rig.center.eventAdds(byText: RigTexts.burst("pending-s13", count: 200)).allAdds.count,
                postedAfterGrant: granted.count == 1,
                caseCheck: agentRequests == 0 && appAsked && granted.first?.request.sound != NotificationSound.none && PermissionCase.allPlacedOnce(placed))
        case .presenterFailure:
            try await catchUp.owner.command("presenterFailure", ["adds": "unavailable"])
            let failing = try await catchUp.bob.send(text: "failing-s13", in: room)
            try await catchUp.settlePresented()
            let placed = try await catchUp.owner.eventStates([failing], account: key)
            for _ in 0..<12 {
                try await rig.time.advance(by: .seconds(300))
            }
            try await catchUp.settlePresented()
            let addsWhileBlocked = try rig.center.eventAdds(containing: "failing-s13").count
            try await catchUp.owner.command("presenterFailure", ["adds": "none"])
            try await rig.time.advance(by: .seconds(300))
            try await catchUp.settlePresented()
            let recovered = try rig.center.eventAdds(containing: "failing-s13")
            try await catchUp.bob.send(text: "granted-s13", in: room)
            try await catchUp.settlePresented()
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: true, staleAddsAfterGrant: 0,
                postedAfterGrant: try rig.center.eventAdds(containing: "granted-s13").count == 1,
                caseCheck: placed.first?.placements == 1 && recovered.count == 1 && recovered.first?.request.sound == NotificationSound.none
                    && recovered.first?.request.interruption == .passive)
        }
    }

    /// Moves the rig's clocks by twice the authorization monitor's reading interval, so every member reads the
    /// center's permission anew before its next add.
    private static func outlastPermissionReading(_ rig: HostRig) async throws {
        try await rig.time.advance(by: AuthorizationMonitor.passReadInterval * 2)
        try await rig.time.settle()
    }

    /// Whether every event of `states` was placed exactly once.
    private static func allPlacedOnce(_ states: [EventState]) -> Bool {
        for state in states where state.placements != 1 {
            return false
        }
        return !states.isEmpty
    }
}

/// What a PN-S13 case observed.
struct PermissionOutcome: Sendable {
    /// Adds made while posting was not allowed.
    let addsWhileBlocked: Int
    /// The problem was reported by every role that met it.
    let problemReported: Bool
    /// Adds for messages decided while blocked, after the grant.
    let staleAddsAfterGrant: Int
    /// A new message posted once after the grant.
    let postedAfterGrant: Bool
    /// The case's own check.
    let caseCheck: Bool
}

extension StoreRows {
    /// How many presented rows are `rejected`.
    func rejectedCount() throws -> Int {
        var count = 0
        for state in try presentedStates().values where state == .rejected {
            count += 1
        }
        return count
    }
}

extension RigRequests {
    /// The requests of `exchanges` that `account`'s device made: under its key or with its token.
    static func made(by account: RigAccount, in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for exchange in exchanges
        where exchange.request.caller == .account(account.key) || exchange.request.caller == .bearer(account.user.accessToken) {
            found.append(exchange.request.path)
        }
        return found
    }

    /// The requests of `exchanges` that would make a device: a login or a registration.
    static func deviceCreations(in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for exchange in exchanges where exchange.request.path.hasSuffix("/login") || exchange.request.path.hasSuffix("/register") {
            found.append(exchange.request.path)
        }
        return found
    }
}
