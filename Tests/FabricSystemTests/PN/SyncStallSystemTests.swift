import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricHostKit
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// A stalled sync on the in-process `HostRig` (PN 1.10.2, backbone 6.4; PN-S14, BB-A21): the agent's watchdog on its
/// manual awake clock, the stall and the faults scripted at the rig's server. Every request after the wake, a reset or
/// a restart is `timeout = 0`, a computed request, whose first-byte wait is excluded from the stall time up to 30
/// minutes, so `syncStalled` needs 41 minutes of awake time (the 10-minute threshold, the 30 excluded minutes, one of
/// margin), which the test crosses by advancing the rig's clocks. Every read follows a settle.
@Suite(.scratchDirectory)
struct SyncStallSystemTests {
    /// PN-S14: the account's `/sync`s get three 500s, then three resets, then no answer at all: exactly one
    /// `syncStalled` notice, from the agent, removed once sync recovers, and the five messages bob sent during the stall
    /// are each notified (individually or in their room's summary). Then a fresh account's first sync, a computed
    /// request, has its first byte held six minutes: the agent reports `catchingUp(serverPreparing)` for it and shows no
    /// notice.
    @Test func stalledSyncRaisesOneNoticeOnTheRigAndWithdrawsItOnRecovery() async throws {
        try await HostRig.with(named: "s14-stall") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let stall = RigSyncStall(catchUp: catchUp)
            let before = stall.syncs.count
            stall.fail(times: 3, with: .response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "Internal error")))
            stall.fail(times: 3, with: .fault(.connectionLost))
            rig.model.holdSyncs(of: catchUp.account.user)
            rig.server.setLongPolls(.parkUntilAnswered)
            try await catchUp.owner.command("path", ["interface": "en0"])
            try await catchUp.owner.command("wake")
            try await rig.time.advance(by: RigSyncStall.backoffs)
            let faulted = stall.syncs.dropFirst(before).prefix(6).map(\.outcomeText)

            // Act
            var events: [EventId] = []
            for index in 0..<5 {
                events.append(try await catchUp.bob.send(text: BurstText.text("stalled-s14", index), in: room))
            }
            let noticesBeforeStall = try rig.center.healthNotices().count
            try await rig.time.advance(by: RigSyncStall.stallTime)
            try await catchUp.settlePresented()
            let notices = try rig.center.healthNotices().filter { $0.problem.hasPrefix("syncStalled") }
            let stalledReported = RigHealth.anyContains(RigHealth.states(of: catchUp.account.key, from: catchUp.owner), "syncStalled")
            rig.server.setLongPolls(.answerEmptyAtTimeout)
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.owner.command("wake")
            try await catchUp.settlePresented()
            let notified = try RigSyncStall.notifiedOnce(events, texts: RigTexts.burst("stalled-s14", count: 5), in: catchUp)
            let withdrawn = try notices.map { try !rig.center.state().isDelivered($0.add.request.identifier) }
            let fresh = try await RigComputedHold.run(through: catchUp.owner, in: rig)

            // Assert
            #expect(faulted == ["500", "500", "500", "connectionLost", "connectionLost", "connectionLost"])
            #expect(noticesBeforeStall == 0)
            #expect(stalledReported)
            #expect(notices.count == 1)
            #expect(Set(notices.map(\.add.request.identifier)).count == 1)
            #expect(notices.first?.add.presenter == "agent")
            #expect(withdrawn == [true])
            #expect(notified == [true, true, true, true, true])
            #expect(try rig.center.healthNotices().filter { $0.problem.hasPrefix("syncStalled") }.count == 1)
            #expect(fresh.reportedServerPreparing)
            #expect(fresh.noticesDuringHold == 0)
        }
    }

    /// BB-A21: the long poll is swallowed until `syncStalled`, meanwhile the watchdog restarts the loop (new `/sync`
    /// requests after the swallowed one); then the account's `/sync`s are answered a 500, an HTML 429 and malformed JSON,
    /// one after another: the loop keeps going through each, the agent reports the stall, and bob's next message is
    /// posted within three finished `/sync`s after the faults cleared.
    @Test func swallowedLongPollIsRestartedAndTheLoopOutlastsAServerErrorAnHTML429AndMalformedJSON() async throws {
        try await HostRig.with(named: "a21-supervised") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let stall = RigSyncStall(catchUp: catchUp)
            rig.model.holdSyncs(of: catchUp.account.user)
            rig.server.setLongPolls(.parkUntilAnswered)
            try await catchUp.owner.command("path", ["interface": "en0"])
            try await catchUp.owner.command("wake")
            let before = stall.syncs.count

            // Act
            try await rig.time.advance(by: RigSyncStall.stallTime)
            try await rig.time.settle()
            let restartsDuringStall = stall.syncs.count - before
            let stalledReported = RigHealth.anyContains(RigHealth.states(of: catchUp.account.key, from: catchUp.owner), "syncStalled")
            let faultsFrom = stall.syncs.count
            stall.fail(times: 1, with: .response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "Internal error")))
            stall.fail(times: 1, with: .response(ServerResponse(status: 429, body: .bytes(Array("<html>slow down</html>".utf8), contentType: "text/html"))))
            stall.fail(times: 1, with: .response(ServerResponse(status: 200, body: .bytes(Array("{not json".utf8), contentType: "application/json"))))
            rig.server.setLongPolls(.answerEmptyAtTimeout)
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.owner.command("wake")
            try await rig.time.advance(by: RigSyncStall.backoffs)
            let faulted = stall.syncs.dropFirst(faultsFrom).prefix(3).map(\.outcomeText)
            let cleared = stall.syncs.count
            try await catchUp.bob.send(text: "after-a21", in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(containing: "after-a21")
            let pollsToMessage = stall.syncs.dropFirst(cleared).filter(\.finished).count

            // Assert
            #expect(restartsDuringStall >= 2)
            #expect(stalledReported)
            #expect(faulted == ["500", "429", "200"])
            #expect(posted.count == 1)
            #expect(pollsToMessage <= 3)
        }
    }
}

