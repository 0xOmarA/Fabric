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
import Synchronization
import Testing

/// Invites and dismissals at the presenter boundary (PN 1.7.3, 1.7.8; PN-S12a, PN-S21) on the in-process `HostRig`:
/// bob and the account's other device are in-process peers of the rig's server, and every read of the one shared
/// center or of the server's request log follows a settle.
@Suite(.scratchDirectory)
struct DismissalSystemTests {
    /// PN-S21: with only the agent running, an invite is posted once with the inviter's name and the room's name from
    /// the invite's stripped state, and no `/context` or `/event` request is made for it; an invite and the user's join
    /// that arrive in one gappy batch after a time the agent's `/sync`s were held post no invite.
    @Test func inviteNotifiesOnceFromStrippedStateWithoutFetch() async throws {
        try await HostRig.with(named: "s21-invite") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let flushRoom = try await catchUp.pairRooms(1)[0]
            let requestsBefore = rig.server.exchanges.count

            // Act
            try await catchUp.bobCreatesRoom(named: "Stripped Room S21")
            try await catchUp.settlePresented()
            let fetches = RigRequests.eventFetches(in: Array(rig.server.exchanges.dropFirst(requestsBefore)))
            let invitesBefore = try rig.center.adds(of: .invite)
            let night = try await RigNight.begin(catchUp, flush: flushRoom, rest: .awake)
            let gappy = try await catchUp.bobCreatesRoom(named: "Gappy Room S21")
            try await catchUp.otherDevice.join(gappy)
            _ = try await catchUp.bob.send(burst: 25, prefix: "gappy-s21", in: gappy)
            try await night.end(after: .seconds(5), rest: .awake)
            let joined = try await catchUp.owner.probe("room", account: catchUp.account.key, room: gappy)
            let invites = try rig.center.adds(of: .invite)

            // Assert
            #expect(invitesBefore.identifiers.count == 1)
            #expect(invitesBefore.first?.text.contains("Stripped Room S21") == true)
            #expect(invitesBefore.first?.text.contains("bob") == true)
            #expect(fetches.isEmpty)
            #expect(try joined.decode(Int64.self, at: "own") == OwnMembershipCode.joined)
            #expect(invites == invitesBefore)
        }
    }
}

/// PN-S12a on the in-process `HostRig` (PN 1.7.8, 1.8.5): dismissed notifications stay dismissed through edits,
/// pruning, handovers, updates, later catch-ups and repeated quarantines.
@Suite(.scratchDirectory)
struct DismissalRigTests {
    /// PN-S12a: 40 messages, 3 room summaries (a night's catch-up into three rooms) and one quarantine alert are
    /// posted by the agent; the user dismisses 25 messages, 2 summaries and the alert. Then, step by step: an edit of a
    /// dismissed message; a run of `notify.prune` at retention zero; a handover to an app and back; an app update in
    /// the primary mode (shared list) and in the `codeIdentityBoundList` mode; the next night's catch-up into the rooms
    /// with dismissed summaries; a repeated quarantine an hour later on the homeserver clock. After every step no dismissed
    /// subject was added again and the 15 other messages are still delivered; the summary rooms get a summary of a new
    /// generation, the quarantined room an alert of a new generation. Finally, in the third room, the summary is
    /// dismissed while its gap fill still runs (each `/messages` page's first byte held 3 s), and a summary of a newer
    /// generation follows with the later pages' messages (the fill asks for more pages after the dismissal), the dismissed
    /// one never added again.
    @Test func dismissedNotificationsStayDismissedThroughEveryStepOnTheRig() async throws {
        try await HostRig.with(named: "s12a-dismissed", timelineLimit: 50) { rig in
            // Arrange
            let world = try await RigDismissalWorld.prepare(in: rig)
            try await world.postEverything()
            let dismissed = try await world.dismiss()

            // Act
            var checks: [RigDismissalCheck] = []
            for step in RigDismissalStep.allCases {
                try await step.run(world)
                checks.append(try await world.check(dismissed, after: step))
            }
            let midFill = try await world.dismissSummaryMidFill()

            // Assert
            #expect(dismissed.count == 28)
            #expect(checks.count == RigDismissalStep.allCases.count)
            #expect(checks.allSatisfy { $0.redisplayed.isEmpty })
            #expect(checks.allSatisfy { $0.missingOthers.isEmpty })
            #expect(checks.allSatisfy { $0.markerPosted })
            #expect(try world.summaryGenerations(of: world.summaryRooms[0]).count >= 2)
            #expect(try world.summaryGenerations(of: world.summaryRooms[1]).count >= 2)
            #expect(try rig.center.adds(of: .quarantineAlert).identifiers.count >= 2)
            #expect(midFill.dismissedDuringTheFill)
            #expect(midFill.newerGenerationAdded)
            #expect(midFill.dismissedAddedAgain == 0)
        }
    }
}

