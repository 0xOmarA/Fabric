package import FabricCore
internal import FabricJSON

/// Where an agent-access command came from (agent access 6.3, CR-W12-50): the approved client that made the call, the
/// tool it called and the digest of the call's decoded arguments. Held in the sealed inbox envelope and kept on the
/// intent (`IntentSource.command`), so an operation stays bound to its client, names its tool and keeps its idempotency
/// check (`request_id_conflict`) even when `agent.sqlite` is recreated.
///
/// JSON form: `{"type":"agentAccess","client":"<32 hex>","tool":"send_message","arguments":"<64 hex>"}`. A build that
/// does not know the `agentAccess` type refuses the envelope and leaves the row in the inbox until a newer owner imports
/// it (backbone 4.2, BB-A30, AA-P8).
package struct AgentAccessOrigin: Sendable, Hashable {
    /// The measured client (agent access 3.5).
    package let client: ClientKey
    /// The tool's wire name.
    package let tool: CommandTag
    /// SHA-256 over the canonical encoding of the call's decoded input.
    package let arguments: ArgumentDigest

    /// An origin from its parts.
    package init(client: ClientKey, tool: CommandTag, arguments: ArgumentDigest) {
        self.client = client
        self.tool = tool
        self.arguments = arguments
    }

    /// The members of the origin's JSON object, beside `type`.
    var members: [JSONObject.Member] {
        [
            JSONObject.Member(key: "client", value: .string(client.hex)),
            JSONObject.Member(key: "tool", value: .string(tool.rawValue)),
            JSONObject.Member(key: "arguments", value: .string(HexBytes.text(of: arguments.bytes))),
        ]
    }

    /// Decodes the members of the origin's JSON object.
    init(json: JSONView) throws(JSONDecodingError) {
        do {
            client = try ClientKey(bytes: try HexBytes.bytes(of: try json.decode(String.self, at: "client"), count: 16))
            tool = try CommandTag(try json.decode(String.self, at: "tool"))
            arguments = try ArgumentDigest(bytes: try HexBytes.bytes(of: try json.decode(String.self, at: "arguments"), count: 32))
        } catch let error as JSONDecodingError {
            throw error
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.agentAccessOrigin.member")))
        }
    }
}

/// A tool's wire name as an origin carries it (agent access 6.3): 1 to 64 characters of `a`-`z`, `0`-`9` and `_`, the
/// catalog's naming rule, so it can be logged `.public` and never carries user text.
package struct CommandTag: Sendable, Hashable {
    /// The name.
    package let rawValue: String

    /// A tag of `rawValue`, refused unless it follows the naming rule.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard (1...64).contains(rawValue.utf8.count),
            rawValue.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F })
        else {
            throw .invalidFormat
        }
        self.rawValue = rawValue
    }
}

/// SHA-256 over the canonical encoding of a call's decoded input (agent access 6.3): a retry with the same
/// `client_request_id` is the same request only when its digest matches.
package struct ArgumentDigest: Sendable, Hashable {
    /// Exactly 32 bytes.
    package let bytes: [UInt8]

    /// Wraps 32 bytes; any other count is refused.
    package init(bytes: [UInt8]) throws(IdentifierError) {
        guard bytes.count == 32 else {
            throw .invalidFormat
        }
        self.bytes = bytes
    }
}

/// Lower-case hex of the origin's byte members.
enum HexBytes {
    /// The hex text of `bytes`.
    static func text(of bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// The `count` bytes of lower-case hex `text`, or `invalidFormat`.
    static func bytes(of text: String, count: Int) throws(IdentifierError) -> [UInt8] {
        let nibbles = try text.utf8.map { character throws(IdentifierError) -> UInt8 in
            switch character {
            case 0x30...0x39: character - 0x30
            case 0x61...0x66: character - 0x61 + 10
            default: throw .invalidFormat
            }
        }
        guard nibbles.count == count * 2 else {
            throw .invalidFormat
        }
        return stride(from: 0, to: nibbles.count, by: 2).map { nibbles[$0] << 4 | nibbles[$0 + 1] }
    }
}
