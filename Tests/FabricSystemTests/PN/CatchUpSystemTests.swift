import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Catch-up episodes, gap fills and their limits (PN 1.3.4, 1.7.5, 1.7.7; PN-S51; C5, C53): what an owner presents
/// after a time nobody observed, checked against nio's sends and the ledger's own rows. PN-S51 runs a `FabricHost`
/// against tuwunel; the night scenarios (PN-S5, PN-S6 to PN-S6c, PN-S43, PN-S52) are `CatchUpRigTests`, on the
/// in-process rig with the night crossed by advancing its clocks.
@Suite(.serialized, .scratchDirectory)
struct CatchUpSystemTests {

    /// PN-S51: while the agent owns and is offline, nio sends three DMs and the second session reads the first two; the
    /// server then answers the agent's next continuation with `M_UNKNOWN_POS`: the resync skeleton (one latest event per
    /// room, with receipts) yields exactly one notification, for the unread third DM, and none for the two read ones.
    @Test(.timeLimit(.minutes(6)))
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
}

/// The night scenarios of PN's catch-up (PN 1.3.4, 1.7.5, 1.7.7; PN-S5, PN-S6 to PN-S6c, PN-S43, PN-S52; C5, C53) on
/// the in-process `HostRig`: bob, carol and the account's other device are in-process peers of the rig's server, the
/// night is crossed by moving the rig's clocks (`RigNight`), the server computes every `unsigned.age` from its own
/// clock, and every read follows a settle. Volumes are the smallest that still cross each limit: more than the
/// server's 10-event timeline per room (a gap the notification gap fill closes), more than 3 messages per room and
/// 20 per episode where a cap must bind, past 200 placed events where the gap fill turns `deep`.
@Suite(.scratchDirectory)
struct CatchUpRigTests {
    /// PN-S6: while the app's machine sleeps, 24 messages arrive in each of 5 group rooms (each beyond the server's
    /// 10-event timeline, so each room has a gap), two of them mentions inside the wake response's timeline, and the
    /// account's other device reads room A to its last message: after the wake response and the gap fills nothing is
    /// posted for room A, each mention is posted once, no room has more than 3 individual notifications and the
    /// episode no more than 20, the other rooms have summaries, at most one notification sounds, every sent message has
    /// a candidate, no episode or gap work is left, and the counts are exact (24 notifications in each unread room, the
    /// mention rooms one highlight each, 0 in A).
    @Test func wakeAfterANightInFiveRoomsCapsTheEpisodeAndSkipsTheRoomReadElsewhere() async throws {
        try await HostRig.with(named: "s6-wake") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let rooms = try await catchUp.groupRooms(5)
            let night = try await RigNight.begin(catchUp, flush: rooms[0], rest: .asleep)
            let sent = try await RigSends.send(perRoom: 24, rooms: rooms, mentions: [1: 20, 2: 17], prefix: "s6", in: catchUp)
            try await catchUp.readElsewhere(sent.events[0][23], in: rooms[0])

            // Act
            try await night.end(rest: .asleep)
            let adds = try catchUp.center().adds
            let byText = try catchUp.eventAdds(byText: sent.texts.flatMap { $0 })
            let store = catchUp.store
            let counts = try rooms.map { try store.counts(of: $0) }

            // Assert
            #expect(sent.texts[0].allSatisfy { byText[$0] == nil })
            #expect(byText[sent.texts[1][20]]?.identifiers.count == 1)
            #expect(byText[sent.texts[2][17]]?.identifiers.count == 1)
            #expect(sent.texts.allSatisfy { roomTexts in roomTexts.filter { byText[$0] != nil }.count <= 3 })
            #expect(adds.filter { $0.kind == .event }.identifiers.count <= 20)
            #expect(!adds.filter { $0.kind == .summary }.isEmpty)
            #expect(adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
            #expect(try store.candidateCount(of: sent.all) == 120)
            #expect(try store.gapWorkCount() == 0)
            #expect(try store.episodeCount() == 0)
            #expect(counts.map { $0?.notify } == [0, 24, 24, 24, 24])
            #expect(counts.map { $0?.highlight } == [0, 1, 1, 0, 0])
        }
    }

    /// PN-S6a: only the agent runs (no app member is ever launched); while its machine sleeps a group room receives 30
    /// messages, the 6th mentioning the user, so the wake response's timeline holds the last 10 and the mention lies
    /// behind the gap: the agent's notification gap fill places it and it is notified once (its one candidate shown
    /// individually, or counted in the room's summary once the room's 3 individual slots of the episode are used, PN
    /// 1.7.5), by the agent.
    @Test func agentAloneNotifiesAnOvernightMentionBehindTheGap() async throws {
        try await HostRig.with(named: "s6a-lid") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.groupRooms(1)[0]
            let night = try await RigNight.begin(catchUp, flush: room, rest: .asleep)
            let sent = try await RigSends.send(perRoom: 30, rooms: [room], mentions: [0: 5], prefix: "s6a", in: catchUp)

            // Act
            try await night.end(rest: .asleep)
            let mention = try catchUp.eventAdds(byText: [sent.texts[0][5]])[sent.texts[0][5]] ?? []
            let mentionStates = try catchUp.store.candidateStates(of: sent.events[0][5])

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(mention.allSatisfy { $0.presenter == catchUp.owner.role.name })
            #expect(rig.members.map(\.role) == [.agent])
            #expect(try catchUp.store.candidateCount(of: sent.all) == 30)
            #expect(try catchUp.store.gapWorkCount() == 0)
        }
    }

    /// PN-S6b: while the app's machine sleeps 8 unmuted group rooms receive 24 messages each (8 rooms of 3 individual
    /// slots are more than the episode's 20), five of them with a mention behind their gap: after the wake response and
    /// every gap-fill page the episode has at most 20 individual notifications and at most one message sound; each
    /// mention has one candidate, shown individually or counted in its room's summary; and in no room is a non-mention
    /// message individual while a newer one of the same room is summarised.
    @Test func eightBusyRoomsAndTheirGapFillsShareOneEpisodeCap() async throws {
        try await HostRig.with(named: "s6b-busy") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let rooms = try await catchUp.groupRooms(8)
            let night = try await RigNight.begin(catchUp, flush: rooms[0], rest: .asleep)
            let mentions = [0: 2, 2: 2, 4: 2, 5: 2, 7: 2]
            let sent = try await RigSends.send(perRoom: 24, rooms: rooms, mentions: mentions, prefix: "s6b", in: catchUp)

            // Act
            try await night.end(rest: .asleep)
            let store = catchUp.store
            let adds = try catchUp.center().adds
            let byText = try catchUp.eventAdds(byText: sent.texts.flatMap { $0 })
            let summaries = adds.filter { $0.kind == .summary }
            let mentionOutcomes = try mentions.map { room, index in
                let states = try store.candidateStates(of: sent.events[room][index])
                return (states == [CandidateCode.shown] && byText[sent.texts[room][index]] != nil) || (states == [CandidateCode.summarised] && !summaries.isEmpty)
            }
            let inversions = try store.individualBelowSummarised(excluding: mentions.map { sent.events[$0.key][$0.value] })

            // Assert
            #expect(adds.filter { $0.kind == .event }.identifiers.count <= 20)
            #expect(adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
            #expect(mentionOutcomes == [Bool](repeating: true, count: mentions.count))
            #expect(inversions == 0)
            #expect(try store.candidateCount(of: sent.all) == 192)
            #expect(try store.gapWorkCount() == 0)
        }
    }

    /// PN-S6c: only the agent runs; while its machine sleeps one group room receives 330 messages, the 61st mentioning
    /// the user: the gap fill continues past its first 200 placed events (where its priority turns `deep`) until the gap
    /// is closed, the mention is notified once (its one candidate shown or summarised), every message is placed, and no
    /// summary of the room still says "More messages".
    @Test func agentAloneContinuesADeepGapPastTwoHundredEventsToItsMention() async throws {
        try await HostRig.with(named: "s6c-deep") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.groupRooms(1)[0]
            let night = try await RigNight.begin(catchUp, flush: room, rest: .asleep)
            let sent = try await RigSends.send(perRoom: 330, rooms: [room], mentions: [0: 60], prefix: "s6c", in: catchUp)

            // Act
            try await night.end(rest: .asleep)
            let store = catchUp.store
            let mention = try catchUp.eventAdds(byText: [sent.texts[0][60]])[sent.texts[0][60]] ?? []
            let mentionStates = try store.candidateStates(of: sent.events[0][60])
            let latestSummaries = Dictionary(grouping: try catchUp.center().adds.filter { $0.kind == .summary }, by: \.request.identifier).compactMap { $0.value.last }

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(latestSummaries.allSatisfy { !$0.text.contains("More messages") })
            #expect(try store.placedCount(of: sent.all) == 330)
            #expect(try store.gapWorkCount() == 0)
        }
    }

    /// PN-S52, for a join on another device and for a join by Fabric's own command (Accept on the invite notification):
    /// the agent shows an invite to a room with three messages of history; the room is joined; while the machine sleeps
    /// 25 messages arrive, the 3rd mentioning the user, so the wake response is limited with the join behind its gap:
    /// the mention is notified once (its one candidate shown or summarised), no pre-join message has a candidate, the gap
    /// work ends (at the join), and every message of the night has a candidate.
    @Test(arguments: RigJoinPath.allCases)
    func joinThenANightNotifiesTheMentionAfterTheJoinOnly(path: RigJoinPath) async throws {
        try await HostRig.with(named: "s52-\(path.rawValue)") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let team = try await catchUp.bob.createRoom(inviting: [catchUp.carol.userId], encrypted: false)
            try await catchUp.carol.join(team)
            var history: [EventId] = []
            for index in 0..<3 {
                history.append(try await catchUp.bob.send(text: BurstText.text("history-s52", index), in: team))
            }
            try await catchUp.bob.invite(catchUp.account.user.userId, to: team)
            try await catchUp.settlePresented()
            let invite = try #require(try catchUp.center().adds.first { $0.kind == .invite })
            try await path.join(team, invite: invite, in: catchUp)
            let flushRoom = try await catchUp.groupRooms(1)[0]
            let night = try await RigNight.begin(catchUp, flush: flushRoom, rest: .asleep)
            let sent = try await RigSends.send(perRoom: 25, rooms: [team], mentions: [0: 2], prefix: "s52", in: catchUp)

            // Act
            try await night.end(rest: .asleep)
            let store = catchUp.store
            let mention = try catchUp.eventAdds(byText: [sent.texts[0][2]])[sent.texts[0][2]] ?? []
            let mentionStates = try store.candidateStates(of: sent.events[0][2])

            // Assert
            #expect(mentionStates == [CandidateCode.shown] || mentionStates == [CandidateCode.summarised])
            #expect(mention.identifiers.count <= 1)
            #expect(try store.candidateCount(of: history) == 0)
            #expect(try store.gapWork(in: team).isEmpty)
            #expect(try store.candidateCount(of: sent.events[0]) == 25)
        }
    }

    /// PN-S43 (relaunch): the app owns, then quits, and nobody owns the account while the machine sleeps 10 hours; bob
    /// sends 4 messages into each of 10 group rooms meanwhile (40 in all, more than the episode's 20 and the rooms' 3).
    /// The next app acquires in the morning: the window from the receipt the last owner stored with the position is the
    /// night, over the 120 s bound, so every message is catch-up by its age: at most 20 individual notifications, at
    /// most 3 in any room, at least one, at most one sound, and no candidate left undecided.
    @Test func appRelaunchedAfterANightNobodyOwnedPresentsTheNightAsOneCatchUp() async throws {
        try await HostRig.with(named: "s43-relaunch") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let rooms = try await catchUp.groupRooms(10)
            _ = try await catchUp.owner.quit()
            let sent = try await RigSends.send(perRoom: 4, rooms: rooms, prefix: "s43", in: catchUp)
            try await rig.time.sleepMachine(for: .seconds(36_000))

            // Act
            let next = try await rig.launch(.app)
            _ = try await next.waitForOwning(catchUp.account.key)
            try await catchUp.settlePresented()
            let byText = try catchUp.eventAdds(byText: sent.texts.flatMap { $0 })
            let individual = try next.member.environment.center.state().adds.filter { $0.kind == .event }
            let undecided = try catchUp.store.undecidedCount(of: sent.all)

            // Assert
            #expect(individual.identifiers.count <= 20)
            #expect(individual.identifiers.count >= 1)
            #expect(sent.texts.allSatisfy { roomTexts in roomTexts.filter { byText[$0] != nil }.count <= 3 })
            #expect(try next.member.environment.center.state().adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
            #expect(try catchUp.store.candidateCount(of: sent.all) == 40)
            #expect(undecided == 0)
        }
    }

    /// PN-S5 (attack R1-P14): the agent's network is gone while its machine stays awake for 240 s, and bob sends a
    /// message every 11 s of it, 20 in all; the first response after the outage carries the last 10 (the server's
    /// timeline) and the gap fill the first 10. The window runs from the last response before the outage, 240 s, over
    /// the 120 s bound, so each message is classified by the age the server reports: with ages reported (240 s less 11 s
    /// per message), exactly the 9 messages younger than 120 s are live and each is shown individually, and the 11
    /// older ones are catch-up, at most 3 of them individual and the rest in the room's summary; with no ages reported
    /// (a server that leaves `unsigned.age` out), nothing proves a message young and all 20 are catch-up. Every
    /// message has one candidate and is notified, and at most one notification sounds.
    @Test(arguments: OutageAges.allCases)
    func awakeOutageResponseSplitsLiveAndCatchUpByAge(_ ages: OutageAges) async throws {
        try await HostRig.with(named: "s5-outage-\(ages.rawValue)") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.groupRooms(1)[0]
            rig.server.shape(.sync, .unsignedAge(ages.script))
            rig.server.shape(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/"), .unsignedAge(ages.script))
            let night = try await RigNight.begin(catchUp, flush: room, rest: .awake)
            var events: [EventId] = []
            for index in 0..<20 {
                events.append(try await catchUp.bob.send(text: BurstText.text("s5", index), in: room))
                try await rig.time.advance(by: .seconds(11))
            }

            // Act
            try await night.end(after: .seconds(20), rest: .awake)
            let store = catchUp.store
            let arrivals = try events.map { try store.arrivals(of: $0) }
            let states = try events.map { try store.candidateStates(of: $0) }
            let byText = try catchUp.eventAdds(byText: (0..<20).map { BurstText.text("s5", $0) })
            let liveShown = (0..<20).filter { arrivals[$0] == [ArrivalCode.live] }
            let caughtUpShown = (0..<20).filter { arrivals[$0] == [ArrivalCode.catchUp] && states[$0] == [CandidateCode.shown] }
            let caughtUpSummarised = (0..<20).filter { arrivals[$0] == [ArrivalCode.catchUp] && states[$0] == [CandidateCode.summarised] }
            let liveAddedOnce = liveShown.filter { states[$0] == [CandidateCode.shown] && byText[BurstText.text("s5", $0)]?.identifiers.count == 1 }

            // Assert
            #expect(liveShown == ages.live)
            #expect(liveAddedOnce == ages.live)
            #expect(caughtUpShown.count <= 3)
            #expect(caughtUpShown.count + caughtUpSummarised.count == 20 - ages.live.count)
            #expect(try store.candidateCount(of: events) == 20)
            #expect(try store.notifiedCount(of: events) == 20)
            #expect(try catchUp.center().adds.filter { $0.kind == .event || $0.kind == .summary }.sounding.count <= 1)
        }
    }
}