/// The rooms and messages of PN-S12a on a rig whose agent owns the account.
struct RigDismissalWorld: Sendable {
    /// The account and its counterparts.
    let catchUp: CatchUpRig
    /// The room of the 40 individual messages.
    let individual: RoomId
    /// The three summary rooms.
    let summaryRooms: [RoomId]
    /// The quarantined room.
    let quarantined: RoomId
    /// The room of the marker messages that make the owner run a pass after each step.
    let markers: RoomId
    /// The agent's ownership generations so far, the latest last.
    let generations: RigGenerations

    /// An hour and a little more.
    static let anHourLater = Duration.seconds(3_700)
    /// How long the first byte of each of the quarantine repair's reads of the room is held.
    static let repairHold = Duration.seconds(30)
    /// How many of the repair's reads are held.
    static let repairReads = 10
    /// How long each gap-fill page's first byte is held in the final part.
    static let slowPage = Duration.seconds(3)

    /// Signs the user in through an agent and builds the rooms.
    static func prepare(in rig: HostRig) async throws -> RigDismissalWorld {
        let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
        let rooms = try await catchUp.groupRooms(6)
        let generations = RigGenerations(try await catchUp.owner.waitForOwning(catchUp.account.key))
        return RigDismissalWorld(
            catchUp: catchUp, individual: rooms[0], summaryRooms: Array(rooms[1...3]), quarantined: rooms[4], markers: rooms[5], generations: generations)
    }

    /// The text of individual message `index`.
    static func individualText(_ index: Int) -> String {
        BurstText.text("s12a individual", index)
    }

    /// The rig.
    var rig: HostRig {
        catchUp.rig
    }

    /// The center.
    var center: CenterRecords {
        catchUp.rig.center
    }

    /// Posts the 40 individual messages (one live response), a night's catch-up into the summary rooms (10
    /// messages each) and the quarantine alert.
    func postEverything() async throws {
        rig.model.holdSyncs(of: catchUp.account.user)
        for index in 0..<40 {
            try await catchUp.bob.send(text: Self.individualText(index), in: individual)
        }
        rig.model.releaseSyncs(of: catchUp.account.user)
        try await catchUp.settlePresented()
        try await night(messages: 10, rooms: summaryRooms, prefix: "s12a first night")
        try await quarantine(prefix: "s12a quarantined")
    }

