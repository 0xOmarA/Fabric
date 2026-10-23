import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Catch-up episodes, gap fills and their limits (PN 1.3.4, 1.7.5, 1.7.7; PN-S5, PN-S6, PN-S6a, PN-S6b, PN-S6c,
/// PN-S43, PN-S51, PN-S52; C5, C53): what an owner presents after a time nobody observed, checked against nio's sends
/// and the ledger's own rows.
@Suite(.serialized, .scratchDirectory)
struct CatchUpSystemTests {
    /// PN-S5, over four minutes of an awake network outage (every request swallowed) rather than ten: 20 messages in one
    /// room spread over the outage; when the network returns (a path change), the response's window exceeds 120 s, so
    /// the messages sent more than 130 s before it are catch-up (at most 3 of them individual, the rest summarised) and
    /// those sent less than 110 s before it are live (each individual); every message is notified exactly once,
    /// individually or in the summary, and at most one message notification sounds.
    ///
    /// "Before it" is bounded on both sides, so the split does not depend on how long the machine takes to send the
    /// first request after the outage: with the path unsatisfied (no request leaves), the black hole gives way to a hold
    /// of the next answer, so the server made that answer after `before` (the path coming back) and before `restored`
    /// (the hold seen); each message was stamped after its send began and before it returned. A message counted live is
    /// younger than 110 s at the answer, one counted caught up older than 130 s, by the age Fabric reads: the sweep's
    /// `skewed-age` profile adds its shift to every age, and under `spec-minimum` the server sends no `unsigned.age`, so
    /// an event of unknown age in a window over 120 s is catch-up (PN 1.3.4: nothing proves it young) and every message
    /// counts as caught up.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func blackholedNetworkWhileAwakeNotifiesEveryEventOnceUnderThe120sRule() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("outage", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Outage", by: bob.account, members: [account.user, carol])
            try await bob.syncOnce()
            let offline = try await Offline.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s5", to: room) }
            let start = ContinuousClock.now
            var sends: [TimedSend] = []

            // Act
            for index in 0..<20 {
                let due = start + .seconds(11 * index)
                try await Task.sleep(until: due)
                let text = BurstText.text("s5", index)
                let began = ContinuousClock.now
                let event = try await bob.sendText(text, to: room)
                sends.append(TimedSend(text: text, event: event, began: began, at: ContinuousClock.now))
            }
            try await Task.sleep(until: start + .seconds(240))
            try await app.command("path")
            let answer = try await scenario.proxy.addRule(SystemSync.continuation, .hold(name: "s5-restored", until: .release), times: 1)
            try await scenario.proxy.removeRule(offline.rule)
            let before = ContinuousClock.now
            try await app.command("path", ["interface": "en1"])
            try await eventually("the first answer after the outage is held", timeout: .seconds(60), interval: .milliseconds(20)) {
                !(try await scenario.proxy.pending().holds.isEmpty)
            }
            let restored = ContinuousClock.now
            try await scenario.proxy.removeRule(answer)
            _ = try await scenario.proxy.release(name: "s5-restored")
            let store = StoreRows(account, in: scenario)
            try await scenario.waitForPlaced(sends.map(\.event), account: account, through: app)
            try await eventually("every message is decided", timeout: .seconds(60), interval: .milliseconds(200)) {
                try store.notifiedCount(of: sends.map(\.event)) == 20
            }
            try await store.waitUntilPresented()
            let byText = try CenterRecords(file: scenario.center).eventAdds(byText: sends.map(\.text))
            let shift: Duration? =
                switch HarnessEnvironment.current.profileSweep.age {
                case .unchanged: .zero
                case .shifted(let shift): shift
                case .omitted: nil
                }
            let live = shift.map { shift in sends.filter { $0.began.duration(to: restored) + shift < .seconds(110) } } ?? []
            let caughtUp = shift.map { shift in sends.filter { $0.at.duration(to: before) + shift > .seconds(130) } } ?? sends
            let sounding = try CenterRecords(file: scenario.center).adds().filter { $0.kind == .event || $0.kind == .summary }.sounding

            // Assert
            #expect(try store.candidateCount(of: sends.map(\.event)) == 20)
            #expect(live.allSatisfy { byText[$0.text]?.identifiers.count == 1 })
            #expect(caughtUp.filter { byText[$0.text] != nil }.count <= 3)
            #expect(!caughtUp.isEmpty)
            #expect(sounding.count <= 1)
        }
    }

    /// PN-S6: during a simulated sleep (no network for more than 120 s, ages skewed) 200 messages arrive in 5 group rooms
    /// (40 each, beyond the 20-event timeline limit, so each room has a gap), two of them mentions in the wake response's
    /// timeline, and the second
    /// session reads room A: after the wake response and the gap fills, nothing is posted for room A, both mentions are
    /// individual, no room has more than 3 individual notifications and the episode no more than 20, the other rooms
    /// have summaries, at most one notification sounds, every sent event has a candidate, no episode or gap work is
    /// left, and the counts are exact (40 notifications in each unread room, the mention rooms one highlight each, 0 in A).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func wakeAfterSleepAppliesCatchUpLimitsAndSkipsReadRooms() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let user = try await scenario.registerUser("sleep")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = try await scenario.groupRooms(5, named: "Sleep", by: bob.account, members: [user, carol])
            let account = try await scenario.provision(user, through: app)
            let second = try await SecondSession.login(user, in: scenario)
            let night = try await Night.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s6", to: rooms[0]) }
            let sent = try await NightSends.send(perRoom: 40, rooms: rooms, mentions: [1: 35, 2: 30], prefix: "s6", account: account, bob: bob, scenario: scenario)
            try await second.receipt(sent.events[0][39], in: rooms[0])

            // Act
            try await night.end(waking: [app])
            let store = StoreRows(account, in: scenario)
            try await sent.waitUntilSettled(through: app, store: store)
            let adds = try CenterRecords(file: scenario.center).adds()
            let byText = try CenterRecords(file: scenario.center).eventAdds(byText: sent.texts.flatMap { $0 })
            let counts = try rooms.map { try store.counts(of: $0) }

            // Assert
            #expect(sent.texts[0].allSatisfy { byText[$0] == nil })
            #expect(byText[sent.texts[1][35]]?.identifiers.count == 1)
            #expect(byText[sent.texts[2][30]]?.identifiers.count == 1)
            #expect(sent.texts.allSatisfy { roomTexts in roomTexts.filter { byText[$0] != nil }.count <= 3 })
            #expect(adds.filter { $0.kind == .event }.identifiers.count <= 20)
            #expect(!adds.filter { $0.kind == .summary }.isEmpty)
            #expect(adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
            #expect(try store.candidateCount(of: sent.events.flatMap { $0 }) == 200)
            #expect(counts.map { $0?.notify } == [0, 40, 40, 40, 40])
            #expect(counts.map { $0?.highlight } == [0, 1, 1, 0, 0])
        }
    }

    /// PN-S6a: only the agent runs (no app host is ever started); overnight a group room receives 180 messages, the 60th
    /// mentioning the user, so the wake response's timeline holds the last 20 and the mention lies behind the gap: the
    /// agent's notification gap fill places it and it is notified once (its one candidate shown individually, or counted
    /// in the room's summary once the room's 3 individual slots of the episode are used, PN 1.7.5).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func agentOnlyOvernightGapMentionIsNotifiedWithoutTheApp() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("lid", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Lid", by: bob.account, members: [account.user, carol])
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s6a", to: room) }
            let sent = try await NightSends.send(perRoom: 180, rooms: [room], mentions: [0: 59], prefix: "s6a", account: account, bob: bob, scenario: scenario)

            // Act
            try await night.end(waking: [agent])
            try await sent.waitUntilSettled(through: agent, store: StoreRows(account, in: scenario))
            let mention = try CenterRecords(file: scenario.center).eventAdds(byText: [sent.texts[0][59]])[sent.texts[0][59]] ?? []
            let mentionStates = try StoreRows(account, in: scenario).candidateStates(of: sent.events[0][59])

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(mention.allSatisfy { $0.presenter == "agent" })
            #expect(try RunningHosts.roles(on: scenario.root) == ["agent"])
        }
    }

    /// PN-S6b: overnight 60 unmuted group rooms receive 40 messages each, five of them with a mention behind their gap:
    /// after the wake response and every gap-fill page the episode has at most 20 individual notifications and at most
    /// one message sound; each mention has one candidate, shown individually or counted in its room's summary; and in no
    /// room is
    /// a non-mention message individual while a newer one of the same room is summarised.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func manyBusyRoomsAndTheirGapFillsShareOneEpisodeCap() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let user = try await scenario.registerUser("busy")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = try await scenario.groupRooms(60, named: "Busy", by: bob.account, members: [user, carol])
            let account = try await scenario.provision(user, through: app)
            let night = try await Night.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s6b", to: rooms[0]) }
            let mentions = [3: 5, 11: 5, 23: 5, 37: 5, 52: 5]
            let sent = try await NightSends.send(perRoom: 40, rooms: rooms, mentions: mentions, prefix: "s6b", account: account, bob: bob, scenario: scenario)

            // Act
            try await night.end(waking: [app])
            let store = StoreRows(account, in: scenario)
            try await sent.waitUntilSettled(through: app, store: store, timeout: .seconds(300))
            let center = CenterRecords(file: scenario.center)
            let adds = try center.adds()
            let byText = try center.eventAdds(byText: sent.texts.flatMap { $0 })
            let summaries = adds.filter { $0.kind == .summary }
            let mentionOutcomes = try mentions.map { room, index in
                let states = try store.candidateStates(of: sent.events[room][index])
                return (states == [CandidateCode.shown] && byText[sent.texts[room][index]] != nil) || (states == [CandidateCode.summarised] && !summaries.isEmpty)
            }
            let mentionEvents = mentions.map { sent.events[$0.key][$0.value] }
            let inversions = try store.individualBelowSummarised(excluding: mentionEvents)

            // Assert
            #expect(adds.filter { $0.kind == .event }.identifiers.count <= 20)
            #expect(adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
            #expect(mentionOutcomes.allSatisfy { $0 })
            #expect(inversions == 0)
        }
    }

    /// PN-S6c: only the agent runs; overnight one group room receives 450 messages, the 100th mentioning the user: the
    /// gap fill continues past its first 200 events (where its priority turns `deep`) until the gap is closed, the
    /// mention is notified once (its one candidate shown or summarised), every message is placed, and no summary of the
    /// room still says "More messages".
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func agentOnlyDeepGapMentionIsNotified() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("deep", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Deep", by: bob.account, members: [account.user, carol])
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s6c", to: room) }
            let sent = try await NightSends.send(perRoom: 450, rooms: [room], mentions: [0: 99], prefix: "s6c", account: account, bob: bob, scenario: scenario)

            // Act
            try await night.end(waking: [agent])
            let store = StoreRows(account, in: scenario)
            try await sent.waitUntilSettled(through: agent, store: store, timeout: .seconds(300))
            let center = CenterRecords(file: scenario.center)
            let mention = try center.eventAdds(byText: [sent.texts[0][99]])[sent.texts[0][99]] ?? []
            let mentionStates = try store.candidateStates(of: sent.events[0][99])
            let latestSummaries = Dictionary(grouping: try center.adds(of: .summary), by: \.request.identifier).compactMap { $0.value.last }

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(latestSummaries.allSatisfy { !$0.text.contains("More messages") })
            #expect(try store.gapWorkCount() == 0)
        }
    }

    /// PN-S43, in three scenarios. (1) The app quits while the agent cannot read the sealing key; 300 messages arrive
    /// in 10 rooms over a night (ages skewed ten hours, the machine's clock ten hours on: `OvernightRooms`); the app
    /// relaunches: catch-up limits, at most 20 individual and 3 per room, no more than one sound. (2) The agent is
    /// killed and five messages arrive seconds before an app launches: its first response's window runs from the
    /// receipt the agent stored with the position (BB CR-W13-4), seconds, so each is individual whether or not the
    /// server sends `unsigned.age` (the sweep's `spec-minimum` leaves it out). (3) An awake
    /// network outage of over 120 s with ages skewed three hours: the room's 30 messages get the catch-up limits (at most
    /// 3 individual).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: UnobservedNight.allCases)
    func acquisitionAfterUnobservedNightClassifiesByAge(night: UnobservedNight) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let prepared = try await night.prepare(scenario)

            // Act
            let outcome = try await night.finish(prepared, scenario: scenario)

            // Assert
            #expect(outcome.individualTotal <= night.individualLimit)
            #expect(outcome.individualPerRoom.allSatisfy { $0 <= night.perRoomLimit })
            #expect(outcome.individualTotal >= night.individualMinimum)
            #expect(outcome.sounding <= night.soundLimit)
            #expect(outcome.undecided == 0)
        }
    }

    /// PN-S51: while the agent owns and is offline, nio sends three DMs and the second session reads the first two; the
    /// server then answers the agent's next continuation with `M_UNKNOWN_POS`: the resync skeleton (one latest event per
    /// room, with receipts) yields exactly one notification, for the unread third DM, and none for the two read ones.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func streamResetSkeletonNotifiesNewestUnreadOnly() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("reset", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let second = try await SecondSession.login(account.user, in: scenario)
            let offline = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s51", to: flushRoom) }
            let addsBefore = try center.adds().count
            try await bob.sendText("dm-1-s51", to: room)
            let second2 = try await bob.sendText("dm-2-s51", to: room)
            try await bob.sendText("dm-3-s51", to: room)
            try await second.receipt(second2, in: room)
            try await scenario.proxy.addRule(
                SystemSync.continuation, .replace(ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN_POS", "error": "Unknown position"])), forward: .never),
                times: 1)

            // Act
            try await offline.end(waking: [agent])
            let posted = try await center.waitForEvents(["dm-3-s51"])
            try await bob.sendText("marker-s51", to: room)
            try await center.waitForEvents(["marker-s51"])
            let resetAdds = try center.adds().dropFirst(addsBefore).filter { add in
                add.kind == .event && !add.text.contains("marker-s51") && !add.text.contains("flush-s51")
            }

            // Assert
            #expect(posted["dm-3-s51"]?.count == 1)
            #expect(resetAdds.count == 1, "adds after the reset: \(resetAdds.map { "\($0.request.identifier), sound \($0.request.sound), \($0.request.content)" })")
            #expect(try center.eventAdds(containing: "dm-1-s51").isEmpty)
            #expect(try center.eventAdds(containing: "dm-2-s51").isEmpty)
        }
    }

    /// PN-S52, for a join on another device and for a join by Fabric's own command (Accept on the invite
    /// notification): the agent shows an invite to a room with ten messages of history; the room is joined; during a
    /// sleep 60 messages arrive, the 15th mentioning the user, so the wake response is limited with the join behind its
    /// gap: the mention is notified once (its one candidate shown or summarised), no pre-join message has a candidate, and
    /// the gap work ends (at the join).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)), arguments: JoinPath.allCases)
    func joinOnAnotherDeviceThenLimitedBatchNotifiesPostJoinMention(path: JoinPath) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("joiner", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let team = try await scenario.groupRoom(named: "Team", by: bob.account, members: [carol])
            let history = try await bob.sendBurst(10, prefix: "history-s52", to: team)
            try await bob.invite(account.user.userID, to: team)
            let center = CenterRecords(file: scenario.center)
            let invite = try await center.waitForAdd("the invite notification") { $0.kind == .invite }
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await path.join(team, invite: invite, account: account, through: agent, scenario: scenario)
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s52", to: flushRoom) }
            let sent = try await NightSends.send(perRoom: 60, rooms: [team], mentions: [0: 14], prefix: "s52", account: account, bob: bob, scenario: scenario)

            // Act
            try await night.end(waking: [agent])
            let store = StoreRows(account, in: scenario)
            try await sent.waitUntilSettled(through: agent, store: store)
            let mention = try center.eventAdds(byText: [sent.texts[0][14]])[sent.texts[0][14]] ?? []
            let mentionStates = try store.candidateStates(of: sent.events[0][14])

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(try store.candidateCount(of: history) == 0)
            #expect(try store.gapWork(in: team).isEmpty)
            #expect(try store.candidateCount(of: sent.events[0]) == 60)
        }
    }
}

