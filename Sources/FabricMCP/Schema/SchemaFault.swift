/// Why an argument was refused (agent access 5.1): a JSON Pointer path and the rule, never the value, so neither the
/// model nor the log sees user text from a refused argument.
package enum SchemaFault: Error, Sendable, Hashable {
    /// A required member is absent.
    case missing(JSONPointer)
    /// A member the shape does not declare.
    case unknown(JSONPointer)
    /// A member whose value breaks a rule.
    case invalid(JSONPointer, SchemaRule)

    /// The path.
    package var path: JSONPointer {
        switch self {
        case .missing(let path), .unknown(let path), .invalid(let path, _): path
        }
    }

    /// The same fault one level further down the document.
    package func prefixed(with component: JSONPointer.Component) -> SchemaFault {
        switch self {
        case .missing(let path): .missing(path.prefixed(with: component))
        case .unknown(let path): .unknown(path.prefixed(with: component))
        case .invalid(let path, let rule): .invalid(path.prefixed(with: component), rule)
        }
    }
}

/// The rule a value broke.
package enum SchemaRule: Sendable, Hashable {
    /// The JSON type differs.
    case type(SchemaType)
    /// An integer outside its range.
    case range
    /// Text outside its length.
    case length
    /// An array outside its count.
    case count
    /// Text not matching its pattern.
    case pattern
    /// Not one of the enum's cases.
    case enumCase
    /// Options that exclude each other were both given, or neither (checked by the decoder, never a combinator).
    case exclusive

    /// The rule's wire name in `invalid_argument` answers.
    package var name: StaticString {
        switch self {
        case .type: "type"
        case .range: "range"
        case .length: "length"
        case .count: "count"
        case .pattern: "pattern"
        case .enumCase: "enum"
        case .exclusive: "exclusive"
        }
    }
}

/// A JSON Schema type.
package enum SchemaType: String, Sendable, Hashable {
    /// `boolean`.
    case boolean
    /// `integer`.
    case integer
    /// `string`.
    case string
    /// `array`.
    case array
    /// `object`.
    case object
}

/// A JSON Pointer (RFC 6901) built only from Fabric's own field names and indices.
package struct JSONPointer: Sendable, Hashable, CustomStringConvertible {
    /// One step.
    package enum Component: Sendable, Hashable {
        /// An object member, by a name in the field-name grammar.
        case member(FieldName)
        /// An array index.
        case index(Int)
    }

    /// The steps from the root.
    package let components: [Component]

    /// The document root.
    package static let root = JSONPointer(components: [])

    /// A pointer.
    package init(components: [Component]) {
        self.components = components
    }

    /// The pointer with `component` in front.
    package func prefixed(with component: Component) -> JSONPointer {
        JSONPointer(components: [component] + components)
    }

    /// The pointer with `component` at the end.
    package func appending(_ component: Component) -> JSONPointer {
        JSONPointer(components: components + [component])
    }

    /// `/a/0/b`; the root is the empty string.
    package var description: String {
        components.map { component in
            switch component {
            case .member(let name): "/" + name.rawValue
            case .index(let index): "/" + String(index)
            }
        }.joined()
    }
}

/// A property name: snake_case, 1 to 64 characters of `[a-z0-9_]` (agent access 5.2). Only such names ever appear in
/// a `JSONPointer`, so a path never carries text the client chose outside that grammar.
package struct FieldName: Sendable, Hashable, ExpressibleByStringLiteral {
    /// The name.
    package let rawValue: String

    /// A name Fabric declares; the catalog's checks refuse a declaration outside the grammar.
    package init(stringLiteral value: StaticString) {
        rawValue = value.description
    }

    /// A name read from a document, only when it is in the grammar.
    package init?(checking text: String) {
        guard Self.isValid(text) else {
            return nil
        }
        rawValue = text
    }

    /// Whether `text` is in the grammar.
    package static func isValid(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...64).contains(bytes.count)
            && bytes.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5F }
    }

    /// Whether this declared name is in the grammar.
    package var isValid: Bool {
        Self.isValid(rawValue)
    }
}
