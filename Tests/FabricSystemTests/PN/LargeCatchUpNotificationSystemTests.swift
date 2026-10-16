import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Catch-ups over many rooms (PN 1.7.4 steps 9 to 11, 1.7.5, 1.7.7, 1.9; PN-S48, PN-S54; attack R1-P4, R2-INTEGRITY-07):
/// the gap work, the order and concurrency of its fills, and a ring in a large response.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpNotificationSystemTests {
    /// PN-S48: overnight 300 rooms become limited (21 messages each), 200 of them muted by override rules: gap work is
    /// created for none of the muted rooms and for the 100 others (and at most the flush room besides, unmuted too,
    /// when a gap of its own is placed after its horizon), never more than 2 gap-fill requests are in flight (each slowed by a second at the
    /// proxy), the two-member rooms are filled first (all 20 are among the first 40 rooms filled: the rooms of the
    /// response's first segment may start filling before the later segments' rows exist, and after that the queue goes
    /// by priority), and each unmuted mention behind a gap is notified once (its one
    /// candidate shown individually or counted in its room's summary).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func overnightCatchUpOverManyRoomsIsBounded() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let user = try await scenario.registerUser("many")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let pairs = try await scenario.groupRooms(20, named: "Pair", by: bob.account, members: [user])
            let groups = try await scenario.groupRooms(80, named: "Group", by: bob.account, members: [user, carol])
            let muted = try await scenario.groupRooms(200, named: "Muted", by: bob.account, members: [user, carol])
            for room in muted {
                try await PushRules.mute(room, for: user, in: scenario)
            }
            let account = try await scenario.provision(user, through: agent)
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s48", to: flushRoom) }
            let rooms = pairs + groups + muted
            let mentionRooms = [20: 2, 35: 2, 50: 2, 65: 2, 80: 2]
            let sent = try await NightSends.send(perRoom: 21, rooms: rooms, mentions: mentionRooms, prefix: "s48", account: account, bob: bob, scenario: scenario)
            try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), .delay(.seconds(1), at: .firstByte))
            let mark = try await scenario.logMark()

            // Act
            try await night.end(waking: [agent])
            let watch = try await GapFillWatch.observe(scenario: scenario, store: StoreRows(account, in: scenario), since: mark) {
                let synced = try await scenario.syncLog(since: mark).count
                return try StoreRows(account, in: scenario).gapWorkCount() == 0 && synced > 0
            }
            let unmutedEvents = Array(sent.events.prefix(100).joined())
            try await scenario.waitForPlaced(unmutedEvents, account: account, through: agent, timeout: .seconds(900))
            let center = CenterRecords(file: scenario.center)
            let byText = try center.eventAdds(byText: mentionRooms.map { sent.texts[$0.key][$0.value] })
            let summaries = try center.adds(of: .summary)
            let store = StoreRows(account, in: scenario)
            let mentionNotified = try mentionRooms.map { room, index in
                let states = try store.candidateStates(of: sent.events[room][index])
                return (states == [CandidateCode.shown] && byText[sent.texts[room][index]]?.identifiers.count == 1)
                    || (states == [CandidateCode.summarised] && !summaries.isEmpty)
            }
            let unmuted = Set((pairs + groups).map(\.rawValue))
            let earlyFilled = Set(watch.roomOrder.prefix(40))

            // Assert
            #expect(watch.gapWorkRooms.isDisjoint(with: muted.map(\.rawValue)))
            #expect(watch.gapWorkRooms.subtracting(unmuted).isSubset(of: [flushRoom.rawValue]), "gap work outside the 100 rooms: \(watch.gapWorkRooms.subtracting(unmuted))")
            #expect(watch.gapWorkRooms.count >= 90)
            #expect(watch.maxInFlight <= 2)
            #expect(watch.maxInFlight >= 1)
            #expect(pairs.allSatisfy { earlyFilled.contains($0.rawValue) }, "fill order: \(watch.roomOrder.prefix(40))")
            #expect(mentionNotified.allSatisfy { $0 })
        }
    }

    /// PN-S54: overnight 150 group rooms change and a DM mention arrives early (more than 120 s before the wake, so it is
    /// catch-up), and a call invite arrives seconds before the wake (live) in the DM; the response spans more than one
    /// segment (over 100 rooms): the invite rings at once with the ring sound, the DM mention gets an individual
    /// notification by the response-wide ranking, and at most one message notification sounds.
    @Test(
        .reservedServerSlots(1), .timeLimit(.minutes(15)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.specMinimum),
            "its invite is live only by its real age, which spec-minimum leaves out; an invite of unknown age after the night is catch-up and never rings (PN 1.3.4)"))
    func ringInALaterSegmentRingsAtOnce() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let user = try await scenario.registerUser("segments")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = try await scenario.groupRooms(150, named: "Segment", by: bob.account, members: [user, carol])
            let account = try await scenario.provision(user, through: agent)
            let dm = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s54", to: dm) }
            let sent = try await NightSends.send(perRoom: 1, rooms: rooms, mentions: [:], prefix: "s54", account: account, bob: bob, scenario: scenario)
            let dmMention = try await bob.sendMention("dm-mention-s54", of: account.user.userID, to: dm)
            try await Task.sleep(until: night.start + .seconds(125))
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s54", lifetime: 60_000), to: dm)

            // Act
            try await night.end(waking: [agent], skew: nil)
            let center = CenterRecords(file: scenario.center)
            let ring = try await center.waitForAdd("the ring") { $0.kind == .ring }
            try await sent.waitUntilSettled(through: agent, store: StoreRows(account, in: scenario))
            _ = try? await center.waitForEvents(["dm-mention-s54"], timeout: .seconds(60))
            let mention = try center.eventAdds(byText: ["dm-mention-s54"])["dm-mention-s54"] ?? []
            let mentionStates = try StoreRows(account, in: scenario).candidateStates(of: dmMention)
            let sounding = try center.adds().filter { $0.kind == .event || $0.kind == .summary }.sounding

            // Assert
            #expect(ring.request.sound == .ring)
            #expect(mention.identifiers.count == 1, "the mention's candidate states: \(mentionStates)")
            #expect(sounding.count <= 1, "sounding adds: \(sounding.map { "\($0.request.identifier) \($0.request.content)" })")
        }
    }
}

