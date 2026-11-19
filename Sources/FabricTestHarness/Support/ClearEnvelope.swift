package import FabricJSON

/// What of an event this account sent into an encrypted room the server, and anyone who reads the room's events without
/// its keys, can read (DC 9.4's rule and its two named exceptions): the oracle the wire tests read every stored event
/// against, written from the specification, not from Fabric's code.
///
/// - `m.room.encrypted` (`end_to_end_encryption.md`, "Messaging Algorithms": `m.megolm.v1.aes-sha2`): `algorithm`,
///   `ciphertext`, `session_id`, and the deprecated `sender_key` and `device_id`; and `m.relates_to`, which the
///   specification keeps outside the ciphertext so servers can aggregate relations (`event_relationships.md`,
///   "Relationships and encryption"), holding only `rel_type`, `event_id`, `is_falling_back` and `m.in_reply_to`'s
///   `event_id`, and, on an annotation alone, its `key`.
/// - `m.reaction` (`event_annotations.md`), the first named exception, sent in clear in every room (the owner's report
///   R19, 2026-11-17): only its `m.relates_to`, an `m.annotation` with `event_id` and `key` (the emoji), which the
///   specification keeps in clear in any case.
/// - `m.room.redaction` (`redaction.yaml`): `redacts` and `reason`, which the server must read to act on it; the reason is
///   the second named exception.
///
/// Anything else is a leak: a `body`, a file's `url`, any other content member, a relation's other member, or an event of
/// any other type.
///
/// ```swift
/// #expect(ClearEnvelope.leaks(type: event.type, content: event.content).isEmpty)
/// ```
package enum ClearEnvelope {
    /// The members of `m.room.encrypted` content the server may read.
    static let envelope: Set<String> = ["algorithm", "ciphertext", "session_id", "sender_key", "device_id", "m.relates_to"]
    /// The members of a relation the server may read.
    static let relation: Set<String> = ["rel_type", "event_id", "is_falling_back", "m.in_reply_to"]
    /// The members of a redaction's content the server may read.
    static let redaction: Set<String> = ["redacts", "reason"]

    /// Every readable part of an event of `type` with `content` beyond the envelope and the named exceptions, each as a
    /// short path (`"m.room.message"`, `"content.body"`, `"m.relates_to.foo"`); empty when it shows nothing else.
    package static func leaks(type: String, content: JSONValue) -> [String] {
        guard case .object(let object) = content else {
            return ["content is not an object"]
        }
        switch type {
        case "m.room.encrypted":
            var found = object.members.map(\.key.rawValue).filter { !envelope.contains($0) }.map { "content.\($0)" }
            if let algorithm = object["algorithm"], algorithm != .string("m.megolm.v1.aes-sha2") {
                found.append("content.algorithm is not Megolm")
            }
            if let relates = object["m.relates_to"] {
                found += relationLeaks(relates)
            }
            return found
        case "m.room.redaction":
            return object.members.map(\.key.rawValue).filter { !redaction.contains($0) }.map { "content.\($0)" }
        case "m.reaction":
            var found = object.members.map(\.key.rawValue).filter { $0 != "m.relates_to" }.map { "content.\($0)" }
            guard case .object(let relates)? = object["m.relates_to"], relates["rel_type"] == .string("m.annotation") else {
                return found + ["m.reaction without an annotation"]
            }
            found += relates.members.map(\.key.rawValue).filter { !["rel_type", "event_id", "key"].contains($0) }.map { "m.relates_to.\($0)" }
            return found
        default:
            return ["\(type) in clear"]
        }
    }

    /// The parts of a clear relation beyond what the specification keeps there.
    private static func relationLeaks(_ value: JSONValue) -> [String] {
        guard case .object(let relates) = value else {
            return ["m.relates_to is not an object"]
        }
        let annotation = relates["rel_type"] == .string("m.annotation")
        var found = relates.members.map(\.key.rawValue).filter { !relation.contains($0) && !(annotation && $0 == "key") }.map { "m.relates_to.\($0)" }
        if let reply = relates["m.in_reply_to"] {
            if case .object(let inner) = reply {
                found += inner.members.map(\.key.rawValue).filter { $0 != "event_id" }.map { "m.relates_to.m.in_reply_to.\($0)" }
            } else {
                found.append("m.relates_to.m.in_reply_to is not an object")
            }
        }
        return found
    }

    /// The emoji an annotation shows in clear, the first named exception; nil for anything else.
    package static func reactionKey(of content: JSONValue) -> String? {
        guard case .object(let object) = content, case .object(let relates)? = object["m.relates_to"], relates["rel_type"] == .string("m.annotation"),
            case .string(let key)? = relates["key"]
        else {
            return nil
        }
        return key
    }

    /// The reason a redaction shows in clear, the second named exception; nil when it has none.
    package static func redactionReason(of content: JSONValue) -> String? {
        guard case .object(let object) = content, case .string(let reason)? = object["reason"] else {
            return nil
        }
        return reason
    }
}
