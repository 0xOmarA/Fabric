import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// The control lines and options of `FabricHost` that stand for the user's actions and the platform's failures the
/// notification and identity suites drive (PN 4.4), on the in-process `HostRig`: each line does what its row says,
/// observed in the account store (read by `sqlite3`), in the server's request log, in the shared notification center
/// or in the member's events, never through the line's own answer alone. Every read follows a settle of the rig, and
/// every timer runs on the rig's clocks.
@Suite(.scratchDirectory)
struct HostControlLineSystemTests {
    /// `provision` with the login answer's refresh token, lifetime and `Date`: the credentials row keeps the refresh
    /// token and schedules the proactive refresh at half the lifetime from the issue instant (EI 1.10).
    @Test func provisionWithRefreshTokenSchedulesTheRefreshAtHalfLife() async throws {
        try await HostRig.with(named: "refresh-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let user = try rig.model.registerUser("refreshline")
            let issued = "Wed, 07 Oct 2026 10:00:00 GMT"
            let issuedMilliseconds: Int64 = 1_791_367_200_000

            // Act
            let result = try await app.command(
                "provision",
                [
                    "user": .string(user.userId.rawValue), "device": .string(user.deviceId.rawValue),
                    "accessToken": .string(user.accessToken.revealForAuthorizationHeader()), "refreshToken": "refresh-line-token",
                    "expiresInMilliseconds": 3_600_000, "issuedAt": .string(issued), "homeserver": .string(HostRig.homeserver),
                ])
            let account = try result.decode(AccountKey.self, at: "account")
            try await rig.time.settle()
            let row = try LineStore(rig: rig, account: account).values(
                "SELECT (refresh_token IS NOT NULL) || '|' || refresh_due_at || '|' || expires_at FROM credentials")

            // Assert
            #expect(row == ["1|\(issuedMilliseconds + 1_800_000)|\(issuedMilliseconds + 3_600_000)"])
        }
    }

