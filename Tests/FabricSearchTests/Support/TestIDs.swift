import FabricSearch
import FabricCore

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
}
