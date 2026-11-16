package import FabricCore
package import FabricJSON

/// One receipt of an `m.receipt` ephemeral event: one (event, receipt type, user) entry (spec `receipts.md`;
/// DC 6.4 "Receipts", 11.1).
///
/// `m.receipt` content nests event ID, receipt type and user; `entries(of:)` flattens it into one
/// `Decoded` per entry, so a malformed entry is skipped and counted without losing its neighbours.
package struct ReceiptEntry: Sendable, Equatable {
    /// The event the receipt points at.
    package let event: EventId
    /// The receipt type, read with the same open enum as `ReceiptContent`, so both views of one `m.receipt`
    /// event name its types alike.
    package let type: ReceiptType
    /// The user whose receipt it is.
    package let user: UserId
    /// `ts`, the server's timestamp of the receipt.
    package let timestamp: HintField<ServerInstant>
    /// `thread_id`.
    package let thread: ReceiptThread

    /// The entries of an `m.receipt` content object, in document order. An event or type whose value is
    /// not an object, or whose key is not an event ID, yields one malformed item for its whole value.
    package static func entries(of content: EventContentView) -> [Decoded<ReceiptEntry>] {
        guard let events = try? content.view.members() else {
            return []
        }
        return events.flatMap { eventMember -> [Decoded<ReceiptEntry>] in
            guard let event = try? EventId(eventMember.key.rawValue) else {
                return [.malformed(eventMember.value.raw, Self.violation("receipt.eventId", at: [.key(eventMember.key)]))]
            }
            guard let types = try? eventMember.value.members() else {
                return [.malformed(eventMember.value.raw, Self.violation("receipt.typesNotAnObject", at: [.key(eventMember.key)]))]
            }
            return types.flatMap { typeMember -> [Decoded<ReceiptEntry>] in
                let type = ReceiptType(wireValue: typeMember.key.rawValue)
                guard let users = try? typeMember.value.members() else {
                    return [.malformed(typeMember.value.raw, Self.violation("receipt.usersNotAnObject", at: [.key(eventMember.key), .key(typeMember.key)]))]
                }
                return users.map { userMember in
                    entry(event: event, type: type, userMember: userMember)
                }
            }
        }
    }

    /// One entry from its user member.
    private static func entry(event: EventId, type: ReceiptType, userMember: JSONMember) -> Decoded<ReceiptEntry> {
        let raw = userMember.value.raw
        guard let user = try? UserId(userMember.key.rawValue) else {
            return .malformed(raw, violation("receipt.userId", at: [.key(userMember.key)]))
        }
        guard userMember.value.kind == .object else {
            return .malformed(raw, JSONDecodingError(.typeMismatch(expected: .object, found: userMember.value.kind)))
        }
        let thread: ReceiptThread
        switch HintField<String>.read("thread_id", of: userMember.value) {
        case .absent:
            thread = .unthreaded
        case .present(let text) where text.utf8.elementsEqual("main".utf8):
            thread = .main
        case .present(let text):
            guard let root = try? EventId(text) else {
                return .malformed(raw, violation("receipt.threadId", at: [.key("thread_id")]))
            }
            thread = .thread(root)
        case .invalid(_, let error):
            return .malformed(raw, error)
        }
        let timestamp = HintField<ServerInstant>.read("ts", of: userMember.value) { view throws(JSONDecodingError) in
            guard let instant = WireNumber.instant(try view.int64()) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "receipt.timestampWindow")))
            }
            return instant
        }
        return .valid(ReceiptEntry(event: event, type: type, user: user, timestamp: timestamp, thread: thread), raw)
    }

    /// A constraint violation named `rule` at `path`.
    private static func violation(_ rule: String, at path: [JSONPathComponent]) -> JSONDecodingError {
        JSONDecodingError(path: path, failure: .constraint(JSONConstraintViolation(rule: rule)))
    }
}

/// The thread a receipt applies to (`thread_id`; spec "Threaded read receipts").
package enum ReceiptThread: Sendable, Hashable {
    /// No `thread_id`: the receipt covers the whole room.
    case unthreaded
    /// `thread_id: "main"`: the main timeline only.
    case main
    /// The thread with this root.
    case thread(EventId)
}
