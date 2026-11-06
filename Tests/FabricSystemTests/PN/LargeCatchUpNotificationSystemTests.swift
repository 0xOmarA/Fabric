import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Catch-ups over many rooms (PN 1.7.4 steps 9 to 11, 1.7.5, 1.7.7, 1.9; PN-S48, PN-S54; attacks R1-P4,
/// R2-INTEGRITY-07) on the in-process rig: the gap work a response of more rooms than one segment holds opens, and a
/// ring in its later segment. Every age is the server's, scripted where the scenario needs one (`AgeScript`).
@Suite(.scratchDirectory)
struct LargeCatchUpNotificationSystemTests {
    /// PN-S48: while the agent's machine sleeps 60 rooms receive 11 messages each, one more than the server's
    /// timeline, so each becomes limited and the response's 600 timeline events take six room segments; 30 of the
    /// rooms are muted by override rules, 10 are two-member rooms and 20 group rooms. The agent's notification gap fill
    /// pages back in exactly the 30 unmuted rooms and in none of the muted ones, each page held a second of the server
    /// clock: exactly 2 pages in flight at the peak and never more, the 10 two-member rooms first (theirs are the
    /// first 10 rooms paged), no gap work left, and each unmuted mention behind a gap notified once (its one
    /// candidate shown individually or counted in its room's summary); no muted room's message is
    /// presented, the night's messages show at most 20 individual notifications, and at most one of them or the
    /// summaries sounds.
    @Test func nightOverSixtyLimitedRoomsFillsTheGapsOfTheUnmutedRoomsOnly() async throws {
        try await HostRig.with(named: "s48-many") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let pairs = try await catchUp.pairRooms(10)
            let groups = try await catchUp.groupRooms(20)
            let muted = try await catchUp.groupRooms(30)
            try await LargeCatchUpRooms.mute(muted, in: catchUp)
            try await rig.time.settle()
            let night = try await RigNight.begin(catchUp, flush: groups[0], rest: .asleep)
            let rooms = pairs + groups + muted
            let mentions = [2: 0, 7: 0, 12: 0, 20: 0, 29: 0]
            let sent = try await RigSends.send(perRoom: 11, rooms: rooms, mentions: mentions, prefix: "s48", in: catchUp)
            let pagesBefore = rig.server.exchanges.count
            rig.server.pace(LargeCatchUpRooms.pages, try BodyPacing(firstByte: .seconds(1), bytesPerSecond: 1_000_000), times: 1_000)

            // Act
            try await night.end(rest: .asleep)
            try await rig.time.advance(by: .seconds(120))
            let filled = Set(LargeCatchUpRooms.pagedRooms(in: Array(rig.server.exchanges.dropFirst(pagesBefore))))
            let store = catchUp.store
            let adds = try catchUp.center().adds
            let byText = try catchUp.eventAdds(byText: sent.allTexts)
            let mentionOutcomes = try sent.mentionsNotifiedOnce(mentions, store: store, byText: byText, summariesShown: !adds.of(.summary).isEmpty)
            let firstPages = LargeCatchUpRooms.firstPagedRooms(on: rig.server)
            let nightIndividual = byText.allAdds
            let unmuted = LargeCatchUpRooms.identifiers(of: pairs + groups)
            let pairIdentifiers = LargeCatchUpRooms.identifiers(of: pairs)


            // Assert
            #expect(filled == Set(unmuted))
            #expect(try store.gapWorkCount() == 0)
            #expect(rig.server.pacedBodies.peakFlowing == 2)
            #expect(Set(firstPages.prefix(10)) == Set(pairIdentifiers))
            #expect(mentionOutcomes == [Bool](repeating: true, count: mentions.count))
            #expect(RigTexts.noneShown(RigTexts.flat(Array(sent.texts.suffix(30))), in: byText))
            #expect(nightIndividual.identifiers.count <= 20)
            #expect((nightIndividual + adds.of(.summary)).sounding.count <= 1)
        }
    }

    /// PN-S54: while the agent's machine sleeps 150 group rooms receive one message each and then the direct room a
    /// mention and a call invite, so the response spans two segments with the direct room in the last. With ages
    /// reported, the mention is 130 s old (catch-up) and the invite 5 s (live): the invite rings at once (one ring add
    /// with the ring sound) and the mention is shown once, with at most one message sound; with no ages reported (a
    /// server that leaves `unsigned.age` out), nothing proves the invite young, so it is catch-up and never rings
    /// (PN 1.9 rule 7), and the mention is still shown once.
    @Test(arguments: OutageAges.allCases)
    func ringInviteInTheLaterSegmentOfACatchUpRingsAtOnceOnlyWhenItsAgeIsKnown(_ ages: OutageAges) async throws {
        try await HostRig.with(named: "s54-ring-\(ages.rawValue)") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let groups = try await catchUp.groupRooms(150)
            let direct = try await catchUp.pairRooms(1)[0]
            let night = try await RigNight.begin(catchUp, flush: groups[0], rest: .asleep)
            _ = try await RigSends.send(perRoom: 1, rooms: groups, prefix: "s54", in: catchUp)
            let user = catchUp.account.user.userId.rawValue
            let mention = try await catchUp.bob.send(
                ["msgtype": "m.text", "body": .string("\(user) s54 mention"), "m.mentions": ["user_ids": [.string(user)]]], type: "m.room.message",
                in: direct)
            let invite = try await catchUp.bob.send(CallEvents.invite(callID: "s54", lifetime: 60_000), type: "m.call.invite", in: direct)
            switch ages {
            case .reported:
                rig.server.shape(.sync, .unsignedAge(.perEvent([mention.rawValue: .seconds(130), invite.rawValue: .seconds(5)])))
            case .omitted:
                rig.server.shape(.sync, .unsignedAge(.removed))
            }

            // Act
            try await night.end(rest: .asleep)
            let adds = try catchUp.center().adds
            let rings = adds.of(.ring)
            let mentionAdds = adds.of(.event).containing("s54 mention")

            // Assert
            #expect(rings.sounds == (ages == .reported ? [.ring] : []))
            #expect(mentionAdds.identifiers.count == 1)
            #expect(adds.messagesAndSummaries.sounding.count <= 1)
        }
    }
}

