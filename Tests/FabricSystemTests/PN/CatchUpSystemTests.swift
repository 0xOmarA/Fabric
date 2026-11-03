import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Catch-up episodes, gap fills and their limits (PN 1.3.4, 1.7.5, 1.7.7; PN-S51; C5, C53): what an owner presents
/// after a time nobody observed, checked against nio's sends and the ledger's own rows. The night scenarios (PN-S6,
/// PN-S6a, PN-S6b, PN-S6c, PN-S52) jumped a system-clock host's clocks, which `FabricHost` no longer does; S-CATCHUP
/// replaces them on manual clocks (scripts/test-verdicts.txt).
@Suite(.serialized, .scratchDirectory)
struct CatchUpSystemTests {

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