/// What the gap fills of PN-S48 did, sampled every 100 ms from the store and the proxy log.
struct GapFillWatch: Sendable {
    /// Every room that had a gap-work row in a sample.
    let gapWorkRooms: Set<String>
    /// The most `/messages` requests in flight in one sample.
    let maxInFlight: Int
    /// The rooms of the fill requests, in the order of their first request.
    let roomOrder: [String]

    /// Samples until `done` holds (at most 15 minutes).
    static func observe(scenario: SystemScenario, store: StoreRows, since mark: Int, until done: @escaping @Sendable () async throws -> Bool) async throws -> GapFillWatch {
        var rooms: Set<String> = []
        var maxInFlight = 0
        let end = ContinuousClock.now + .seconds(900)
        while ContinuousClock.now < end {
            rooms.formUnion(try store.roomsWithGapWork())
            let fills = try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/messages") }
            maxInFlight = max(maxInFlight, fills.filter { $0.progress == .inFlight }.count)
            if try await done(), !fills.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let fills = try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/messages") }
        let order = fills.map { $0.path.replacingOccurrences(of: "/_matrix/client/v3/rooms/", with: "").replacingOccurrences(of: "/messages", with: "") }
            .reduce(into: [String]()) { list, room in
                if let decoded = room.removingPercentEncoding, !list.contains(decoded) {
                    list.append(decoded)
                }
            }
        return GapFillWatch(gapWorkRooms: rooms, maxInFlight: maxInFlight, roomOrder: order)
    }
}
