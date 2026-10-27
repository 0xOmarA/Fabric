import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Focus suppression and the receipt gate in the app role (PN 1.7.9, 1.11.3; PN-S11, PN-S29, PN-S44, PN-S44b; N18,
/// R1-B2): attention facts published through the app host's `attention` line, system input idle through `idle`, and
/// the receipts the gate sends observed as host events and at the proxy. A locked session or sleeping displays are
/// both delivered as the operating-system event and published as an inactive session, which is what ES's attention
/// publisher does with them in the UI role (PN 1.3.6); the host has no publisher of its own.
@Suite(.serialized, .scratchDirectory)
struct FocusReceiptSystemTests {
    /// PN-S11: a message in the room an attentive user shows at its live edge in the key window is not posted; with the
    /// window not key, the timeline scrolled up, the user idle for over 5 minutes, the displays asleep, or another
    /// thread shown, the message is posted.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func focusedRoomAtLiveEdgeIsSuppressedOtherwisePosted() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("focus", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let root = try await bob.sendText("root-s11", to: room)
            let center = CenterRecords(file: scenario.center)
            try await center.waitForEvents(["root-s11"])
            var outcomes: [FocusVariant: Bool] = [:]

            // Act
            for variant in FocusVariant.allCases {
                try await variant.publish(on: app, room: room, account: account, otherThread: root)
                let text = "\(variant.rawValue)-s11"
                let event = try await bob.sendText(text, to: room)
                try await scenario.waitForPlaced([event], account: account, through: app)
                if variant.expectsPost {
                    try await center.waitForEvents([text])
                }
                outcomes[variant] = try !center.eventAdds(containing: text).isEmpty
                try await variant.reset(on: app)
            }

            // Assert
            #expect(outcomes == Dictionary(uniqueKeysWithValues: FocusVariant.allCases.map { ($0, $0.expectsPost) }))
        }
    }

    /// PN-S29: a message is posted while the window is not key; with its row visible for 120 s in that window, or with the
    /// session locked, the displays asleep, or the user idle for 200 s, no receipt or read-marker request is made; with
    /// the window key and the row scrolled into view by an attentive user, exactly one receipt is sent, for that row.
    /// Each quiet state is held until the gate has judged it (its `gate` event for that publication of facts), so "no
    /// receipt" is the gate's decision for that state, never what a fixed wait happened to see.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func receiptsOnlyAfterAttentiveDisplay() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("gate", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let event = try await bob.sendText("gated-s29", to: room)
            try await center.waitForEvents(["gated-s29"])
            let mark = try await scenario.logMark()
            let quiet = GateWindow(app: app, room: room, row: event, account: account)
            var quietDecisions: [GateVariant: GateEvaluation] = [:]

            // Act
            for variant in GateVariant.allCases {
                quietDecisions[variant] = try await quiet.observeWithoutReceipt(variant)
            }
            let quietRequests = try await scenario.markerRequests(since: mark)
            try await app.showRoom(room, rows: [event], account: account)
            let receipt = try await app.channel.waitForEvent(named: "receipt", timeout: .seconds(30))
            try await eventually("the receipt reaches the server", timeout: .seconds(30), interval: .milliseconds(200)) {
                try await scenario.markerRequests(since: mark).count >= 1
            }
            let allRequests = try await scenario.markerRequests(since: mark)

            // Assert
            #expect(quietDecisions.count == GateVariant.allCases.count)
            #expect(quietDecisions.values.allSatisfy { $0.receipts == 0 && $0.readMarkers == 0 })
            #expect(quietRequests.isEmpty)
            #expect(try receipt.data.decode(String.self, at: "event") == event.rawValue)
            #expect(allRequests.filter { $0.path.contains("/receipt/") }.count == 1)
            #expect(app.channel.events(named: "receipt").count == 1)
        }
    }

    /// PN-S44: the app publishes facts once: room R at its live edge, input now, system idle growing with the clock. A
    /// message in R is suppressed, and its row, published visible, is receipted a second later by the gate's own timer
    /// with no further fact. Then nothing is published while the app's clocks move five minutes on (jumps of its awake
    /// time, which its attention facts, idle time and commit contexts follow, CR-W6-4): a mention in R is posted,
    /// because the user is idle by the clock at the mention's commit.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func idleUserIsNotFocusedWithoutRepublishedFacts() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("idle", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await app.command("idle", ["seconds": 0, "growWithClock": true])
            try await app.showRoom(room, rows: [], account: account)

            // Act
            let suppressed = try await bob.sendText("recent-s44", to: room)
            try await scenario.waitForPlaced([suppressed], account: account, through: app)
            let suppressedAdds = try center.eventAdds(containing: "recent-s44")
            try await app.command(
                "attention",
                [
                    "window": "keyAndVisible", "session": "active", "lastInputMilliseconds": 0,
                    "timeline": [
                        "account": .string(account.key.rawValue), "room": .string(room.rawValue), "liveEdge": "visible",
                        "rows": [["event": .string(suppressed.rawValue), "visibleSinceMilliseconds": 0]],
                    ],
                ])
            let receipt = try await app.channel.waitForEvent(named: "receipt", timeout: .seconds(30))
            try await app.advanceAwake(by: .seconds(310))
            try await bob.sendMention("later-s44", of: account.user.userID, to: room)
            let later = try await center.waitForEvents(["later-s44"])

            // Assert
            #expect(suppressedAdds.isEmpty)
            #expect(try receipt.data.decode(String.self, at: "event") == suppressed.rawValue)
            #expect(later["later-s44"]?.count == 1)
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

    /// Whether a message is posted under the variant.
    var expectsPost: Bool {
        self != .focused
    }

    /// Publishes the variant's facts.
    func publish(on app: SystemHost, room: RoomId, account: SystemAccount, otherThread root: EventId) async throws {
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
                    "account": .string(account.key.rawValue), "room": .string(room.rawValue), "liveEdge": .string(liveEdge), "thread": thread,
                    "rows": [],
                ],
            ])
    }

    /// Undoes what the variant changed besides the facts.
    func reset(on app: SystemHost) async throws {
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

/// One row of PN-S29 shown under a gate variant.
struct GateWindow: Sendable {
    /// The app.
    let app: SystemHost
    /// The room.
    let room: RoomId
    /// The row.
    let row: EventId
    /// The account.
    let account: SystemAccount

    /// Shows the row under `variant`, visible for longer than the gate's 1 s dwell already, until the gate has judged
    /// those facts, then clears the facts and undoes the variant; returns the gate's decision for them.
    func observeWithoutReceipt(_ variant: GateVariant) async throws -> GateEvaluation {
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
                    "account": .string(account.key.rawValue), "room": .string(room.rawValue), "liveEdge": "visible",
                    "rows": [["event": .string(row.rawValue), "visibleSinceMilliseconds": .number(JSONNumber(visible))]],
                ],
            ])
        let evaluation = try await app.waitForGate(try published.decode(Int.self, at: "publication"))
        try await app.command("attention", ["none": true])
        switch variant {
        case .notKey: break
        case .locked: try await app.command("unlock")
        case .displaysAsleep: try await app.command("displaysAwake")
        case .idle: try await app.command("idle", ["seconds": 0])
        }
        return evaluation
    }
}

