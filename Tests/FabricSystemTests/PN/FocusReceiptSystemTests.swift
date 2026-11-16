import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Focus suppression and the receipt gate in the app role (PN 1.7.9, 1.11.3; PN-S11, PN-S29, PN-S44, PN-S44b; N18,
/// R1-B2) on the in-process `HostRig`: attention facts published through the app member's `attention` line, system
/// input idle through `idle`, the receipts the gate sends observed as member events and at the rig's server. Dwell,
/// idle and poll times are crossed by advancing the rig's clocks, and every read follows a settle. A locked session
/// or sleeping displays are both delivered as the operating-system event and published as an inactive session, which
/// is what ES's attention publisher does with them in the UI role (PN 1.3.6); the member has no publisher of its own.
@Suite(.scratchDirectory)
struct FocusReceiptSystemTests {
    /// PN-S11: a message in the room an attentive user shows at its live edge in the key window is not posted; with the
    /// window not key, the timeline scrolled up, the user idle for over 5 minutes, the displays asleep, or another
    /// thread shown, the message is posted, once.
    @Test func focusedRoomAtLiveEdgeIsSuppressedOtherwisePosted() async throws {
        try await HostRig.with(named: "s11-focus") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            let root = try await catchUp.bob.send(text: "root-s11", in: room)
            try await catchUp.settlePresented()
            let rootPosted = try rig.center.eventAdds(containing: "root-s11").count
            var outcomes: [FocusVariant: Int] = [:]

            // Act
            for variant in FocusVariant.allCases {
                try await variant.publish(on: catchUp.owner, room: room, account: catchUp.account.key, otherThread: root)
                try await catchUp.bob.send(text: "\(variant.rawValue)-s11", in: room)
                try await catchUp.settlePresented()
                outcomes[variant] = try rig.center.eventAdds(containing: "\(variant.rawValue)-s11").count
                try await variant.reset(on: catchUp.owner)
            }

            // Assert
            #expect(rootPosted == 1)
            #expect(outcomes == FocusVariant.expectedAdds)
        }
    }

    /// PN-S29: a message is posted while the window is not key; with its row visible for 120 s in that window, or with the
    /// session locked, the displays asleep, or the user idle for 200 s, no receipt or read-marker request is made; with
    /// the window key and the row scrolled into view by an attentive user, exactly one receipt is sent, for that row.
    /// Each such state is held until the gate has judged it (its `gate` event for that publication of facts) and past
    /// the gate's own poll, so "no receipt" is the gate's decision for that state.
    @Test func receiptsOnlyAfterAttentiveDisplay() async throws {
        try await HostRig.with(named: "s29-gate") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let app = catchUp.owner
            let room = try await catchUp.pairRooms(1)[0]
            let event = try await catchUp.bob.send(text: "gated-s29", in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(containing: "gated-s29").count
            let requestsBefore = rig.server.exchanges.count
            let window = RigGateWindow(app: app, room: room, row: event, account: catchUp.account.key)
            var silentDecisions: [GateVariant: GateEvaluation] = [:]

            // Act
            for variant in GateVariant.allCases {
                silentDecisions[variant] = try await window.observeWithoutReceipt(variant, in: rig)
            }
            let silentRequests = RigRequests.markers(of: catchUp.account, in: Array(rig.server.exchanges.dropFirst(requestsBefore)))
            try await app.showRoom(room, rows: [event], account: catchUp.account.key)
            try await rig.time.settle()
            try await rig.time.advance(by: ReceiptGateDriver.receiptInterval)
            let allRequests = RigRequests.markers(of: catchUp.account, in: Array(rig.server.exchanges.dropFirst(requestsBefore)))
            let receipts = app.events(named: "receipt")

            // Assert
            #expect(posted == 1)
            #expect(silentDecisions.count == GateVariant.allCases.count)
            #expect(silentDecisions.values.allSatisfy { $0.receipts == 0 && $0.readMarkers == 0 })
            #expect(silentRequests.isEmpty)
            #expect(receipts.count == 1)
            #expect(try receipts.first?.data.decode(String.self, at: "event") == event.rawValue)
            #expect(allRequests.filter { $0.contains("/receipt/") }.count == 1)
        }
    }

    /// A conversation's Send Read Receipts switch decides the type of the receipt the gate sends there, through the app's
    /// own rule (`GateSubmission`, `ReceiptKindRule`; DESIGN.md 3.13.2): turned on in one room, the receipt is public
    /// (`m.read`); turned off in the other, private (`m.read.private`), at the member's events and at the server. Before
    /// 2026-11-16 the host's sink was a copy that read every conversation as never turned, so this could not be said.
    @Test func aConversationsReceiptSwitchDecidesTheReceiptsType() async throws {
        try await HostRig.with(named: "receipt-switch") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let app = catchUp.owner
            let account = catchUp.account.key
            let rooms = try await catchUp.pairRooms(2)
            let on = try await catchUp.bob.send(text: "switched-on", in: rooms[0])
            let off = try await catchUp.bob.send(text: "switched-off", in: rooms[1])
            try await catchUp.settlePresented()
            for (room, send) in [(rooms[0], true), (rooms[1], false)] {
                _ = try await app.command(
                    "receiptSwitch", ["account": .string(account.rawValue), "room": .string(room.rawValue), "send": .bool(send)])
            }
            let requestsBefore = rig.server.exchanges.count

            // Act
            for (room, event) in [(rooms[0], on), (rooms[1], off)] {
                try await app.showRoom(room, rows: [event], account: account)
                try await rig.time.settle()
                try await rig.time.advance(by: ReceiptGateDriver.receiptInterval)
            }
            let requests = RigRequests.markers(of: catchUp.account, in: Array(rig.server.exchanges.dropFirst(requestsBefore)))
            let kinds = app.events(named: "receipt").map { try? $0.data.decode(String.self, at: "kind") }

            // Assert
            #expect(kinds == ["read", "readPrivate"])
            #expect(requests.filter { $0.contains("/receipt/m.read/") }.count == 1)
            #expect(requests.filter { $0.contains("/receipt/m.read.private/") }.count == 1)
        }
    }

    /// PN-S44: the app publishes facts once: the room at its live edge, input now, system idle growing with the clock. A
    /// message in the room is decided suppressed for focus and never added, and its row, published visible, is
    /// receipted once a second later by the gate's own timer with no further fact. Then nothing is published while the
    /// rig's clocks move five minutes and ten seconds on: a mention in the room is posted once, because the user is idle
    /// by the clock at the mention's commit.
    @Test func idleUserByTheClockIsNotFocusedWithoutRepublishedFacts() async throws {
        try await HostRig.with(named: "s44-idle") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let app = catchUp.owner
            let key = catchUp.account.key
            let room = try await catchUp.pairRooms(1)[0]
            try await app.command("idle", ["seconds": 0, "growWithClock": true])
            try await app.showRoom(room, rows: [], account: key)

            // Act
            let suppressed = try await catchUp.bob.send(text: "recent-s44", in: room)
            try await catchUp.settlePresented()
            let suppressedAdds = try rig.center.eventAdds(containing: "recent-s44").count
            let placed = try await app.eventStates([suppressed], account: key)
            try await app.command(
                "attention",
                [
                    "window": "keyAndVisible", "session": "active", "lastInputMilliseconds": 0,
                    "timeline": [
                        "account": .string(key.rawValue), "room": .string(room.rawValue), "liveEdge": "visible",
                        "rows": [["event": .string(suppressed.rawValue), "visibleSinceMilliseconds": 0]],
                    ],
                ])
            try await rig.time.settle()
            let receiptsBeforeDwell = app.events(named: "receipt").count
            try await rig.time.advance(by: .seconds(1))
            let receipts = app.events(named: "receipt")
            try await rig.time.advance(by: .seconds(310))
            try await catchUp.bob.send(mention: "later-s44", of: catchUp.account.user.userId, in: room)
            try await catchUp.settlePresented()
            let later = try rig.center.eventAdds(containing: "later-s44")

            // Assert
            #expect(suppressedAdds == 0)
            #expect(placed.map(\.placements) == [1])
            #expect(receiptsBeforeDwell == 0)
            #expect(receipts.count == 1)
            #expect(try receipts.first?.data.decode(String.self, at: "event") == suppressed.rawValue)
            #expect(later.count == 1)
        }
    }

    /// PN-S44b: the room open at its live edge in the key window, the last input in Fabric at the start, system idle
    /// growing under 5 minutes, bob posting every 10 s for 3 minutes (each new row published visible): nothing is posted
    /// for the room; rows that became visible within 120 s of the last input are receipted and later ones are not; the
    /// first input anywhere (system idle reset, no Fabric fact) has the newest visible row receipted within the gate's
    /// 5 s poll; once the system has been idle for over 5 minutes the next message is posted once.
    @Test func readingALiveConversationWithoutInputStaysFocusedOnTheRig() async throws {
        try await HostRig.with(named: "s44b-reading") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let app = catchUp.owner
            let room = try await catchUp.pairRooms(1)[0]
            let reading = RigReading(app: app, room: room, account: catchUp.account.key, start: app.time.continuous.now)
            try await app.command("idle", ["seconds": 0, "growWithClock": true])
            try await reading.publish([])
            var rows: [ReaderRow] = []

            // Act
            for index in 0..<RigReading.messages {
                try await reading.advance(to: .seconds(10 * index), in: rig)
                let event = try await catchUp.bob.send(text: BurstText.text("live-s44b", index), in: room)
                try await catchUp.settlePresented()
                rows.append(ReaderRow(event: event, visibleAfter: reading.elapsed))
                try await reading.publish(rows)
                try await rig.time.settle()
            }
            try await rig.time.advance(by: ReceiptGateDriver.receiptInterval)
            let receiptsBeforeInput = Set(RigReading.receiptEvents(of: app))
            let postedWhileReading = try rig.center.eventAdds(byText: RigTexts.burst("live-s44b", count: RigReading.messages))
            try await app.command("idle", ["seconds": 0, "growWithClock": true])
            try await rig.time.advance(by: ReceiptGate.idlePoll)
            let receiptsAfterInput = RigReading.receiptEvents(of: app)
            try await app.command("idle", ["seconds": 301])
            try await reading.advance(to: .seconds(305), in: rig)
            try await catchUp.bob.send(text: "after-idle-s44b", in: room)
            try await catchUp.settlePresented()
            let afterIdle = try rig.center.eventAdds(containing: "after-idle-s44b")
            let early = rows.filter { $0.visibleAfter < .seconds(115) }.map(\.event.rawValue)
            let late = rows.filter { $0.visibleAfter > .seconds(125) }.map(\.event.rawValue)
            let newest = try #require(rows.last).event.rawValue

            // Assert
            #expect(postedWhileReading.isEmpty)
            #expect(!early.isEmpty)
            #expect(!late.isEmpty)
            #expect(receiptsBeforeInput.contains(try #require(early.last)))
            #expect(late.allSatisfy { !receiptsBeforeInput.contains($0) })
            #expect(!receiptsBeforeInput.contains(newest))
            #expect(receiptsAfterInput.last == newest)
            #expect(afterIdle.count == 1)
        }
    }
}

