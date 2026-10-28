package import FabricJSON

/// A value that can cross the MCP edge (agent access 5.1): its JSON Schema, decoder and encoder come from one
/// declaration. `String` does not conform, so free text crosses only as one of the text wrappers the log rules cover.
package protocol SchemaValue: Sendable {
    /// The value's JSON Schema (2020-12, no `$schema`, no `$ref`).
    static var schema: JSONSchema { get }
    /// Decodes and validates; a failure names the JSON Pointer path and the rule, never the value.
    init(schemaJSON: JSONView) throws(SchemaFault)
    /// Encodes in schema key order.
    func schemaJSON() -> JSONValue
    /// The value an absent member (or JSON `null`) decodes to, when absence is allowed: `nil` for `Optional`.
    static var absentValue: Self? { get }
}

extension SchemaValue {
    /// Absence is not allowed unless a type says otherwise.
    package static var absentValue: Self? { nil }
}

/// An object whose fields are declared once, in `shape`.
package protocol SchemaObject: SchemaValue {
    /// The fields, in the order of the memberwise initialiser.
    static var shape: ObjectShape<Self> { get }
}

extension SchemaObject {
    /// The shape's schema.
    package static var schema: JSONSchema { shape.schema }

    /// Decodes through the shape.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        self = try Self.shape.decode(schemaJSON)
    }

    /// Encodes through the shape.
    package func schemaJSON() -> JSONValue {
        Self.shape.encode(self)
    }
}

/// A string enum crossing the edge: `string` with `enum` in declaration order.
package protocol SchemaEnum: SchemaValue, CaseIterable, RawRepresentable where RawValue == String, AllCases: Sendable {}

extension SchemaEnum {
    /// `{"type":"string","enum":[...]}`.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "enum": .array(allCases.map { .string($0.rawValue) })])
    }

    /// Decodes one of the cases.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard let value = Self(rawValue: text) else {
            throw .invalid(JSONPointer.root, .enumCase)
        }
        self = value
    }

    /// The raw value.
    package func schemaJSON() -> JSONValue {
        .string(rawValue)
    }
}

/// A JSON Schema document (2020-12 dialect, inlined, deterministic key order).
package struct JSONSchema: Sendable, Hashable {
    /// The schema object.
    package let value: JSONValue

    /// A schema.
    package init(_ value: JSONValue) {
        self.value = value
    }

    /// The schema with members added or replaced, in order.
    package func adding(_ members: JSONObject) -> JSONSchema {
        guard case .object(var object) = value else {
            return self
        }
        for member in members.members {
            object[member.key] = member.value
        }
        return JSONSchema(.object(object))
    }
}

/// `boolean`.
extension Bool: SchemaValue {
    /// `{"type":"boolean"}`.
    package static var schema: JSONSchema { JSONSchema(["type": "boolean"]) }

    /// Decodes `true` or `false`.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard let value = try? schemaJSON.bool() else {
            throw .invalid(JSONPointer.root, .type(.boolean))
        }
        self = value
    }

    /// The boolean.
    package func schemaJSON() -> JSONValue {
        .bool(self)
    }
}

/// `integer`.
extension Int64: SchemaValue {
    /// `{"type":"integer"}`; a field's rule adds `minimum` and `maximum`.
    package static var schema: JSONSchema { JSONSchema(["type": "integer"]) }

    /// Decodes an integer in 64-bit range; fractions and exponents are refused.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .number, let value = try? schemaJSON.int64() else {
            throw .invalid(JSONPointer.root, .type(.integer))
        }
        self = value
    }

    /// The number.
    package func schemaJSON() -> JSONValue {
        .number(JSONNumber(self))
    }
}

/// An optional member: the wrapped schema, left out of `required`.
extension Optional: SchemaValue where Wrapped: SchemaValue {
    /// The wrapped schema.
    package static var schema: JSONSchema { Wrapped.schema }

    /// Decodes the wrapped value (absence is handled by the field).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        self = .some(try Wrapped(schemaJSON: schemaJSON))
    }

    /// The wrapped value, or `null` (a field leaves an absent member out instead).
    package func schemaJSON() -> JSONValue {
        map { $0.schemaJSON() } ?? .null
    }

    /// Absent decodes as `nil`.
    package static var absentValue: Self? { .some(.none) }
}

/// An array: `array` with `items`; a field's rule adds `maxItems`.
extension Array: SchemaValue where Element: SchemaValue {
    /// `{"type":"array","items":...}`.
    package static var schema: JSONSchema { JSONSchema(["type": "array", "items": Element.schema.value]) }

    /// Decodes every element; a fault names the element's index.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .array, let elements = try? schemaJSON.elements() else {
            throw .invalid(JSONPointer.root, .type(.array))
        }
        var values: [Element] = []
        values.reserveCapacity(elements.count)
        for (index, element) in elements.enumerated() {
            do {
                values.append(try Element(schemaJSON: element))
            } catch {
                throw error.prefixed(with: .index(index))
            }
        }
        self = values
    }

    /// The elements.
    package func schemaJSON() -> JSONValue {
        .array(map { $0.schemaJSON() })
    }
}
