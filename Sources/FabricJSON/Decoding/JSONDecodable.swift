/// A type decoded from a JSON view with typed throws (backbone 8.2).
///
/// Decoders read only what they model and keep the rest (`extensions: JSONObject`); a failure names the
/// path and the reason, and the caller's `Decoded<T>` keeps the item inert with its raw bytes.
///
/// ```swift
/// struct Ping: JSONDecodable {
///     let seq: Int64
///     init(json: JSONView) throws(JSONDecodingError) { seq = try json.decode(Int64.self, at: "seq") }
/// }
/// ```
package protocol JSONDecodable: Sendable {
    /// Decodes a value from `json`.
    init(json: JSONView) throws(JSONDecodingError)
}

/// A type that encodes itself as a `JSONValue` (Fabric's outgoing JSON and persisted payloads, 8.3).
package protocol JSONEncodable: Sendable {
    /// The JSON form of the value.
    func jsonValue() -> JSONValue
}

/// Both directions; intent payloads, command origins and other persisted values conform (backbone 4.3).
package typealias JSONCodable = JSONDecodable & JSONEncodable

/// JSON strings decode into and encode from `String`.
extension String: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try json.string()
    }

    /// Encodes as a JSON string.
    package func jsonValue() -> JSONValue {
        .string(self)
    }
}

/// `true` and `false` decode into and encode from `Bool`.
extension Bool: JSONDecodable, JSONEncodable {
    /// Decodes `true` or `false`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try json.bool()
    }

    /// Encodes as `true` or `false`.
    package func jsonValue() -> JSONValue {
        .bool(self)
    }
}

/// Integer numbers decode into and encode from `Int64`.
extension Int64: JSONDecodable, JSONEncodable {
    /// Decodes an integer number within range.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try json.int64()
    }

    /// Encodes as an integer number.
    package func jsonValue() -> JSONValue {
        .number(JSONNumber(self))
    }
}

/// Integer numbers decode into and encode from `Int`.
extension Int: JSONDecodable, JSONEncodable {
    /// Decodes an integer number within range.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = Int(try json.int64())
    }

    /// Encodes as an integer number.
    package func jsonValue() -> JSONValue {
        .number(JSONNumber(self))
    }
}

/// Any value materialises into a `JSONValue`.
extension JSONValue: JSONDecodable, JSONEncodable {
    /// Materialises any value.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try json.value()
    }

    /// Itself.
    package func jsonValue() -> JSONValue {
        self
    }
}

/// Objects materialise into a `JSONObject`.
extension JSONObject: JSONDecodable, JSONEncodable {
    /// Materialises an object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard case .object(let object) = try json.value() else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        self = object
    }

    /// Encodes as an object.
    package func jsonValue() -> JSONValue {
        .object(self)
    }
}

/// Arrays of decodable elements decode as a whole.
extension Array: JSONDecodable where Element: JSONDecodable {
    /// Decodes every element; the first bad element fails the whole array (use `decodeEach` to isolate).
    package init(json: JSONView) throws(JSONDecodingError) {
        var values: [Element] = []
        for (offset, element) in try json.elements().enumerated() {
            do {
                values.append(try Element(json: element))
            } catch {
                throw error.prefixed(with: .index(offset))
            }
        }
        self = values
    }
}

/// Arrays of encodable elements encode element by element.
extension Array: JSONEncodable where Element: JSONEncodable {
    /// Encodes as an array.
    package func jsonValue() -> JSONValue {
        .array(map { $0.jsonValue() })
    }
}