/// The attention variants of PN-S11.
enum FocusVariant: String, Sendable, CaseIterable, Hashable {
    /// Key window, room at its live edge, input a second ago.
    case focused
    /// The window is not key.
    case notKey
    /// The timeline is scrolled up.
    case scrolledUp
    /// No input for over 5 minutes, anywhere.
    case idle
    /// Every display is asleep.
    case displaysAsleep
    /// Another thread of the room is shown.
    case otherThread

    /// The adds each variant's message gets: none when focused, one otherwise.
    static var expectedAdds: [FocusVariant: Int] {
        var adds: [FocusVariant: Int] = [:]
        for variant in allCases {
            adds[variant] = variant == .focused ? 0 : 1
        }
        return adds
    }

    /// Publishes the variant's facts.
    func publish(on app: RigHost, room: RoomId, account: AccountKey, otherThread root: EventId) async throws {
        var window: JSONValue = "keyAndVisible"
        var input: Int64 = -1_000
        var liveEdge = "visible"
        var thread: JSONValue = .null
        var session: JSONValue = "active"
        switch self {
        case .focused: break
        case .notKey: window = "notAttended"
        case .scrolledUp: liveEdge = "scrolledAway"
        case .idle:
            input = -400_000
            try await app.command("idle", ["seconds": 400])
        case .displaysAsleep:
            session = "inactive"
            try await app.command("displaysAsleep")
        case .otherThread: thread = .string(root.rawValue)
        }
        try await app.command(
            "attention",
            [
                "window": window, "session": session, "lastInputMilliseconds": .number(JSONNumber(input)),
                "timeline": [
                    "account": .string(account.rawValue), "room": .string(room.rawValue), "liveEdge": .string(liveEdge), "thread": thread,
                    "rows": [],
                ],
            ])
    }

