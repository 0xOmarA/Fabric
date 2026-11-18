package import FabricJSON

/// The fields of an object (agent access 5.1): one declaration gives the decoder, the encoder and the JSON Schema.
///
/// The fields are a parameter pack matched against the parameters of `make`, so a missing, extra, reordered (by type)
/// or wrongly typed field does not compile; two fields of one type passed to `make` in the wrong order are caught by
/// the round-trip test of the generic suite.
///
/// ```swift
/// static let shape = ObjectShape(Rename.init,
///     Field("conversation", \.conversation, doc: "The room ID."),
///     Field("name", \.name, doc: "The new name.", rule: .length(1...255)))
/// ```
package struct ObjectShape<Object: Sendable>: Sendable {
    /// The pack-typed storage behind the erased interface.
    private let storage: any ShapeStorage<Object>

    /// One field per parameter of `make`, in order.
    package init<each Value: SchemaValue>(
        _ make: @escaping @Sendable (repeat each Value) -> Object,
        _ field: repeat Field<Object, each Value>
    ) {
        storage = PackedShape(make: make, fields: (repeat each field))
    }

    /// `type: object`, `properties`, `required`, `additionalProperties: false`.
    package var schema: JSONSchema {
        var properties = JSONObject()
        var required: [JSONValue] = []
        for field in storage.descriptors {
            properties[JSONKey(field.name.rawValue)] = field.schema.value
            if case .required = field.presence {
                required.append(.string(field.name.rawValue))
            }
        }
        var object: JSONObject = ["type": "object"]
        if !properties.members.isEmpty {
            object["properties"] = .object(properties)
        }
        if !required.isEmpty {
            object["required"] = .array(required)
        }
        object["additionalProperties"] = false
        return JSONSchema(.object(object))
    }

    /// Pure metadata for the catalog's checks and the test kit.
    package var fields: [FieldDescriptor] {
        storage.descriptors
    }

    /// The wire name of the field that reads `property`, or `nil` when no field does: how agent access names the
    /// argument a gate or a raising rule points at by key path, and how its catalog refuses a key path that names no
    /// field (agent access 5.8).
    package func fieldName(reading property: AnyKeyPath) -> FieldName? {
        storage.fieldName(reading: property)
    }

    /// Decodes an object; unknown members fail, absent optional members and JSON `null` decode as absent.
    package func decode(_ json: JSONView) throws(SchemaFault) -> Object {
        guard json.kind == .object, let members = try? json.members() else {
            throw .invalid(JSONPointer.root, .type(.object))
        }
        let known = Set(storage.descriptors.map(\.name.rawValue))
        for member in members where !known.contains(member.key.rawValue) {
            guard let name = FieldName(checking: member.key.rawValue) else {
                throw .unknown(JSONPointer.root)
            }
            throw .unknown(JSONPointer.root.appending(.member(name)))
        }
        if json.count != Set(members.map(\.key.rawValue)).count {
            throw .invalid(JSONPointer.root, .type(.object))
        }
        return try storage.decode(json)
    }

    /// Encodes in declaration order; absent optional members are left out.
    package func encode(_ value: Object) -> JSONValue {
        .object(JSONObject(members: storage.encode(value)))
    }
}

