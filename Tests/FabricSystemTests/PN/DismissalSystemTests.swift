import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Dismissed subjects and invites (PN 1.7.3, 1.7.5, 1.7.8, 1.8.2, 1.8.3, 1.8.5; PN-S12a, PN-S21; attacks R1-IC-05, R1-B9):
/// what the user removed is never presented again, whatever happens afterwards.
@Suite(.serialized, .scratchDirectory)
struct DismissalSystemTests {
    /// PN-S12a: 40 messages, 3 room summaries (a night's catch-up into three rooms) and one quarantine alert are
    /// posted; the user dismisses 25 messages, 2 summaries and the alert. Then, step by step: an edit of a dismissed
    /// message; a handover to an app and back; an app update in the primary mode (shared list) and in the
    /// `codeIdentityBoundList` mode; the next night's catch-up into the rooms with dismissed summaries; a repeated
    /// quarantine an hour later on the homeserver clock (the proxy shifts the `Date` header). After every step no
    /// dismissed subject was added again and the 15 other messages are delivered; the summary rooms get a summary of a
    /// new generation, the quarantined room an alert of a new generation. Finally, in the third room, the summary is
    /// dismissed while its gap fill still runs, and a summary of a newer generation follows with the later pages'
    /// messages. A run of `notify.prune` at retention zero (the host's `prune` line) after the edit removes the
    /// dismissed rows before the later steps.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func dismissedNotificationsAreNeverPresentedAgain() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let world = try await DismissalWorld.prepare(scenario)
            try await world.postEverything()
            let dismissed = try await world.dismiss()

            // Act
            var stepChecks: [DismissalCheck] = []
            for step in DismissalStep.allCases {
                try await step.run(world)
                stepChecks.append(try await world.check(dismissed, after: step))
            }
            let midFill = try await world.dismissSummaryMidFill()

            // Assert
            #expect(stepChecks.allSatisfy { $0.redisplayed.isEmpty })
            #expect(stepChecks.allSatisfy { $0.missingOthers.isEmpty })
            #expect(try world.summaryGenerations(of: world.summaryRooms[0]).count >= 2)
            #expect(try world.summaryGenerations(of: world.summaryRooms[1]).count >= 2)
            #expect(try world.center.adds(of: .quarantineAlert).identifiers.count >= 2)
            #expect(midFill.newerGenerationAdded)
        }
    }

    /// The name `sharedRoom` gives the flush room. Its own invite may be posted (and withdrawn at the join) when the
    /// agent syncs between the setup's invite and join, which is right and not what this test counts.
    private static let flushRoomName = "Shared"

    /// PN-S21: with only the agent running, an invite is posted once with the inviter's name and the room's name from
    /// the invite's stripped state, and no `/context` or `/event` request is made for it; an invite and the user's join
    /// that arrive in one gappy batch after an outage post no invite.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func inviteNotifiesOnceFromStrippedStateWithoutFetch() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("invited", through: agent)
            let bob = try await scenario.peer("bob")
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let mark = try await scenario.logMark()

            // Act
            _ = try await bob.createRoom(name: "Stripped Room S21", encryption: .plain, invite: [account.user.userID])
            let invite = try await center.waitForAdd("the invite notification") { $0.kind == .invite && !$0.text.contains(Self.flushRoomName) }
            let fetches = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/context/") || $0.path.contains("/event/") }
            let offline = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s21", to: flushRoom) }
            let gappy = try await bob.createRoom(name: "Gappy Room S21", encryption: .plain, invite: [account.user.userID])
            try await SecondSession.login(account.user, in: scenario).join(gappy)
            _ = try await bob.sendBurst(25, prefix: "gappy-s21", to: gappy)
            try await offline.end(waking: [agent])
            try await scenario.waitForJoined([gappy], account: account, through: agent)
            let marker = try await bob.sendText("marker-s21", to: flushRoom)
            try await scenario.waitForPlaced([marker], account: account, through: agent)
            let invites = try center.adds(of: .invite).filter { !$0.text.contains(Self.flushRoomName) }

            // Assert
            #expect(invites.identifiers.count == 1)
            #expect(invite.text.contains("Stripped Room S21"))
            #expect(invite.text.contains(String(bob.account.userID.rawValue.dropFirst().prefix { $0 != ":" })))
            #expect(fetches.isEmpty)
            #expect(!invites.contains { $0.text.contains("Gappy Room S21") })
        }
    }
}