    /// Undoes what the variant changed besides the facts.
    func reset(on app: RigHost) async throws {
        switch self {
        case .idle: try await app.command("idle", ["seconds": 0])
        case .displaysAsleep: try await app.command("displaysAwake")
        case .focused, .notKey, .scrolledUp, .otherThread: break
        }
        try await app.command("attention", ["none": true])
    }
}

/// The states of PN-S29 in which the gate must send nothing.
enum GateVariant: String, Sendable, CaseIterable {
    /// The row visible for 120 s in a window that is not key.
    case notKey
    /// The session locked.
    case locked
    /// The displays asleep.
    case displaysAsleep
    /// The user idle for 200 s.
    case idle
}

/// One row of PN-S29 shown on the rig's app member under a gate variant.
struct RigGateWindow: Sendable {
    /// The app.
    let app: RigHost
    /// The room.
    let room: RoomId
    /// The row.
    let row: EventId
    /// The account.
    let account: AccountKey

    /// Shows the row under `variant`, visible for longer than the gate's 1 s dwell already, until the gate has judged
    /// those facts and its 5 s poll has passed, then clears the facts and undoes the variant; returns the gate's
    /// decision for them.
    func observeWithoutReceipt(_ variant: GateVariant, in rig: HostRig) async throws -> GateEvaluation {
        var window: JSONValue = "keyAndVisible"
        var input: Int64 = -1_000
        var visible: Int64 = -2_000
        var session: JSONValue = "active"
        switch variant {
        case .notKey:
            window = "notAttended"
            visible = -120_000
        case .locked:
            session = "inactive"
            try await app.command("lock")
        case .displaysAsleep:
            session = "inactive"
            try await app.command("displaysAsleep")
        case .idle:
            input = -200_000
            try await app.command("idle", ["seconds": 200])
        }
        let published = try await app.command(
            "attention",
            [
                "window": window, "session": session, "lastInputMilliseconds": .number(JSONNumber(input)),
                "timeline": [
                    "account": .string(account.rawValue), "room": .string(room.rawValue), "liveEdge": "visible",
                    "rows": [["event": .string(row.rawValue), "visibleSinceMilliseconds": .number(JSONNumber(visible))]],
                ],
            ])
        try await rig.time.settle()
        let evaluation = try await app.gateEvaluation(after: try published.decode(Int.self, at: "publication"))
        try await rig.time.advance(by: ReceiptGate.idlePoll)
        try await app.command("attention", ["none": true])
        switch variant {
        case .notKey: break
        case .locked: try await app.command("unlock")
        case .displaysAsleep: try await app.command("displaysAwake")
        case .idle: try await app.command("idle", ["seconds": 0])
        }
        try await rig.time.settle()
        return evaluation
    }
}

