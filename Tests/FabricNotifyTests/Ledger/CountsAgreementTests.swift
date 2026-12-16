import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-T4: counts and the ledger share one decision per event (PN 1.6.3; attack R1-B13, R2-NOTIFICATIONS-04).
@Suite(.scratchDirectory)
struct CountsAgreementTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// A third member.
    static let bob = try! UserId("@bob:example.org")

    /// One event of the property, alone in its room.
    struct Case {
        /// The room.
        let room: RoomId
        /// Whether the room has two members.
        let direct: Bool
        /// The event as placed.
        let event: TestEvent
        /// The decrypted content, for encrypted events that decrypt.
        let decrypted: JSONValue?
        /// Whether it arrives live.
        let live: Bool
    }

    /// The push rules of a seed: the defaults, or with group messages off, a keyword, a muted room or direct chats
    /// off (the user's settings of PN 1.12).
    static func rules(seed: UInt64, muted: RoomId) -> JSONValue {
        let message: JSONValue = [
            "rule_id": ".m.rule.message", "default": true, "enabled": false,
            "conditions": [["kind": "event_match", "key": "type", "pattern": "m.room.message"]], "actions": ["notify"],
        ]
        let keyword: JSONValue = [
            "rule_id": "cake", "default": false, "enabled": true, "pattern": "cake",
            "actions": ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]],
        ]
        let mute: JSONValue = [
            "rule_id": .string(muted.rawValue), "default": false, "enabled": true,
            "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(muted.rawValue)]], "actions": [],
        ]
        let direct: JSONValue = [
            "rule_id": ".m.rule.room_one_to_one", "default": true, "enabled": false,
            "conditions": [["kind": "room_member_count", "is": "2"], ["kind": "event_match", "key": "type", "pattern": "m.room.message"]],
            "actions": ["notify", ["set_tweak": "sound", "value": "default"]],
        ]
        switch seed % 5 {
        case 1: return ["global": ["underride": [message]]]
        case 2: return ["global": ["content": [keyword]]]
        case 3: return ["global": ["override": [mute]]]
        case 4: return ["global": ["underride": [direct]]]
        default: return ["global": [:]]
        }
    }

    /// The random cases of a seed.
    static func cases(seed: UInt64, generator: inout SplitMix64) -> [Case] {
        (0..<Int.random(in: 6...14, using: &generator)).map { index in
            let room = try! RoomId("!c\(seed)_\(index):example.org")
            let direct = Bool.random(using: &generator)
            let live = Bool.random(using: &generator)
            let age: Int64 = live ? 2_000 : 2 * 3_600_000
            let id = "$c\(seed)_\(index)"
            let mention = Int.random(in: 0..<4, using: &generator) == 0
            let body = Int.random(in: 0..<4, using: &generator) == 0 ? "let them eat cake" : "hello"
            let clear: JSONValue = mention
                ? ["msgtype": "m.text", "body": .string(body), "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]
                : ["msgtype": Int.random(in: 0..<6, using: &generator) == 0 ? "m.notice" : "m.text", "body": .string(body)]
            switch Int.random(in: 0..<4, using: &generator) {
            case 0:
                return Case(room: room, direct: direct, event: .encrypted(id, from: alice, age: age), decrypted: nil, live: live)
            case 1:
                return Case(room: room, direct: direct, event: .encrypted(id, from: alice, age: age), decrypted: clear, live: live)
            default:
                return Case(room: room, direct: direct, event: .event(id, from: alice, type: "m.room.message", content: clear, age: age), decrypted: nil, live: live)
            }
        }
    }

    /// Property: for random events (clear, decrypted and undecryptable; live and catch-up), rules and room sizes,
    /// DC's notify and highlight counts equal the ledger's decision for the event; once the live graces expired, an
    /// undecryptable event counts as a notification exactly when the ledger presents it as a placeholder or in a
    /// summary.
    @Test(arguments: Array(UInt64(1)...UInt64(15)))
    func countsAndLedgerShareOneDecisionPerEvent(seed: UInt64) async throws {
        // Arrange
        var generator = SplitMix64(seed: seed)
        let fixture = try await LedgerFixture.make()
        let cases = Self.cases(seed: seed, generator: &generator)
        let rules = Self.rules(seed: seed, muted: cases[0].room)
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, rules.encoded(), effect: .changes([.pushRules: [.account]]))
        }
        try await fixture.createRooms(cases.map { RoomMembers(room: $0.room, members: $0.direct ? [Self.alice] : [Self.alice, Self.bob]) })

        // Act
        for item in cases {
            let origin = item.live ? LedgerOrigins.live(since: item.room.rawValue) : LedgerOrigins.catchUp(since: item.room.rawValue)
            try await fixture.sync(item.room, [item.event], origin: origin)
            if let decrypted = item.decrypted {
                try await fixture.decrypt(item.room, item.event.id, type: "m.room.message", content: decrypted)
            }
        }
        let deadlines = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(deadlines, in: &txn)
        }
        let rooms = cases.map(\.room)
        let ids = cases.map(\.event.id)
        let read = try await fixture.read { snapshot throws(StoreFailure) in
            CountedView(
                view: try LedgerView(rooms: rooms, events: ids, in: snapshot),
                counts: try rooms.map { room throws(StoreFailure) in try UnreadRead.counts(of: room, account: LedgerFixture.me, in: snapshot) })
        }
        let view = read.view
        let counts = read.counts
        var disagreements: [String] = []
        for (item, reading) in zip(cases, counts) {
            guard case .counted(let room) = reading else {
                disagreements.append("\(item.event.id): no counts")
                continue
            }
            let candidate = view.candidate(item.room, item.event.id)
            let notified = candidate.map { $0.state.isVisible } ?? false
            if (room.total.notify.value > 0) != notified {
                disagreements.append("\(item.event.id): counts notify \(room.total.notify.value), ledger \(String(describing: candidate?.state))")
            }
            if candidate?.state == .shown(.individual) {
                let presented = view.presented(of: item.event.id).first
                if (room.total.highlight.value > 0) != (presented?.request?.relevance == .highlight) {
                    disagreements.append("\(item.event.id): counts highlight \(room.total.highlight.value), ledger relevance \(String(describing: presented?.request?.relevance))")
                }
            }
        }

        // Assert
        #expect(disagreements.isEmpty, "\(disagreements)")
        await fixture.release()
    }
}

/// Writes the user's push rules.
enum TestRulesWrite: StoreStatement {
    /// The global ruleset document.
    case global

    /// The content bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (1, -1, 'm.push_rules', ?1, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
