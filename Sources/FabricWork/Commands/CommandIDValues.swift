internal import FabricCore
package import FabricJSON
package import FabricStore

/// A command ID as a command payload carries it (agent access 15.8): 32 lower-case hex digits, the form a direct chat's
/// first message names its send's ID in.
extension CommandID {
    /// The command ID a payload member carries as 32 lower-case hex digits (a direct chat's first message names its
    /// send's this way, `sync.openDM` version 2); `rule` names the payload's constraint in the error.
    package init(hex text: String, rule: String) throws(JSONDecodingError) {
        guard let bytes = Hexadecimal.decode(text, count: 16), let id = try? CommandID(bytes: bytes) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))
        }
        self = id
    }

    /// The ID as a payload member: 32 lower-case hex digits.
    package var hexValue: JSONValue {
        .string(description)
    }
}
