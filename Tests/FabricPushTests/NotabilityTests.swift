import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Testing

/// The one definition of unread (PN 1.6.3, U4).
struct NotabilityTests {
    /// Each event type and state in the table of PN 1.6.3 has the stated `UnreadEffect`: the counting types
    /// count (notices included although they are silent, an undecryptable envelope included), other types
    /// count exactly when they notify (provisionally included), and state events other than the tombstone,
    /// membership, edits, reactions, redactions, receipts and call signalling never count even when a rule
    /// makes them notify; own, ignored and redacted events never count.
    @Test func unreadClassificationTableHolds() throws {
        // Arrange
        let rules = try PushFixtures.ruleset(
            #"{"override": [{"rule_id": "alerts", "default": false, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "org.example.alert"}], "actions": ["notify"]}, {"rule_id": "loud", "default": false, "enabled": true, "conditions": [{"kind": "event_match", "key": "content.loud", "pattern": "yes"}], "actions": ["notify"]}, {"rule_id": "maybe", "default": false, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "org.example.maybe"}, {"kind": "room_member_count", "is": "3"}], "actions": ["notify"]}]}"#
        )
        let ignored = IgnoredUsers(users: [try UserId("@spam:example.org")])
        let rows = UnreadTable.rows

        // Act
        let effects = try rows.map { row in
            let event = try row.event()
            let context = try PushFixtures.context(members: row.members)
            return Notability.classify(event, state: row.state, rules: rules, context: context, ignored: ignored).unread
        }

        // Assert
        #expect(rows.count == 27)
        for (row, effect) in zip(rows, effects) {
            #expect(effect == row.expected, "\(row.label)")
        }
    }

