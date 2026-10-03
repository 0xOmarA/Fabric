import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Testing

/// The examples of the spec's push module and appendices as vectors (PN 1.6.2, PN-T1; weaker oracle: the
/// spec text itself, the third-party oracle being tuwunel in `EvaluatorTuwunelTests`).
struct SpecExampleTests {
    /// Every example of `push.md` and the appendix (globs, `ex*ple` word boundaries, escaped dotted keys,
    /// scalar non-coercion) gives the documented result.
    ///
    /// Each condition example becomes a user override rule `vector` ahead of the spec defaults; the example
    /// matches exactly when that rule decides. The `curl` examples of "Push Rules: Events" (room and sender
    /// mutes, the `cake` keyword with its sound, `cake*lie`, the `beer` override with `room_member_count <=10`)
    /// are evaluated as whole rulesets.
    @Test func specExamplesEvaluateAsDocumented() throws {
        // Arrange
        let conditionVectors = SpecVectors.conditions
        let rulesetVectors = SpecVectors.rulesets

        // Act
        let conditionResults = try conditionVectors.map { vector in
            let rules = try PushFixtures.ruleset(
                #"{"override": [{"rule_id": "vector", "default": false, "enabled": true, "conditions": [\#(vector.condition)], "actions": ["notify"]}]}"#)
            let decision = PushFixtures.decide(try PushFixtures.event(vector.event), rules, try PushFixtures.context(members: .known(vector.members)))
            return VectorResult(label: vector.label, expected: vector.expected ? "vector" : "not vector", actual: PushFixtures.decidingRule(decision) == "vector" ? "vector" : "not vector")
        }
        let rulesetResults = try rulesetVectors.map { vector in
            let decision = PushFixtures.decide(
                try PushFixtures.event(vector.event), try PushFixtures.ruleset(vector.global), try PushFixtures.context(members: .known(vector.members)))
            return VectorResult(label: vector.label, expected: vector.expected, actual: SpecVectors.describe(decision))
        }

        // Assert
        #expect(conditionResults.count == 22)
        #expect(rulesetResults.count == 8)
        for result in conditionResults + rulesetResults {
            #expect(result.actual == result.expected, "\(result.label)")
        }
    }

    /// The appendix's escape examples parse to the documented property names, and other backslash sequences
    /// stay as written.
    @Test func dottedPathsFollowTheAppendixEscapes() {
        // Arrange
        let sources = ["content.m\\.relates_to", "content.m\\\\foo", "content.\\x", "a..b", "trailing\\"]

        // Act
        let parsed = sources.map { DottedPath($0).names }

        // Assert
        #expect(parsed[0] == ["content", "m.relates_to"])
        #expect(parsed[1] == ["content", "m\\foo"])
        #expect(parsed[2] == ["content", "\\x"])
        #expect(parsed[3] == ["a", "", "b"])
        #expect(parsed[4] == ["trailing\\"])
    }
}

/// One evaluated vector.
private struct VectorResult {
    /// What the vector exercises.
    let label: String
    /// The documented outcome.
    let expected: String
    /// Fabric's outcome.
    let actual: String
}

/// A condition example: one condition, one event, whether it matches.
private struct ConditionVector {
    /// What the vector exercises.
    let label: String
    /// The condition object.
    let condition: String
    /// The event.
    let event: String
    /// The room's member count.
    let members: Int
    /// Whether the spec says it matches.
    let expected: Bool
}

/// A ruleset example: a `global` object, one event, the documented decision.
private struct RulesetVector {
    /// What the vector exercises.
    let label: String
    /// The `global` ruleset.
    let global: String
    /// The event.
    let event: String
    /// The room's member count.
    let members: Int
    /// The documented decision, as `describe` writes it.
    let expected: String
}

/// The vectors, transcribed from `push.md` and the appendices.
private enum SpecVectors {
    /// A topic event with `topic` as raw JSON.
    static func topic(_ topic: String) -> String {
        #"{"content": {"topic": \#(topic)}, "event_id": "$143273582443PhrSn:example.org", "room_id": "!636q39766251:example.com", "sender": "@example:example.org", "state_key": "", "type": "m.room.topic"}"#
    }

    /// A message with `body`.
    static func body(_ body: String) -> String {
        #"{"content": {"body": "\#(body)"}, "event_id": "$143273976499sgjks:example.org", "room_id": "!636q39766251:example.com", "sender": "@example:example.org", "type": "m.room.message"}"#
    }

