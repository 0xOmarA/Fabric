package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
package import FabricWork
internal import Foundation

/// The send commands of a poll's start, vote and end (MSC3381; DC 12.1 "send (text, emote, notice, location, poll, sticker)").
///
/// Fabric sends the unstable spelling, `org.matrix.msc3381.poll.*` with its text under `org.matrix.msc1767.text`:
/// MSC3381 says the stable types "should only be sent in a room version which supports extensible events", and no
/// room version does yet, so every room this build meets gets the unstable types, which every client that shows polls
/// reads. Fabric reads both spellings (`PollStartContent`, `PollFold`). Each command relates to the poll's start with
/// `m.reference`; in an encrypted room the send encrypts the event like any other and keeps the relation in the
/// clear, so the server can relate it and nothing of the vote leaves in clear. The caller checks the room's
/// capability first (`RoomCapabilities.send` for the response's or the end's type).
///
/// ```swift
/// let vote = try SendRoomEventCommand.pollResponse(room: room, poll: start, selections: ["wednesday"])
/// let end = try SendRoomEventCommand.pollEnd(room: room, poll: start, fallback: "The poll has ended.")
/// ```
extension SendRoomEventCommand {
    /// The type of a poll start Fabric sends.
    package static let pollStartType = "org.matrix.msc3381.poll.start"
    /// The type of a poll response Fabric sends.
    package static let pollResponseType = "org.matrix.msc3381.poll.response"
    /// The type of a poll end Fabric sends.
    package static let pollEndType = "org.matrix.msc3381.poll.end"

    /// The start of `poll` in `room`, related by `relation` as the composer would relate a message in the same place (a
    /// reply, a thread): `kind` disclosed or undisclosed, `max_selections` one or the number of answers, the question and
    /// the answers (IDs `answer-1`, `answer-2`, …), a text fallback with the question and the numbered answers for clients
    /// that do not show polls, and an empty `m.mentions`. The caller checks the account's capability and the room's rules
    /// first (`AccountAction.poll`, `RoomCapabilities.send` of `pollStartType`).
    package static func pollStart(room: RoomId, poll: PollStartDraft, relation: MessageRelation) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let answers = poll.answers.enumerated().map { index, answer in
            PollAnswer(naming: .unstable, id: "answer-\(index + 1)", text: ExtensibleText(plain: answer))
        }
        let kind: String =
            switch poll.disclosure {
            case .disclosed: "org.matrix.msc3381.poll.disclosed"
            case .undisclosed: "org.matrix.msc3381.poll.undisclosed"
            }
        let definition = PollDefinition(
            kind: kind, maxSelections: Int64(poll.allowsMultiple ? poll.answers.count : 1),
            question: ExtensibleText(value: .object(JSONObject(members: [JSONObject.Member(key: PollNaming.unstable.textKey, value: .string(poll.question))]))),
            answers: answers)
        let fallback = ([poll.question] + poll.answers.enumerated().map { "\($0.offset + 1). \($0.element)" }).joined(separator: "\n")
        let content = PollStartContent(naming: .unstable, poll: definition, fallbackText: ExtensibleText(plain: fallback), mentions: MentionsContent())
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try pollType(pollStartType), content: relation.applied(to: pollObject(content.jsonValue())),
            kind: .poll, target: relation.target, thread: relation.sendThread)
    }

    /// The response that votes for `selections` (empty withdraws the vote, MSC3381 "send a response with an empty
    /// selection") in the poll `poll` of `room`.
    package static func pollResponse(room: RoomId, poll: EventId, selections: [String]) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let content = PollResponseContent(naming: .unstable, relatesTo: reference(to: poll), selections: selections)
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try pollType(pollResponseType), content: pollObject(content.jsonValue()),
            kind: .pollResponse, target: .event(poll))
    }

    /// The end of the poll `poll` of `room`, with `fallback` as the text a client that does not show polls shows.
    package static func pollEnd(room: RoomId, poll: EventId, fallback: String) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let content = PollEndContent(naming: .unstable, relatesTo: reference(to: poll), fallbackText: ExtensibleText(plain: fallback))
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try pollType(pollEndType), content: pollObject(content.jsonValue()),
            kind: .pollEnd, target: .event(poll))
    }

    /// The `m.reference` relation to `poll`.
    private static func reference(to poll: EventId) -> RelatesToContent {
        RelatesToContent(relationType: .reference, eventId: poll)
    }

    /// The event type `name`, which is always valid.
    private static func pollType(_ name: String) throws(CommandSubmitFailure) -> EventType {
        do throws(IdentifierError) {
            return try EventType(name)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not a valid event type")))
        }
    }

    /// The members of an encoded content object.
    private static func pollObject(_ value: JSONValue) -> JSONObject {
        if case .object(let object) = value { object } else { JSONObject(members: []) }
    }
}

/// A poll as its author wrote it, ready to start: a question and two to twenty answers, each trimmed and not empty.
///
/// ```swift
/// guard let poll = PollStartDraft(question: "Which day?", answers: ["Tuesday", "Wednesday"]) else { return }
/// ```
package struct PollStartDraft: Sendable, Equatable {
    /// The fewest answers a poll has.
    package static let fewestAnswers = 2
    /// The most answers a poll has (MSC3381 truncates to twenty).
    package static let mostAnswers = 20

    /// The question.
    package let question: String
    /// The answers, in order.
    package let answers: [String]
    /// Whether the results show while the poll is open.
    package let disclosure: PollStartDisclosure
    /// Whether a vote may choose several answers (up to all of them).
    package let allowsMultiple: Bool

    /// The poll of `question` and `answers`, each trimmed of spaces and new lines at its ends, the empty answers left
    /// out; nil when the question is empty or fewer than two or more than twenty answers are left.
    package init?(question: String, answers: [String], disclosure: PollStartDisclosure = .disclosed, allowsMultiple: Bool = false) {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let offered = answers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !asked.isEmpty, (Self.fewestAnswers...Self.mostAnswers).contains(offered.count) else {
            return nil
        }
        self.question = asked
        self.answers = offered
        self.disclosure = disclosure
        self.allowsMultiple = allowsMultiple
    }
}

/// Whether a poll Fabric starts shows its results while open.
package enum PollStartDisclosure: Sendable, Equatable {
    /// Results show while voting is open.
    case disclosed
    /// Results show once the poll ends.
    case undisclosed
}
