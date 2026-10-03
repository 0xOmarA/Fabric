import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import FabricTestHarness
import Testing

/// Differential tests of `PushEvaluator` against tuwunel, whose push rules are ruma's evaluator (PN 4.1).
struct EvaluatorTuwunelTests {
    /// On unencrypted twin rooms (the same members, power levels and rules tuwunel evaluates), Fabric's
    /// decision for every event equals the one tuwunel recorded for the observer in `GET /notifications`:
    /// whether it notifies, whether it highlights and its sound.
    ///
    /// The observer's rules exercise every spec condition kind: content keywords (word-bounded globs, with a
    /// custom sound and with highlight), `event_match` on a state event's topic, `event_property_is` and
    /// `event_property_contains`, `room_member_count`, `sender_notification_permission`, the deprecated
    /// `contains_display_name`, an override that mutes one room, a sender rule, a room rule, an underride, a
    /// disabled rule and a rule with an unknown condition kind. The events reach every default rule: notices,
    /// user and room mentions (from a moderator, from a member, from a version 12 creator and in a room
    /// whose `notifications.room` is 0), edits, reactions, server ACLs, member events, an invite for the
    /// observer, tombstones, calls, encrypted-typed events in a group and a two-member room, and tuwunel's
    /// extra poll rules (F-PN10). The rules Fabric evaluates are the ones tuwunel serves, so its extra
    /// defaults are on both sides.
    @Test func evaluatorMatchesTuwunelOnUnencryptedTwins() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "push")) { instance in
            // Arrange
            let scenario = try await PushTwinScenario.start(instance: instance)
            try await TwinScript.installRules(scenario)
            let subjects = try await TwinScript.sendEvents(scenario)
            let rules = try await scenario.rules()
            let last = try #require(subjects.last)
            let recorded = try await eventuallyFinds("tuwunel to record the last notification", timeout: .seconds(20), interval: .milliseconds(100)) {
                let notifications = try await scenario.notifications()
                return notifications[last.event] == nil ? nil : notifications
            }

            // Act
            var comparisons: [TwinComparison] = []
            for subject in subjects {
                let served = try await scenario.served(subject.event, in: subject.room)
                let context = try await scenario.context(room: subject.room, sender: subject.sender)
                let decision = PushEvaluator().evaluate(try PushableEvent(clear: served.root, room: subject.room), rules: rules, context: context)
                comparisons.append(TwinComparison(label: subject.label, fabric: TwinEffect(decision), tuwunel: TwinEffect(recorded[subject.event])))
            }

            // Assert
            #expect(comparisons.count == 37)
            #expect(comparisons.filter { $0.tuwunel.notifies }.count >= 18)
            #expect(comparisons.filter { !$0.tuwunel.notifies }.count >= 10)
            #expect(comparisons.contains { $0.tuwunel.highlights })
            for comparison in comparisons {
                #expect(comparison.fabric == comparison.tuwunel, "\(comparison.label): Fabric \(String(describing: comparison.fabric)), tuwunel \(comparison.tuwunel)")
            }
        }
    }
}

/// Fabric's and tuwunel's effect for one event.
private struct TwinComparison {
    /// What the event exercises.
    let label: String
    /// Fabric's effect (`nil` when undetermined, which a complete context never gives).
    let fabric: TwinEffect?
    /// tuwunel's effect.
    let tuwunel: TwinEffect
}

/// The rules and the events of the differential test.
private enum TwinScript {
    /// The observer's rules.
    static func installRules(_ scenario: PushTwinScenario) async throws {
        try await scenario.putRule("content", "cake", ["pattern": "cake*lie", "actions": ["notify", ["set_tweak": "sound", "value": "cakealarm"]]])
        try await scenario.putRule("content", "lunch", ["pattern": "lunch", "actions": ["notify", ["set_tweak": "highlight"]]])
        try await scenario.putRule(
            "override", "topic",
            ["conditions": [["kind": "event_match", "key": "content.topic", "pattern": "lunc?*"]], "actions": ["notify", ["set_tweak": "sound", "value": "default"]]])
        try await scenario.putRule(
            "override", "flag",
            ["conditions": [["kind": "event_property_is", "key": "content.org\\.fabric\\.flag", "value": true]], "actions": ["notify", ["set_tweak": "highlight"]]])
        try await scenario.putRule(
            "override", "tags", ["conditions": [["kind": "event_property_contains", "key": "content.tags", "value": "urgent"]], "actions": ["notify"]])
        try await scenario.putRule(
            "override", "small",
            [
                "conditions": [["kind": "event_match", "key": "type", "pattern": "org.fabric.ping"], ["kind": "room_member_count", "is": "<=2"]],
                "actions": ["notify", ["set_tweak": "sound", "value": "ring"]],
            ])
        try await scenario.putRule(
            "override", "alert",
            [
                "conditions": [["kind": "event_match", "key": "type", "pattern": "org.fabric.alert"], ["kind": "sender_notification_permission", "key": "room"]],
                "actions": ["notify"],
            ])
        try await scenario.putRule("override", "name", ["conditions": [["kind": "contains_display_name"]], "actions": ["notify", ["set_tweak": "highlight"]]])
        try await scenario.putRule("override", "future", ["conditions": [["kind": "org.fabric.future", "x": 1]], "actions": ["notify"]])
        try await scenario.putRule("override", "off", ["conditions": [["kind": "event_match", "key": "type", "pattern": "org.fabric.quiet"]], "actions": ["notify"]])
        try await scenario.disableRule("override", "off")
        try await scenario.putRule("sender", scenario.dave.userID.rawValue, ["actions": []])
        try await scenario.putRule("underride", "custom", ["conditions": [["kind": "event_match", "key": "type", "pattern": "org.fabric.custom"]], "actions": ["notify"]])
    }

