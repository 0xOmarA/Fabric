package import FabricJSON
package import FabricStore

extension CommandID {
    /// The command ID a payload member carries as 32 lower-case hex digits (a direct chat's first message names its
    /// send's this way, `sync.openDM` version 2); `rule` names the payload's constraint in the error.
    package init(hex json: JSONView, rule: String) throws(JSONDecodingError) {
        do {
            try self.init(bytes: try HexBytes.bytes(of: try json.decode(String.self), count: 16))
        } catch let error as JSONDecodingError {
            throw error
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))
        }
    }

    /// The ID as a payload member: 32 lower-case hex digits.
    package var hexValue: JSONValue {
        .string(HexBytes.text(of: bytes))
    }
}
