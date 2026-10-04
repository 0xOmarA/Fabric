import FabricCore
import FabricVoIP

/// Identifiers from test literals; a literal that does not parse is a broken test.
enum TestIDs {
    /// The user ID `text`.
    static func user(_ text: String) -> UserId {
        guard let id = try? UserId(text) else {
            preconditionFailure("test user IDs are valid: \(text)")
        }
        return id
    }

    /// `!<name>:fabric.test`.
    static func room(_ name: String) -> RoomId {
        guard let id = try? RoomId("!\(name):fabric.test") else {
            preconditionFailure("test room names are valid: \(name)")
        }
        return id
    }

    /// `$<name>`.
    static func event(_ name: String) -> EventId {
        guard let id = try? EventId("$\(name)") else {
            preconditionFailure("test event names are valid: \(name)")
        }
        return id
    }

    /// The call ID `text`.
    static func call(_ text: String) -> CallID {
        guard let id = try? CallID(text) else {
            preconditionFailure("test call IDs are valid: \(text)")
        }
        return id
    }

    /// The party ID `text`.
    static func party(_ text: String) -> CallPartyID {
        guard let id = try? CallPartyID(text) else {
            preconditionFailure("test party IDs are valid: \(text)")
        }
        return id
    }
}