    /// The push half of a classification is the evaluator's decision, except that own and ignored senders
    /// are silent by their cause; an undecryptable direct message counts and notifies by its envelope.
    @Test func pushHalfIsTheEnvelopeDecisionAndOwnAndIgnoredAreSilent() throws {
        // Arrange
        let rules = PushRuleset.specDefaults(for: try UserId(PushFixtures.ownUser))
        let ignored = IgnoredUsers(users: [try UserId("@spam:example.org")])
        let room = try RoomId(PushFixtures.roomId)
        let envelope = try PushableEvent(
            undecryptable: try PushFixtures.view(#"{"type": "m.room.encrypted", "sender": "@bob:example.org", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}"#),
            room: room)
        let own = try PushFixtures.event(#"{"type": "m.room.message", "sender": "@alice:example.org", "content": {"body": "x"}}"#)
        let spam = try PushFixtures.event(#"{"type": "m.room.message", "sender": "@spam:example.org", "content": {"body": "x"}}"#)

        // Act
        let direct = Notability.classify(envelope, state: .intact, rules: rules, context: try PushFixtures.context(members: .known(2)), ignored: ignored)
        let ownClass = Notability.classify(own, state: .intact, rules: rules, context: try PushFixtures.context(), ignored: ignored)
        let spamClass = Notability.classify(spam, state: .intact, rules: rules, context: try PushFixtures.context(), ignored: ignored)

        // Assert
        #expect(
            direct
                == Notability(
                    unread: .counts,
                    push: .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.encrypted_room_one_to_one"), sound: .standard, highlight: .plain))))
        #expect(ownClass == Notability(unread: .doesNotCount(.ownEvent), push: .silent(.ownEvent)))
        #expect(spamClass == Notability(unread: .doesNotCount(.ignoredSender), push: .silent(.ignoredSender)))
    }
}

/// One row of the unread table.
private struct UnreadRow {
    /// What the row exercises.
    let label: String
    /// The event JSON.
    let json: String
    /// How the event is presented to the evaluator.
    let form: RowForm
    /// Redaction state.
    let state: EventRedactionState
    /// Joined members of the room.
    let members: Knowledge<Int>
    /// The stated effect.
    let expected: UnreadEffect

    /// The pushable event of the row.
    func event() throws -> PushableEvent {
        let room = try RoomId(PushFixtures.roomId)
        switch form {
        case .clear:
            return try PushableEvent(clear: try PushFixtures.view(json), room: room)
        case .undecryptable:
            return try PushableEvent(undecryptable: try PushFixtures.view(json), room: room)
        case .decrypted(let payload):
            return try PushableEvent(decrypted: try PushFixtures.view(payload), envelope: try PushFixtures.view(json), room: room)
        }
    }
}

/// How a row's event reaches the evaluator.
private enum RowForm {
    /// As received.
    case clear
    /// As an undecryptable envelope.
    case undecryptable
    /// Decrypted, with this payload.
    case decrypted(String)
}

/// The rows of PN 1.6.3's table.
private enum UnreadTable {
    /// An event of `type` from Bob with `content`, optionally a state event.
    static func json(_ type: String, _ content: String = "{}", stateKey: String? = nil, sender: String = "@bob:example.org") -> String {
        let state = stateKey.map { #", "state_key": "\#($0)""# } ?? ""
        return #"{"type": "\#(type)", "sender": "\#(sender)", "event_id": "$e"\#(state), "content": \#(content)}"#
    }

    /// A row of a clear, intact event in a room of 5.
    static func row(_ label: String, _ json: String, _ expected: UnreadEffect) -> UnreadRow {
        UnreadRow(label: label, json: json, form: .clear, state: .intact, members: .known(5), expected: expected)
    }

    /// The rows.
    static let rows: [UnreadRow] = [
        row("text message", json("m.room.message", #"{"msgtype": "m.text", "body": "hi"}"#), .counts),
        row("notice, silent but counting", json("m.room.message", #"{"msgtype": "m.notice", "body": "hi"}"#), .counts),
        row("verification request message", json("m.room.message", #"{"msgtype": "m.key.verification.request", "body": "x"}"#), .counts),
        row("sticker", json("m.sticker", #"{"body": "s", "url": "mxc://x/y"}"#), .counts),
        UnreadRow(
            label: "undecryptable envelope", json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2"}"#), form: .undecryptable,
            state: .intact, members: .known(5), expected: .counts),
        UnreadRow(
            label: "undecryptable reaction, which the timeline leaves out",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.annotation", "event_id": "$x", "key": "x"}}"#),
            form: .undecryptable, state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "undecryptable reference, which the timeline leaves out",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .undecryptable, state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "undecryptable reply in a thread, which the timeline shows",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.thread", "event_id": "$x"}}"#),
            form: .undecryptable, state: .intact, members: .known(5), expected: .counts),
        UnreadRow(
            label: "undecryptable edit, which the timeline leaves out",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.replace", "event_id": "$x"}}"#),
            form: .undecryptable, state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted edit",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.replace", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "m.room.message", "content": {"body": "* hi", "m.new_content": {"body": "hi"}}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted reaction",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.annotation", "event_id": "$x", "key": "x"}}"#),
            form: .decrypted(#"{"type": "m.reaction", "content": {}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted poll answer",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "m.poll.response", "content": {"m.selections": ["a"]}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted unstable poll answer",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "org.matrix.msc3381.poll.response", "content": {"org.matrix.msc3381.poll.response": {"answers": ["a"]}}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted poll end",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "m.poll.end", "content": {"m.text": [{"body": "ended"}]}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted unstable poll end",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "org.matrix.msc3381.poll.end", "content": {"org.matrix.msc3381.poll.end": {}}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "decrypted verification step",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#),
            form: .decrypted(#"{"type": "m.key.verification.done", "content": {}}"#), state: .intact, members: .known(5), expected: .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "reaction in the clear that decrypts to a message",
            json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2", "m.relates_to": {"rel_type": "m.annotation", "event_id": "$x", "key": "x"}}"#),
            form: .decrypted(#"{"type": "m.room.message", "content": {"msgtype": "m.text", "body": "hi"}}"#), state: .intact, members: .known(5), expected: .counts),
        row(
            "message that references another",
            json("m.room.message", #"{"body": "hi", "m.relates_to": {"rel_type": "m.reference", "event_id": "$x"}}"#), .counts),
        UnreadRow(
            label: "decrypted message", json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2"}"#),
            form: .decrypted(#"{"type": "m.room.message", "content": {"body": "hi"}}"#), state: .intact, members: .known(5), expected: .counts),
        UnreadRow(
            label: "decrypted call hangup", json: json("m.room.encrypted", #"{"algorithm": "m.megolm.v1.aes-sha2"}"#),
            form: .decrypted(#"{"type": "m.call.hangup", "content": {"call_id": "c"}}"#), state: .intact, members: .known(5),
            expected: .doesNotCount(.nonCountingType)),
        row("poll start", json("m.poll.start", #"{"m.poll": {}}"#), .counts),
        row("unstable poll start", json("org.matrix.msc3381.poll.start", #"{"org.matrix.msc3381.poll.start": {}}"#), .counts),
        row("call invite", json("m.call.invite", #"{"call_id": "c"}"#), .counts),
        row("tombstone", json("m.room.tombstone", #"{"replacement_room": "!n:x"}"#, stateKey: ""), .counts),
        row("custom type that notifies", json("org.example.alert"), .counts),
        row("custom type that is silent", json("org.example.quiet"), .doesNotCount(.nonCountingType)),
        UnreadRow(
            label: "custom type provisionally notifying", json: json("org.example.maybe"), form: .clear, state: .intact,
            members: .unknown(.notReportedByServer), expected: .counts),
        row("reaction that a rule makes notify", json("m.reaction", #"{"loud": "yes"}"#), .doesNotCount(.nonCountingType)),
        row(
            "edit", json("m.room.message", #"{"body": "* hi", "m.relates_to": {"rel_type": "m.replace", "event_id": "$x"}}"#),
            .doesNotCount(.nonCountingType)),
        row("redaction", json("m.room.redaction", #"{"redacts": "$x", "loud": "yes"}"#), .doesNotCount(.nonCountingType)),
        row("call answer", json("m.call.answer", #"{"loud": "yes"}"#), .doesNotCount(.nonCountingType)),
        row("call hangup", json("m.call.hangup"), .doesNotCount(.nonCountingType)),
        row("call candidates", json("m.call.candidates"), .doesNotCount(.nonCountingType)),
        row("call reject", json("m.call.reject"), .doesNotCount(.nonCountingType)),
        row("topic state", json("m.room.topic", #"{"topic": "t", "loud": "yes"}"#, stateKey: ""), .doesNotCount(.nonCountingType)),
        row(
            "membership invite for the user", json("m.room.member", #"{"membership": "invite"}"#, stateKey: "@alice:example.org"),
            .doesNotCount(.nonCountingType)),
        row("tombstone-typed message event", json("m.room.tombstone", #"{"loud": "no"}"#), .doesNotCount(.nonCountingType)),
        row("own message", json("m.room.message", #"{"body": "hi"}"#, sender: "@alice:example.org"), .doesNotCount(.ownEvent)),
        row("ignored sender", json("m.room.message", #"{"body": "hi"}"#, sender: "@spam:example.org"), .doesNotCount(.ignoredSender)),
        UnreadRow(
            label: "redacted message", json: json("m.room.message"), form: .clear, state: .redacted, members: .known(5),
            expected: .doesNotCount(.redacted)),
    ]
}
