package import FabricCore
package import FabricJSON

/// The content of an `m.receipt` ephemeral event (spec `receipts.md`): event ID to receipt type to user.
///
/// A member whose key is not an event ID is not an entry and stays in `extensions`; inside an entry the
/// same holds for receipt types whose value is not an object and for users that are not user IDs, so one
/// bad receipt never hides the others.
package struct ReceiptContent: JSONCodable, Sendable, Hashable {
    /// The events with receipts, in the order the event lists them.
    package var events: [ReceiptedEvent]
    /// Members that are not valid entries, kept verbatim.
    package var extensions: JSONObject

    /// A receipt content.
    package init(events: [ReceiptedEvent], extensions: JSONObject = JSONObject()) {
        self.events = events
        self.extensions = extensions
    }

    /// Decodes the receipts member by member.
    package init(json: JSONView) throws(JSONDecodingError) {
        var events: [ReceiptedEvent] = []
        var leftover: [JSONObject.Member] = []
        for member in try json.members() {
            if let eventId = try? EventId(member.key.rawValue), member.value.kind == .object {
                events.append(try ReceiptedEvent(eventId: eventId, json: member.value))
            } else {
                leftover.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            }
        }
        self.events = events
        extensions = JSONObject(members: leftover)
    }

    /// Encodes the receipts.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        for event in events {
            writer.write(JSONKey(event.eventId.rawValue), event)
        }
        return writer.finish(extensions: extensions)
    }
}

/// The receipts that point at one event.
package struct ReceiptedEvent: JSONEncodable, Sendable, Hashable {
    /// The event the receipts are for.
    package var eventId: EventId
    /// The receipts by type, in the order the event lists them.
    package var receipts: [ReceiptGroup]
    /// Members that are not receipt groups, kept verbatim.
    package var extensions: JSONObject

    /// The receipts of one event.
    package init(eventId: EventId, receipts: [ReceiptGroup], extensions: JSONObject = JSONObject()) {
        self.eventId = eventId
        self.receipts = receipts
        self.extensions = extensions
    }

    /// Decodes the object stored under `eventId`.
    package init(eventId: EventId, json: JSONView) throws(JSONDecodingError) {
        self.eventId = eventId
        var groups: [ReceiptGroup] = []
        var leftover: [JSONObject.Member] = []
        for member in try json.members() {
            if member.value.kind == .object {
                groups.append(try ReceiptGroup(type: ReceiptType(wireValue: member.key.rawValue), json: member.value))
            } else {
                leftover.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            }
        }
        receipts = groups
        extensions = JSONObject(members: leftover)
    }

    /// Encodes the receipts of the event.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        for group in receipts {
            writer.write(JSONKey(group.type.wireValue), group)
        }
        return writer.finish(extensions: extensions)
    }
}

/// The receipts of one type for one event.
package struct ReceiptGroup: JSONEncodable, Sendable, Hashable {
    /// The receipt type.
    package var type: ReceiptType
    /// The users and their receipts, in the order the event lists them.
    package var users: [UserReceipt]
    /// Members whose key is not a user ID, kept verbatim.
    package var extensions: JSONObject

    /// A receipt group.
    package init(type: ReceiptType, users: [UserReceipt], extensions: JSONObject = JSONObject()) {
        self.type = type
        self.users = users
        self.extensions = extensions
    }

    /// Decodes the object stored under the receipt type.
    package init(type: ReceiptType, json: JSONView) throws(JSONDecodingError) {
        self.type = type
        var users: [UserReceipt] = []
        var leftover: [JSONObject.Member] = []
        for member in try json.members() {
            if let userId = try? UserId(member.key.rawValue), member.value.kind == .object {
                users.append(try UserReceipt(userId: userId, json: member.value))
            } else {
                leftover.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            }
        }
        self.users = users
        extensions = JSONObject(members: leftover)
    }

    /// Encodes the group without its type, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        for user in users {
            writer.write(JSONKey(user.userId.rawValue), user)
        }
        return writer.finish(extensions: extensions)
    }
}

/// One user's receipt.
package struct UserReceipt: JSONEncodable, Sendable, Hashable {
    /// The user who sent the receipt.
    package var userId: UserId
    /// When the receipt was sent, in milliseconds since the epoch, as the server stamped it.
    package var timestamp: Int64?
    /// The thread the receipt is for: `main` for the main timeline, or a thread root's event ID.
    package var threadId: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A receipt.
    package init(
        userId: UserId, timestamp: Int64? = nil, threadId: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.timestamp = timestamp
        self.threadId = threadId
        self.extensions = extensions
    }

    /// Decodes the object stored under `userId`; both members are lenient.
    package init(userId: UserId, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.userId = userId
        timestamp = fields.lenient("ts", as: Int64.self).flatMap(WireNumber.instant)?.milliseconds
        threadId = fields.lenient("thread_id", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the receipt without its user, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("ts", timestamp)
        writer.writeIfPresent("thread_id", threadId)
        return writer.finish(extensions: extensions)
    }
}

/// A receipt type.
package enum ReceiptType: OpenStringEnum {
    /// `m.read`: a public read receipt.
    case read
    /// `m.read.private`: a read receipt only the user's own account sees.
    case readPrivate
    /// `m.fully_read`, which `/receipt` also accepts as a type.
    case fullyRead
    /// A type a later spec adds.
    case unknown(String)

    /// The known receipt types.
    package static var knownCases: [ReceiptType] { [.read, .readPrivate, .fullyRead] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .read: "m.read"
        case .readPrivate: "m.read.private"
        case .fullyRead: "m.fully_read"
        case .unknown(let value): value
        }
    }
}