/// One field: wire name, the property it reads, its model-facing documentation and its rule.
package struct Field<Object: Sendable, Value: SchemaValue>: Sendable {
    /// The wire name.
    package let name: FieldName
    /// The property it encodes from.
    let property: any KeyPath<Object, Value> & Sendable
    /// The documentation, a `StaticString`, so it can never carry user text.
    package let doc: StaticString
    /// The constraint.
    let rule: ValueRule<Value>
    /// The value an absent member decodes to.
    let defaultValue: Value?

    /// A field.
    package init(
        _ name: FieldName, _ property: any KeyPath<Object, Value> & Sendable, doc: StaticString, rule: ValueRule<Value> = .any,
        default defaultValue: Value? = nil
    ) {
        self.name = name
        self.property = property
        self.doc = doc
        self.rule = rule
        self.defaultValue = defaultValue
    }

    /// Reads the field from an object: absent or `null` gives the default, then the type's absent value, and is
    /// otherwise `missing`; a present value is decoded and checked against the rule.
    func decode(from object: JSONView) throws(SchemaFault) -> Value {
        let path = JSONPointer.root.appending(.member(name))
        guard let member = object[JSONKey(name.rawValue)], !member.isNull else {
            if let defaultValue {
                return defaultValue
            }
            if let absent = Value.absentValue {
                return absent
            }
            throw .missing(path)
        }
        let value: Value
        do {
            value = try Value(schemaJSON: member)
        } catch {
            throw error.prefixed(with: .member(name))
        }
        guard rule.accepts(value) else {
            throw .invalid(path, rule.kind)
        }
        return value
    }

    /// Whether this field reads `property`.
    func reads(_ property: AnyKeyPath) -> Bool {
        (self.property as AnyKeyPath) == property
    }

    /// The member for `object`, or none when an optional value is absent.
    func encode(_ object: Object) -> JSONObject.Member? {
        let value = object[keyPath: property]
        let json = value.schemaJSON()
        if json == .null, Value.absentValue != nil {
            return nil
        }
        return JSONObject.Member(key: JSONKey(name.rawValue), value: json)
    }

    /// The field's metadata.
    var descriptor: FieldDescriptor {
        let presence: FieldPresence =
            if defaultValue != nil { .defaulted } else if Value.absentValue != nil { .optional } else { .required }
        var members: JSONObject = ["description": .string(Self.description(doc: doc.description, of: Value.schema))]
        for member in rule.schemaMembers.members {
            members[member.key] = member.value
        }
        return FieldDescriptor(name: name, doc: doc.description, schema: Value.schema.adding(members), presence: presence)
    }

    /// The field's schema description: its doc, then the description the value's own schema states, so a field's doc
    /// never hides what its type tells the model (agent access 4.9: untrusted text's fixed sentence, an identifier's
    /// labelled-identifier sentence); the doc alone when the type states none.
    static func description(doc: String, of schema: JSONSchema) -> String {
        guard case .object(let object) = schema.value, case .string(let own)? = object["description"], !own.isEmpty, own != doc else {
            return doc
        }
        return "\(doc) \(own)"
    }
}

/// A constraint stated in the schema and enforced by the decoder from one value (agent access 5.1).
package struct ValueRule<Value: SchemaValue>: Sendable {
    /// The rule's kind, reported when it is broken.
    let kind: SchemaRule
    /// The schema members it adds (`minimum`, `maxLength`, ...).
    let schemaMembers: JSONObject
    /// The check.
    let accepts: @Sendable (Value) -> Bool

    /// A rule.
    init(kind: SchemaRule, schemaMembers: JSONObject, accepts: @escaping @Sendable (Value) -> Bool) {
        self.kind = kind
        self.schemaMembers = schemaMembers
        self.accepts = accepts
    }

    /// No constraint.
    package static var any: ValueRule {
        ValueRule(kind: .type(.object), schemaMembers: JSONObject()) { _ in true }
    }
}

extension ValueRule where Value == Int64 {
    /// An integer range: `minimum` and `maximum`.
    package static func range(_ bounds: ClosedRange<Int64>) -> ValueRule {
        ValueRule(
            kind: .range,
            schemaMembers: ["minimum": .number(JSONNumber(bounds.lowerBound)), "maximum": .number(JSONNumber(bounds.upperBound))]
        ) { bounds.contains($0) }
    }
}

extension ValueRule {
    /// An array's element count: `minItems` and `maxItems`.
    package static func count<Element: SchemaValue>(_ bounds: ClosedRange<Int>) -> ValueRule where Value == [Element] {
        ValueRule(
            kind: .count,
            schemaMembers: ["minItems": .number(JSONNumber(bounds.lowerBound)), "maxItems": .number(JSONNumber(bounds.upperBound))]
        ) { bounds.contains($0.count) }
    }
}