/// One message sent at a known moment.
struct TimedSend: Sendable {
    /// Its text.
    let text: String
    /// Its event.
    let event: EventId
    /// When nio's send began: the server stamped the event later.
    let began: ContinuousClock.Instant
    /// When nio's send returned: the server had stamped the event by then.
    let at: ContinuousClock.Instant
}

/// A night's messages, sent at the server as bob (faster than through nio, and as unencrypted as the rooms).
struct NightSends: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// Event IDs by room, in sending order.
    let events: [[EventId]]
    /// Texts by room, in sending order.
    let texts: [[String]]

    /// Sends `perRoom` messages into each of `rooms`, message `mentions[r]` of room `r` mentioning the user.
    static func send(
        perRoom: Int, rooms: [RoomId], mentions: [Int: Int], prefix: String, account: SystemAccount, bob: NioPeer, scenario: SystemScenario
    ) async throws -> NightSends {
        var events: [[EventId]] = []
        var texts: [[String]] = []
        for (roomIndex, room) in rooms.enumerated() {
            var roomEvents: [EventId] = []
            var roomTexts: [String] = []
            for index in 0..<perRoom {
                let text = BurstText.text("\(prefix) r\(roomIndex)", index)
                let content: JSONValue =
                    mentions[roomIndex] == index
                    ? ["msgtype": "m.text", "body": .string("\(account.user.userID.rawValue) \(text)"),
                        "m.mentions": ["user_ids": [.string(account.user.userID.rawValue)]]]
                    : ["msgtype": "m.text", "body": .string(text)]
                roomEvents.append(try await scenario.sendDirect("m.room.message", content, to: room, as: bob.account))
                roomTexts.append(text)
            }
            events.append(roomEvents)
            texts.append(roomTexts)
        }
        return NightSends(scenario: scenario, account: account, events: events, texts: texts)
    }

    /// Waits until every message is placed, has a candidate, no gap work or episode is left, and the reconciler has
    /// given the presenter every decided row, so the center's journal holds every add the decisions call for.
    func waitUntilSettled(through host: SystemHost, store: StoreRows, timeout: Duration = .seconds(180)) async throws {
        let all = events.flatMap { $0 }
        try await scenario.waitForPlaced(all, account: account, through: host, timeout: timeout)
        try await eventually("the catch-up settles", timeout: timeout, interval: .milliseconds(500)) {
            try store.candidateCount(of: all) == all.count && store.gapWorkCount() == 0 && store.episodeCount() == 0
        }
        try await store.waitUntilPresented()
    }
}