    /// `logout`: the account enters the journal and the member's journal wipes it: once the rig settled, its directory
    /// is gone, the registry lists it no more and the server saw the device's logout once. The journal deletes the
    /// directory in `wipingLocal` and removes the registry row only after its `serverLogout` step, so both are read
    /// after the settle that ends the journal.
    @Test func logoutLineRunsTheJournalToTheWipe() async throws {
        try await HostRig.with(named: "logout-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            rig.server.answerAlways(LineServer.logout, with: .response(.ok([:])))
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("logoutline", through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            let directory = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let existedBefore = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))

            // Act
            let answer = try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await rig.time.settle()
            let existsAfter = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            let listed = try await LineServer.listedAccounts(of: app)
            let logouts = rig.server.count(matching: LineServer.logout)

            // Assert
            #expect(try answer.decode(String.self, at: "stage").hasPrefix("loggingOut"))
            #expect(existedBefore)
            #expect(!existsAfter)
            #expect(!listed.contains(account.key))
            #expect(logouts == 1)
        }
    }

    /// `notificationSettings` `deviceDelivery`: off and on again write the account's local preference row (PN 1.12) and
    /// never a push rule.
    @Test func deviceDeliveryLineWritesOnlyTheLocalPreference() async throws {
        try await HostRig.with(named: "device-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("deviceline", through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            let store = LineStore(rig: rig, account: account.key)
            let mark = rig.server.exchanges.count

            // Act
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "off"])
            try await rig.time.settle()
            let off = try store.values("SELECT device_delivery FROM notify_prefs")
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "on"])
            try await rig.time.settle()
            let on = try store.values("SELECT device_delivery FROM notify_prefs")
            let ruleWrites = rig.server.exchanges.dropFirst(mark).filter { $0.request.path.contains("/pushrules") && $0.request.method != .get }

            // Assert
            #expect(off == ["2"])
            #expect(on == ["1"])
            #expect(ruleWrites.isEmpty)
        }
    }

    /// `notificationSettings` `backgroundDelivery` off with `agentAccess` off (PN 1.2.4, agent access 2.3): an agent
    /// member launched while both are off is dormant and owns nothing, and once the app switches delivery on again and
    /// quits, that agent owns.
    @Test func agentStartedWhileBackgroundDeliveryIsOffStaysDormantUntilItIsOn() async throws {
        try await HostRig.with(named: "dormant-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("dormantline", through: app)
            _ = try await app.waitForOwning(account.key)
            try await app.command("notificationSettings", ["agentAccess": "off"])
            try await app.command("notificationSettings", ["backgroundDelivery": "off"])
            try await app.quit()

            // Act
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let dormant = agent.events(named: "dormant").count
            let again = try await rig.launch(.app)
            _ = try await again.waitForOwning(account.key)
            try await rig.time.settle()
            let ownedWhileOff = agent.ownership(of: account.key).contains { $0.state == "owning" }
            try await again.command("notificationSettings", ["backgroundDelivery": "on"])
            try await again.quit()
            _ = try await agent.waitForOwning(account.key)

            // Assert
            #expect(dormant == 1)
            #expect(!ownedWhileOff)
            #expect(agent.ending == nil)
        }
    }

    /// `notificationSettings` `backgroundDelivery` off while an agent member runs with `agentAccess` off: the app's
    /// preference reaches the running agent through the root's files and signals alone, the agent reports `dormant`
    /// once and stops, as the agent whose job the app unregisters ends (F-PN4): its run ends as a quit once the app it
    /// stood by for has gone, and it never takes the account back. A process exits while it stands by on `app.lock`; a
    /// rig member's run returns only once that wait ends, so the app quits first; the wait that follows ends at the
    /// agent's end or at an `owning` of the account above the app's generation, whichever comes first (a settle would
    /// end while the lock changes hands, before the agent wakes), so an agent that ignored the preference owns the
    /// account then and fails it.
    @Test func backgroundDeliveryOffEndsARunningAgentHost() async throws {
        try await HostRig.with(named: "end-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("endline", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let appGeneration = try await app.waitForOwning(account.key, after: first)
            try await app.command("notificationSettings", ["agentAccess": "off"])
            try await rig.time.settle()
            let dormantBefore = agent.events(named: "dormant").count

            // Act
            try await app.command("notificationSettings", ["backgroundDelivery": "off"])
            try await rig.time.settle()
            let dormant = agent.events(named: "dormant").count
            try await app.quit()
            let ownedAgain = try? await agent.waitForOwning(account.key, after: appGeneration)
            let end = agent.ending

            // Assert
            #expect(dormantBefore == 0)
            #expect(dormant == 1)
            #expect(ownedAgain == nil)
            #expect(end == .quit)
        }
    }

    /// `--ignore-yields true`, on the in-process rig: the agent member never yields on the app's request, so the app's
    /// escalation ends it once ten seconds of the app's awake time passed (PN 1.3.3) and the app owns with the next
    /// generation; the agent never yielded as requested (no `yielding(requested)` state among its ownership events) and
    /// exits. An owner that ignores yields ignores their stand-in at its commit boundaries too (`BoundaryYield.never`),
    /// so the agent imports and runs a command submitted through it while the app waits (one `createRoom` of the
    /// account's device reaches the server): an agent that yielded at that commit would hand the account over before
    /// the escalation, short of ten seconds.
    ///
    /// The rig's clocks move 9 s, settled, with the app still waiting; the last 2 s move the app's clocks alone, with no
    /// settle of the whole rig while the escalation's `SIGTERM` (the rig probe's) hands `owner.lock` over
    /// (`InProcessTwin.advanceAcrossHandover(by:to:)`), and the rig settles once the app owns. At that point the app has
    /// probed the agent once and found the headless role: without that `SIGTERM` nothing ends the agent's lease and the
    /// test fails there instead of waiting for the app's `owning` event.
    @Test func ignoredYieldRequestsEndOnlyAtTheEscalationOnTheRig() async throws {
        try await HostRig.with(named: "ignore-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent, ["--ignore-yields", "true"])
            let account = try await rig.signIn("ignoreline", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.time.settle()

            // Act
            let app = try await rig.launch(.app)
            _ = try await app.waitForState("observing", of: account.key)
            try await agent.command("submit", ["account": .string(account.key.rawValue), "createRoom": ["name": "ignoreline"]])
            try await rig.time.settle()
            let createdWhileWaiting = rig.server.count(
                matching: RequestPattern(.post, "/_matrix/client/v3/createRoom", caller: .only(.bearer(account.user.accessToken))))
            let signalsBeforeTheClocksMoved = rig.signals.counts.posted
            try await rig.time.advance(by: .seconds(9))
            let ownedShortOfTheEscalation = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await InProcessTwin(rig: rig).advanceAcrossHandover(by: .seconds(2), to: app)
            let probes = app.probes(of: agent.identity.pid)
            try #require(
                probes == ["headlessRole"],
                """
                at 11 s the app's escalation probed the agent \(probes), not once as the headless role, so no SIGTERM \
                ends its lease; the members posted \(rig.signals.counts.posted - signalsBeforeTheClocksMoved) signals \
                while the clocks moved, and each commit of the agent moves the escalation
                """)
            let next = try await app.waitForOwning(account.key, after: first)
            _ = try await agent.next(event: "exited") { _ in true }
            try await rig.time.settle()
            let requestedYields = agent.ownership(of: account.key).filter { $0.state == "yielding" && $0.reason == "requested" }

            // Assert
            #expect(createdWhileWaiting == 1)
            #expect(!ownedShortOfTheEscalation)
            #expect(next == first + 1)
            #expect(requestedYields.isEmpty)
        }
    }

    /// `--ignore-yields true`, on a `ProcessRig` (the escalation's `SIGTERM` hands the account to the app across a lock,
    /// which only real processes hand over between the rig's settles): the agent owner never yields on the app's
    /// request, so the app's escalation ends it once ten seconds of the rig's awake time passed (PN 1.3.3) and the app
    /// owns with the next generation; the agent never yielded as requested (no `yielding(requested)` state among its
    /// ownership events) and exits. An owner that ignores yields ignores their stand-in at its commit boundaries too
    /// (`BoundaryYield.never`), so the agent imports and runs a command submitted through it while the app waits (its
    /// listener forwards one `createRoom`): an agent that yielded at that commit would hand the account over before the
    /// escalation, short of ten seconds. Replaces `ignoredYieldRequestsEndOnlyAtTheEscalation`, which jumped a
    /// system-clock host.
    ///
    /// Every commit of the agent is liveness that moves the escalation ten seconds on, so the agent may commit nothing
    /// after its import but what the test gives it; the agent's listener keeps the presence tuwunel refreshes in real
    /// time from the agent, whose filter asks for none (`longpoll.excludes_presence`). At eleven seconds the app has
    /// probed the agent once and found the headless role (its `holderProbe` events, written before the advance
    /// answers): without that `SIGTERM` nothing ends the agent's lease and no clock moves while the test waits for the
    /// app's `owning` event, so the test fails there and names the agent's commits instead.
    @Test func ignoredYieldRequestsEndOnlyAtTheEscalationOnTheRigClock() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent, arguments: ["--ignore-yields", "true"])
            let account = try await rig.signIn("ignoreline", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()

            // Act
            let app = try await rig.launch(.app)
            _ = try await app.waitForState("observing", of: account.key)
            try await agent.command("submit", ["account": .string(account.key.rawValue), "createRoom": ["name": "ignoreline"]])
            try await rig.settle()
            let createdWhileWaiting = try await agent.listener.log().filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/createRoom" }.count
            let commitsBeforeTheClocksMoved = agent.commitSignals(of: account.key)
            try await rig.advance(by: .seconds(9))
            let ownedShortOfTheEscalation = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await rig.advance(by: .seconds(2))
            let probes = app.probes(of: agent.pid)
            try #require(
                probes == ["headlessRole"],
                """
                at 11 s the app's escalation probed the agent \(probes), not once as the headless role, so no SIGTERM \
                ends its lease; the agent posted \(agent.commitSignals(of: account.key) - commitsBeforeTheClocksMoved) \
                commit signals while the clocks moved (the import's is one), and each commit moves the escalation
                """)
            let next = try await app.waitForOwning(account.key, after: first)
            _ = try await agent.next(event: "exited") { _ in true }
            let requestedYields = agent.ownership(of: account.key).filter { $0.state == "yielding" && $0.reason == "requested" }

            // Assert
            #expect(createdWhileWaiting == 1)
            #expect(!ownedShortOfTheEscalation)
            #expect(next == first + 1)
            #expect(requestedYields.isEmpty)
        }
    }

    /// `presenterFailure` `unavailable`: every add fails (an `addFailed` presenter event) and nothing reaches the
    /// center; once cleared, the reconciler's next timed pass on the rig's clock posts the message once. Replaces
    /// `presenterFailureFailsEveryAddUntilCleared`, which jumped a system-clock host.
    @Test func presenterFailureFailsEveryAddUntilClearedOnTheRigClock() async throws {
        try await HostRig.with(named: "presenter-line") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let agent = catchUp.owner

            // Act
            try await agent.command("presenterFailure", ["adds": "unavailable"])
            _ = try await catchUp.bob.send(text: "failing-line", in: room)
            try await catchUp.settlePresented()
            let failedAdds = LineServer.presenterCalls("addFailed", of: agent)
            let addsWhileFailing = try catchUp.eventAdds(byText: ["failing-line"])["failing-line"]?.count ?? 0
            try await agent.command("presenterFailure", ["adds": "none"])
            try await rig.time.advance(by: PresentationReconciler.safetyInterval + PresentationReconciler.coalescing)
            try await rig.time.settle()
            let posted = try catchUp.eventAdds(byText: ["failing-line"])["failing-line"]?.count ?? 0

            // Assert
            #expect(failedAdds >= 1)
            #expect(addsWhileFailing == 0)
            #expect(posted == 1)
        }
    }

    /// `reconciler`: while a pass retries an add that failed it answers `working`; once the add posted after the
    /// failure was cleared it answers `settled` with the next timed pass due within the safety interval. Replaces
    /// `reconcilerLineIsWorkingWhileAPassRetriesAndSettledOnceItPosted`, which jumped a system-clock host.
    @Test func reconcilerLineIsWorkingWhileAPassRetriesAndSettledOnceItPostedOnTheRigClock() async throws {
        try await HostRig.with(named: "reconciler-line") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let agent = catchUp.owner
            try await agent.command("presenterFailure", ["adds": "unavailable"])
            _ = try await catchUp.bob.send(text: "retrying-line", in: room)
            try await catchUp.settlePresented()
            let failedAdds = LineServer.presenterCalls("addFailed", of: agent)

            // Act
            let whileRetrying = try await agent.command("reconciler", ["account": .string(catchUp.account.key.rawValue)])
            try await agent.command("presenterFailure", ["adds": "none"])
            try await rig.time.advance(by: PresentationReconciler.safetyInterval + PresentationReconciler.coalescing)
            try await rig.time.settle()
            let posted = try catchUp.eventAdds(byText: ["retrying-line"])["retrying-line"]?.count ?? 0
            let afterPosting = try await agent.command("reconciler", ["account": .string(catchUp.account.key.rawValue)])
            let timedPass = Duration.milliseconds(try afterPosting.decode(Int64.self, at: "timedPassInMilliseconds"))

            // Assert
            #expect(failedAdds >= 1)
            #expect(try whileRetrying.decode(String.self, at: "state") == "working")
            #expect(posted == 1)
            #expect(try afterPosting.decode(String.self, at: "state") == "settled")
            #expect(timedPass > .zero && timedPass <= PresentationReconciler.safetyInterval)
        }
    }

    /// `repair`: DC's `sync.repairRoom` runs for the room, which re-reads its state at the server: once the rig settled
    /// after the line, the request log holds a `GET` of that room's `/state` answered `200`, and none before it. A
    /// repair that sends nothing fails at the settle, with no deadline to wait out.
    @Test func repairLineRunsTheRoomRepair() async throws {
        try await HostRig.with(named: "repair-line") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let mark = rig.server.exchanges.count
            let readsBefore = LineServer.stateReads(of: room, in: rig.server.exchanges)

            // Act
            try await catchUp.owner.command("repair", ["account": .string(catchUp.account.key.rawValue), "room": .string(room.rawValue)])
            try await rig.time.settle()
            let reads = LineServer.stateReads(of: room, in: Array(rig.server.exchanges.dropFirst(mark)))

            // Assert
            #expect(readsBefore.isEmpty)
            #expect(reads.map(\.request.method) == [.get])
            #expect(reads.map(\.disposition) == [.answered(status: 200, by: .route("model.rooms"))])
        }
    }

    /// `paginate`: in a muted room (no notification gap fill, PN-S48) a gappy batch leaves a gap at the live end; one
    /// scroll pages it and places every message behind it.
    @Test func paginateLineFillsTheVisibleGap() async throws {
        try await HostRig.with(named: "paginate-line") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            try await LineServer.mute(room, of: catchUp.account.user, on: rig.server)
            try await rig.time.settle()
            rig.model.holdSyncs(of: catchUp.account.user)
            let history = try await LineServer.burst(60, prefix: "behind-gap", from: catchUp.bob, in: room)
            let latest = try await catchUp.bob.send(text: "live-end-paginate", in: room)
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let latestPlaced = try await catchUp.owner.eventStates([latest], account: catchUp.account.key).map(\.placements)
            let placedBefore = try await catchUp.owner.eventStates(history, account: catchUp.account.key).filter { $0.placements > 0 }.count

            // Act
            let answer = try await catchUp.owner.command(
                "paginate", ["account": .string(catchUp.account.key.rawValue), "room": .string(room.rawValue), "pages": 1, "visibleItems": 100])
            try await rig.time.settle()
            let placedAfter = try await catchUp.owner.eventStates(history, account: catchUp.account.key).filter { $0.placements > 0 }.count
            let demands = try answer.member("demands").elements()

            // Assert
            #expect(latestPlaced == [1])
            #expect(placedBefore < history.count)
            #expect(placedAfter == history.count)
            #expect(demands.count == 1)
            #expect(try demands.first?.decode(Int64.self, at: "placed") ?? 0 >= Int64(history.count - placedBefore))
        }
    }

    /// `paginate` leaves nothing of its lease behind (DC 7.4; BB 3.2): the agent pages a room through its lease's own
    /// pagination controller; once an app took the account over and the rig settled, the agent's census lists that
    /// lease as ended with nothing of it alive. Replaces `paginateLineLeavesNothingOfItsLeaseAfterAHandover`, which
    /// polled the census on wall time.
    @Test func paginateLineLeavesNothingOfItsLeaseAfterAHandoverOnTheRig() async throws {
        try await HostRig.with(named: "paginate-lease") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let agent = catchUp.owner
            let paginated = try await agent.waitForOwning(catchUp.account.key)
            _ = try await LineServer.burst(30, prefix: "paged", from: catchUp.bob, in: room)
            try await rig.time.settle()
            try await agent.command("paginate", ["account": .string(catchUp.account.key.rawValue), "room": .string(room.rawValue), "pages": 1])
            try await rig.time.settle()
            let whileOwning = try await LineServer.leases(of: agent).filter { $0.generation == paginated }

            // Act
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(catchUp.account.key, after: paginated)
            try await rig.time.settle()
            let afterHandover = try await LineServer.leases(of: agent).filter { $0.generation == paginated }

            // Assert
            #expect(whileOwning.map(\.state) == ["current"])
            #expect(afterHandover.map(\.state) == ["ended"])
            #expect(afterHandover.map(\.alive) == [[]])
        }
    }

    /// `prune` at retention zero: the presented row of a notification the user dismissed (terminal, PN 1.7.1) is
    /// deleted, while the delivered one stays as it was.
    @Test func pruneLineDeletesTerminalRowsAtLoweredRetention() async throws {
        try await HostRig.with(named: "prune-line") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            _ = try await catchUp.bob.send(text: "dismissed-prune", in: room)
            try await catchUp.settlePresented()
            let dismissed = try #require(try catchUp.eventAdds(byText: ["dismissed-prune"])["dismissed-prune"]?.first).request.identifier
            try await catchUp.owner.command("dismiss", ["identifier": .string(dismissed.rawValue)])
            _ = try await catchUp.bob.send(text: "kept-prune", in: room)
            try await catchUp.settlePresented()
            let kept = try #require(try catchUp.eventAdds(byText: ["kept-prune"])["kept-prune"]?.first).request.identifier
            let before = try catchUp.store.presentedStates()

            // Act
            let answer = try await catchUp.owner.command(
                "prune", ["account": .string(catchUp.account.key.rawValue), "retainedDecisions": 0, "retainedCommits": 0])
            try await rig.time.settle()
            let after = try catchUp.store.presentedStates()

            // Assert
            #expect(before[dismissed.rawValue] == .dismissed)
            #expect(before[kept.rawValue] != nil)
            #expect(after[dismissed.rawValue] == nil)
            #expect(after[kept.rawValue] == before[kept.rawValue])
            #expect(try answer.decode(Int64.self, at: "deleted") >= 1)
        }
    }

    /// `identity`: once the owner's silent bootstrap (EI 1.12's `crossSigningReady` item) published the identity,
    /// `setupRecovery` runs in the owner and answers the new key, the key a member launched later answers for `status`;
    /// at the server that key is the default secret-storage key and the cross-signing master secret is stored under it
    /// alone.
    @Test func identityLineSetsUpRecoveryAndAnswersTheNotedKeyAfterARestart() async throws {
        try await HostRig.with(named: "identity-line") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("identityline", through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            let checklist = try await LineServer.checklist(of: account.key, through: app)

            // Act
            let setup = try await app.command(
                "identity", ["account": .string(account.key.rawValue), "operation": "setupRecovery", "password": "unused by the model"])
            try await rig.time.settle()
            try await app.quit()
            let restarted = try await rig.launch(.app)
            _ = try await restarted.waitForOwning(account.key)
            let status = try await restarted.command("identity", ["account": .string(account.key.rawValue), "operation": "status"])
            let key = try setup.decode(String.self, at: "key")
            let defaultKey = try await LineServer.accountData("m.secret_storage.default_key", of: account.user, on: rig.server)?.field("key")?.textValue
            let masterKeys = try await LineServer.accountData("m.cross_signing.master", of: account.user, on: rig.server)?.field("encrypted")?.objectMembers?
                .map(\.key.rawValue)

            // Assert
            #expect(checklist["crossSigningReady"] == "done")
            #expect(try setup.decode(String.self, at: "outcome") == "succeeded")
            #expect(try status.decode(String.self, at: "outcome") == "succeeded")
            #expect(try status.decode(String.self, at: "key") == key)
            #expect(defaultKey != nil)
            #expect(masterKeys == [defaultKey].compactMap { $0 })
        }
    }
}

