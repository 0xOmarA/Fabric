import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Testing

/// The three-valued evaluator: missing context, own events, encrypted forms and the conditions that read
/// context (PN 1.6.2).
struct EvaluatorTests {
    /// Missing power levels before `.m.rule.is_room_mention` gives `undetermined([.powerLevels])` and a
    /// provisional `notify` with the rule's highlight, although `.m.rule.message` matches later; with the
    /// levels known the same event is decided either way.
    @Test func unknownContextYieldsUndeterminedWithNotifyingProvisional() throws {
        // Arrange
        let rules = PushRuleset.specDefaults(for: try UserId(PushFixtures.ownUser))
        let roomMention = try PushFixtures.message(#"{"body": "@room look", "m.mentions": {"room": true}}"#)
        let unknownLevels = try PushFixtures.context(senderPower: .unknown(.notYetLoaded), notificationPowers: .unknown(.notYetLoaded))
        let moderator = try PushFixtures.context(senderPower: .known(.level(50)))
        let member = try PushFixtures.context(senderPower: .known(.level(0)))

        // Act
        let undetermined = PushFixtures.decide(roomMention, rules, unknownLevels)
        let fromModerator = PushFixtures.decide(roomMention, rules, moderator)
        let fromMember = PushFixtures.decide(roomMention, rules, member)

        // Assert
        let isRoomMention = try PushRuleId(".m.rule.is_room_mention")
        #expect(
            undetermined
                == .undetermined(missing: [.powerLevels], provisional: .notify(NotifyPresentation(rule: isRoomMention, sound: .none, highlight: .highlight))))
        #expect(fromModerator == .notify(NotifyPresentation(rule: isRoomMention, sound: .none, highlight: .highlight)))
        #expect(fromMember == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.message"), sound: .none, highlight: .plain)))
    }

