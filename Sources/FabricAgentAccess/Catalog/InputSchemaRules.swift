internal import FabricJSON
internal import FabricMCP

/// The input schema rules of agent access 5.2, which the catalog applies to every tool: inputs are what a model writes,
/// so they stay simple enough for every client to send.
enum InputSchemaRules {
    /// The deepest object nesting below the root.
    static let maximumNesting = 3

    /// Checks `schema`, the input schema of `tool`.
    static func check(_ schema: JSONValue, tool: ToolName) throws(CatalogFailure) {
        guard let violation = violation(in: schema, depth: 0) else {
            return
        }
        throw .inputSchema(tool, violation)
    }

    /// The first violation in `schema` at object depth `depth`, or `nil`.
    private static func violation(in schema: JSONValue, depth: Int) -> InputSchemaViolation? {
        guard case .object(let object) = schema else {
            return .notAnObject
        }
        for key in ["anyOf", "oneOf", "allOf"] where object[JSONKey(key)] != nil {
            return .combinator
        }
        if object["$ref"] != nil || object["$schema"] != nil {
            return .reference
        }
        if case .string("object")? = object["type"] {
            guard depth <= maximumNesting else {
                return .tooDeep
            }
            guard object["additionalProperties"] == .bool(false) else {
                return .openObject
            }
            if case .object(let properties)? = object["properties"] {
                for member in properties.members {
                    guard FieldName.isValid(member.key.rawValue) else {
                        return .propertyName
                    }
                    if let inner = violation(in: member.value, depth: depth + 1) {
                        return inner
                    }
                }
            }
        }
        if case .string("array")? = object["type"], let items = object["items"] {
            return violation(in: items, depth: depth)
        }
        return nil
    }
}

/// Which rule of 5.2 an input schema breaks.
package enum InputSchemaViolation: Sendable, Hashable {
    /// A schema that is not an object.
    case notAnObject
    /// `anyOf`, `oneOf` or `allOf`.
    case combinator
    /// `$ref` or `$schema`.
    case reference
    /// An object without `additionalProperties: false`.
    case openObject
    /// Objects nested more than three levels below the root.
    case tooDeep
    /// A property name outside `[a-z0-9_]{1,64}`.
    case propertyName
}