/// How the server reports the messages' ages in PN-S5.
enum OutageAges: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// As a real server computes them, from its clock.
    case reported
    /// Left out, as a minimal server may.
    case omitted

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The server's shaping.
    var script: AgeScript {
        switch self {
        case .reported: .fromServerClock
        case .omitted: .removed
        }
    }

    /// The indices of the messages that are live: those under 120 s old at the response, when ages are reported.
    var live: [Int] {
        switch self {
        case .reported: Array(11..<20)
        case .omitted: []
        }
    }
}

/// How the room of PN-S52 is joined.
enum RigJoinPath: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The account's other device joins at the server.
    case otherDevice
    /// Accept on the invite notification: Fabric's own join command.
    case ownCommand

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Joins `room` and settles the rig.
    func join(_ room: RoomId, invite: CenterAdd, in catchUp: CatchUpRig) async throws {
        switch self {
        case .otherDevice:
            try await catchUp.otherDevice.join(room)
        case .ownCommand:
            let arguments: [JSONObject.Member] = [
                JSONObject.Member(key: "identifier", value: .string(invite.request.identifier.rawValue)),
                JSONObject.Member(key: "category", value: .string(invite.request.category.rawValue)),
                JSONObject.Member(key: "action", value: "accept"),
                JSONObject.Member(key: "activation", value: .string(invite.request.activation.text)),
            ]
            _ = try await catchUp.owner.command("respond", .object(JSONObject(members: arguments)))
        }
        try await catchUp.rig.time.settle()
    }
}

