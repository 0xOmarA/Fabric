import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Testing

/// Reachability from the rules alone, used to skip gap fills in rooms nothing can notify in (PN 1.6.2,
/// attack R1-P4).
struct NotifiabilityTests {
    /// A room muted by an override rule (`event_match room_id`, no `notify`) that precedes every notifying
    /// override, and every room under an enabled master rule, are `impossible`; everything else is
    /// `possible`: a room rule mute (mentions still notify), a mute of another room, a mute placed after a
    /// notifying override, a disabled mute, a mute with a second condition, a mute that notifies, and no
    /// rules at all. The verdict is sound: for every ruleset and a corpus of events and contexts, no event
    /// of an `impossible` room notifies, even provisionally.
    @Test func mutedByOverrideIsImpossibleEverythingElsePossible() throws {
        // Arrange
        let room = try RoomId(PushFixtures.roomId)
        let cases = NotifiabilityCases.all
        let corpus = try NotifiabilityCases.corpus()
        let contexts = try NotifiabilityCases.contexts()

        // Act
        let verdicts = try cases.map { entry in PushEvaluator().notifiability(of: room, rules: try PushFixtures.ruleset(entry.global)) }
        let notifyingInImpossibleRooms = try zip(cases, verdicts).filter { _, verdict in verdict != .possible }.flatMap { entry, _ in
            let rules = try PushFixtures.ruleset(entry.global)
            return corpus.flatMap { event in contexts.map { PushFixtures.decide(event, rules, $0) } }.filter(NotifiabilityCases.mayNotify)
        }

        // Assert
        #expect(verdicts.map(NotifiabilityCases.describe) == cases.map(\.expected))
        #expect(notifyingInImpossibleRooms.isEmpty)
    }
}

/// One ruleset and its expected reachability for `PushFixtures.roomId`.
private struct NotifiabilityCase {
    /// The `global` ruleset.
    let global: String
    /// `possible` or `impossible <rule>`.
    let expected: String
}

/// The rulesets, events and contexts of the reachability test.
private enum NotifiabilityCases {
    /// An override rule object.
    static func override(_ id: String, enabled: Bool = true, conditions: String, actions: String = "[]") -> String {
        #"{"rule_id": "\#(id)", "default": false, "enabled": \#(enabled), "conditions": [\#(conditions)], "actions": \#(actions)}"#
    }

    /// The `event_match room_id` condition for `room`.
    static func roomIs(_ room: String) -> String {
        #"{"kind": "event_match", "key": "room_id", "pattern": "\#(room)"}"#
    }

    /// The cases.
    static let all: [NotifiabilityCase] = [
        NotifiabilityCase(global: #"{"override": [\#(override("mute", conditions: roomIs("!room:example.org")))]}"#, expected: "impossible mute"),
        NotifiabilityCase(global: #"{"override": [\#(override("mute", conditions: roomIs("!ROOM:example.org")))]}"#, expected: "impossible mute"),
        NotifiabilityCase(global: #"{"override": [\#(override("glob", conditions: roomIs("!room:*")))]}"#, expected: "impossible glob"),
        NotifiabilityCase(
            global: #"{"override": [{"rule_id": ".m.rule.master", "default": true, "enabled": true, "conditions": [], "actions": []}]}"#,
            expected: "impossible .m.rule.master"),
        NotifiabilityCase(global: #"{"room": [{"rule_id": "!room:example.org", "default": false, "enabled": true, "actions": []}]}"#, expected: "possible"),
        NotifiabilityCase(global: #"{"override": [\#(override("mute", conditions: roomIs("!elsewhere:example.org")))]}"#, expected: "possible"),
        NotifiabilityCase(
            global:
                #"{"override": [\#(override("keyword", conditions: #"{"kind": "event_match", "key": "content.body", "pattern": "x"}"#, actions: #"["notify"]"#)), \#(override("mute", conditions: roomIs("!room:example.org")))]}"#,
            expected: "possible"),
        NotifiabilityCase(global: #"{"override": [\#(override("mute", enabled: false, conditions: roomIs("!room:example.org")))]}"#, expected: "possible"),
        NotifiabilityCase(
            global:
                #"{"override": [\#(override("mute", conditions: roomIs("!room:example.org") + #", {"kind": "event_match", "key": "type", "pattern": "m.room.message"}"#))]}"#,
            expected: "possible"),
        NotifiabilityCase(
            global: #"{"override": [\#(override("loud", conditions: roomIs("!room:example.org"), actions: #"["notify"]"#))]}"#, expected: "possible"),
        NotifiabilityCase(global: #"{}"#, expected: "possible"),
        NotifiabilityCase(
            global:
                #"{"override": [\#(override("future", conditions: #"{"kind": "org.example.future"}"#, actions: #"["notify"]"#)), \#(override("mute", conditions: roomIs("!room:example.org")))]}"#,
            expected: "impossible mute"),
    ]

    /// Events of every kind the defaults and the case rules react to.
    static func corpus() throws -> [PushableEvent] {
        let room = try RoomId(PushFixtures.roomId)
        let messages = try [
            #"{"body": "x"}"#, #"{"body": "hi", "m.mentions": {"user_ids": ["@alice:example.org"]}}"#, #"{"body": "@room", "m.mentions": {"room": true}}"#,
            #"{"body": "Alice, look"}"#, #"{"msgtype": "m.notice", "body": "n"}"#,
        ].map { try PushFixtures.message($0) }
        let others = try [
            #"{"type": "m.room.tombstone", "state_key": "", "sender": "@bob:example.org", "content": {}}"#,
            #"{"type": "m.call.invite", "sender": "@bob:example.org", "content": {}}"#,
            #"{"type": "m.room.member", "state_key": "@alice:example.org", "sender": "@bob:example.org", "content": {"membership": "invite"}}"#,
        ].map { try PushFixtures.event($0) }
        let envelope = try PushableEvent(
            undecryptable: try PushFixtures.view(#"{"type": "m.room.encrypted", "sender": "@bob:example.org", "content": {}}"#), room: room)
        return messages + others + [envelope]
    }

    /// Contexts with every fact known and with every fact unknown, in rooms of 2 and 5.
    static func contexts() throws -> [PushEvaluationContext] {
        try [
            PushFixtures.context(members: .known(2), senderPower: .known(.creator)),
            PushFixtures.context(members: .known(5)),
            PushFixtures.context(
                displayName: .unknown(.notYetLoaded), members: .unknown(.notYetLoaded), senderPower: .unknown(.notYetLoaded),
                notificationPowers: .unknown(.notYetLoaded)),
        ]
    }

    /// Whether a decision notifies, provisionally included.
    static func mayNotify(_ decision: PushDecision) -> Bool {
        switch decision {
        case .notify, .undetermined(_, .notify): true
        case .silent, .undetermined(_, .silent): false
        }
    }

    /// A verdict as text.
    static func describe(_ verdict: RoomNotifiability) -> String {
        switch verdict {
        case .possible: "possible"
        case .impossible(let rule): "impossible \(rule.rawValue)"
        }
    }
}