    /// Dismisses 25 individual messages, the latest summaries of the first two summary rooms and the alert, through
    /// the owner (the platform's removal of a delivered notification); returns their identifiers.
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
            try await catchUp.owner.dismiss(identifier)
        }
        _ = try await marker("dismissed")
        return identifiers
    }

    /// Sends a marker message through the markers room and settles past the coalescing, so a pass ran after
    /// everything before it; returns whether the marker was posted once.
    func marker(_ name: String) async throws -> Bool {
        let text = "s12a marker \(name)"
        try await catchUp.bob.send(text: text, in: markers)
        try await catchUp.settlePresented()
        return try center.eventAdds(containing: text).count == 1
    }

    /// The distinct summary identifiers of `room`, in the order they were first added.
    func summaryGenerations(of room: RoomId) throws -> [NotificationIdentifier] {
        let nid = try catchUp.store.roomNid(room)
        var identifiers: [NotificationIdentifier] = []
        for add in try center.adds(of: .summary) where add.roomNid == nid && !identifiers.contains(add.request.identifier) {
            identifiers.append(add.request.identifier)
        }
        return identifiers
    }

    /// A night (the machine asleep for over 120 s) during which `rooms` receive `messages` each; returns once the
    /// owner applied the wake response and its gap fills.
    func night(messages: Int, rooms: [RoomId], prefix: String) async throws {
        let night = try await RigNight.begin(catchUp, flush: markers, rest: .asleep)
        _ = try await RigSends.send(perRoom: messages, rooms: rooms, prefix: prefix, in: catchUp)
        try await night.end(rest: .asleep)
    }

    /// The account's `/sync` pattern: the owners' requests carry the account's token.
    private var accountSyncs: RequestPattern {
        RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(catchUp.account.user.accessToken)))
    }

    /// Makes the quarantined room's deltas in the account's `/sync`s structurally defective (its timeline's `events` a
    /// string, DC 6.9's injected ingest fault) and has bob send a message there: the owner quarantines the room behind a
    /// gap and shows a new alert, while the repair's reads of the room have their first byte held `repairHold`; then
    /// lifts the fault and moves the clocks until the repair has read the room. Returns whether a new alert was added.
    @discardableResult
    func quarantine(prefix: String) async throws -> Bool {
        let before = try center.adds(of: .quarantineAlert).identifiers.count
        rig.server.pace(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/\(RigPath.segment(quarantined.rawValue))/"),
            try BodyPacing(firstByte: Self.repairHold, bytesPerSecond: 1_000_000), times: Self.repairReads)
        rig.server.shape(
            accountSyncs, .setting(JSONPath(.key("rooms"), .key("join"), .key(quarantined.rawValue), .key("timeline"), .key("events")), "defective"))
        try await catchUp.bob.send(text: "\(prefix) message", in: quarantined)
        try await catchUp.settlePresented()
        let raised = try center.adds(of: .quarantineAlert).identifiers.count > before
        rig.server.stopShaping(accountSyncs)
        try await rig.time.advance(by: Self.repairHold * Self.repairReads)
        _ = try await marker("\(prefix) lifted")
        return raised
    }

    /// The step's check: dismissed subjects added again, others no longer delivered, and whether its marker posted;
    /// the center's journal is read once.
    func check(_ dismissed: [NotificationIdentifier], after step: RigDismissalStep) async throws -> RigDismissalCheck {
        let markerPosted = try await marker(step.rawValue)
        let state = try center.state()
        let journal = try center.journal()
        var others: [String] = []
        for index in 25..<40 {
            let text = Self.individualText(index)
            let identifier = state.adds.first { $0.kind == .event && $0.text.contains(text) }?.request.identifier
            if !(identifier.map(state.isDelivered) ?? false) {
                others.append(text)
            }
        }
        var dismissedSoFar: Set<NotificationIdentifier> = []
        var redisplayed: [NotificationIdentifier] = []
        for entry in journal {
            switch entry {
            case .dismiss(let identifier): dismissedSoFar.insert(identifier)
            case .add(let request, build: _, presenter: _)
            where dismissedSoFar.contains(request.identifier) && dismissed.contains(request.identifier) && !redisplayed.contains(request.identifier):
                redisplayed.append(request.identifier)
            default: break
            }
        }
        return RigDismissalCheck(redisplayed: redisplayed, missingOthers: others, markerPosted: markerPosted)
    }

    /// Launches an app with `arguments`, lets it own, posts a marker through it and quits it; the agent owns again.
    func handOver(_ arguments: [String], marker name: String) async throws {
        let app = try await rig.launch(.app, arguments)
        _ = try await app.waitForOwning(catchUp.account.key)
        _ = try await marker(name)
        _ = try await app.quit()
        generations.add(try await catchUp.owner.waitForOwning(catchUp.account.key, after: generations.latest))
        try await catchUp.settlePresented()
    }

    /// The final part: a night's catch-up of 150 messages into the third summary room, whose gap-fill pages each have
    /// their first byte held `slowPage`; once the room's summary is shown it is dismissed, and the fill goes on.
    func dismissSummaryMidFill() async throws -> RigMidFillOutcome {
        let room = summaryRooms[2]
        let nid = try catchUp.store.roomNid(room)
        let summariesBefore = try summaryGenerations(of: room)
        let addsBefore = try center.adds().count
        rig.server.pace(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/"), try BodyPacing(firstByte: Self.slowPage, bytesPerSecond: 1_000_000), times: 50)
        let night = try await RigNight.begin(catchUp, flush: markers, rest: .asleep)
        _ = try await RigSends.send(perRoom: 150, rooms: [room], prefix: "s12a mid", in: catchUp)
        try await night.end(rest: .asleep)
        let shown = try center.adds().dropFirst(addsBefore).last { $0.kind == .summary && $0.roomNid == nid }
        let pagesAtTheDismissal = Self.pages(in: rig)
        if let shown {
            try await catchUp.owner.dismiss(shown.request.identifier)
        }
        try await rig.time.advance(by: Self.slowPage * 50)
        try await catchUp.settlePresented()
        _ = try await marker("mid fill")
        let after = try summaryGenerations(of: room)
        return RigMidFillOutcome(
            dismissedDuringTheFill: shown != nil && Self.pages(in: rig) > pagesAtTheDismissal,
            newerGenerationAdded: after.count > summariesBefore.count && after.last != shown?.request.identifier,
            dismissedAddedAgain: try shown.map { try center.addsAfterDismissal(of: $0.request.identifier) } ?? -1)
    }
}

extension RigDismissalWorld {
    /// How many `/messages` pages the owners asked for so far.
    static func pages(in rig: HostRig) -> Int {
        rig.server.exchanges.filter { $0.request.path.hasSuffix("/messages") }.count
    }
}

