package import FabricJSON
package import FabricWork

/// Wraps an ordinary composer send with the exact Activity occurrences the response addresses.
/// The extra data stays in the sealed local command. Only the original send content reaches Matrix.
package struct ActivityReplyCommand: CommandPayload {
    /// The inbox import that records the outgoing reply and its private disposition together.
    package static let kind = CommandKindID("notify.activityReply")
    /// The initial command encoding.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The send made by the existing composer.
    package let send: SendRoomEventCommand
    /// The captured members of the source row.
    package let ids: Set<String>

    /// The same response and source the composer held at the send press.
    package init(send: SendRoomEventCommand, ids: Set<String>) {
        self.send = send
        self.ids = ids
    }

    /// Reads the existing send encoding and bounds the private list as for bulk triage.
    package init(json: JSONView) throws(JSONDecodingError) {
        send = try SendRoomEventCommand(json: json.member("send"))
        let occurrences = try json.member("occurrences").elements()
        guard occurrences.count <= 50_000 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "notify.activityReply.occurrences")))
        }
        ids = Set(try occurrences.map { value throws(JSONDecodingError) in try value.string() })
    }

    /// Writes the complete local command without modifying the Matrix event's content.
    package func jsonValue() -> JSONValue {
        ["send": send.jsonValue(), "occurrences": .array(ids.sorted().map(JSONValue.string))]
    }
}