    /// A create event with `m.federate` as raw JSON.
    static func create(_ federate: String) -> String {
        #"{"content": {"creator": "@example:example.org", "m.federate": \#(federate), "predecessor": {"event_id": "$something:example.org", "room_id": "!oldroom:example.org"}, "room_version": "1"}, "event_id": "$143273582443PhrSn:example.org", "room_id": "!636q39766251:example.com", "sender": "@example:example.org", "state_key": "", "type": "m.room.create"}"#
    }

    /// The canonical alias example.
    static let aliases =
        ##"{"content": {"alias": "#somewhere:localhost", "alt_aliases": ["#somewhere:example.org", "#myroom:example.com"]}, "event_id": "$143273582443PhrSn:example.org", "origin_server_ts": 1432735824653, "room_id": "!jEsUZKDJdhlrceRyVU:example.org", "sender": "@example:example.org", "state_key": "", "type": "m.room.canonical_alias", "unsigned": {"age": 1234}}"##

    /// The condition examples.
    static let conditions: [ConditionVector] = {
        let lunch = #"{"kind": "event_match", "key": "content.topic", "pattern": "lunc?*"}"#
        let example = #"{"kind": "event_match", "key": "content.body", "pattern": "ex*ple"}"#
        let federate = #"{"kind": "event_property_is", "key": "content.m\\.federate", "value": true}"#
        let alias = ##"{"kind": "event_property_contains", "key": "content.alt_aliases", "value": "#myroom:example.com"}"##
        let partial = #"{"kind": "event_property_contains", "key": "content.alt_aliases", "value": ":example.com"}"#
        let star = #"{"kind": "event_match", "key": "content.missing", "pattern": "*"}"#
        return [
            ConditionVector(label: "lunc?* matches Lunch plans", condition: lunch, event: topic(#""Lunch plans""#), members: 5, expected: true),
            ConditionVector(label: "lunc?* matches LUNCH", condition: lunch, event: topic(#""LUNCH""#), members: 5, expected: true),
            ConditionVector(label: "lunc?* not leading space", condition: lunch, event: topic(#"" lunch""#), members: 5, expected: false),
            ConditionVector(label: "lunc?* ? needs a character", condition: lunch, event: topic(#""lunc""#), members: 5, expected: false),
            ConditionVector(label: "lunc?* not null", condition: lunch, event: topic("null"), members: 5, expected: false),
            ConditionVector(label: "ex*ple in An example event.", condition: example, event: body("An example event."), members: 5, expected: true),
            ConditionVector(label: "ex*ple matches exple", condition: example, event: body("exple"), members: 5, expected: true),
            ConditionVector(label: "ex*ple spans words", condition: example, event: body("An exciting triple-whammy"), members: 5, expected: true),
            ConditionVector(label: "ex*ple not inside examples", condition: example, event: body("examples"), members: 5, expected: false),
            ConditionVector(label: "ex*ple not after a word character", condition: example, event: body("reexample"), members: 5, expected: false),
            ConditionVector(label: "m.federate true matches", condition: federate, event: create("true"), members: 5, expected: true),
            ConditionVector(label: "m.federate string true", condition: federate, event: create(#""true""#), members: 5, expected: false),
            ConditionVector(label: "m.federate integer 1", condition: federate, event: create("1"), members: 5, expected: false),
            ConditionVector(label: "alt_aliases contains", condition: alias, event: aliases, members: 5, expected: true),
            ConditionVector(label: "alt_aliases partial value", condition: partial, event: aliases, members: 5, expected: false),
            ConditionVector(label: "* never matches an absent key", condition: star, event: body("x"), members: 5, expected: false),
            ConditionVector(
                label: "escaped key m\\foo", condition: #"{"kind": "event_match", "key": "content.m\\\\foo", "pattern": "b?r"}"#,
                event: #"{"type": "x", "sender": "@b:x", "content": {"m\\foo": "bar"}}"#, members: 5, expected: true),
            ConditionVector(
                label: "unescaped dot is a separator", condition: #"{"kind": "event_match", "key": "content.m.foo", "pattern": "bar"}"#,
                event: #"{"type": "x", "sender": "@b:x", "content": {"m.foo": "bar"}}"#, members: 5, expected: false),
            ConditionVector(
                label: "* matches zero characters", condition: #"{"kind": "event_match", "key": "content.v", "pattern": "a*b"}"#,
                event: #"{"type": "x", "sender": "@b:x", "content": {"v": "ab"}}"#, members: 5, expected: true),
            ConditionVector(
                label: "? matches exactly one", condition: #"{"kind": "event_match", "key": "content.v", "pattern": "a?b"}"#,
                event: #"{"type": "x", "sender": "@b:x", "content": {"v": "ab"}}"#, members: 5, expected: false),
            ConditionVector(
                label: "room_member_count <=10 with 10", condition: #"{"kind": "room_member_count", "is": "<=10"}"#, event: body("x"), members: 10,
                expected: true),
            ConditionVector(
                label: "room_member_count <=10 with 11", condition: #"{"kind": "room_member_count", "is": "<=10"}"#, event: body("x"), members: 11,
                expected: false),
        ]
    }()

    /// The `curl` examples of "Push Rules: Events".
    static let rulesets: [RulesetVector] = {
        let mutedRoom = #"{"room": [{"rule_id": "!room:example.org", "default": false, "enabled": true, "actions": []}]}"#
        let mutedSender = #"{"sender": [{"rule_id": "@spambot:matrix.org", "default": false, "enabled": true, "actions": []}]}"#
        let cake =
            #"{"content": [{"rule_id": "U3BvbmdlIGNha2UgaXMgYmVzdA", "default": false, "enabled": true, "pattern": "cake*lie", "actions": ["notify"]}, {"rule_id": "SSByZWFsbHkgbGlrZSBjYWtl", "default": false, "enabled": true, "pattern": "cake", "actions": ["notify", {"set_tweak": "sound", "value": "cakealarm.wav"}]}]}"#
        let beer =
            #"{"override": [{"rule_id": "U2VlIHlvdSBpbiBUaGUgRHVrZQ", "default": false, "enabled": true, "conditions": [{"kind": "event_match", "key": "content.body", "pattern": "beer"}, {"kind": "room_member_count", "is": "<=10"}], "actions": ["notify", {"set_tweak": "sound", "value": "beeroclock.wav"}]}]}"#
        let spam = #"{"type": "m.room.message", "sender": "@spambot:matrix.org", "content": {"body": "buy"}}"#
        return [
            RulesetVector(label: "room rule mutes the room", global: mutedRoom, event: body("hello"), members: 5, expected: "silent !room:example.org"),
            RulesetVector(label: "sender rule mutes the sender", global: mutedSender, event: spam, members: 5, expected: "silent @spambot:matrix.org"),
            RulesetVector(
                label: "cake keyword with its sound", global: cake, event: body("I like cake"), members: 5,
                expected: #"notify SSByZWFsbHkgbGlrZSBjYWtl sound named("cakealarm.wav") plain"#),
            RulesetVector(
                label: "cake*lie supersedes cake", global: cake, event: body("the cake is a lie"), members: 5,
                expected: "notify U3BvbmdlIGNha2UgaXMgYmVzdA sound none plain"),
            RulesetVector(
                label: "cake is not inside cakes", global: cake, event: body("cakes"), members: 5, expected: "notify .m.rule.message sound none plain"),
            RulesetVector(
                label: "beer in a room of 10", global: beer, event: body("beer time"), members: 10,
                expected: #"notify U2VlIHlvdSBpbiBUaGUgRHVrZQ sound named("beeroclock.wav") plain"#),
            RulesetVector(
                label: "beer in a room of 11", global: beer, event: body("beer time"), members: 11, expected: "notify .m.rule.message sound none plain"),
            RulesetVector(
                label: "beer in a two-member room", global: beer, event: body("beer time"), members: 2,
                expected: #"notify U2VlIHlvdSBpbiBUaGUgRHVrZQ sound named("beeroclock.wav") plain"#),
        ]
    }()

    /// A decision as text: `notify <rule> sound <tweak> <highlight>` or `silent <rule>`.
    static func describe(_ decision: PushDecision) -> String {
        switch decision {
        case .notify(let presentation):
            let highlight =
                switch presentation.highlight {
                case .highlight: "highlight"
                case .plain: "plain"
                }
            return "notify \(presentation.rule.rawValue) sound \(presentation.sound) \(highlight)"
        case .silent(.rule(let rule)):
            return "silent \(rule.rawValue)"
        case .silent(let cause):
            return "silent \(cause)"
        case .undetermined(let missing, let provisional):
            return "undetermined \(missing) \(provisional)"
        }
    }
}