extension StoreRows {
    /// How many pairs of catch-up candidates, in one room, have a non-excluded one shown individually below (older
    /// than) a summarised one: what "older events never appear individually beside a summary of newer ones" forbids
    /// for an episode's gap-fill pages (PN 1.7.5). A live candidate (one shown before the night) is no part of it.
    func individualBelowSummarised(excluding events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            """
            SELECT COUNT(*) FROM notify_candidate AS i JOIN notify_candidate AS s ON s.room_nid = i.room_nid
            WHERE i.state = 5 AND i.presentation = 1 AND s.state = 6 AND i.arrival = 2 AND s.arrival = 2 AND i.stream_order < s.stream_order
            AND i.subject_nid NOT IN (SELECT event_nid FROM event_ref WHERE event_id IN (\(list)))
            """)
    }

    /// The arrival class codes (`notify_candidate.arrival`) of `event`'s candidates.
    func arrivals(of event: EventId) throws -> [Int64] {
        try values(
            "SELECT c.arrival FROM notify_candidate AS c JOIN event_ref AS e ON e.event_nid = c.subject_nid WHERE e.event_id = '\(event.rawValue)'"
        ).compactMap { Int64($0) }
    }

    /// How many candidates of `events` still wait for a decision: for decryption, context or the catch-up's episode.
    func undecidedCount(of events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            """
            SELECT COUNT(*) FROM notify_candidate AS c JOIN event_ref AS e ON e.event_nid = c.subject_nid
            WHERE e.event_id IN (\(list)) AND c.state IN (1, 2, 3)
            """)
    }
}

/// `notify_candidate.arrival` codes (PN 1.3.4, `ArrivalClass`).
enum ArrivalCode {
    /// `live`.
    static let live: Int64 = 1
    /// `catchUp`.
    static let catchUp: Int64 = 2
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
