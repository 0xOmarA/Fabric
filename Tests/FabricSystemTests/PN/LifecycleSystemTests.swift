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
import FabricTestTime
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

    /// An agent told to stop while its teardown is still writing its status (here held at that commit, as a busy
    /// machine leaves it) quits before its stop bound: the advance by the bound that follows the stop moves no clock
    /// until the rig is at rest, so the teardown's local work ends at the instant of the stop, as it does in a few
    /// milliseconds of a real machine's five seconds. The rig's advance took its first step at once instead: the
    /// stop path had armed its bound, the step went straight to it, and the agent ended `.bounded` with its leases
    /// still ending (PN-S41's soft logout, whose restarts ended `.bounded` on a loaded machine).
    @Test func anAgentStoppedWhileItsTeardownStillWritesQuitsBeforeItsBound() async throws {
        try await HostRig.with(named: "stop-mid-teardown") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let agent = catchUp.owner
            try await catchUp.settlePresented()
            let patterns = RigSoftLogout.begin(catchUp)
            try await rig.time.advance(by: RigSoftLogout.longPoll)
            try await catchUp.settlePresented()
            let statusCommit = "shared.agentStatus.beforeCommit"
            let reached = agent.scope.boundaries.filter { $0.point.name == statusCommit }.count
            let held = CrashPause(listedAs: Self.heldCommit)
            agent.scope.arm(CrashScopeRule(name: statusCommit, match: .occurrence(reached + 1), action: .pause(held)))

            // Act
            agent.signalTerminate()
            _ = await held.arrival()
            await Self.untilTheStopBoundIsArmed(on: agent)
            let settlesBegun = rig.time.settlesBegun.count
            let advancing = Task { try await rig.time.advance(by: HostMember.agentStopBound) }
            await rig.time.settlesBegun.wait(atLeast: settlesBegun + 1)
            held.release()
            try await advancing.value
            let end = await agent.runEnd()
            for pattern in patterns {
                rig.server.stopAnswering(pattern)
            }

            // Assert
            #expect(end == .quit)
        }
    }

    /// The external wait the held status commit's task is listed under.
    private static let heldCommit = "test.heldStatusCommit"

    /// Returns once `agent`'s stop bound sleeps on its continuous clock: read at each new sleeper of the clock, never
    /// polled.
    private static func untilTheStopBoundIsArmed(on agent: RigHost) async {
        let clock = agent.time.continuous
        while !clock.sleepers.contains(where: { $0.label == "host.stopBound" }) {
            await clock.sleepers(atLeast: clock.sleeperCount + 1)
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
    /// the call reject reach the server once each; the receipt is private, because a notification's process cannot read
    /// the conversation's Send Read Receipts switch yet, `ReceiptKindRule`, and no public receipt names the event), and the click asks for exactly one activation (navigation in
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
            let receipt = try await catchUp.elsewhere.ownReceipt(in: room, type: "m.read.private")
            let publicReceipt = try await catchUp.elsewhere.ownReceipt(in: room)
            let activations = hosts.receiver.events(named: place.activationEvent).count

            // Assert
            #expect(outcomes.click.hasPrefix("activated("))
            #expect(rejects.count == 1)
            #expect(rejects.first?.sender == catchUp.account.user.userId.rawValue)
            #expect(replies.count == 1)
            #expect(receipt == readEvent)
            #expect(publicReceipt != readEvent)
            #expect(activations == 1)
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

    /// A call's hang-up the quitting app could not send in time is sent by the agent, once: the app placed a call (its
    /// invite went out from this device), the call's `m.call.hangup` is in the account's inbox on the call's own lane (as
    /// the app's calls record it) and the app has not heard of it (its signals are paused), the app quits, and the agent
    /// standing by takes the account over, imports the inbox at once and sends the hang-up. The server holds exactly one
    /// hang-up, with the app's party: the agent's own pass over calls no window owns leaves this call to the queued one.
    @Test func callHangUpTheQuittingAppLeftInTheInboxIsSentOnceByTheAgent() async throws {
        try await HostRig.with(named: "quit-hangup") { rig in
            // Arrange
            let (app, agent, account, room, alice) = try await Self.placedCall("quit-call", on: rig)
            let hangUp = Self.callEvent("m.call.hangup", in: room, call: "quit-call", content: [
                "call_id": "quit-call", "version": "1", "party_id": "alice-party", "reason": "user_hangup",
            ])

            // Act
            rig.signals.pause(app.identity.pid)
            _ = try await agent.command("submit", ["account": .string(account.rawValue), "event": hangUp])
            _ = try await app.quit()
            rig.signals.resume(app.identity.pid)
            _ = try await agent.waitForOwning(account)
            try await rig.time.settle()
            let hangUps = rig.model.timeline(of: room).filter { $0.type == "m.call.hangup" }

            // Assert
            #expect(hangUps.map(\.callID) == ["quit-call"])
            #expect(hangUps.map(\.sender) == [alice.userId.rawValue])
            #expect(agent.ownership(of: account).contains { $0.state == "owning" })
        }
    }

    /// The background part hangs up a call no window owns: the app placed a call and ended without hanging it up (as a
    /// crash or a kill leaves it; here the in-process app has no call window, so its quit sends nothing), and the agent
    /// that takes the account over finds the call this device placed unsettled and sends its `m.call.hangup`, once, with
    /// the app's party and `user_hangup`, so the other side's ring ends.
    @Test func theAgentHangsUpACallThisMacPlacedThatNoWindowOwns() async throws {
        try await HostRig.with(named: "orphan-call") { rig in
            // Arrange
            let (app, agent, account, room, alice) = try await Self.placedCall("orphan-call", on: rig)

            // Act
            _ = try await app.quit()
            _ = try await agent.waitForOwning(account)
            try await rig.time.settle()
            let hangUps = rig.model.timeline(of: room).filter { $0.type == "m.call.hangup" }

            // Assert
            #expect(hangUps.map(\.callID) == ["orphan-call"])
            #expect(hangUps.map(\.sender) == [alice.userId.rawValue])
            #expect(hangUps.map { $0.content.field("party_id")?.textValue } == ["alice-party"])
            #expect(hangUps.map { $0.content.field("reason")?.textValue } == ["user_hangup"])
        }
    }

    /// The background part hangs up a call answered on this Mac that no window owns: bob calls alice, the app answers
    /// (its `m.call.answer` sent from this device and synced back, so the store holds the call answered by the own user),
    /// and the app ends without hanging up; the agent that takes the account over sends the call's `m.call.hangup` once,
    /// with the party of this Mac's answer.
    @Test func theAgentHangsUpACallThisMacAnsweredThatNoWindowOwns() async throws {
        try await HostRig.with(named: "orphan-answer") { rig in
            // Arrange
            let (app, agent, account, room, alice, bob) = try await Self.appAndAgent(on: rig)
            _ = try await RigClient(server: rig.server, account: bob).call(
                .put, "rooms/\(RigPath.segment(room.rawValue))/send/m.call.invite/bob-invite",
                body: CallEvents.invite(callID: "answered-call", lifetime: 90_000, partyID: "bob-party"))
            try await rig.time.settle()
            let answer = Self.callEvent("m.call.answer", in: room, call: "answered-call", content: CallEvents.answer(callID: "answered-call", partyID: "alice-party"))
            _ = try await app.command("submit", ["account": .string(account.rawValue), "event": answer])
            try await rig.time.settle()
            let answered = rig.model.timeline(of: room).filter { $0.type == "m.call.answer" }.map(\.sender)

            // Act
            _ = try await app.quit()
            _ = try await agent.waitForOwning(account)
            try await rig.time.settle()
            let hangUps = rig.model.timeline(of: room).filter { $0.type == "m.call.hangup" }

            // Assert
            #expect(answered == [alice.userId.rawValue])
            #expect(hangUps.map(\.callID) == ["answered-call"])
            #expect(hangUps.map(\.sender) == [alice.userId.rawValue])
            #expect(hangUps.map { $0.content.field("party_id")?.textValue } == ["alice-party"])
        }
    }

    /// An app and an agent standing by on one rig with alice signed in through the app, and the room bob created with her.
    private static func appAndAgent(on rig: HostRig) async throws -> (RigHost, RigHost, AccountKey, RoomId, ModelAccount, ModelAccount) {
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
        return (app, agent, account.key, room, alice, bob)
    }

    /// An app and an agent standing by on one rig, alice signed in through the app, and alice's call `call` to bob placed
    /// from the app's device: its invite sent and synced back, so the store holds the call with its transaction.
    private static func placedCall(_ call: String, on rig: HostRig) async throws -> (RigHost, RigHost, AccountKey, RoomId, ModelAccount) {
        let (app, agent, account, room, alice, _) = try await appAndAgent(on: rig)
        let invite = callEvent("m.call.invite", in: room, call: call, content: CallEvents.invite(callID: call, lifetime: 90_000, partyID: "alice-party"))
        _ = try await app.command("submit", ["account": .string(account.rawValue), "event": invite])
        try await rig.time.settle()
        #expect(rig.model.timeline(of: room).filter { $0.type == "m.call.invite" }.map(\.callID) == [call])
        return (app, agent, account, room, alice)
    }

    /// The `submit` form of a call event of `call` in `room`, on the call's own lane, as the app's calls send it.
    private static func callEvent(_ type: String, in room: RoomId, call: String, content: JSONValue) -> JSONValue {
        ["room": .string(room.rawValue), "type": .string(type), "kind": "callSignal", "call": .string(call), "content": content]
    }

    /// C66 on the in-process rig: the agent stands by on `app.lock` while the app owns the account and has posted a
    /// notification of bob's message (its reconciler's pass runs once the coalescing window passed); the user signs out
    /// in the app (the host's `logout` line) and the app quits at once. Once the rig settled, the agent never owned the
    /// logging-out account, the wipe completed (the account's directory is gone) and none of the account's
    /// notifications is delivered.
    ///
    /// The agent hears of the logout (the `accountsChanged` the line posts) only once the app has quit and the agent has
    /// left its lock waits: signals between processes arrive when they arrive, and in this order the agent's standby
    /// ends before its journal runs, so only the stage check under the lock keeps it from owning the account. Heard at
    /// once, the agent's own journal would wipe the account first and the stage check would never be reached (a
    /// stage check that admitted a logging-out account passed that way, and failed this test and the processes' alike).
    ///
    /// The rig settles only once the agent has left its lock waits (`agentWaitsOnceTheAppQuit`), twice: the app's end
    /// releases `app.lock` and `owner.lock` and the agent, blocked on one of them, wakes in its own time; once it heard
    /// of the logout, its journal and its ownership attempt take `owner.lock` in turn, each blocking on the other's
    /// `flock`. A settle of the rig counts a lock wait as one only another member ends, so it could end before such a
    /// wake and find the agent's work after it.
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
            rig.signals.pause(agent.identity.pid)
            try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await app.quit()
            try await agent.settle(waitingOnlyOn: Self.agentWaitsOnceTheAppQuit, what: "\(agent.name) to leave its lock waits once the app quit")
            rig.time.stimulus()
            rig.signals.resume(agent.identity.pid)
            try await agent.settle(waitingOnlyOn: Self.agentWaitsOnceTheAppQuit, what: "\(agent.name) to run its journal once it heard of the logout")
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
    /// and a wait for another holder's `owner.lock` are outside waits while an app holds them; once it quit, each ends on
    /// its own or is a wait on a lock another task of the agent holds.
    private static let agentWaitsOnceTheAppQuit = HostQuiescence.outsideWaits.subtracting([RoleLock.appStandbyWaitSource, FileLeaseAcquirer.holderWaitSource])
}