/// An account store of a `HostRig` root, read by the system's `sqlite3` opened read-only.
struct LineStore: Sendable {
    /// The rig.
    let rig: HostRig
    /// The account.
    let account: AccountKey

    /// The one-column rows of `query`, as text.
    func values(_ query: String) throws -> [String] {
        try DatabaseWriteLock.values(of: query, in: rig.root.appending(path: "accounts/\(account.rawValue)/store.sqlite", directoryHint: .notDirectory))
    }
}

extension HostEndpoint {
    /// How many `storeCommitted` signals of `account` the host posted so far: one per trailing-edge window of its
    /// commits (`CommitSignalPoster`).
    func commitSignals(of account: AccountKey) -> Int {
        events(named: "signal").filter { event in
            (try? event.data.decode(String.self, at: "signal")) == "storeCommitted" && (try? event.data.decode(AccountKey.self, at: "account")) == account
        }.count
    }
}

/// One lease of a member's census as its `leases` line answers it.
struct LineLease: Sendable, Equatable {
    /// The account.
    let account: String
    /// The lease's generation.
    let generation: Int64
    /// `current` or `ended`.
    let state: String
    /// What of the lease is still alive, by name.
    let alive: [String]
}

/// The requests, routes and readings the control-line scenarios share.
enum LineServer {
    /// `POST /logout`: the journal's `serverLogout` step.
    static let logout = RequestPattern(.post, "/_matrix/client/v3/logout")
    /// `POST /createRoom`.
    static let createRoom = RequestPattern(.post, "/_matrix/client/v3/createRoom")