    /// Creates the rooms, adds the room-specific rules and sends every event, returning them in order.
    static func sendEvents(_ scenario: PushTwinScenario) async throws -> [TwinSubject] {
        let alice = scenario.alice
        let bob = scenario.bob
        let carol = scenario.carol
        let group = try await scenario.room(members: [alice, carol, scenario.dave])
        let direct = try await scenario.room(members: [alice])
        let muted = try await scenario.room(members: [alice, carol])
        let open = try await scenario.room(members: [alice, carol], powerLevels: ["notifications": ["room": 0]])
        let creatorRoom = try await scenario.room(members: [alice, carol], version: "12")
        try await scenario.putRule(
            "override", "mute", ["conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(muted.rawValue)]], "actions": []])
        try await scenario.putRule("room", open.rawValue, ["actions": ["notify", ["set_tweak": "sound", "value": "room"]]])

        var subjects: [TwinSubject] = []
        func event(_ label: String, _ room: RoomId, _ sender: TestAccount, _ type: String, _ content: JSONValue) async throws {
            subjects.append(TwinSubject(label: label, room: room, event: try await scenario.send(type, content, in: room, as: sender), sender: sender.userID))
        }
        func message(_ label: String, _ room: RoomId, _ sender: TestAccount, _ content: JSONValue) async throws {
            try await event(label, room, sender, "m.room.message", content)
        }
        func state(_ label: String, _ room: RoomId, _ sender: TestAccount, _ type: String, key: String = "", _ content: JSONValue) async throws {
            subjects.append(
                TwinSubject(label: label, room: room, event: try await scenario.state(type, key: key, content, in: room, as: sender), sender: sender.userID))
        }
        let mentionAlice: JSONValue = ["msgtype": "m.text", "body": "hi Alicia", "m.mentions": ["user_ids": [.string(alice.userID.rawValue)]]]
        let roomMention: JSONValue = ["msgtype": "m.text", "body": "@room look", "m.mentions": ["room": true]]

        try await message("group text", group, bob, ["msgtype": "m.text", "body": "hello all"])
        let original = try #require(subjects.last).event
        try await message("notice", group, carol, ["msgtype": "m.notice", "body": "bot says hi"])
        try await message("user mention", group, bob, mentionAlice)
        try await message("room mention by a creator", group, bob, roomMention)
        try await message("room mention by a member", group, carol, roomMention)
        try await message("keyword glob", group, carol, ["msgtype": "m.text", "body": "the cake is a lie"])
        try await message("keyword at a boundary", group, carol, ["msgtype": "m.text", "body": "Lunch?"])
        try await message("keyword inside a word", group, carol, ["msgtype": "m.text", "body": "launches and lunchbox"])
        try await message("display name", group, carol, ["msgtype": "m.text", "body": "hey alicia!"])
        try await message("display name inside a word", group, carol, ["msgtype": "m.text", "body": "Alicias"])
        try await message("legacy body @room", group, carol, ["msgtype": "m.text", "body": "@room everyone"])
        try await message(
            "edit", group, bob,
            ["msgtype": "m.text", "body": "* hello", "m.new_content": ["msgtype": "m.text", "body": "hello"], "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)]])
        try await event("reaction", group, carol, "m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(original.rawValue), "key": "👍"]])
        try await state("topic glob", group, bob, "m.room.topic", ["topic": "Lunch plans"])
        try await state("topic not matching", group, bob, "m.room.topic", ["topic": " lunch"])
        try await event("property is true", group, bob, "org.fabric.flag", ["org.fabric.flag": true])
        try await event("property is string", group, bob, "org.fabric.flag", ["org.fabric.flag": "true"])
        try await event("property contains", group, carol, "org.fabric.tagged", ["tags": ["low", "urgent"]])
        try await event("permission denied", group, carol, "org.fabric.alert", [:])
        try await event("permission granted", group, bob, "org.fabric.alert", [:])
        try await message("sender rule", group, scenario.dave, ["msgtype": "m.text", "body": "muted words"])
        try await event("underride", group, carol, "org.fabric.custom", [:])
        try await event("disabled rule", group, carol, "org.fabric.quiet", [:])
        try await event("encrypted in a group", group, carol, "m.room.encrypted", ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA"])
        try await event("member count too high", group, carol, "org.fabric.ping", [:])
        try await event("call invite", group, carol, "m.call.invite", ["call_id": "c1", "version": "1", "lifetime": 60_000, "offer": ["type": "offer", "sdp": "v=0"]])
        try await state("server acl", group, bob, "m.room.server_acl", ["allow": ["*"], "deny": []])
        try await message("direct text", direct, bob, ["msgtype": "m.text", "body": "just us"])
        try await event("encrypted in a direct room", direct, bob, "m.room.encrypted", ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA"])
        try await event("member count low", direct, bob, "org.fabric.ping", [:])
        try await event("poll start", direct, bob, "org.matrix.msc3381.poll.start", ["org.matrix.msc3381.poll.start": ["question": ["body": "?"], "answers": []]])
        try await message("muted room mention", muted, bob, mentionAlice)
        try await message("room mention under notifications.room 0", open, carol, roomMention)
        try await message("room rule", open, carol, ["msgtype": "m.text", "body": "anything"])
        try await message("room mention by a version 12 creator", creatorRoom, bob, roomMention)
        let invitation = try await scenario.invitation()
        subjects.append(
            TwinSubject(
                label: "invite for the observer", room: invitation,
                event: try await scenario.stateEventId("m.room.member", key: alice.userID.rawValue, in: invitation), sender: bob.userID))
        try await state("tombstone", group, bob, "m.room.tombstone", ["body": "moved", "replacement_room": .string(direct.rawValue)])
        return subjects
    }
}
