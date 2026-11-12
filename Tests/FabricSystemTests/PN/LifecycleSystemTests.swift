import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Processes, sessions and responses across the account's life (PN 1.2, 1.3, 1.8.5, 1.8.7; PN-S33, PN-S41, PN-S56,
/// PN-S57; C12, C55, C66).
@Suite(.serialized, .scratchDirectory)
struct LifecycleSystemTests {
    /// PN-S33 at the process boundary: with an agent and an app on one root, a second app copy is refused at its
    /// start (`app.lock` is held: it writes `failed` with `roleLockHeld` and exits with `EX_SOFTWARE`, owning nothing),
    /// and while bob sends three messages, each answering the app's parked long poll, the account keeps one long poll at
    /// a time: the app's listener never had two of its `/sync` requests in flight, the agent standing by sent none, and
    /// the app stores each message once and keeps running. The 100 room keys of PN-S33, each opening one message once,
    /// are owed in process (scripts/test-verdicts.txt).
    ///
    /// It must be processes: `app.lock` is held by another process, and the refused copy is a process that exits with
    /// `EX_SOFTWARE`, which no in-process member shows (a refused member's launch throws in the test process instead,
    /// `HostRigTests.secondMemberOfARoleIsRefusedItsRoleLockUntilTheFirstQuits`). It is also the cross-process half of
    /// the proof that `flock` on one root excludes in-process members as it excludes processes.
    @Test func secondAppCopyIsRefusedAndTheAccountKeepsOneLongPollAtATime() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.settle()

            // Act
            let secondCopy = try await rig.start(expectingRefusal: .app)
            var sent: [EventId] = []
            for index in 0..<3 {
                let poll = try await app.parkedPoll()
                sent.append(try await rig.post("one long poll \(index)", to: room, as: bob, transaction: "one-poll-\(index)"))
                try await app.waitForAnswer(to: poll)
                try await rig.settle()
            }
            let appSyncs = try await app.listener.counters().sync(token: alice.accessToken, since: .present)
            let agentSyncs = try await agent.listener.counters().syncs.filter { $0.token == alice.accessToken }
            let placed = try await app.eventStates(sent, account: account.key)

