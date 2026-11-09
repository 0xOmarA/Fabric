package import FabricJSON

/// One inbound line, classified (agent access 3.6, 3.7). Parsing uses FabricJSON's tape parser; a failure keeps only
/// its case and offset, never a byte of the line.
package enum IncomingLine: Sendable {
    /// A request: an id and a method.
    case request(IncomingRequest)
    /// A notification: a method and no id. Never answered.
    case notification(IncomingNotification)
    /// A response from the client, to one of Fabric's own requests (legacy `elicitation/create`).
    case response(IncomingResponse)
    /// A line that cannot be served, with the id when one could be read.
    case refused(LineRefusal)

    /// Classifies one line of at most the inbound bound. A line that is not UTF-8 is unparsable (agent access 3.7:
    /// frames are UTF-8 JSON-RPC, and RFC 8259 8.1 makes JSON text UTF-8), so it is refused before FabricJSON, which
    /// repairs ill-formed strings rather than fail a parse (backbone 8.1), could serve it.
    package static func classify(_ bytes: [UInt8], limits: MCPLimits) -> IncomingLine {
        if let offset = firstIllFormedByte(in: bytes) {
            return .refused(LineRefusal(id: nil, reason: .unparsable(.notUTF8(offset: offset))))
        }
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(bytes)
        } catch {
            return .refused(LineRefusal(id: nil, reason: .unparsable(ParseFailureCase(error))))
        }
        let root = document.root
        switch root.kind {
        case .array:
            return .refused(LineRefusal(id: nil, reason: .batch))
        case .object:
            break
        case .null, .boolean, .number, .string:
            return .refused(LineRefusal(id: nil, reason: .notAnObject))
        }
        let id = root["id"].flatMap(RPCID.init(json:))
        guard Self.depth(of: root, limit: limits.nesting) <= limits.nesting else {
            return .refused(LineRefusal(id: id, reason: .tooDeep))
        }
        guard case .some("2.0") = try? root["jsonrpc"]?.string() else {
            return .refused(LineRefusal(id: id, reason: .invalid))
        }
        if let method = root["method"] {
            guard let name = try? method.string() else {
                return .refused(LineRefusal(id: id, reason: .invalid))
            }
            let params = root["params"]
            if let params, params.kind != .object {
                return .refused(LineRefusal(id: id, reason: .invalid))
            }
            guard let idView = root["id"] else {
                return .notification(IncomingNotification(method: MCPNotificationMethod(name: name), params: params))
            }
            guard let id = RPCID(json: idView) else {
                return .refused(LineRefusal(id: nil, reason: .invalid))
            }
            return .request(IncomingRequest(id: id, method: MCPMethod(name: name), params: params))
        }
        guard let id else {
            return .refused(LineRefusal(id: nil, reason: .invalid))
        }
        if let result = root["result"] {
            return .response(IncomingResponse(id: id, outcome: .result(result)))
        }
        if let error = root["error"], error.kind == .object {
            return .response(IncomingResponse(id: id, outcome: .error))
        }
        return .refused(LineRefusal(id: id, reason: .invalid))
    }

    /// The offset of the first byte of `bytes` that does not begin a well-formed UTF-8 sequence, `nil` when every
    /// sequence is well formed; an all-ASCII line is answered without decoding.
    private static func firstIllFormedByte(in bytes: [UInt8]) -> Int? {
        guard !bytes.allSatisfy({ $0 < 0x80 }) else {
            return nil
        }
        var codec = Unicode.UTF8()
        var iterator = bytes.makeIterator()
        var offset = 0
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar): offset += Unicode.UTF8.width(scalar)
            case .emptyInput: return nil
            case .error: return offset
            }
        }
    }

    /// The nesting depth of a value, counted up to `limit + 1` so a deep document costs no more than the bound.
    private static func depth(of view: JSONView, limit: Int) -> Int {
        var deepest = 0
        var stack: [(JSONView, Int)] = [(view, 1)]
        while let (current, level) = stack.popLast() {
            deepest = max(deepest, level)
            if deepest > limit {
                return deepest
            }
            switch current.kind {
            case .object:
                for member in (try? current.members()) ?? [] where member.value.kind == .object || member.value.kind == .array {
                    stack.append((member.value, level + 1))
                }
            case .array:
                for element in (try? current.elements()) ?? [] where element.kind == .object || element.kind == .array {
                    stack.append((element, level + 1))
                }
            case .null, .boolean, .number, .string:
                break
            }
        }
        return deepest
    }
}

/// A request as received.
package struct IncomingRequest: Sendable {
    /// Its id.
    package let id: RPCID
    /// Its method.
    package let method: MCPMethod
    /// Its `params` object, when present.
    package let params: JSONView?

    /// The request's `params._meta`, when present.
    package var meta: JSONView? {
        params?["_meta"]
    }
}

/// A notification as received.
package struct IncomingNotification: Sendable {
    /// Its method.
    package let method: MCPNotificationMethod
    /// Its `params` object, when present.
    package let params: JSONView?
}

/// A response the client sent.
package struct IncomingResponse: Sendable {
    /// The id of Fabric's request it answers.
    package let id: RPCID
    /// What it carried.
    package let outcome: ResponseOutcome
}

/// What a client's response carried.
package enum ResponseOutcome: Sendable {
    /// A result object.
    case result(JSONView)
    /// An error object (its contents are not used).
    case error
}

/// A line that is refused before any method runs.
package struct LineRefusal: Sendable {
    /// The id, when one could be read.
    package let id: RPCID?
    /// Why.
    package let reason: RefusalReason
}

/// Why a line was refused (agent access 10.1).
package enum RefusalReason: Sendable, Equatable {
    /// Not JSON: `-32700`.
    case unparsable(ParseFailureCase)
    /// Nested past the bound: `-32700`.
    case tooDeep
    /// A batch: `-32600`.
    case batch
    /// JSON but not an object: `-32600`.
    case notAnObject
    /// Not a valid JSON-RPC 2.0 message: `-32600`.
    case invalid
    /// Longer than the inbound bound: `-32600`.
    case tooLong

    /// The JSON-RPC code of the refusal.
    package var code: RPCErrorCode {
        switch self {
        case .unparsable, .tooDeep: .parseError
        case .batch, .notAnObject, .invalid, .tooLong: .invalidRequest
        }
    }
}

/// The case of a parse failure with its offset, never the byte (`JSONParseError.unexpectedByte` carries one).
package enum ParseFailureCase: Sendable, Equatable {
    /// The text ended early.
    case unexpectedEnd(offset: Int)
    /// A byte the grammar does not allow.
    case unexpectedByte(offset: Int)
    /// A bad escape.
    case invalidEscape(offset: Int)
    /// Bytes after the value.
    case trailingContent(offset: Int)
    /// Too large to parse.
    case tooLarge
    /// A byte sequence that is not well-formed UTF-8 starts here.
    case notUTF8(offset: Int)

    /// The case of a FabricJSON failure.
    package init(_ error: JSONParseError) {
        switch error {
        case .unexpectedEnd(let offset): self = .unexpectedEnd(offset: offset)
        case .unexpectedByte(_, let offset): self = .unexpectedByte(offset: offset)
        case .invalidEscape(let offset): self = .invalidEscape(offset: offset)
        case .trailingContent(let offset): self = .trailingContent(offset: offset)
        case .documentTooLarge, .unreadable: self = .tooLarge
        }
    }
}