    /// The accounts `host`'s `status` line lists.
    static func listedAccounts(of host: some HostEndpoint) async throws -> [AccountKey] {
        try await host.command("status").member("accounts").elements().compactMap { try? $0.decode(AccountKey.self, at: "account") }
    }

    /// How many `presenter` events of `host` report the call `call` (`add`, `addFailed`).
    static func presenterCalls(_ call: String, of host: some HostEndpoint) -> Int {
        host.events(named: "presenter").filter { (try? $0.data.decode(String.self, at: "call")) == call }.count
    }

    /// The exchanges of `exchanges` that read `room`'s state (`/rooms/<room>/state`).
    static func stateReads(of room: RoomId, in exchanges: [ServerExchange]) -> [ServerExchange] {
        exchanges.filter { exchange in
            let path = exchange.request.path.removingPercentEncoding ?? exchange.request.path
            return path.hasSuffix("/rooms/\(room.rawValue)/state")
        }
    }

    /// `host`'s census of leases (`leases` line).
    static func leases(of host: some HostEndpoint) async throws -> [LineLease] {
        try await host.command("leases").member("leases").elements().map { lease in
            LineLease(
                account: try lease.decode(String.self, at: "account"), generation: try lease.decode(Int64.self, at: "generation"),
                state: try lease.decode(String.self, at: "state"), alive: try lease.decode([String].self, at: "alive"))
        }
    }