            // Assert
            #expect(secondCopy == .refused(reasons: ["roleLockHeld"], exit: .exited(EX_SOFTWARE)))
            #expect(appSyncs?.maxInFlight == 1)
            #expect((appSyncs?.total ?? 0) > 3)
            #expect(agentSyncs.isEmpty)
            #expect(placed.map(\.placements) == [1, 1, 1])
            #expect(!app.system.hasExited)
        }
    }

    /// PN-S33's keys, on the in-process rig with an agent standing by and the app owning: bob sends 100 messages in the
    /// account's encrypted DM, each in a Megolm session of its own, so 100 room keys reach the app over to-device in
    /// one response; the app decrypts every message once (each placed once, with its text), stores bob's 100
    /// sessions, and kept one long poll of the account at a time, the agent none.
    @Test func hundredRoomKeysOverToDeviceOpenEachMegolmSessionsMessageOnceOnTheRig() async throws {
        try await HostRig.with(named: "s33-keys", timelineLimit: 250) { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let catchUp = try await CatchUpRig.make(in: rig, signingInThrough: app)
            let keys = try await RigKeys.encryptedRoom(of: catchUp)
            let texts = RigTexts.burst("copies-s33", count: 100)
            let syncs = RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(catchUp.account.user.accessToken)))
            let sessionsBefore = try await app.probe("megolmSessions", account: catchUp.account.key).member("sessions").elements().count

            // Act
            rig.model.holdSyncs(of: catchUp.account.user)
            var events: [EventId] = []
            for text in texts {
                await catchUp.bob.rotate(keys.room)
                events.append(try await catchUp.bob.send(text: text, in: keys.room))
            }
            rig.model.releaseSyncs(of: catchUp.account.user)
            try await catchUp.settlePresented()
            let states = try await app.eventStates(events, account: catchUp.account.key)
            let sessions = try await app.probe("megolmSessions", account: catchUp.account.key).member("sessions").elements().count
            let sent = await catchUp.bob.counts

            // Assert
            #expect(sent.megolmSessionsCreated == 100)
            #expect(sent.roomKeysSent == 100)
            #expect(states.map(\.body) == texts)
            #expect(states.allSatisfy { $0.placements == 1 })
            #expect(sessions - sessionsBefore == 100)
            #expect(rig.server.peakInFlight(matching: syncs) == 1)
            #expect(!agent.everOwned(catchUp.account.key))
            #expect(!app.hasRunEnded)
        }
    }

    /// PN-S41, on the in-process rig with the agent owning and bob's three messages posted. `wipe`: a notification
    /// posted by the app too; logout (the `logout` line) while the account has no network: the wipe completes offline,
    /// and once the network is back and the journal ends (the registry lists the account no more) none of the
    /// account's identifiers is delivered and none was added after the logout began, bob's later message included.
    /// `wipeKilledBeforeDeletion`: the same logout, the agent killed at `notify.afterNotificationWipeBeforeDelete` (the
    /// account directory still in place); one of the account's notifications is shown again meanwhile (a platform
    /// removal the kill lost), and the next agent repeats the removal at resume: the directory goes and nothing of the
    /// account is delivered. `softLoggedOut`: every request answered `M_UNKNOWN_TOKEN` with `soft_logout`, reported as
    /// `sessionEnded`; the account's three delivered notifications survive ten agent restarts and an app launch,
    /// still delivered, never alerting again and none recorded dismissed, each owner's reconciler pass run to its end
    /// before the next step, and the registry keeps the account.
    @Test(arguments: LogoutCase.allCases)
    func logoutRemovesEveryNotificationOfTheAccount(logout: LogoutCase) async throws {
        try await HostRig.with(named: "s41-\(logout.rawValue)") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            let texts = ["one-s41", "two-s41", "three-s41"]
            for text in texts {
                try await catchUp.bob.send(text: text, in: room)
            }
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: texts)

            // Act
            let outcome = try await logout.run(catchUp, room: room, posted: posted)

            // Assert
            #expect(posted.count == 3)
            #expect(outcome.reachedWithoutNetwork)
            #expect(outcome.deliveredAfter == logout.expectedDelivered)
            #expect(outcome.addsAfter == 0)
            #expect(outcome.dismissedRows == 0)
            #expect(outcome.killedBeforeDeletion == logout.killsBeforeDeletion)
            #expect(outcome.listed == logout.keepsTheRegistryRow)
            #expect(outcome.restartEnds == logout.expectedRestartEnds)
        }
    }

    /// PN-S41, the prefix sweep: two accounts with delivered notifications, every member stopped. One account's store
    /// is deleted as a crash would leave it (its directory gone; the next agent's custody check retires it); the other's
    /// registry stage is rewritten to a code a newer build would write, which this build reads as `unknown`. At the
    /// next start (the app's) the sweep removes every notification of the deleted store, and neither that start nor the
    /// agent's sweeps the account in the unknown stage: its notification stays delivered, none recorded dismissed, and
    /// no member owns it.
    @Test func prefixSweepCleansADeletedStoreAndNeverAnUnknownStage() async throws {
        try await HostRig.with(named: "s41-sweep") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let deleted = try await RigPairedAccount.make("deletedstore", through: agent, in: rig)
            let newer = try await RigPairedAccount.make("newerstage", through: agent, in: rig)
            try await deleted.bob.send(text: "deleted-store-s41", in: deleted.room)
            try await newer.bob.send(text: "newer-stage-s41", in: newer.room)
            try await rig.time.settle()
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            let posted = try rig.center.eventAdds(byText: ["deleted-store-s41", "newer-stage-s41"])
            try await agent.quit()
            try FileManager.default.removeItem(at: RigFiles.directory(of: deleted.account.key, in: rig))
            try RegistryRows.setStage(RegistryRows.newerBuildStage, of: newer.account.key, registry: RigFiles.registry(of: rig))

            // Act
            let retiring = try await rig.launch(.agent)
            try await rig.time.settle()
            let deletedStage = try await retiring.registryStage(of: deleted.account.key)
            let app = try await rig.launch(.app)
            try await rig.time.settle()
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            let state = try rig.center.state()
            let newerIdentifiers = try #require(posted["newer-stage-s41"]).identifiers
            let deletedDelivered = state.delivered.withIdentifierPrefix(NotificationIdentifier.accountPrefix(deleted.account.key))
            let newerDelivered = state.delivered.withIdentifierPrefix(NotificationIdentifier.accountPrefix(newer.account.key))

            // Assert
            #expect(posted.count == 2)
            #expect(deletedStage?.hasPrefix("retired") == true)
            #expect(newerIdentifiers.count == 1)
            #expect(Set(newerDelivered.identifiers) == newerIdentifiers)
            #expect(try !rig.center.wasDismissed(try #require(newerIdentifiers.first)))
            #expect(deletedDelivered.isEmpty)
            #expect(!retiring.everOwned(newer.account.key))
            #expect(!app.everOwned(newer.account.key))
        }
    }

    /// PN-S56, with agent access off (agent access 2.3; the shipped default `on` makes the agent serve on demand instead):
    /// background delivery switched off (the host's `notificationSettings` line) while an agent-posted notification
    /// is visible: the app's reconciler withdraws it when it is read elsewhere, the agent's run ends once the app
    /// quits, an agent started by hand while the preference is off is dormant (its `dormant` event) and owns nothing,
    /// and once the preference is switched on again that agent owns.
    @Test
    func backgroundDeliveryOffLeavesNoSyncingAgent() async throws {
        try await HostRig.with(named: "s56-background") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let catchUp = try await CatchUpRig.make(in: rig, signingInThrough: agent)
            let key = catchUp.account.key
            let room = try await catchUp.pairRooms(1)[0]
            let event = try await catchUp.bob.send(text: "agent-posted-s56", in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.identifier(containing: "agent-posted-s56")
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(key)
            try await catchUp.settlePresented()

            // Act
            try await app.command("notificationSettings", ["agentAccess": "off"])
            try await app.command("notificationSettings", ["account": .string(key.rawValue), "backgroundDelivery": "off"])
            try await catchUp.elsewhere.receipt(event, in: room)
            try await catchUp.settlePresented()
            let deliveredAfterRead = try rig.center.isDelivered(containing: "agent-posted-s56")
            try await app.quit()
            let stopped = await agent.runEnd()
            let byHand = try await rig.launch(.agent)
            try await rig.time.settle()
            let dormant = byHand.events(named: "dormant").count
            let ownedWhileOff = byHand.everOwned(key)
            let again = try await rig.launch(.app)
            try await again.command("notificationSettings", ["account": .string(key.rawValue), "backgroundDelivery": "on"])
            try await again.quit()
            _ = try await byHand.waitForOwning(key)

            // Assert
            #expect(try rig.center.removers(of: posted) == ["app"])
            #expect(!deliveredAfterRead)
            #expect(dormant == 1)
            #expect(!ownedWhileOff)
            #expect(stopped == .quit)
        }
    }

    /// PN-S57, for each place a response can be delivered (the UI role; the headless role while the UI runs; the
    /// headless role alone): reply, Mark as Read and Decline each submit exactly one command (the reply, the receipt and
    /// the call reject reach the server once each), and the click asks for exactly one activation (navigation in
    /// process in the UI role, one relayed launch in the headless role), the other responses for none. The router's
    /// outcome of each response is kept: the three commands must have been submitted to the inbox before the rig
    /// settles, so a reply that never arrives is told apart from one the router opened the window for instead. Every
    /// effect is read from the server once the rig settled.
    @Test(arguments: ResponsePlace.allCases)
    func notificationResponseIsHandledWhicheverRoleReceivesIt(place: ResponsePlace) async throws {
        try await HostRig.with(named: "s57-\(place.rawValue)") { rig in
            // Arrange
            let hosts = try await place.start(rig)
            let catchUp = hosts.catchUp
            let room = try await catchUp.pairRooms(1)[0]
            try await catchUp.bob.send(text: "click-s57", in: room)
            try await catchUp.bob.send(text: "reply-s57", in: room)
            let readEvent = try await catchUp.bob.send(text: "read-s57", in: room)
            try await catchUp.bob.send(CallEvents.invite(callID: "s57", lifetime: 60_000), type: "m.call.invite", in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: ["click-s57", "reply-s57", "read-s57"])
            let ring = try #require(try rig.center.adds(of: .ring).first)

            // Act
            let outcomes = ResponseOutcomes(
                click: try await hosts.receiver.respond(to: try #require(posted["click-s57"]?.first), action: "defaultClick"),
                reply: try await hosts.receiver.respond(to: try #require(posted["reply-s57"]?.first), action: "reply", text: "answer-s57"),
                markRead: try await hosts.receiver.respond(to: try #require(posted["read-s57"]?.first), action: "markRead"),
                decline: try await hosts.receiver.respond(to: ring, action: "decline"))
            try #require(outcomes.submittedEveryCommand, "the router's outcomes: \(outcomes)")
            try await catchUp.settlePresented()
            let replies = RigTimeline.bodies(of: rig.serverMessages(in: room), equalTo: "answer-s57")
            let rejects = RigTimeline.events(of: rig.model.timeline(of: room), type: "m.call.reject")
            let receipt = try await catchUp.elsewhere.ownReceipt(in: room)
            let activations = hosts.receiver.events(named: place.activationEvent).count

            // Assert
            #expect(outcomes.click.hasPrefix("activated("))
            #expect(rejects.count == 1)
            #expect(rejects.first?.sender == catchUp.account.user.userId.rawValue)
            #expect(replies.count == 1)
            #expect(receipt == readEvent)
            #expect(activations == 1)
        }
    }

    /// PN-S34 on manual time, for each holder the app's escalation meets. `stopped`: the agent owner is stopped with
    /// `SIGSTOP`; an app launched on the root waits through 2 minutes and 2 hours of its awake time and 2 hours of
    /// machine sleep, each settled: its escalation probes the holder (its `holderProbe` events, PN 4.4), finds it
    /// stopped every time and never signals it, so the agent is still alive and the app owns nothing; once resumed the
    /// agent yields as asked and keeps running. `ignoresYields`: the agent owns but does not yield when asked
    /// (`--ignore-yields`); 8 s of the app's awake time after its launch the app has probed nothing and owns nothing,
    /// and at 10 s it probes the holder once, finds the headless role and sends it `SIGTERM`, the agent's stop path
    /// quits it cleanly, and the app owns with the next generation.
    @Test(arguments: EscalationHolder.allCases)
    func escalationSignalsOnlyARunningHolderOnManualTime(holder: EscalationHolder) async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent, arguments: holder.agentArguments)
            let account = try await rig.signIn("escalation", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()

            // Act
            let outcome = try await holder.run(rig: rig, agent: agent, account: account.key, first: first)

            // Assert
            #expect(outcome.probesWhileHeld == holder.expectedProbesWhileHeld)
            #expect(!outcome.ownedWhileHeld)
            #expect(outcome.next == first + 1)
            #expect(outcome.agentYields == holder.expectedYields)
            #expect(outcome.agentExit == holder.expectedExit)
        }
    }

    /// The inbox between the roles (backbone 3.5; C3), on the in-process rig: the app owns the account and the agent
    /// stands by on `app.lock`; a send the agent writes into the account's inbox reaches the app through the signal the
    /// agent posts, the app imports it and sends it, and once the rig settled the server holds it exactly once, every
    /// send request of it carrying the transaction ID the agent gave it, the app's store holds it once, and the agent
    /// never owned.
    @Test func inboxCommandOfTheStandbyAgentIsSentOnceByTheOwningAppOnTheRig() async throws {
        try await HostRig.with(named: "standby-inbox") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let twin = InProcessTwin(rig: rig)
            let bob = try rig.model.registerUser("bob")
            let alice = try rig.model.registerUser("alice")
            let room = try await twin.room(createdBy: bob, joining: [alice])
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()

            // Act
            let sent = try await agent.submitSend("from the standby agent", to: room, account: account.key)
            try await rig.time.settle()
            let atServer = rig.serverMessages(in: room).filter { $0.content.field("body")?.textValue == "from the standby agent" }
            let transactions = Set(rig.server.messageTransactions(of: alice))
            let stored = try await app.timeline(of: room, account: account.key).filter { entry in atServer.contains { $0.eventId == entry.event } }

            // Assert
            #expect(atServer.count == 1)
            #expect(transactions == [sent.transaction])
            #expect(stored.map(\.event) == atServer.map(\.eventId))
            #expect(agent.ownership(of: account.key).allSatisfy { $0.state != "owning" })
        }
    }

    /// C66 on the in-process rig: the agent stands by on `app.lock` while the app owns the account and has posted a
    /// notification of bob's message (its reconciler's pass runs once the coalescing window passed); the user signs out
    /// in the app (the host's `logout` line) and the app quits at once. Once the rig settled, the agent never owned the
    /// logging-out account, the wipe completed (the account's directory is gone) and none of the account's
    /// notifications is delivered.
    @Test func agentStandingByNeverOwnsTheAccountTheQuittingAppSignedOutAndTheWipeCompletesOnTheRig() async throws {
        try await HostRig.with(named: "c66-standby") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let twin = InProcessTwin(rig: rig)
            let bob = try rig.model.registerUser("bob")
            let alice = try rig.model.registerUser("alice")
            let room = try await twin.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            _ = try await twin.deliver("before-logout-c66", to: room, as: bob, owner: app)
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            let postedBefore = try rig.center.isDelivered(containing: "before-logout-c66")
            let directory = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)

            // Act
            try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await app.quit()
            // The app's end releases `app.lock` and `owner.lock`; the agent's journal, blocked on one of them, wakes in
            // its own time. Until it left both waits, a settle of the rig could end before the wake and find the
            // journal's work (its `POST /logout`) after it.
            try await agent.settle(waitingOnlyOn: Self.agentWaitsOnceTheAppQuit, what: "\(agent.name) to leave its lock waits once the app quit")
            try await rig.time.settle()
            let agentOwned = agent.ownership(of: account.key).contains { $0.state == "owning" }
            let directoryLeft = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            let delivered = try rig.center.state().delivered.filter {
                $0.request.identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(account.key))
            }

            // Assert
            #expect(postedBefore)
            #expect(!agentOwned)
            #expect(!directoryLeft)
            #expect(delivered.isEmpty)
        }
    }

    /// The external waits an agent member may rest at once no app runs: requests on the wire. A standby on `app.lock`
    /// and a wait for another holder's `owner.lock` are outside waits while an app holds them, and end on their own once
    /// it quit.
    private static let agentWaitsOnceTheAppQuit = HostQuiescence.outsideWaits.subtracting([RoleLock.appStandbyWaitSource, FileLeaseAcquirer.holderWaitSource])

    /// Cross-process visibility of the inbox (backbone 3.5; C3): the app owns the account and the agent stands by on
    /// `app.lock`; a send the agent writes into the account's inbox reaches the app through the relayed signal, the app
    /// imports it and sends it, and once the rig settled the server holds it exactly once with the transaction ID the
    /// agent gave it, the app's store holds it once, and the agent never owned.
    @Test func inboxCommandOfTheStandbyAgentIsSentOnceByTheOwningApp() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            let agent = try await rig.launch(.agent)
            try await rig.settle()
            let poll = try await app.parkedPoll()

            // Act
            let sent = try await agent.submitSend("from the standby agent", to: room, account: account.key)
            try await rig.settle()
            let atServer = try await rig.messages(in: room, as: alice).filter { $0.body == "from the standby agent" }
            try await app.waitForAnswer(to: poll)
            try await rig.settle()
            let stored = try await app.timeline(of: room, account: account.key).filter { entry in atServer.contains { $0.event == entry.event } }

            // Assert
            #expect(atServer.map(\.transaction) == [sent.transaction])
            #expect(stored.map(\.event) == atServer.map(\.event))
            #expect(agent.ownership(of: account.key).allSatisfy { $0.state != "owning" })
        }
    }

    /// C66 at the process boundary: the agent stands by on `app.lock` while the app owns the account and has posted a
    /// notification of bob's message (its reconciler's pass runs once the coalescing window passed); the user signs out
    /// in the app (the host's `logout` line) and the app quits at once. Once the rig settled, the agent never owned the
    /// logging-out account, the wipe completed (the account's directory is gone) and none of the account's
    /// notifications is delivered.
    @Test func agentStandingByNeverOwnsTheAccountTheQuittingAppSignedOutAndTheWipeCompletes() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.settle()
            let poll = try await app.parkedPoll()
            try await rig.post("before-logout-c66", to: room, as: bob, transaction: "before-logout-c66")
            try await app.waitForAnswer(to: poll)
            try await rig.settle()
            try await rig.advance(by: PresentationReconciler.coalescing)
            try await rig.settle()
            let center = CenterRecords(file: rig.center)
            let postedBefore = try center.isDelivered(containing: "before-logout-c66")
            let directory = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)

            // Act
            try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await app.quit()
            try await rig.settle()
            let agentOwned = agent.ownership(of: account.key).contains { $0.state == "owning" }
            let directoryLeft = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            let delivered = try center.state().delivered.filter { $0.request.identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(account.key)) }

            // Assert
            #expect(postedBefore)
            #expect(!agentOwned)
            #expect(!directoryLeft)
            #expect(delivered.isEmpty)
        }
    }
}

