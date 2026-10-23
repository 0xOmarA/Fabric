import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Notifications across owner changes, kills and crash points (PN 1.3, 1.7.5, 1.8.3, 1.8.4; PN-S3, PN-S4, PN-S7,
/// PN-S55, C3): every expected identifier presented once, whichever process decided and whichever added it.
@Suite(.serialized, .scratchDirectory)
struct HandoverNotificationSystemTests {
    /// PN-S3: for five minutes ownership moves every three seconds (the app launched, quit and killed in turn, the
    /// agent killed and relaunched) while nio sends the PN-S1 mix and rotates its Megolm session every ten messages, so
    /// new room keys keep arriving over Olm: afterwards every encrypted message is decrypted, every non-muted message has
    /// exactly one notification identifier with at most one alerting add (later adds are silent replacements), the
    /// muted room has none, and Fabric claimed no one-time key (no Olm session was rebuilt for missing keys).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func handoversEveryThreeSecondsLoseAndDuplicateNothing() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let mix = try await PostingMix.prepare(scenario, through: agent)
            let storm = HandoverStorm(scenario: scenario, agent: agent)
            let sender = StormSender(mix: mix, scenario: scenario)
            let mark = try await scenario.logMark()

            // Act
            async let stormed: Void = storm.run(for: .seconds(300), interval: .seconds(3))
            let sent = try await sender.send(for: .seconds(300), pace: .milliseconds(500))
            try await stormed
            try await storm.settle()
            let owner = await storm.agent
            try await owner.waitForOwning(mix.account.key)
            let outcome = try await StormOutcome.collect(sent, account: mix.account, through: owner, scenario: scenario)
            let claims = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/keys/claim" }

            // Assert
            #expect(outcome.undecrypted.isEmpty)
            #expect(outcome.missing.isEmpty)
            #expect(outcome.duplicated.isEmpty)
            #expect(outcome.realerted.isEmpty)
            #expect(outcome.mutedAdds == 0)
            #expect(claims.isEmpty)
            #expect(await storm.steps.count >= 60)
        }
    }

    /// C3 (EI's crypto side of PN-S3): an encrypted DM whose sender rotates its Megolm session every five messages
    /// while ownership moves every three seconds for five minutes: no message stays undecryptable and no message is
    /// posted twice (one identifier each, at most one alerting add).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func concurrentHandoversEvery3sNoUtdNoDuplicatePost() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("c3", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let storm = HandoverStorm(scenario: scenario, agent: agent)

            // Act
            async let stormed: Void = storm.run(for: .seconds(300), interval: .seconds(3))
            var sent: [SentMessage] = []
            let end = ContinuousClock.now + .seconds(300)
            var index = 0
            while ContinuousClock.now < end {
                if index.isMultiple(of: 5) {
                    _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                }
                let text = BurstText.text("c3 dm", index)
                sent.append(SentMessage(text: text, event: try await bob.sendText(text, to: room), kind: .encrypted))
                index += 1
                try await Task.sleep(for: .milliseconds(400))
            }
            try await stormed
            try await storm.settle()
            let owner = await storm.agent
            try await owner.waitForOwning(account.key)
            let outcome = try await StormOutcome.collect(sent, account: account, through: owner, scenario: scenario)

            // Assert
            #expect(outcome.undecrypted.isEmpty)
            #expect(outcome.missing.isEmpty)
            #expect(outcome.duplicated.isEmpty)
            #expect(outcome.realerted.isEmpty)
            #expect(sent.count > 300)
        }
    }

    /// PN-S4, at each crash point of the ledger and reconciler pipeline (armed in the running agent once it is
    /// steady, so the crash hits the messages' processing): 20 messages in 4 rooms (and, for the removal point, a
    /// receipt of the second session withdrawing an earlier notification) kill the agent at the point; a fresh owner
    /// then gives exactly 20 notifications, each presented once (an add made before the crash is found in the
    /// delivered list and recorded, never added twice), and the withdrawn notification is gone. A presentation may be
    /// followed by silent updates that change its text: under a lazy server (the sweep's `lazy-everywhere`) the sender's
    /// name arrives after the first add labelled the sender by user ID, and the ledger updates the row silently
    /// (PN 1.7.8, 1.7.10). A row updated so before an add the crash or a cut pass left unrecorded is added again
    /// quietly and in place with the same text (PN 1.8.3 step 5, CR-W7-12). `presentOnceWithSilentUpdates(in:)`,
    /// reading each row's revision from the store after the adds, tells both apart from a second post (CR-W13-8).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: PipelineCrash.allCases)
    func killAtEveryLedgerAndReconcilerCrashPointPostsEachMessageOnce(crash: PipelineCrash) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("crash", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            var rooms: [RoomId] = []
            for index in 0..<4 {
                rooms.append(try await scenario.groupRoom(named: "Crash \(index)", by: bob.account, members: [account.user, carol]))
            }
            try await bob.syncOnce()
            let second = try await SecondSession.login(account.user, in: scenario)
            let center = CenterRecords(file: scenario.center)
            let earlier = try await bob.sendText("earlier-s4", to: rooms[0])
            try await center.waitForEvents(["earlier-s4"])
            try await crash.arm(in: agent, center: center, account: account, scenario: scenario)

            // Act
            try await second.receipt(earlier, in: rooms[0])
            var texts: [String] = []
            var events: [EventId] = []
            for index in 0..<20 {
                let text = BurstText.text("s4", index)
                events.append(try await bob.sendText(text, to: rooms[index % 4]))
                texts.append(text)
            }
            try await crash.trigger(CrashTarget(scenario: scenario, center: center, agent: agent, account: account, events: events, bob: bob, room: rooms[0]))
            let crashed = try await agent.waitForCrashPoint(timeout: .seconds(90))
            let next = try await scenario.launch(crash.recoveringRole)
            try await next.waitForOwning(account.key)
            try await center.waitForEvents(texts, timeout: .seconds(120))
            try await center.waitUntilGone(containing: "earlier-s4")
            let store = StoreRows(account, in: scenario)
            try await store.waitUntilPresented()
            let posted = try center.eventAdds(byText: texts)
            let revisions = try store.presentedRevisions()

            // Assert
            #expect(crashed)
            #expect(posted.count == 20)
            #expect(
                posted.values.allSatisfy { $0.presentOnceWithSilentUpdates(in: revisions) },
                "the adds by message: \(posted.mapValues { adds in adds.map { "\($0.request.identifier) r\(revisions.reach(of: $0.request.identifier)) by \($0.presenter) alerts \($0.alerts)" } })")
        }
    }

    /// PN-S7: thirty messages arrive while Fabric is offline, so the reconnecting batch is limited and its gap holds ten
    /// of them; the owner is killed once the gap's notification work is committed and before its fill completes (the
    /// fill's `/messages` request swallowed, or held in flight), and a fresh owner finishes: each of the thirty events
    /// has exactly one candidate, all thirty are notified individually or in a summary, and no identifier is added twice
    /// with an alert.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: GapCrash.allCases)
    func limitedLiveBatchGapIsEvaluatedAfterCrash(crash: GapCrash) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("gap", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let store = StoreRows(account, in: scenario)
            let network = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s7", to: room) }
            let events = try await bob.sendBurst(30, prefix: "s7", to: room)
            let rule = try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), crash.fault)

            // Act
            try await network.end(waking: [agent])
            try await eventually("the gap's notification work is committed", timeout: .seconds(60), interval: .milliseconds(50)) {
                (try? store.gapWorkCount()) ?? 0 > 0
            }
            try await crash.waitUntilReady(scenario)
            try await agent.kill()
            try await scenario.proxy.removeRule(rule)
            _ = try await scenario.proxy.release()
            let next = try await scenario.launch(.agent)
            try await next.waitForOwning(account.key)
            try await scenario.waitForPlaced(events, account: account, through: next)
            try await eventually("every gap event is decided", timeout: .seconds(90), interval: .milliseconds(200)) {
                try store.notifiedCount(of: events) == 30 && store.gapWorkCount() == 0
            }
            let candidates = try store.candidateCount(of: events)
            let adds = try CenterRecords(file: scenario.center).adds().filter { $0.kind == .event }

            // Assert
            #expect(candidates == 30)
            #expect(try store.notifiedCount(of: events) == 30)
            #expect(Dictionary(grouping: adds.alerting, by: \.request.identifier).values.allSatisfy { $0.count == 1 })
        }
    }

    /// PN-S55: a segmented catch-up (300 messages in 15 rooms, two of them mentions, aged ten hours by the proxy's
    /// skewed-age profile) is cut after its first segment, once by the app's terminating yield while the body still
    /// arrives (the agent re-requests from the same `since`) and once by killing the agent after segment 1 (the app
    /// re-requests): across both processes the catch-up is one episode, at most 20 messages are notified individually
    /// and at most one message notification sounds, every message has exactly one candidate, and no episode row is left.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: CatchUpCut.allCases)
    func yieldInTheMiddleOfACatchUpDoesNotDoubleTheEpisodeCap(cut: CatchUpCut) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let night = try await OvernightRooms.prepare(scenario, rooms: 15, cut: cut)
            let events = try await night.sendNight(perRoom: 20, mentionRooms: [0, 1])
            try await scenario.proxy.setProfiles([.skewedAge(age: OvernightRooms.night, timestamp: .zero - OvernightRooms.night, date: nil)])
            try await night.passNight()

            // Act
            let finisher = try await night.cut(cut)
            try await finisher.waitForOwning(night.account.key)
            let store = StoreRows(night.account, in: scenario)
            try await scenario.waitForPlaced(events.flatMap { $0 }, account: night.account, through: finisher, timeout: .seconds(180))
            try await eventually("the episode ends", timeout: .seconds(120), interval: .milliseconds(500)) {
                try store.episodeCount() == 0 && store.notifiedCount(of: events.flatMap { $0 }) == 300
            }
            let adds = try CenterRecords(file: scenario.center).adds()
            let individual = adds.filter { $0.kind == .event }.identifiers
            let sounding = adds.filter { $0.kind == .event || $0.kind == .summary }.sounding

            // Assert
            #expect(individual.count <= 20)
            #expect(individual.count >= 2)
            #expect(sounding.count <= 1)
            #expect(try store.candidateCount(of: events.flatMap { $0 }) == 300)
            #expect(try store.episodeCount() == 0)
        }
    }
}