/// The `/sync`s of one account at the rig's server, and the faults a test scripts for them.
struct RigSyncStall: Sendable {
    /// The account.
    let catchUp: CatchUpRig

    /// Awake time that crosses every retry backoff of six failed attempts in a row (`RetryPolicy` caps one at 60 s).
    static let backoffs = Duration.seconds(600)
    /// The 10-minute threshold, the 30 excluded minutes of computed waiting and one minute of margin.
    static let stallTime = SyncLivenessModel.stallThreshold + SyncLivenessModel.computedExclusionCap + .seconds(60)

    /// The account's `/sync` pattern: the owner's requests carry the account's token.
    var pattern: RequestPattern {
        RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(catchUp.account.user.accessToken)))
    }

    /// The account's `/sync` exchanges so far, oldest first.
    var syncs: [ServerExchange] {
        catchUp.rig.server.exchanges(matching: pattern)
    }

    /// Answers the account's next `times` `/sync`s with `outcome`, ahead of everything else.
    func fail(times: Int, with outcome: ServerOutcome) {
        for _ in 0..<times {
            catchUp.rig.server.enqueue(outcome, for: pattern)
        }
    }

    /// For each of `events`, whether it was notified once: its row shown with one add of its text, or summarised.
    static func notifiedOnce(_ events: [EventId], texts: [String], in catchUp: CatchUpRig) throws -> [Bool] {
        let states = try catchUp.store.candidateStates(of: events)
        let byText = try catchUp.rig.center.eventAdds(byText: texts)
        var notified: [Bool] = []
        for (index, state) in states.enumerated() {
            let adds = byText[texts[index]]?.count ?? 0
            notified.append((state == [CandidateCode.shown] && adds == 1) || (state == [CandidateCode.summarised] && adds == 0))
        }
        return notified
    }
}

/// PN-S14's last part: a fresh account signed in through the agent while its first sync's first byte is held six
/// minutes on the server's clock.
enum RigComputedHold {
    /// How long the first byte is held.
    static let hold = Duration.seconds(360)

    /// Signs a fresh account in through `host` with its first `/sync`'s first byte held for `hold`, and moves the rig's
    /// clocks through the hold; returns what the host reported meanwhile.
    static func run(through host: RigHost, in rig: HostRig) async throws -> ComputedHoldOutcome {
        let noticesBefore = try rig.center.healthNotices().count
        let user = try rig.model.registerUser("computed")
        rig.server.pace(
            RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(user.accessToken))), try BodyPacing(firstByte: hold, bytesPerSecond: 1_000_000))
        let account = try await rig.signIn(user, through: host)
        _ = try await host.waitForOwning(account.key)
        for _ in 0..<18 {
            try await rig.time.advance(by: .seconds(20))
        }
        try await rig.time.advance(by: PresentationReconciler.coalescing)
        return ComputedHoldOutcome(
            reportedServerPreparing: RigHealth.anyContains(RigHealth.states(of: account.key, from: host), "serverPreparing"),
            noticesDuringHold: try rig.center.healthNotices().count - noticesBefore)
    }
}

/// What a held computed request showed.
struct ComputedHoldOutcome: Sendable {
    /// The host reported `catchingUp(serverPreparing)` for the account.
    let reportedServerPreparing: Bool
    /// Health notices added during the hold.
    let noticesDuringHold: Int
}

extension ServerExchange {
    /// The answer's status as text, the fault's name, or the disposition's name when it has neither.
    var outcomeText: String {
        switch disposition {
        case .answered(let status, _): String(status)
        case .failed(let fault, _): String(describing: fault)
        case .parked: "parked"
        case .withdrawn: "withdrawn"
        case .undeliverable: "undeliverable"
        case .callerDied: "callerDied"
        }
    }

    /// Whether the exchange ended with an answer.
    var finished: Bool {
        if case .answered = disposition {
            return true
        }
        return false
    }
}
