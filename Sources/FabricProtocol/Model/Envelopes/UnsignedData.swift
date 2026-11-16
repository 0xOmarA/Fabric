package import FabricCore
package import FabricJSON

/// The `unsigned` object of a room event: hints the serving homeserver adds (spec `UnsignedData`).
///
/// Every field is a `HintField`: a defective hint never makes its event malformed, and an unreadable one is
/// never mistaken for an absent one. `age` is the server's raw report; `EventAge.atReceipt` clamps it
/// (backbone 3.7). Bundled aggregations are hints too (DC 8.9).
package struct UnsignedData: Sendable, Equatable {
    /// `age` in milliseconds as reported, possibly negative (backbone F21).
    package let age: HintField<Int64>
    /// `transaction_id`, present on the sending device's own events (DC D10).
    package let transactionId: HintField<TransactionId>
    /// `prev_content` of a state event.
    package let prevContent: HintField<EventContentView>
    /// `redacted_because`, the redaction event as an object's bytes.
    package let redactedBecause: HintField<RawJSON>
    /// `replaces_state`, the state event this one replaced (v1.19).
    package let replacesState: HintField<EventId>
    /// `membership` of the requesting user at the event (v1.11), as sent.
    package let membership: HintField<String>
    /// `m.relations`, the bundled aggregations.
    package let relations: HintField<BundledAggregations>
}

/// `unsigned` decodes field by field; only a non-object value fails.
extension UnsignedData: JSONDecodable {
    /// Decodes an `unsigned` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        age = HintField.read("age", of: json) { view throws(JSONDecodingError) in WireNumber.integer(try view.int64()) }
        transactionId = HintField.read("transaction_id", of: json)
        prevContent = HintField.read("prev_content", of: json)
        redactedBecause = HintField.read("redacted_because", of: json, ObjectBytes.read)
        replacesState = HintField.read("replaces_state", of: json)
        membership = HintField.read("membership", of: json)
        relations = HintField.read("m.relations", of: json)
    }
}

/// The bundled aggregations of an event (`unsigned.m.relations`; spec "Aggregations of child events",
/// DC 8.9). Hints only: relating events found here enter the normal paths with the container's room ID.
package struct BundledAggregations: Sendable, Equatable {
    /// `m.thread`: the thread summary of a root.
    package let thread: HintField<BundledThreadSummary>
    /// `m.replace`: the most recent replacement event, as an object's bytes (decoded by DC with the
    /// container room).
    package let latestEdit: HintField<RawJSON>
    /// `m.reference`: the event IDs of the `chunk`.
    package let references: HintField<[EventId]>
    /// The whole `m.relations` object, so aggregations of other relation types survive.
    package let raw: RawJSON
}

/// Bundled aggregations decode per relation type; only a non-object value fails.
extension BundledAggregations: JSONDecodable {
    /// Decodes an `m.relations` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        thread = HintField.read("m.thread", of: json)
        latestEdit = HintField.read("m.replace", of: json, ObjectBytes.read)
        references = HintField.read("m.reference", of: json) { view throws(JSONDecodingError) in
            var targets: [EventId] = []
            for (offset, element) in try view.member("chunk").elements().enumerated() {
                do throws(JSONDecodingError) {
                    targets.append(try element.decode(EventId.self, at: "event_id"))
                } catch {
                    throw error.prefixed(with: .index(offset)).prefixed(with: .key("chunk"))
                }
            }
            return targets
        }
        raw = json.raw
    }
}

/// The bundled `m.thread` aggregation of a thread root.
package struct BundledThreadSummary: Sendable, Equatable {
    /// `latest_event`, the newest reply, as an object's bytes.
    package let latestEvent: RawJSON
    /// `count`, the server's reply count; shown only as approximate (DC 8.9).
    package let count: Int64
    /// `current_user_participated`.
    package let participation: ThreadParticipation
}

/// The thread summary decodes its three required fields.
extension BundledThreadSummary: JSONDecodable {
    /// Decodes an `m.thread` aggregation.
    package init(json: JSONView) throws(JSONDecodingError) {
        latestEvent = try ObjectBytes.read(try json.member("latest_event"))
        count = WireNumber.count(try json.decode(Int64.self, at: "count"))
        participation = try json.decode(Bool.self, at: "current_user_participated") ? .participated : .notParticipated
    }
}

/// Whether the requesting user took part in a thread.
package enum ThreadParticipation: Sendable, Equatable {
    /// `current_user_participated: true`.
    case participated
    /// `current_user_participated: false`.
    case notParticipated
}

/// Reading a value that must be an object as its exact bytes.
enum ObjectBytes {
    /// The bytes of `view`, which must be an object.
    static func read(_ view: JSONView) throws(JSONDecodingError) -> RawJSON {
        guard view.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: view.kind))
        }
        return view.raw
    }
}