/// The crash points PN-S4 kills the owner at.
enum PipelineCrash: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// After the final unit of a response committed, before the engine publishes it.
    case afterCommitBeforePublish
    /// After the first segment of a response committed.
    case afterSegment
    /// After the ledger's decision committed, before the reconciler adds it.
    case afterDecisionBeforeAdd
    /// After the first add of a pass, before the pass records it.
    case afterAddBeforeRecord
    /// After a pass's removals, before it ends.
    case afterRemoveBeforePassEnd
    /// In the last pass of a yielding owner, before its first add.
    case midLastPass

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The `crashAt` rule.
    var rule: String {
        switch self {
        case .afterCommitBeforePublish: "sync.afterCommitBeforePublish"
        case .afterSegment: "sync.afterSegment(*)"
        case .afterDecisionBeforeAdd: "notify.afterDecisionBeforeAdd"
        case .afterAddBeforeRecord: "notify.afterAddBeforeRecord(0)"
        case .afterRemoveBeforePassEnd: "notify.afterRemoveBeforePassEnd"
        case .midLastPass: "notify.midLastPass"
        }
    }

    /// The role that recovers: the app for the last pass (a yield to an app is what runs it), otherwise an agent.
    var recoveringRole: HostRoleArgument {
        switch self {
        case .midLastPass: .app
        case .afterCommitBeforePublish, .afterSegment, .afterDecisionBeforeAdd, .afterAddBeforeRecord, .afterRemoveBeforePassEnd: .agent
        }
    }

    /// Arms the point in the running agent. For the last pass the account's silent cross-signing bootstrap (EI 1.12)
    /// is first waited out, so none of its commits (the identity's publication, the own keys' next query, the item's
    /// last evaluation) can wake a reconciler pass later; then the permission is taken away and the agent made to read
    /// it (a wake reads it afresh, PN 1.8.1) before any message arrives, so no pass reuses an earlier `authorized`
    /// reading and the messages' rows stay pending until the yield's last pass.
    func arm(in agent: SystemHost, center: CenterRecords, account: SystemAccount, scenario: SystemScenario) async throws {
        if case .midLastPass = self {
            try await scenario.waitForCrossSigning(of: account, through: agent)
            try center.setAuthorization(.denied)
            try await agent.command("wake")
            try await agent.waitForHealth("notificationsNotAuthorized", of: account.key)
        }
        try await agent.command("crashAt", ["rule": .string(rule)])
    }

    /// What makes the armed point reachable once the messages are sent. For the last pass: the messages are placed,
    /// so their rows are committed and wait under the withheld permission. The agent's network then goes (`Offline`,
    /// flushed by a message of bob's), so no sync response, key query or receipt can commit and wake another pass,
    /// and the agent's reconciler is waited for until it is settled (the `reconciler` line, PN 4.4): every commit so
    /// far, the flush's included, was handled by a pass that has ended, and no pass runs, coalesces or is due, so
    /// every pass that could add before the yield has read the withheld permission. The end of one pass begun after a
    /// mark is no such point: the flush's commit can begin it while a later signal, landing during it, schedules one
    /// more that waits out its coalescing on the host clock the jump below moves, and that pass then adds every row
    /// before the yield. No wake is sent: its signal reaches the reconciler asynchronously, after the wait
    /// could have seen it settled. Only then does the permission come back, and the agent's awake clock is jumped past
    /// twice the authorization monitor's reading interval (PN 1.8.1: a read before adds is reused for one second, on
    /// that clock), so the last pass reads it afresh; the settled reconciler's timed pass lies beyond that jump, so the
    /// jump starts no pass. Then an app launches. The app quits only once it owns the account: it can acquire only after the
    /// agent's lease ended, so by then the agent was asked to yield and its last pass ran (PN 1.3.2, 1.8.3), dying at
    /// the point or not; an app that quit at once could end before it asked the agent to yield, and no last pass would
    /// run. The network comes back for the owner that recovers.
    func trigger(_ target: CrashTarget) async throws {
        guard case .midLastPass = self else {
            return
        }
        try await target.scenario.waitForPlaced(target.events, account: target.account, through: target.agent)
        let offline = try await Offline.begin(target.scenario, account: target.account, through: target.agent) {
            try await target.bob.sendText("flush-s4", to: target.room)
        }
        try await target.agent.waitForSettledReconciler(of: target.account.key, clear: SystemHost.permissionReadingJump)
        try target.center.setAuthorization(.authorized)
        try await target.agent.outlastPermissionReading()
        let app = try await target.scenario.launch(.app)
        try await app.waitForOwning(target.account.key, timeout: .seconds(90))
        try await app.quit()
        try await offline.end(waking: [])
    }
}