/// The holders PN-S34's escalation meets.
enum EscalationHolder: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent owner is stopped with `SIGSTOP`.
    case stopped
    /// The agent owner runs but ignores yield requests (`--ignore-yields`).
    case ignoresYields

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The agent's extra command line.
    var agentArguments: [String] {
        switch self {
        case .stopped: []
        case .ignoresYields: ["--ignore-yields", "true"]
        }
    }

    /// The app's probes of the agent while it held the account. A stopped holder is probed once per 10 s of the app's
    /// awake time (YieldEscalation's idle threshold, polled each second), so 12 times in 2 minutes and 720 times in 2
    /// hours, never in machine sleep, which moves no awake clock, and found stopped each time; a running holder is not
    /// probed before the threshold.
    var expectedProbesWhileHeld: ProbeTally {
        switch self {
        case .stopped: ProbeTally(perStep: [12, 720, 0], answers: ["unconfirmed"])
        case .ignoresYields: ProbeTally(perStep: [0], answers: [])
        }
    }

    /// The reasons of the agent's yields.
    var expectedYields: [String] {
        switch self {
        case .stopped: ["requested"]
        case .ignoresYields: ["terminating"]
        }
    }

    /// How the agent process ended: still running when stopped and resumed; a clean exit after `SIGTERM`.
    var expectedExit: ProcessExit? {
        switch self {
        case .stopped: nil
        case .ignoresYields: .exited(EXIT_SUCCESS)
        }
    }

    /// Runs the case from an agent that owns `account` with `first`, settled.
    func run(rig: ProcessRig, agent: ProcessRigHost, account: AccountKey, first: Int64) async throws -> EscalationOutcome {
        switch self {
        case .stopped:
            try await rig.stop(agent, holdingNone: QuietStop.locks(of: account, root: rig.root))
            let app = try await rig.launch(.app)
            try await rig.settle()
            var perStep: [Int] = []
            for step in [EscalationStep.awake(.seconds(120)), .awake(.seconds(7_200)), .asleep(.seconds(7_200))] {
                let before = app.probes(of: agent.pid).count
                try await step.take(on: rig)
                perStep.append(app.probes(of: agent.pid).count - before)
            }
            let answers = Set(app.probes(of: agent.pid))
            let owned = app.ownership(of: account).contains { $0.state == "owning" }
            try await rig.resume(agent)
            try await rig.settle()
            let next = try await app.waitForOwning(account, after: first)
            try await agent.waitForLeaseEnd(account, generation: first)
            return EscalationOutcome(
                probesWhileHeld: ProbeTally(perStep: perStep, answers: answers), ownedWhileHeld: owned, next: next,
                agentYields: agent.yieldReasons(of: account), agentExit: agent.system.controller.process.exit)
        case .ignoresYields:
            let app = try await rig.launch(.app)
            try await rig.settle()
            try await rig.advance(by: .seconds(8))
            let answers = app.probes(of: agent.pid)
            let tally = ProbeTally(perStep: [answers.count], answers: Set(answers))
            let owned = app.ownership(of: account).contains { $0.state == "owning" }
            try await rig.advance(by: .seconds(2))
            // Read before waiting: without the probe that confirms the headless role no SIGTERM ends the agent's
            // lease, and nothing would end the wait for the app's owning event.
            let probes = app.probes(of: agent.pid)
            guard probes == ["headlessRole"] else {
                throw HarnessFailure.malformed(what: "the app's probes of the agent at the escalation", reason: "\(probes)")
            }
            let next = try await app.waitForOwning(account, after: first)
            let exit = await agent.system.controller.process.exited()
            return EscalationOutcome(
                probesWhileHeld: tally, ownedWhileHeld: owned, next: next, agentYields: agent.yieldReasons(of: account), agentExit: exit)
        }
    }
}

/// One move of the rig's clocks in PN-S34's `stopped` case, settled.
private enum EscalationStep {
    /// Awake time of every host.
    case awake(Duration)
    /// Machine sleep: only the continuous clocks.
    case asleep(Duration)

    /// Moves the clocks and settles.
    func take(on rig: ProcessRig) async throws {
        switch self {
        case .awake(let duration): try await rig.advance(by: duration)
        case .asleep(let duration): try await rig.sleepMachine(for: duration)
        }
        try await rig.settle()
    }
}

/// What a PN-S34 case observed.
struct EscalationOutcome: Sendable {
    /// The app's probes of the agent while the agent held the account.
    let probesWhileHeld: ProbeTally
    /// The app owned while the agent held the account.
    let ownedWhileHeld: Bool
    /// The app's generation once it owned.
    let next: Int64
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// How the agent process ended, `nil` while it runs.
    let agentExit: ProcessExit?
}
