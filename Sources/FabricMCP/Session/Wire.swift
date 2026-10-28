package import FabricJSON

/// The bytes of every message Fabric writes (agent access 3.6, 3.7): results with the members each era requires,
/// errors that leave `id` out when none could be read (never `"id": null`), and notifications.
package enum Wire {
    /// `_meta` key of the server's `Implementation` on modern results.
    package static let serverInfoKey: JSONKey = "io.modelcontextprotocol/serverInfo"
    /// `_meta` key of a listen stream's id.
    package static let subscriptionIdKey: JSONKey = "io.modelcontextprotocol/subscriptionId"
    /// `_meta` key of a request's protocol version.
    package static let protocolVersionKey: JSONKey = "io.modelcontextprotocol/protocolVersion"
    /// `_meta` key of a request's capabilities.
    package static let clientCapabilitiesKey: JSONKey = "io.modelcontextprotocol/clientCapabilities"
    /// `_meta` key of a request's client info.
    package static let clientInfoKey: JSONKey = "io.modelcontextprotocol/clientInfo"
    /// The revisions `server/discover` lists: the modern one, then the handshake ones (through `initialize` only).
    package static let supportedVersions: [ProtocolRevision] = [.modern, .legacy, .legacyJune]

    /// A result response.
    package static func result(id: RPCID, _ result: JSONObject) -> [UInt8] {
        var bytes = Array(#"{"jsonrpc":"2.0","id":"#.utf8)
        bytes += id.bytes
        bytes += Array(#","result":"#.utf8)
        bytes += JSONValue.object(result).encoded()
        bytes.append(UInt8(ascii: "}"))
        return bytes
    }

    /// An error response; with no readable id the member is left out, which 2026-07-28 and 2025-11-25 allow.
    package static func error(id: RPCID?, _ fault: MCPFault) -> [UInt8] {
        var bytes = Array(#"{"jsonrpc":"2.0","#.utf8)
        if let id {
            bytes += Array(#""id":"#.utf8) + id.bytes + [UInt8(ascii: ",")]
        }
        bytes += Array(#""error":"#.utf8)
        bytes += fault.errorObject.encoded()
        bytes.append(UInt8(ascii: "}"))
        return bytes
    }

    /// A notification with its params.
    package static func notification(_ method: String, params: JSONObject) -> [UInt8] {
        JSONValue.object(["jsonrpc": "2.0", "method": .string(method), "params": .object(params)]).encoded()
    }

    /// A server-sent request (legacy `elicitation/create`).
    package static func request(id: RPCID, method: String, params: JSONObject) -> [UInt8] {
        var bytes = Array(#"{"jsonrpc":"2.0","id":"#.utf8)
        bytes += id.bytes
        bytes += Array(#","method":"#.utf8)
        bytes += JSONValue.string(method).encoded()
        bytes += Array(#","params":"#.utf8)
        bytes += JSONValue.object(params).encoded()
        bytes.append(UInt8(ascii: "}"))
        return bytes
    }

    /// The members every result of `era` carries around a method's own members: on modern results `resultType`,
    /// `serverInfo` in `_meta` (merged with the result's own `_meta`) and, for cacheable results, `ttlMs` and
    /// `cacheScope: private`; legacy results only the method's members (and the result's own `_meta`).
    package static func envelope(
        _ members: JSONObject, era: MCPEra, info: ServerInfo, cache: CacheFields, resultType: ResultTypeName = .complete,
        icon: ServerIcon? = nil, ownMeta: JSONObject = JSONObject()
    ) -> JSONObject {
        var result = members
        switch era {
        case .legacy:
            if !ownMeta.members.isEmpty {
                result["_meta"] = .object(ownMeta)
            }
        case .modern:
            if case .cacheable(let milliseconds) = cache {
                result["ttlMs"] = .number(JSONNumber(milliseconds))
                result["cacheScope"] = "private"
            }
            result["resultType"] = .string(resultType.rawValue)
            var meta = ownMeta
            meta[serverInfoKey] = info.jsonValue(icon: icon)
            result["_meta"] = .object(meta)
        }
        return result
    }

    /// Fabric's fixed capabilities (agent access 3.6): the same whatever the grant says.
    package static func capabilities(channel: Bool) -> JSONValue {
        var object: JSONObject = [
            "tools": ["listChanged": true],
            "resources": ["subscribe": true, "listChanged": true],
            "prompts": [:],
        ]
        if channel {
            object["experimental"] = ["claude/channel": [:]]
        }
        return .object(object)
    }

    /// The drop answer of a `tools/call` (agent access 3.3): a retryable tool error, so the model retries the call.
    package static func restartedCall(id: RPCID, era: MCPEra, info: ServerInfo) -> [UInt8] {
        let content: JSONValue = [[
            "type": "text",
            "text": "fabric_restarted: Fabric restarted while handling this call. Call the tool again; pass the same client_request_id if you sent one.",
        ]]
        let members: JSONObject = ["content": content, "isError": true]
        let meta: JSONObject = ["app.fabric/error": ["code": "fabric_restarted", "retryable": true]]
        return result(id: id, envelope(members, era: era, info: info, cache: .none, ownMeta: meta))
    }

    /// The drop answer of any other request: `-31004` with `data.retryable`, never `-32603`.
    package static func restartedRequest(id: RPCID) -> [UInt8] {
        error(id: id, MCPFault(code: .restarted, message: "Fabric restarted while handling this request.", data: ["retryable": true]))
    }

    /// The give-up answer of a listen request: `-31004` naming its stream.
    package static func restartedStream(id: RPCID) -> [UInt8] {
        error(
            id: id,
            MCPFault(
                code: .restarted, message: "Fabric's agent stopped; listen again.",
                data: ["retryable": true, "subscriptionId": id.jsonValue]))
    }
}

/// Whether a result carries the caching members.
package enum CacheFields: Sendable, Hashable {
    /// Not cacheable.
    case none
    /// `ttlMs` with this value and `cacheScope: private`.
    case cacheable(milliseconds: Int64)
}

/// The modern `resultType` values Fabric sends.
package enum ResultTypeName: String, Sendable, Hashable {
    /// A finished result.
    case complete
    /// An `InputRequiredResult`.
    case inputRequired = "input_required"
}