/// What PN-S4's trigger works on: the scenario, its center, the armed agent, its account, the messages sent and who
/// flushes the agent's long poll when its network goes.
struct CrashTarget: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The shared notification center.
    let center: CenterRecords
    /// The agent the point is armed in.
    let agent: SystemHost
    /// The agent's account.
    let account: SystemAccount
    /// The messages that must be placed before the trigger.
    let events: [EventId]
    /// The sender of the messages.
    let bob: NioPeer
    /// A room the agent's account shares with bob.
    let room: RoomId
}

/// How PN-S7 stops the gap fill before the owner is killed.
enum GapCrash: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The fill's request never reaches the server (the kill falls after the gap work, before any page).
    case beforeFill
    /// The fill's request reached the server and its answer is held (the kill falls in the middle of the fill).
    case midFill

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The proxy fault on `/messages`.
    var fault: ProxyFault {
        switch self {
        case .beforeFill: .blackHole
        case .midFill: .hold(name: "s7-fill", until: .release)
        }
    }

    /// Waits until the fill's request is in the proxy.
    func waitUntilReady(_ scenario: SystemScenario) async throws {
        try await eventually("the fill's request reaches the proxy", timeout: .seconds(60), interval: .milliseconds(50)) {
            let pending = try await scenario.proxy.pending()
            switch self {
            case .beforeFill: return pending.blackHoles > 0
            case .midFill: return !pending.holds.isEmpty
            }
        }
    }
}