/// One evaluation of an app member's receipt gate, as its `gate` event reports it.
struct GateEvaluation: Sendable, Equatable {
    /// The number of the publication of facts it judged.
    let publication: Int
    /// The receipts it decided.
    let receipts: Int
    /// The read-marker moves it decided.
    let readMarkers: Int
}

extension RigHost {
    /// The gate's first evaluation of the facts of publication `publication` or later ones (its first `gate` event
    /// naming such a publication), which the gate writes after the receipts and marker moves it decided. Read after a
    /// settle, when the member has judged every publication it was given.
    func gateEvaluation(after publication: Int) async throws -> GateEvaluation {
        let event = try await next(event: "gate") { data in
            ((try? data.decode(Int.self, at: "publication")) ?? 0) >= publication
        }
        return GateEvaluation(
            publication: try event.data.decode(Int.self, at: "publication"), receipts: try event.data.decode(Int.self, at: "receipts"),
            readMarkers: try event.data.decode(Int.self, at: "readMarkers"))
    }
}

/// A row PN-S44b published, with when it became visible relative to the start.
struct ReaderRow: Sendable {
    /// The event.
    let event: EventId
    /// When it became visible, after the start.
    let visibleAfter: Duration
}

/// PN-S44b's reading view on the rig's app member: the room at its live edge in the key window, the last input at
/// `start` (the member's continuous clock), each row visible since the instant it arrived.
struct RigReading: Sendable {
    /// The app.
    let app: RigHost
    /// The room.
    let room: RoomId
    /// The account.
    let account: AccountKey
    /// The instant of the last input.
    let start: ManualClock.Instant

