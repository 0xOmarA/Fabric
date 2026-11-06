package import FabricJSON

/// The JSON-RPC error codes Fabric sends (agent access 10.1). Fabric's own codes sit outside the reserved range
/// `-32768` to `-32000`; nothing else is sent inside it.
package enum RPCErrorCode: Int64, Sendable, Hashable, CaseIterable {
    /// Unparsable line or nesting over the bound.
    case parseError = -32700
    /// Invalid request, batch, over-long line, a legacy request before `initialize`.
    case invalidRequest = -32600
    /// Unknown or unsupported method.
    case methodNotFound = -32601
    /// Invalid params; an unknown resource in 2026-07-28.
    case invalidParams = -32602
    /// A broken invariant of the protocol layer.
    case internalError = -32603
    /// Unknown resource in 2025-11-25 and 2025-06-18.
    case resourceNotFound = -32002
    /// A request needs a capability the client did not declare.
    case missingClientCapability = -32021
    /// An unsupported protocol version.
    case unsupportedProtocolVersion = -32022
    /// Not approved, denied or unidentifiable, outside `tools/call`.
    case notApproved = -31001
    /// Rate limited or busy, outside `tools/call`.
    case busy = -31002
    /// Agent access is off.
    case accessOff = -31003
    /// Fabric restarted while handling the request (the bridge's drop answer).
    case restarted = -31004
    /// Temporarily unavailable.
    case unavailable = -31005
    /// Refused.
    case refused = -31006
    /// Too large.
    case tooLarge = -31007
    /// Cursor expired.
    case cursorExpired = -31008
}

/// A JSON-RPC error a handler returns for a non-call method (agent access 10.1): code, Fabric's own message and
/// optional data. `message` is a `StaticString` or a sentence the handler built from its own templates, never user
/// text.
package struct MCPFault: Error, Sendable, Hashable {
    /// The code.
    package let code: RPCErrorCode
    /// Fabric's sentence.
    package let message: String
    /// The `data` member, when the code defines one.
    package let data: JSONValue?

    /// A fault.
    package init(code: RPCErrorCode, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    /// The error object.
    package var errorObject: JSONValue {
        var object: JSONObject = ["code": .number(JSONNumber(code.rawValue)), "message": .string(message)]
        if let data {
            object["data"] = data
        }
        return .object(object)
    }
}

/// The protocol layer's bounds (agent access 3.7, 12.2).
package struct MCPLimits: Sendable, Hashable {
    /// Largest inbound line.
    package let inboundLineBytes: Int
    /// Largest outbound line.
    package let outboundLineBytes: Int
    /// Deepest JSON nesting.
    package let nesting: Int
    /// Largest chunk of an outbound line in one frame.
    package let chunkBytes: Int
    /// Requests in flight per connection, listen streams not counted.
    package let inFlightRequests: Int
    /// Listen streams per connection.
    package let listenStreams: Int
    /// URIs honoured per listen stream.
    package let urisPerStream: Int
    /// Legacy subscriptions per legacy session.
    package let legacySubscriptions: Int
    /// Lines retained per connection.
    package let retainedLines: Int
    /// Bytes of retained lines per connection.
    package let retainedBytes: Int
    /// Items per listing page.
    package let pageSize: Int

    /// Bytes of frames a connection queues for a bridge that stopped receiving, behind the line being written (which is
    /// not counted and may be up to `outboundLineBytes`), before the transport ends the connection (12.2): one large
    /// answer never closes a client that reads. The transport (`XPCAccessConnection`) enforces it.
    package static let outboundQueueBytes = 2 * 1024 * 1024

    /// The shipped bounds.
    package static let standard = MCPLimits(
        inboundLineBytes: 5 * 1024 * 1024, outboundLineBytes: 6 * 1024 * 1024, nesting: 64, chunkBytes: 256 * 1024,
        inFlightRequests: 12, listenStreams: 4, urisPerStream: 32, legacySubscriptions: 32, retainedLines: 40,
        retainedBytes: 256 * 1024, pageSize: 50)

    /// Bounds for tests that need small edges.
    package init(
        inboundLineBytes: Int, outboundLineBytes: Int, nesting: Int, chunkBytes: Int, inFlightRequests: Int,
        listenStreams: Int, urisPerStream: Int, legacySubscriptions: Int, retainedLines: Int, retainedBytes: Int,
        pageSize: Int
    ) {
        self.inboundLineBytes = inboundLineBytes
        self.outboundLineBytes = outboundLineBytes
        self.nesting = nesting
        self.chunkBytes = chunkBytes
        self.inFlightRequests = inFlightRequests
        self.listenStreams = listenStreams
        self.urisPerStream = urisPerStream
        self.legacySubscriptions = legacySubscriptions
        self.retainedLines = retainedLines
        self.retainedBytes = retainedBytes
        self.pageSize = pageSize
    }
}

/// The MCP revisions Fabric serves (agent access 0.3).
package enum ProtocolRevision: String, Sendable, Hashable, CaseIterable {
    /// The current revision: stateless, per-request `_meta`.
    case modern = "2026-07-28"
    /// The legacy revision with URL elicitation.
    case legacy = "2025-11-25"
    /// The older legacy revision: no `icons`, form elicitation only.
    case legacyJune = "2025-06-18"

    /// Whether a legacy session of this revision may carry `icons` and URL elicitation.
    package var hasIconsAndURLElicitation: Bool {
        switch self {
        case .modern, .legacy: true
        case .legacyJune: false
        }
    }
}

/// The era a message is served in, decided from the message alone (agent access 3.6).
package enum MCPEra: Sendable, Hashable {
    /// 2026-07-28, stateless.
    case modern
    /// A legacy session at this revision.
    case legacy(ProtocolRevision)
}