/// One message a storm sender sent.
struct SentMessage: Sendable, Equatable {
    /// Its unique text.
    let text: String
    /// Its event.
    let event: EventId
    /// Which part of the mix it is.
    let kind: MixKind
}

/// The parts of the PN-S1 mix.
enum MixKind: Sendable, Equatable {
    /// A plain group message.
    case plain
    /// An encrypted message.
    case encrypted
    /// A mention.
    case mention
    /// A keyword message.
    case keyword
    /// A message in the muted room.
    case muted
}

/// nio sending the PN-S1 mix round robin, rotating the encrypted room's Megolm session every ten messages.
struct StormSender: Sendable {
    /// The mix's rooms and sender.
    let mix: PostingMix
    /// The scenario.
    let scenario: SystemScenario

    /// Sends for `duration`, one message per `pace`; returns what was sent.
    func send(for duration: Duration, pace: Duration) async throws -> [SentMessage] {
        let end = ContinuousClock.now + duration
        var sent: [SentMessage] = []
        var index = 0
        let kinds: [MixKind] = [.plain, .encrypted, .mention, .keyword, .muted]
        while ContinuousClock.now < end {
            let kind = kinds[index % kinds.count]
            let text = BurstText.text("s3", index)
            if index.isMultiple(of: 10) {
                _ = try await mix.bob.peer.send("ext_ei_rotate", ["room": .string(mix.encrypted.rawValue)])
            }
            let event: EventId =
                switch kind {
                case .plain: try await mix.bob.sendText(text, to: mix.plain)
                case .encrypted: try await mix.bob.sendText(text, to: mix.encrypted)
                case .mention: try await mix.bob.sendMention(text, of: mix.account.user.userID, to: mix.plain)
                case .keyword: try await mix.bob.sendText("\(text) \(PostingMix.keyword)", to: mix.plain)
                case .muted: try await mix.bob.sendText(text, to: mix.muted)
                }
            sent.append(SentMessage(text: text, event: event, kind: kind))
            index += 1
            try await Task.sleep(for: pace)
        }
        return sent
    }
}