/// The agent's ownership generations of PN-S12a, the latest last.
final class RigGenerations: Sendable {
    /// The generations.
    private let state: Mutex<[Int64]>

    /// Starting at `first`.
    init(_ first: Int64) {
        state = Mutex([first])
    }

    /// The latest.
    var latest: Int64 {
        state.withLock { $0.last ?? 0 }
    }

    /// Adds `generation`.
    func add(_ generation: Int64) {
        state.withLock { $0.append(generation) }
    }
}

/// The steps of PN-S12a after the dismissals.
enum RigDismissalStep: String, Sendable, CaseIterable {
    /// bob edits a dismissed message.
    case editDismissed
    /// The owner runs `notify.prune` with both retention windows at zero, so the dismissed rows are pruned.
    case pruneAtLoweredRetention
    /// An app launches, owns and quits; the agent owns again.
    case handover
    /// An app of another build owns (shared list) and quits.
    case updatePrimary
    /// An app of a third build that lists none of the previous builds' notifications owns and quits.
    case updateCodeIdentityBound
    /// The next night's catch-up into the summary rooms whose summaries were dismissed.
    case nextNight
    /// The room is quarantined again an hour later on the homeserver clock (the owner's machine asleep meanwhile).
    case repeatedQuarantine

    /// Runs the step.
    func run(_ world: RigDismissalWorld) async throws {
        switch self {
        case .editDismissed:
            guard let original = world.rig.serverMessages(in: world.individual).first(body: RigDismissalWorld.individualText(0)) else {
                throw HarnessFailure.malformed(what: "the room's history", reason: "the first message is missing")
            }
            try await world.catchUp.bob.send(editOf: try EventId(original.eventId), body: "s12a edited", in: world.individual)
            try await world.catchUp.settlePresented()
        case .pruneAtLoweredRetention:
            try await world.catchUp.owner.command(
                "prune", ["account": .string(world.catchUp.account.key.rawValue), "retainedDecisions": 0, "retainedCommits": 0])
            try await world.catchUp.settlePresented()
        case .handover:
            try await world.handOver([], marker: "app owns")
        case .updatePrimary:
            try await world.handOver(["--build-id", "02"], marker: "build 02")
        case .updateCodeIdentityBound:
            try await world.handOver(["--build-id", "03", "--delivered-list", "codeIdentityBound"], marker: "build 03")
        case .nextNight:
            try await world.night(messages: 5, rooms: Array(world.summaryRooms.prefix(2)), prefix: "s12a second night")
        case .repeatedQuarantine:
            let hour = try await RigNight.begin(world.catchUp, flush: world.markers, rest: .asleep)
            try await hour.end(after: RigDismissalWorld.anHourLater, rest: .asleep)
            try await world.quarantine(prefix: "s12a requarantined")
        }
    }
}

/// One step's check of PN-S12a.
struct RigDismissalCheck: Sendable {
    /// Dismissed identifiers that were added again.
    let redisplayed: [NotificationIdentifier]
    /// Texts of the 15 other messages that are no longer delivered.
    let missingOthers: [String]
    /// The step's marker was posted once.
    let markerPosted: Bool
}

/// What the mid-fill dismissal showed.
struct RigMidFillOutcome: Sendable {
    /// The room's summary was shown, and dismissed, before the gap fill asked for its last page.
    let dismissedDuringTheFill: Bool
    /// A summary of a newer generation followed.
    let newerGenerationAdded: Bool
    /// The adds of the dismissed summary after its dismissal (-1 when none was shown).
    let dismissedAddedAgain: Int
}

extension CatchUpRig {
    /// Bob creates a private room named `name` inviting the account, as a client's `createRoom` with a name does, and
    /// syncs so his peer holds the room; returns it.
    @discardableResult
    func bobCreatesRoom(named name: String) async throws -> RoomId {
        let answer = try await RigClient(server: rig.server, account: bobAccount).call(
            .post, "createRoom", body: ["preset": "private_chat", "name": .string(name), "invite": [.string(account.user.userId.rawValue)]])
        guard let id = answer?.field("room_id")?.textValue else {
            throw RigCatchUpFailure.refused("createRoom")
        }
        try await bob.sync()
        return try RoomId(id)
    }
}

/// Readings of the requests members made.
enum RigRequests {
    /// The requests of `exchanges` that fetch one event or its context (`/event/`, `/context/`).
    static func eventFetches(in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for exchange in exchanges where exchange.request.path.contains("/context/") || exchange.request.path.contains("/event/") {
            found.append(exchange.request.path)
        }
        return found
    }
}