/// The rooms and messages of PN-S12a.
struct DismissalWorld: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The agent owner.
    let agent: SystemHost
    /// The account.
    let account: SystemAccount
    /// The sender.
    let bob: NioPeer
    /// The room of the 40 individual messages.
    let individual: RoomId
    /// The three summary rooms.
    let summaryRooms: [RoomId]
    /// The quarantined room.
    let quarantined: RoomId
    /// The room of the marker messages that make the owner run a pass after each step.
    let markers: RoomId

    /// The center.
    var center: CenterRecords {
        CenterRecords(file: scenario.center)
    }

    /// Signs the user in through an agent and builds the rooms.
    static func prepare(_ scenario: SystemScenario) async throws -> DismissalWorld {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signedIn("dismiss", through: agent)
        let bob = try await scenario.peer("bob")
        let carol = try await scenario.registerUser("carol")
        let rooms = try await scenario.groupRooms(6, named: "Dismiss", by: bob.account, members: [account.user, carol])
        try await scenario.waitForJoined(rooms, account: account, through: agent)
        try await bob.syncOnce()
        return DismissalWorld(
            scenario: scenario, agent: agent, account: account, bob: bob, individual: rooms[0], summaryRooms: Array(rooms[1...3]), quarantined: rooms[4],
            markers: rooms[5])
    }

    /// The text of individual message `index`.
    static func individualText(_ index: Int) -> String {
        BurstText.text("s12a individual", index)
    }

    /// Posts the 40 individual messages, a night's catch-up into the summary rooms (10 messages each) and the
    /// quarantine alert.
    func postEverything() async throws {
        _ = try await bob.sendBurst(40, prefix: "s12a individual", to: individual)
        try await center.waitForEvents((0..<40).map(Self.individualText), timeout: .seconds(120))
        try await night(messages: 10, rooms: summaryRooms, prefix: "s12a first night")
        try await eventually("the three summaries are posted", timeout: .seconds(120), interval: .milliseconds(200)) {
            try summaryRooms.allSatisfy { try !summaryGenerations(of: $0).isEmpty }
        }
        try await quarantine(prefix: "s12a quarantined")
    }

    /// Dismisses 25 individual messages, the summaries of the first two summary rooms and the alert; returns their
    /// identifiers.
    func dismiss() async throws -> [NotificationIdentifier] {
        var identifiers: [NotificationIdentifier] = []
        for index in 0..<25 {
            identifiers.append(try center.identifier(containing: Self.individualText(index)))
        }
        for room in summaryRooms.prefix(2) {
            if let latest = try summaryGenerations(of: room).last {
                identifiers.append(latest)
            }
        }
        if let alert = try center.adds(of: .quarantineAlert).last?.request.identifier {
            identifiers.append(alert)
        }
        for identifier in identifiers {
            try center.dismiss(identifier)
        }
        try await marker("dismissed")
        return identifiers
    }

    /// Sends a marker message and waits for its notification, so a pass ran after everything before it.
    func marker(_ name: String) async throws {
        let text = "s12a marker \(name)"
        try await bob.sendText(text, to: markers)
        try await center.waitForEvents([text], timeout: .seconds(120))
    }

    /// The distinct summary identifiers of `room`, in generation order.
    func summaryGenerations(of room: RoomId) throws -> [NotificationIdentifier] {
        let nid = try StoreRows(account, in: scenario).roomNid(room)
        let adds = try center.adds(of: .summary).filter { $0.roomNid == nid }
        return adds.sorted { ($0.summaryGeneration ?? 0) < ($1.summaryGeneration ?? 0) }.map(\.request.identifier).reduce(into: []) { list, identifier in
            if !list.contains(identifier) {
                list.append(identifier)
            }
        }
    }

    /// A night (no network for over 120 s, ages skewed) during which `rooms` receive `messages` each.
    func night(messages: Int, rooms: [RoomId], prefix: String) async throws {
        let owner = try await currentOwner()
        let night = try await Night.begin(scenario, account: account, through: owner) { try await bob.sendText("\(prefix) flush", to: markers) }
        let sent = try await NightSends.send(perRoom: messages, rooms: rooms, mentions: [:], prefix: prefix, account: account, bob: bob, scenario: scenario)
        try await night.end(waking: [owner])
        try await sent.waitUntilSettled(through: owner, store: StoreRows(account, in: scenario))
        try await scenario.proxy.setProfiles([])
    }

    /// Quarantines the quarantined room's next delta (a message from bob) and waits for the alert.
    func quarantine(prefix: String, dateShift: Duration? = nil) async throws {
        let before = try center.adds(of: .quarantineAlert).identifiers.count
        if let dateShift {
            try await scenario.proxy.setProfiles([.skewedAge(age: .zero, timestamp: .zero, date: dateShift)])
        }
        let fault = try await Quarantine.inject(into: quarantined, in: scenario) { try await bob.sendText("\(prefix) flush", to: markers) }
        try await bob.sendText("\(prefix) message", to: quarantined)
        try await eventually("a new quarantine alert", timeout: .seconds(120), interval: .milliseconds(200)) {
            try center.adds(of: .quarantineAlert).identifiers.count > before
        }
        try await fault.stop()
    }

    /// The host owning the account now: the agent, which every step leaves owning.
    func currentOwner() async throws -> SystemHost {
        try await agent.waitForOwning(account.key, timeout: .seconds(120))
        return agent
    }

    /// The step's check: dismissed subjects added again, and others no longer delivered.
    func check(_ dismissed: [NotificationIdentifier], after step: DismissalStep) async throws -> DismissalCheck {
        try await marker(step.rawValue)
        let state = try center.state()
        var others: [String] = []
        for index in 25..<40 where !state.isDelivered(try center.identifier(containing: Self.individualText(index))) {
            others.append(Self.individualText(index))
        }
        return DismissalCheck(redisplayed: try dismissed.filter { try center.addsAfterDismissal(of: $0) > 0 }, missingOthers: others)
    }

    /// The final part: a night's catch-up of 150 messages into the third summary room, whose gap fill pages are each
    /// slowed by 3 s; as soon as the room's summary is shown it is dismissed; a summary of a newer generation follows.
    func dismissSummaryMidFill() async throws -> MidFillOutcome {
        let room = summaryRooms[2]
        let slow = try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), .delay(.seconds(3), at: .firstByte))
        let owner = try await currentOwner()
        let night = try await Night.begin(scenario, account: account, through: owner) { try await bob.sendText("s12a mid flush", to: markers) }
        let summariesBefore = try summaryGenerations(of: room).count
        let addsBefore = try center.adds().count
        let sent = try await NightSends.send(perRoom: 150, rooms: [room], mentions: [:], prefix: "s12a mid", account: account, bob: bob, scenario: scenario)
        try await night.end(waking: [owner])
        let nid = try StoreRows(account, in: scenario).roomNid(room)
        let shown = try await eventuallyFinds("the room's summary during the fill", timeout: .seconds(120), interval: .milliseconds(50)) {
            try center.adds().dropFirst(addsBefore).last { $0.kind == .summary && $0.roomNid == nid }
        }
        try center.dismiss(shown.request.identifier)
        try await scenario.proxy.removeRule(slow)
        try await sent.waitUntilSettled(through: owner, store: StoreRows(account, in: scenario))
        try await marker("mid fill")
        let after = try summaryGenerations(of: room)
        let newer = after.count > summariesBefore && after.last != shown.request.identifier
        let readded = try center.addsAfterDismissal(of: shown.request.identifier)
        return MidFillOutcome(newerGenerationAdded: newer && readded == 0)
    }
}