/// One evaluation of an app host's receipt gate, as its `gate` event reports it.
struct GateEvaluation: Sendable, Equatable {
    /// The number of the publication of facts it judged.
    let publication: Int
    /// The receipts it decided.
    let receipts: Int
    /// The read-marker moves it decided.
    let readMarkers: Int
}

extension SystemHost {

    /// Waits until this app host's receipt gate has judged the facts of publication `publication` (or later ones): its
    /// first `gate` event naming such a publication. The gate reports every evaluation after its receipts and marker
    /// moves, so what it decided for those facts has been reported by then.
    @discardableResult
    func waitForGate(_ publication: Int, timeout: Duration = .seconds(30)) async throws -> GateEvaluation {
        let event = try await channel.waitForEvent(named: "gate", timeout: timeout) { data in
            ((try? data.decode(Int.self, at: "publication")) ?? 0) >= publication
        }
        return GateEvaluation(
            publication: try event.data.decode(Int.self, at: "publication"), receipts: try event.data.decode(Int.self, at: "receipts"),
            readMarkers: try event.data.decode(Int.self, at: "readMarkers"))
    }
}

extension SystemScenario {
    /// The receipt and read-marker requests the proxy logged since `mark`.
    func markerRequests(since mark: Int) async throws -> [ProxyLogEntry] {
        try await proxy.log(since: mark).filter { $0.path.contains("/receipt/") || $0.path.hasSuffix("/read_markers") }
    }
}

/// Whole milliseconds of a duration, for attention offsets.
enum HostDurations {
    /// The whole milliseconds of `duration`, truncated toward zero.
    static func milliseconds(_ duration: Duration) -> Int64 {
        Int64(clamping: duration.attoseconds / 1_000_000_000_000_000)
    }
}