/// What a storm left behind.
struct StormOutcome: Sendable {
    /// Encrypted messages without a decrypted body.
    let undecrypted: [String]
    /// Messages that should notify and have no notification.
    let missing: [String]
    /// Messages with more than one notification identifier.
    let duplicated: [String]
    /// Messages whose notification was added with an alert more than once.
    let realerted: [String]
    /// Adds for the muted room's messages.
    let mutedAdds: Int

    /// Waits until every sent message is placed, each encrypted one decrypted (up to two minutes: a key still missing
    /// then is an undecryptable message) and every notifying one has a notification, then collects the outcome.
    static func collect(_ sent: [SentMessage], account: SystemAccount, through owner: SystemHost, scenario: SystemScenario) async throws -> StormOutcome {
        let center = CenterRecords(file: scenario.center)
        let notifying = sent.filter { $0.kind != .muted }
        try await scenario.waitForPlaced(sent.map(\.event), account: account, through: owner, timeout: .seconds(180))
        let encrypted = sent.filter { $0.kind == .encrypted }
        try? await scenario.waitForDecrypted(encrypted.map(\.event), account: account, through: owner, timeout: .seconds(120))
        let states = try await owner.eventStates(encrypted.map(\.event), account: account.key)
        _ = try? await center.waitForEvents(notifying.map(\.text), timeout: .seconds(180))
        let byText = try center.eventAdds(byText: sent.map(\.text))
        return StormOutcome(
            undecrypted: states.filter { $0.body == nil }.map(\.event),
            missing: notifying.map(\.text).filter { byText[$0] == nil },
            duplicated: notifying.map(\.text).filter { (byText[$0]?.identifiers.count ?? 0) > 1 },
            realerted: notifying.map(\.text).filter { (byText[$0]?.alerting.count ?? 0) > 1 },
            mutedAdds: sent.filter { $0.kind == .muted }.reduce(0) { $0 + (byText[$1.text]?.count ?? 0) })
    }
}