extension LargeCatchUpRooms {
    /// Mutes each of `rooms` in one `m.push_rules` write: an override rule per room with no actions.
    static func mute(_ rooms: [RoomId], in catchUp: CatchUpRig) async throws {
        try await writeRules(
            rooms.map { room in
                [
                    "rule_id": .string(room.rawValue), "default": false, "enabled": true, "actions": [],
                    "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]],
                ]
            }, in: catchUp)
    }

    /// Every `GET` under `/rooms/`: a test paces them to hold each gap-fill page in flight for a second of the server
    /// clock (the account's other room reads answer as fast as before, and none is made during a catch-up).
    static let pages = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")

    /// The ID texts of `rooms`, in order.
    static func identifiers(of rooms: [RoomId]) -> [String] {
        var texts: [String] = []
        for room in rooms {
            texts.append(room.rawValue)
        }
        return texts
    }

    /// The rooms the `/messages` requests of `exchanges` page through, in order, a room once per page.
    static func pagedRooms(in exchanges: [ServerExchange]) -> [String] {
        var rooms: [String] = []
        for exchange in exchanges {
            if let room = pagedRoom(of: exchange.request) {
                rooms.append(room)
            }
        }
        return rooms
    }

    /// The rooms of `server`'s paced `/messages` pages in the order their first page began, each once.
    static func firstPagedRooms(on server: MemoryHomeserver) -> [String] {
        let exchanges = server.exchanges
        var order: [String] = []
        for body in server.pacedBodies {
            guard body.exchange.position < exchanges.count, let room = pagedRoom(of: exchanges[body.exchange.position].request), !order.contains(room) else {
                continue
            }
            order.append(room)
        }
        return order
    }

    /// The room whose `/messages` `request` pages through; absent for any other request.
    static func pagedRoom(of request: ServerRequest) -> String? {
        let prefix = "/_matrix/client/v3/rooms/"
        guard request.method == .get, request.path.hasPrefix(prefix), request.path.hasSuffix("/messages") else {
            return nil
        }
        return String(request.path.dropFirst(prefix.count).dropLast("/messages".count)).removingPercentEncoding
    }
}
