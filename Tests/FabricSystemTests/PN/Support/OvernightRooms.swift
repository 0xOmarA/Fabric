import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// An account whose rooms fill while no process owns it (PN 1.3.4: "Nobody owned the account overnight"; PN-S43,
/// PN-S55): the rooms exist before the user signs in, the app signs it in and quits, and messages are sent at the
/// server as bob while nothing syncs. The night is the machine's: `passNight` sleeps the host standing by through it
/// and every host launched afterwards starts with its continuous clock that far ahead (`morningArguments`), as a
/// machine asleep overnight moves the clock of every process, so the next owner's first response is a catch-up whose
/// window spans the night from the receipt the app stored before it quit (BB CR-W13-4), with the events aged by the
/// proxy as much.
struct OvernightRooms: Sendable {
    /// How long the night lasts.
    static let night = Duration.seconds(36_000)

    /// The arguments of a host launched after the night.
    static var morningArguments: [String] {
        ["--machine-slept", String(HostDurations.milliseconds(night))]
    }

    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// The sender (a nio peer, whose token the night's direct sends use).
    let bob: NioPeer
    /// The rooms, group rooms of bob, carol and the user.
    let rooms: [RoomId]
    /// An agent standing by that cannot read the account's sealing key, when the cut needs one.
    let lockedAgent: SystemHost?

    /// Prepares `count` rooms and an account that the app signed in and left; for `CatchUpCut.appQuits` an agent
    /// whose keychain view is locked stands by.
    static func prepare(_ scenario: SystemScenario, rooms count: Int, cut: CatchUpCut) async throws -> OvernightRooms {
        let lockedAgent: SystemHost?
        switch cut {
        case .appQuits:
            let agent = try await scenario.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            lockedAgent = agent
        case .agentKilled:
            lockedAgent = nil
        }
        let app = try await scenario.launch(.app)
        let user = try await scenario.registerUser("night")
        let bob = try await scenario.peer("bob")
        let carol = try await scenario.registerUser("carol")
        var rooms: [RoomId] = []
        for index in 0..<count {
            rooms.append(try await scenario.groupRoom(named: "Night \(index)", by: bob.account, members: [user, carol]))
        }
        let account = try await scenario.provision(user, through: app)
        try await app.quit()
        return OvernightRooms(scenario: scenario, account: account, bob: bob, rooms: rooms, lockedAgent: lockedAgent)
    }

    /// Sends `perRoom` messages into every room at the server as bob, message 5 of each of `mentionRooms` mentioning the
    /// user; returns the event IDs by room.
    func sendNight(perRoom: Int, mentionRooms: Set<Int>) async throws -> [[EventId]] {
        var events: [[EventId]] = []
        for (roomIndex, room) in rooms.enumerated() {
            var roomEvents: [EventId] = []
            for index in 0..<perRoom {
                let text = BurstText.text("night r\(roomIndex)", index)
                let content: JSONValue =
                    mentionRooms.contains(roomIndex) && index == 5
                    ? ["msgtype": "m.text", "body": .string("\(account.user.userID.rawValue) \(text)"),
                        "m.mentions": ["user_ids": [.string(account.user.userID.rawValue)]]]
                    : ["msgtype": "m.text", "body": .string(text)]
                roomEvents.append(try await scenario.sendDirect("m.room.message", content, to: room, as: bob.account))
            }
            events.append(roomEvents)
        }
        return events
    }

    /// The night passes: the agent standing by sleeps through it (the hosts launched later start after it).
    func passNight() async throws {
        try await lockedAgent?.command("advanceClock", ["milliseconds": .number(JSONNumber(HostDurations.milliseconds(Self.night))), "asleep": true])
    }

    /// Cuts the morning's catch-up after its first segment as `cut` says; returns the host that finishes it.
    func cut(_ cut: CatchUpCut) async throws -> SystemHost {
        let store = StoreRows(account, in: scenario)
        switch cut {
        case .appQuits:
            guard let agent = lockedAgent else {
                throw HarnessFailure.malformed(what: "the overnight rooms", reason: "no agent stands by")
            }
            let throttle = try await scenario.proxy.addRule(SystemSync.any, .throttle(bytesPerSecond: 40_000))
            let app = try await scenario.launch(.app, arguments: Self.morningArguments)
            try await app.waitForOwning(account.key)
            try await eventually("the first segment of the catch-up is committed", timeout: .seconds(120), interval: .milliseconds(20)) {
                (try? store.pendingCatchUpCount()) ?? 0 > 0
            }
            try await agent.command("keychain", ["state": "unlocked"])
            try await agent.command("unlock")
            try await app.quit()
            try await scenario.proxy.removeRule(throttle)
            return agent
        case .agentKilled:
            let agent = try await scenario.launch(
                .agent, crashPoints: [CrashPointRule(name: "sync.afterSegment", index: .exactly(1), action: .terminate)], arguments: Self.morningArguments)
            guard try await agent.waitForCrashPoint(timeout: .seconds(120)) else {
                throw HarnessFailure.malformed(what: "the agent", reason: "it finished the catch-up without reaching segment 1")
            }
            return try await scenario.launch(.app, arguments: Self.morningArguments)
        }
    }
}

/// How PN-S55 cuts a catch-up after its first segment.
enum CatchUpCut: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The app quits (a terminating yield) while the body still arrives; the agent re-requests.
    case appQuits
    /// The agent is killed after segment 1; the app re-requests.
    case agentKilled

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

extension StoreRows {
    /// The candidates waiting for their response's position-advancing segment (`pendingCatchUp`).
    func pendingCatchUpCount() throws -> Int64 {
        try integer("SELECT COUNT(*) FROM notify_candidate WHERE state = \(CandidateCode.pendingCatchUp)")
    }
}