    /// EI 1.12's checklist of `account` as `host` reads it: each item's state by item.
    static func checklist(of account: AccountKey, through host: some HostEndpoint) async throws -> [String: String] {
        var items: [String: String] = [:]
        for item in try await host.probe("deviceBootstrap", account: account).member("items").elements() {
            items[try item.decode(String.self, at: "item")] = try item.decode(String.self, at: "state")
        }
        return items
    }

    /// `count` text messages `peer` sends into `room`, one after another; their event IDs.
    static func burst(_ count: Int, prefix: String, from peer: InProcessPeer, in room: RoomId) async throws -> [EventId] {
        var events: [EventId] = []
        for index in 0..<count {
            events.append(try await peer.send(text: "\(prefix) \(index)", in: room))
        }
        return events
    }

    /// Mutes `room` for `user`, as another client of the user writes it: the whole `m.push_rules` global account data
    /// with one override rule matching the room and no actions, which Fabric learns from its sync.
    static func mute(_ room: RoomId, of user: ModelAccount, on server: MemoryHomeserver) async throws {
        let rules: JSONValue = [
            "global": [
                "override": [
                    [
                        "rule_id": .string("mute-\(room.rawValue)"), "default": false, "enabled": true,
                        "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]], "actions": [],
                    ]
                ],
                "content": [], "room": [], "sender": [], "underride": [],
            ]
        ]
        _ = try await call(.put, "user/\(RigPath.segment(user.userId.rawValue))/account_data/m.push_rules", body: rules, as: user, on: server)
    }

    /// `user`'s global account data of `type` at the server, `nil` when it has none.
    static func accountData(_ type: String, of user: ModelAccount, on server: MemoryHomeserver) async throws -> JSONValue? {
        try await call(.get, "user/\(RigPath.segment(user.userId.rawValue))/account_data/\(type)", body: nil, as: user, on: server)
    }

    /// The JSON answer of `method` on `/_matrix/client/v3/<path>` as `user`; `nil` for a `404`; any other status outside
    /// 2xx throws.
    private static func call(_ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue?, as user: ModelAccount, on server: MemoryHomeserver)
        async throws -> JSONValue?
    {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path, body: body.map { .bytes($0.encoded()) } ?? .empty, caller: .bearer(user.accessToken))
        guard case .answered(let answer) = await server.exchange(request) else {
            throw HarnessFailure.malformed(what: "the server's answer to \(path)", reason: "no answer")
        }
        if answer.status == 404 {
            return nil
        }
        guard (200..<300).contains(answer.status) else {
            throw HarnessFailure.malformed(what: "the server's answer to \(path)", reason: "status \(answer.status)")
        }
        return try JSONDocument.parse(answer.body).root.value()
    }
}
