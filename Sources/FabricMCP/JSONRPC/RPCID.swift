package import FabricJSON

/// A JSON-RPC request id (agent access 3.7): `string` or `integer` in every MCP revision's schema, never `null`. A
/// string id keeps its exact received bytes, so the answer echoes it byte for byte; ids are never logged in clear.
package enum RPCID: Sendable, Hashable {
    /// An integer id.
    case int(Int64)
    /// A string id, as the bytes of its JSON string (quotes and escapes included).
    case string(RawJSON)

    /// Reads an id; `nil` for anything but an integer or a string (so `null`, a fraction or an object is no id).
    package init?(json: JSONView) {
        switch json.kind {
        case .number:
            guard let value = try? json.int64() else {
                return nil
            }
            self = .int(value)
        case .string:
            self = .string(json.raw)
        case .null, .boolean, .object, .array:
            return nil
        }
    }

    /// A string id from text Fabric chose itself (the ids of its own `elicitation/create` requests).
    package init(text: String) {
        self = .string(RawJSON(bytes: JSONValue.string(text).encoded()))
    }

    /// The id's JSON bytes, ready to splice into an answer.
    package var bytes: [UInt8] {
        switch self {
        case .int(let value): Array(String(value).utf8)
        case .string(let raw): raw.bytes
        }
    }

    /// The id as a materialised value, for `_meta` members that repeat it (`subscriptionId`).
    package var jsonValue: JSONValue {
        switch self {
        case .int(let value):
            return .number(JSONNumber(value))
        case .string(let raw):
            guard let text = try? raw.document().root.string() else {
                return .null
            }
            return .string(text)
        }
    }
}