/// The steps of PN-S12a after the dismissals.
enum DismissalStep: String, Sendable, CaseIterable {
    /// bob edits a dismissed message.
    case editDismissed
    /// The owner runs `notify.prune` with both retention windows at zero, so the dismissed rows are pruned.
    case pruneAtLoweredRetention
    /// An app launches and owns.
    case handoverToApp
    /// The app quits and the agent owns.
    case handoverToAgent
    /// An app of another build owns (shared list) and quits.
    case updatePrimary
    /// An app of a third build that lists none of the previous builds' notifications owns and quits.
    case updateCodeIdentityBound
    /// The next night's catch-up into the summary rooms whose summaries were dismissed.
    case nextNight
    /// The room is quarantined again an hour later on the homeserver clock.
    case repeatedQuarantine

    /// Runs the step.
    func run(_ world: DismissalWorld) async throws {
        switch self {
        case .editDismissed:
            let original = try await world.scenario.serverMessages(in: world.individual, as: world.bob.account).first { event in
                (try? event.member("content").decode(String.self, at: "body")) == DismissalWorld.individualText(0)
            }
            guard let original else {
                throw HarnessFailure.malformed(what: "the room's history", reason: "the first message is missing")
            }
            let event = try original.decode(EventId.self, at: "event_id")
            try await world.bob.sendEdit(of: event, body: "s12a edited", to: world.individual)
        case .pruneAtLoweredRetention:
            let owner = try await world.currentOwner()
            try await owner.command("prune", ["account": .string(world.account.key.rawValue), "retainedDecisions": 0, "retainedCommits": 0])
        case .handoverToApp:
            let app = try await world.scenario.launch(.app)
            try await app.waitForOwning(world.account.key)
            try await world.marker("app owns")
            try await app.quit()
        case .handoverToAgent:
            _ = try await world.currentOwner()
        case .updatePrimary:
            let app = try await world.scenario.launch(.app, arguments: ["--build-id", "02"])
            try await app.waitForOwning(world.account.key)
            try await world.marker("build 02")
            try await app.quit()
        case .updateCodeIdentityBound:
            let app = try await world.scenario.launch(.app, arguments: ["--build-id", "03", "--delivered-list", "codeIdentityBound"])
            try await app.waitForOwning(world.account.key)
            try await world.marker("build 03")
            try await app.quit()
        case .nextNight:
            try await world.night(messages: 5, rooms: Array(world.summaryRooms.prefix(2)), prefix: "s12a second night")
        case .repeatedQuarantine:
            try await world.quarantine(prefix: "s12a requarantined", dateShift: .seconds(3_700))
            try await world.scenario.proxy.setProfiles([])
        }
    }
}

/// One step's check of PN-S12a.
struct DismissalCheck: Sendable {
    /// Dismissed identifiers that were added again.
    let redisplayed: [NotificationIdentifier]
    /// Texts of the 15 other messages that are no longer delivered.
    let missingOthers: [String]
}

/// What the mid-fill dismissal showed.
struct MidFillOutcome: Sendable {
    /// A summary of a newer generation followed, and the dismissed one was not added again.
    let newerGenerationAdded: Bool
}