/// How the room of PN-S52 is joined.
enum JoinPath: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The second session joins at the server.
    case otherDevice
    /// Accept on the invite notification: Fabric's own join command, applied locally.
    case ownCommand

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Joins `room` and waits until `host` holds the join.
    func join(_ room: RoomId, invite: CenterAdd, account: SystemAccount, through host: SystemHost, scenario: SystemScenario) async throws {
        switch self {
        case .otherDevice:
            try await SecondSession.login(account.user, in: scenario).join(room)
        case .ownCommand:
            try await host.respond(to: invite, action: "accept")
        }
        try await eventually("the join is applied", timeout: .seconds(60), interval: .milliseconds(200)) {
            await host.holdsJoin(of: room, account: account, members: 3)
        }
    }
}

/// PN-S43's three nights nobody observed.
enum UnobservedNight: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The app relaunches after a night the agent could not own.
    case appRelaunch
    /// An app takes over seconds after the agent died.
    case freshHandover
    /// A long awake outage.
    case awakeOutage

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The most individual notifications allowed.
    var individualLimit: Int {
        switch self {
        case .appRelaunch: 20
        case .freshHandover: 5
        case .awakeOutage: 3
        }
    }

    /// The fewest individual notifications expected.
    var individualMinimum: Int {
        switch self {
        case .appRelaunch: 1
        case .freshHandover: 5
        case .awakeOutage: 1
        }
    }

    /// The most individual notifications in one room.
    var perRoomLimit: Int {
        switch self {
        case .appRelaunch, .awakeOutage: 3
        case .freshHandover: 5
        }
    }

    /// The most sounding message notifications.
    var soundLimit: Int {
        switch self {
        case .appRelaunch, .awakeOutage: 1
        case .freshHandover: 5
        }
    }

    /// Sets the night up; returns what `finish` needs.
    func prepare(_ scenario: SystemScenario) async throws -> PreparedNight {
        switch self {
        case .appRelaunch:
            let night = try await OvernightRooms.prepare(scenario, rooms: 10, cut: .appQuits)
            let sent = try await NightSends.send(
                perRoom: 30, rooms: night.rooms, mentions: [:], prefix: "s43a", account: night.account, bob: night.bob, scenario: scenario)
            try await scenario.proxy.setProfiles([.skewedAge(age: OvernightRooms.night, timestamp: .zero - OvernightRooms.night, date: nil)])
            try await night.passNight()
            return PreparedNight(account: night.account, sent: sent, owner: nil, night: nil)
        case .freshHandover:
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("fresh", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = [
                try await scenario.groupRoom(named: "Fresh A", by: bob.account, members: [account.user, carol]),
                try await scenario.groupRoom(named: "Fresh B", by: bob.account, members: [account.user, carol]),
            ]
            try await scenario.waitForJoined(rooms, account: account, through: agent)
            try await agent.kill()
            let sent = try await NightSends.send(perRoom: 5, rooms: [rooms[0]], mentions: [:], prefix: "s43b", account: account, bob: bob, scenario: scenario)
            return PreparedNight(account: account, sent: sent, owner: nil, night: nil)
        case .awakeOutage:
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("awake", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Awake", by: bob.account, members: [account.user, carol])
            let offline = try await Offline.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s43c", to: room) }
            let night = Night.awake(offline, owner: app)
            let sent = try await NightSends.send(perRoom: 30, rooms: [room], mentions: [:], prefix: "s43c", account: account, bob: bob, scenario: scenario)
            return PreparedNight(account: account, sent: sent, owner: app, night: night)
        }
    }

    /// Lets the next owner catch up and collects what it presented.
    func finish(_ prepared: PreparedNight, scenario: SystemScenario) async throws -> NightOutcome {
        let owner: SystemHost
        switch self {
        case .appRelaunch:
            owner = try await scenario.launch(.app, arguments: OvernightRooms.morningArguments)
        case .freshHandover:
            owner = try await scenario.launch(.app)
        case .awakeOutage:
            guard let app = prepared.owner, let night = prepared.night else {
                throw HarnessFailure.malformed(what: "the outage", reason: "no owner")
            }
            try await night.end(waking: [], skew: .seconds(10_800))
            try await app.command("path", ["interface": "en0"])
            owner = app
        }
        try await owner.waitForOwning(prepared.account.key)
        let store = StoreRows(prepared.account, in: scenario)
        try await prepared.sent.waitUntilSettled(through: owner, store: store)
        let center = CenterRecords(file: scenario.center)
        let byText = try center.eventAdds(byText: prepared.sent.texts.flatMap { $0 })
        let all = prepared.sent.events.flatMap { $0 }
        return NightOutcome(
            individualTotal: byText.count, individualPerRoom: prepared.sent.texts.map { texts in texts.filter { byText[$0] != nil }.count },
            sounding: try center.adds().filter { $0.kind == .event || $0.kind == .summary }.sounding.count,
            undecided: all.count - Int(try store.notifiedCount(of: all)))
    }
}

/// A prepared PN-S43 night.
struct PreparedNight: Sendable {
    /// The account.
    let account: SystemAccount
    /// The night's messages.
    let sent: NightSends
    /// The owner that stays (the outage case).
    let owner: SystemHost?
    /// The outage (the outage case).
    let night: Night?
}

/// What an owner presented after a night.
struct NightOutcome: Sendable {
    /// Messages with an individual notification.
    let individualTotal: Int
    /// The same, by room.
    let individualPerRoom: [Int]
    /// Message and summary notifications that sounded.
    let sounding: Int
    /// Messages neither individual nor summarised.
    let undecided: Int
}

extension SystemScenario {
    /// Waits until `host` holds the user's join of each of `rooms`, each with at least two members.
    func waitForJoined(_ rooms: [RoomId], account: SystemAccount, through host: SystemHost) async throws {
        try await eventually("\(rooms.count) rooms are joined", timeout: .seconds(60), interval: .milliseconds(200)) {
            for room in rooms {
                guard await host.holdsJoin(of: room, account: account, members: 2) else {
                    return false
                }
            }
            return true
        }
    }
}

extension SystemHost {
    /// Whether this host holds the user's join of `room` with at least `members` joined members: the user's own
    /// membership is `join` and its member rows or the server's `m.joined_member_count` count that many. A lazy server
    /// withholds the member events of members who sent nothing in the batch, the user's own included (DC 6.10, the
    /// sweep's `lazy-everywhere`), so the member rows alone never show such a join, while the section of the response
    /// still says the user joined.
    func holdsJoin(of room: RoomId, account: SystemAccount, members: Int64) async -> Bool {
        guard let state = try? await probe("room", account: account.key, room: room),
            (try? state.decode(Int64.self, at: "own")) == OwnMembershipCode.joined
        else {
            return false
        }
        let rows = (try? state.decode(Int64.self, at: "joined")) ?? 0
        let server = (try? state.decode(Int64.self, at: "serverJoined")) ?? 0
        return max(rows, server) >= members
    }
}

/// `room_meta.own_membership` codes (DC 9.1, `OwnMembership`).
enum OwnMembershipCode {
    /// `joined`.
    static let joined: Int64 = 1
}

extension StoreRows {
    /// How many pairs, in one room, have a non-excluded candidate shown individually below (older than) a summarised one:
    /// what "no older message is individual beside a summary of newer ones" forbids (PN 1.7.5).
    func individualBelowSummarised(excluding events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            """
            SELECT COUNT(*) FROM notify_candidate AS i JOIN notify_candidate AS s ON s.room_nid = i.room_nid
            WHERE i.state = 5 AND i.presentation = 1 AND s.state = 6 AND i.stream_order < s.stream_order
            AND i.subject_nid NOT IN (SELECT event_nid FROM event_ref WHERE event_id IN (\(list)))
            """)
    }
}

/// The `FabricHost` processes running on a test root, read from the process table with `/bin/ps` (the oracle of "no
/// app process exists", PN-S6a).
enum RunningHosts {
    /// The `--host-role` values of the hosts whose command line names `root`.
    static func roles(on root: URL) throws -> Set<String> {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-ax", "-o", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let path = root.path(percentEncoded: false)
        return Set(
            String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.contains("FabricHost") && $0.contains(path) }.compactMap { line in
                line.split(separator: " ").first { $0.hasPrefix("--host-role=") }.map { String($0.dropFirst("--host-role=".count)) }
            })
    }
}
