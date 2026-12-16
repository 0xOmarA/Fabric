internal import FabricCrypto
internal import FabricCore
package import FabricJSON
package import FabricMCP
package import FabricStore
internal import FabricWork
internal import Foundation

/// A client's name for one request (agent access 5.7, 6.3): 1 to 64 characters of `[A-Za-z0-9_.-]`. A retry with the
/// same value and the same arguments joins the first operation; the same value with other arguments is
/// `request_id_conflict`.
package struct ClientRequestID: SchemaValue, Hashable {
    /// The text.
    package let rawValue: String

    /// `string` with the pattern and its bounds.
    package static var schema: JSONSchema {
        JSONSchema([
            "type": "string", "pattern": "^[A-Za-z0-9_.-]{1,64}$", "minLength": 1, "maxLength": 64,
            "description": "Your own name for this request. Pass the same value when you retry, so Fabric never does it twice.",
        ])
    }

    /// An id of `text`; anything outside the pattern is refused.
    package init(_ text: String) throws(SchemaFault) {
        guard (1...64).contains(text.utf8.count),
            text.utf8.allSatisfy({ byte in
                (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x5F || byte == 0x2E
                    || byte == 0x2D
            })
        else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        rawValue = text
    }

    /// Decodes a string of the pattern.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        try self.init(text)
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(rawValue)
    }
}

/// What names a call's command when it has no step (agent access 6.3): its `client_request_id`, or the line that
/// carried it, so a line the bridge replays after a reconnect names the same command (3.3).
package enum CallIdentity: Sendable, Hashable {
    /// The client named the request.
    case request(ClientRequestID)
    /// The bridge's identity and the line's sequence number.
    case line(LineIdentity)
    /// The command identity a Fabric-side step of the call derived (4.7): a call whose file step was allowed submits
    /// under the step's identity.
    case step(CommandID)
}

/// How the gateway names commands (agent access 6.3).
enum CommandIdentity {
    /// The `CommandID` of a call: the first 16 bytes of HMAC-SHA256 under the account's command key over the client,
    /// the account, the tool and the call's identity. Every part is bound, so a request id reused on another account,
    /// tool or client names another command.
    static func command(
        for identity: CallIdentity, client: ClientKey, account: AccountKey, tool: ToolName, key: SecretBytes
    ) throws(ToolError) -> CommandID {
        let named: String
        switch identity {
        case .request(let id): named = "request|\(id.rawValue)"
        case .line(let line): named = "line|\(Hexadecimal.encode(line.bytes))"
        case .step(let id): return id
        }
        let message = Array("fabric.agentAccess.command|\(client.hex)|\(account.rawValue)|\(tool.rawValue)|\(named)".utf8)
        guard let id = try? CommandID(bytes: Array(HMACSHA256.tag(key: key, message: message).prefix(16))) else {
            throw .internalFault(FaultReference.logged("a command identity was not 16 bytes"))
        }
        return id
    }

    /// SHA-256 over the canonical encoding of a call's decoded input, in schema key order: the framework arguments are
    /// stripped before decoding, so `wait_seconds` and `client_request_id` never change it.
    static func digest(of input: JSONValue) throws(ToolError) -> ArgumentDigest {
        do {
            return try ArgumentDigest(bytes: SHA256Digest.hash(input.encoded()))
        } catch {
            throw .internalFault(FaultReference.logged("an argument digest was not 32 bytes"))
        }
    }
}
