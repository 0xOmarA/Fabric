package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
package import FabricWork

/// The send commands of a poll's vote and end (MSC3381; DC 12.1 "send (text, emote, notice, location, poll, sticker)").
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
    /// The type of a poll response Fabric sends.
    package static let pollResponseType = "org.matrix.msc3381.poll.response"
    /// The type of a poll end Fabric sends.
    package static let pollEndType = "org.matrix.msc3381.poll.end"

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