extension ValueRule {
    /// An optional array's element count when present, as `count(_:)` bounds a required one; absent is accepted, so an
    /// empty list is refused where the field means "this filter" and absence means "no filter".
    package static func count<Element: SchemaValue>(_ bounds: ClosedRange<Int>) -> ValueRule where Value == [Element]? {
        ValueRule(
            kind: .count,
            schemaMembers: ["minItems": .number(JSONNumber(bounds.lowerBound)), "maxItems": .number(JSONNumber(bounds.upperBound))]
        ) { value in value.map { bounds.contains($0.count) } ?? true }
    }
}

extension ValueRule where Value: SchemaText {
    /// A text length in Unicode scalars (the count JSON Schema uses): `minLength` and `maxLength`.
    package static func length(_ bounds: ClosedRange<Int>) -> ValueRule {
        ValueRule(
            kind: .length,
            schemaMembers: ["minLength": .number(JSONNumber(bounds.lowerBound)), "maxLength": .number(JSONNumber(bounds.upperBound))]
        ) { bounds.contains($0.scalarCount) }
    }
}

extension ValueRule {
    /// An optional text's length when present, as `length(_:)` bounds a required one; absent is accepted.
    package static func length<Wrapped: SchemaText>(_ bounds: ClosedRange<Int>) -> ValueRule where Value == Wrapped? {
        ValueRule(
            kind: .length,
            schemaMembers: ["minLength": .number(JSONNumber(bounds.lowerBound)), "maxLength": .number(JSONNumber(bounds.upperBound))]
        ) { value in value.map { bounds.contains($0.scalarCount) } ?? true }
    }
}

/// A text wrapper whose length a rule can bound (the text values of FabricAgentAccess conform).
package protocol SchemaText: SchemaValue {
    /// The length in Unicode scalars.
    var scalarCount: Int { get }
}

/// Whether a field must be present.
package enum FieldPresence: Sendable, Hashable {
    /// Listed in `required`.
    case required
    /// May be absent; absent decodes as `nil`.
    case optional
    /// May be absent; absent decodes as the declared default.
    case defaulted
}

/// A field's metadata for the catalog's checks and the test kit.
package struct FieldDescriptor: Sendable, Hashable {
    /// The wire name.
    package let name: FieldName
    /// The documentation.
    package let doc: String
    /// The member's schema, documentation and rule included.
    package let schema: JSONSchema
    /// Whether it must be present.
    package let presence: FieldPresence
}

/// The erased interface of a shape's pack-typed storage.
private protocol ShapeStorage<Object>: Sendable {
    /// The object type.
    associatedtype Object: Sendable
    /// Field metadata in declaration order.
    var descriptors: [FieldDescriptor] { get }
    /// Decodes every field and calls `make`.
    func decode(_ json: JSONView) throws(SchemaFault) -> Object
    /// Encodes every present field.
    func encode(_ object: Object) -> [JSONObject.Member]
    /// The name of the field that reads `property`.
    func fieldName(reading property: AnyKeyPath) -> FieldName?
}

/// The storage of one shape: `make` and its fields as a pack.
private struct PackedShape<Object: Sendable, each Value: SchemaValue>: ShapeStorage {
    /// The memberwise initialiser.
    let make: @Sendable (repeat each Value) -> Object
    /// The fields, one per parameter of `make`.
    let fields: (repeat Field<Object, each Value>)

    /// Field metadata in declaration order.
    var descriptors: [FieldDescriptor] {
        var all: [FieldDescriptor] = []
        for field in repeat each fields {
            all.append(field.descriptor)
        }
        return all
    }

    /// Decodes every field and calls `make`.
    func decode(_ json: JSONView) throws(SchemaFault) -> Object {
        make(repeat try (each fields).decode(from: json))
    }

    /// Encodes every present field.
    func encode(_ object: Object) -> [JSONObject.Member] {
        var members: [JSONObject.Member] = []
        for field in repeat each fields {
            if let member = field.encode(object) {
                members.append(member)
            }
        }
        return members
    }

    /// The name of the first field whose key path equals `property`.
    func fieldName(reading property: AnyKeyPath) -> FieldName? {
        for field in repeat each fields {
            if field.reads(property) {
                return field.name
            }
        }
        return nil
    }
}
