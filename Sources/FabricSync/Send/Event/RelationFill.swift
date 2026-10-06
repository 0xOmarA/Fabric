internal import FabricCore
internal import FabricJSON

/// Fills the event ID of a relation whose target was still an outgoing item when the content was written
/// (DC 12.2 "Relations to pending events"): the reaction, edit, reply or thread reply was composed before the
/// target had an event ID, and the send resolved it in `prepare`.
///
/// Only a missing `event_id` is filled; a relation that names its target already is never rewritten.
///
/// ```swift
/// let content = RelationFill.apply(content, target: payload.target)
/// ```
enum RelationFill {
    /// The content with its relation pointed at `target`'s event.
    static func apply(_ content: JSONObject, target: SendTarget) -> JSONObject {
        guard case .event(let event) = target, case .object(var relation) = content["m.relates_to"] else {
            return content
        }
        let id = JSONValue.string(event.rawValue)
        if relation["rel_type"] != nil, relation["event_id"] == nil {
            relation["event_id"] = id
        }
        if case .object(var reply) = relation["m.in_reply_to"], reply["event_id"] == nil {
            reply["event_id"] = id
            relation["m.in_reply_to"] = .object(reply)
        }
        var filled = content
        filled["m.relates_to"] = .object(relation)
        return filled
    }
}