    /// The messages bob posts, one every 10 s: three minutes of them.
    static let messages = 18

    /// The member's continuous time since `start`.
    var elapsed: Duration {
        start.duration(to: app.time.continuous.now)
    }

    /// Moves the rig's clocks until `instant` after `start`, when that is still ahead.
    func advance(to instant: Duration, in rig: HostRig) async throws {
        let remaining = instant - elapsed
        if remaining > .zero {
            try await rig.time.advance(by: remaining)
        }
    }

    /// Publishes the facts with `rows` visible since their own instants; returns the publication's number.
    @discardableResult
    func publish(_ rows: [ReaderRow]) async throws -> Int {
        let now = elapsed
        var published: [JSONValue] = []
        for row in rows {
            published.append(["event": .string(row.event.rawValue), "visibleSinceMilliseconds": .number(JSONNumber(-HostDurations.milliseconds(now - row.visibleAfter)))])
        }
        return try await app.command(
            "attention",
            [
                "window": "keyAndVisible", "session": "active", "lastInputMilliseconds": .number(JSONNumber(-HostDurations.milliseconds(now))),
                "timeline": ["account": .string(account.rawValue), "room": .string(room.rawValue), "liveEdge": "visible", "rows": .array(published)],
            ]
        ).decode(Int.self, at: "publication")
    }

    /// The events of the member's `receipt` events, in order.
    static func receiptEvents(of app: RigHost) -> [String] {
        var events: [String] = []
        for receipt in app.events(named: "receipt") {
            if let event = try? receipt.data.decode(String.self, at: "event") {
                events.append(event)
            }
        }
        return events
    }
}

extension RigRequests {
    /// The receipt and read-marker requests among `exchanges` that `account`'s device made, by path.
    static func markers(of account: RigAccount, in exchanges: [ServerExchange]) -> [String] {
        var found: [String] = []
        for path in made(by: account, in: exchanges) where path.contains("/receipt/") || path.hasSuffix("/read_markers") {
            found.append(path)
        }
        return found
    }
}

/// Whole milliseconds of a duration, for attention offsets.
enum HostDurations {
    /// The whole milliseconds of `duration`, truncated toward zero.
    static func milliseconds(_ duration: Duration) -> Int64 {
        Int64(clamping: duration.attoseconds / 1_000_000_000_000_000)
    }
}