    /// Every need of every undecided rule before the deciding one is reported: an unknown member count
    /// (the one-to-one rules) and an unknown display name (a user rule) together.
    @Test func everyMissingNeedBeforeTheDecidingRuleIsReported() throws {
        // Arrange
        let rules = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "name", "default": false, "enabled": true, "conditions": [{"kind": "contains_display_name"}], "actions": ["notify", {"set_tweak": "highlight"}]}]}"#
        )
        let message = try PushFixtures.message(#"{"body": "plain words"}"#)
        let context = try PushFixtures.context(displayName: .unknown(.partialData), members: .unknown(.notReportedByServer))

        // Act
        let decision = PushFixtures.decide(message, rules, context)

        // Assert
        #expect(
            decision
                == .undetermined(
                    missing: [.displayName, .memberCount],
                    provisional: .notify(NotifyPresentation(rule: try PushRuleId("name"), sound: .none, highlight: .highlight))))
    }

    /// `contains_display_name` matches the name between word boundaries, case-insensitively and literally
    /// (a `*` in the name matches only a `*`); an absent display name never matches.
    @Test func displayNameMatchesAsWordBoundedLiteralText() throws {
        // Arrange
        let rules = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "name", "default": false, "enabled": true, "conditions": [{"kind": "contains_display_name"}], "actions": ["notify"]}]}"#
        )
        let cases: [(body: String, name: Knowledge<UserText>)] = [
            ("hey ALICE, lunch?", .known(UserText("Alice"))), ("malice aforethought", .known(UserText("Alice"))),
            ("a*b is here", .known(UserText("a*b"))), ("axxb is here", .known(UserText("a*b"))), ("Alice", .confirmedAbsent),
        ]

        // Act
        let deciding = try cases.map { entry in
            PushFixtures.decidingRule(
                PushFixtures.decide(try PushFixtures.message(#"{"body": "\#(entry.body)"}"#), rules, try PushFixtures.context(displayName: entry.name)))
        }

        // Assert
        #expect(deciding == ["name", ".m.rule.message", "name", ".m.rule.message", ".m.rule.message"])
    }

    /// The user's own events are silent whatever the rules; a disabled rule and a rule with an unknown
    /// condition kind never match; an enabled master rule silences everything first.
    @Test func ownEventsDisabledRulesUnknownConditionsAndMasterBehaveAsSpecified() throws {
        // Arrange
        let mention = #"{"body": "x", "m.mentions": {"user_ids": ["@alice:example.org"]}}"#
        let own = try PushFixtures.event(#"{"type": "m.room.message", "sender": "@alice:example.org", "content": \#(mention)}"#)
        let other = try PushFixtures.message(mention)
        let ruleset = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "off", "default": false, "enabled": false, "conditions": [], "actions": []}, {"rule_id": "future", "default": false, "enabled": true, "conditions": [{"kind": "related_event_match", "rel_type": "m.in_reply_to"}], "actions": []}]}"#
        )
        let mastered = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "mine", "default": false, "enabled": true, "conditions": [], "actions": ["notify"]}, {"rule_id": ".m.rule.master", "default": true, "enabled": true, "conditions": [], "actions": []}]}"#
        )

        // Act
        let ownDecision = PushFixtures.decide(own, ruleset, try PushFixtures.context())
        let otherDecision = PushFixtures.decide(other, ruleset, try PushFixtures.context())
        let masterDecision = PushFixtures.decide(other, mastered, try PushFixtures.context())

        // Assert
        #expect(ownDecision == .silent(.ownEvent))
        #expect(PushFixtures.decidingRule(otherDecision) == ".m.rule.is_user_mention")
        #expect(masterDecision == .silent(.rule(try PushRuleId(".m.rule.master"))))
    }

    /// A decrypted event is evaluated as its clear type and content with the container's room, but its
    /// relation is read from the envelope's cleartext copy, so a payload claiming `m.replace` is not an
    /// edit while an envelope that says `m.replace` is; an undecryptable event matches the encrypted rules.
    @Test func encryptedEventsAreEvaluatedAsPayloadOverEnvelope() throws {
        // Arrange
        let rules = PushRuleset.specDefaults(for: try UserId(PushFixtures.ownUser))
        let room = try RoomId(PushFixtures.roomId)
        let envelope = try PushFixtures.view(
            #"{"type": "m.room.encrypted", "sender": "@bob:example.org", "event_id": "$x", "content": {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA"}}"#)
        let editEnvelope = try PushFixtures.view(
            #"{"type": "m.room.encrypted", "sender": "@bob:example.org", "event_id": "$y", "content": {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "m.relates_to": {"rel_type": "m.replace", "event_id": "$x"}}}"#)
        let payload = try PushFixtures.view(
            #"{"type": "m.room.message", "room_id": "!other:example.org", "content": {"body": "hi", "m.relates_to": {"rel_type": "m.replace", "event_id": "$x"}}}"#)

        // Act
        let decrypted = PushFixtures.decide(try PushableEvent(decrypted: payload, envelope: envelope, room: room), rules, try PushFixtures.context())
        let edited = PushFixtures.decide(try PushableEvent(decrypted: payload, envelope: editEnvelope, room: room), rules, try PushFixtures.context())
        let groupUndecryptable = PushFixtures.decide(try PushableEvent(undecryptable: envelope, room: room), rules, try PushFixtures.context())
        let directUndecryptable = PushFixtures.decide(
            try PushableEvent(undecryptable: envelope, room: room), rules, try PushFixtures.context(members: .known(2)))
        let roomProperty = try PushableEvent(decrypted: payload, envelope: envelope, room: room).property(at: DottedPath("room_id"))

        // Assert
        #expect(PushFixtures.decidingRule(decrypted) == ".m.rule.message")
        #expect(edited == .silent(.rule(try PushRuleId(".m.rule.suppress_edits"))))
        #expect(PushFixtures.decidingRule(groupUndecryptable) == ".m.rule.encrypted")
        #expect(directUndecryptable == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.encrypted_room_one_to_one"), sound: .standard, highlight: .plain)))
        #expect({ if case .identifier(PushFixtures.roomId) = roomProperty { true } else { false } }())
    }

    /// `sender_notification_permission` follows the listed level, the `room` default of 50 and a version 12
    /// creator's power above every integer; a key without a level is permitted to no one, even when the
    /// sender's power is unknown.
    @Test func senderPermissionFollowsLevelsDefaultsAndCreators() throws {
        // Arrange
        let rules = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "perm", "default": false, "enabled": true, "conditions": [{"kind": "sender_notification_permission", "key": "room"}], "actions": ["notify"]}, {"rule_id": "other", "default": false, "enabled": true, "conditions": [{"kind": "sender_notification_permission", "key": "custom"}], "actions": ["notify"]}]}"#
        )
        let event = try PushFixtures.event(#"{"type": "org.example.ping", "sender": "@bob:example.org", "content": {}}"#)
        let contexts = [
            try PushFixtures.context(senderPower: .known(.level(49))),
            try PushFixtures.context(senderPower: .known(.level(50))),
            try PushFixtures.context(senderPower: .known(.level(99)), notificationPowers: .known(NotificationPowers(levels: [.room: 100]))),
            try PushFixtures.context(senderPower: .known(.creator), notificationPowers: .known(NotificationPowers(levels: [.room: 100]))),
        ]
        let unknownSender = try PushFixtures.context(senderPower: .unknown(.partialData))
        let customRules = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "other", "default": false, "enabled": true, "conditions": [{"kind": "sender_notification_permission", "key": "custom"}], "actions": ["notify"]}]}"#
        )

        // Act
        let deciding = contexts.map { PushFixtures.decidingRule(PushFixtures.decide(event, rules, $0)) }
        let customUnknown = PushFixtures.decide(event, customRules, unknownSender)

        // Assert
        #expect(deciding == [nil, "perm", nil, "perm"])
        #expect(customUnknown == .silent(.noRuleMatched))
    }
}
