import FabricJSON
import FabricTestHarness
import Testing

/// AA-G2 `schemasAreValidAndHonoured` (agent access 5.2, 17.5): the body `scripts/generate-tool-case-index.sh` runs in
/// `Generic/Generated/SchemasGeneric/`, one suite per scenario file whose test takes that file's cases in both eras, on
/// the fixture host. The case's tool as the listing gives it: its input and output schemas pass
/// `Draft202012Validator.check_schema` (the MCP peer's check of every listed schema) and its input schema the rules of
/// 5.2; the arguments the case registers and the kit synthesises validate against the input schema; and the call's
/// structured result, when it succeeds, validates against the output schema (the SDK checks each call too, and a call it
/// refuses is a finding) and equals its text mirror; every message the server wrote validates against the negotiated
/// revision's official schema. The case binds through its client, so `wait_for_events` answers its setup's message
/// and the events' tagged union is checked too. A new scenario file adds its cases here with no edit.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`). `SchemasGenericFaultTests` shows the same oracle finding the
/// host's seeded schema mismatch.
enum SchemasGeneric {
    /// The case's schemas are valid, follow 5.2 and are honoured by its arguments and its answer.
    static func schemasAreValidAndHonoured(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()

        try await GenericWorlds.with(toolCase, test: test, file: file) { kit in
            // Arrange
            // Act
            let findings = try await schemaFindings(of: toolCase, era: era, in: kit)

            // Assert
            #expect(findings == [])
            return findings.isEmpty
        }
    }

    /// What AA-G2's oracle finds wrong with `toolCase` in `era` on a host serving `catalog`: none when its schemas are
    /// valid, follow 5.2 and are honoured.
    static func schemaFindings(
        of toolCase: ToolCase, era: MCPClientEra, catalog: ServedCatalog, test: String, file: String
    ) async throws -> [SchemaFinding] {
        try GenericCaseSlots.required()
        return try await MCPScenario.with(catalog: catalog, test: test, file: file) { kit in
            try await schemaFindings(of: toolCase, era: era, in: kit)
        }
    }

    /// What AA-G2's oracle finds wrong with `toolCase` in `era` in `kit`'s world.
    static func schemaFindings(of toolCase: ToolCase, era: MCPClientEra, in kit: MCPScenario) async throws -> [SchemaFinding] {
        do {
            let client = try await kit.client(.readAndSend, era: era)
            let listing = try await client.listing()
            let tool = try ListedTool.named(toolCase.tool, in: listing)
            let listed = try ListedSchemas.named(toolCase.tool, in: listing)
            var findings = try listing.member("schema_faults").elements().filter { (try? $0.decode(String.self, at: "tool")) == toolCase.tool }.map {
                SchemaFinding.metaSchema(member: try $0.decode(String.self, at: "schema"), message: try $0.decode(String.self, at: "message"))
            }
            findings += InputSchemaRules.violations(of: listed.input).map(SchemaFinding.inputRule)
            let bound = try await kit.bind(toolCase, for: tool, caller: client)
            findings += try await client.validationErrors(of: .object(bound.arguments), against: listed.input).map(SchemaFinding.argumentsInvalid)
            let answer: JSONView
            do {
                answer = try await client.callTool(tool.name, arguments: bound.arguments)
            } catch {
                await client.stop()
                return findings + [.callRefusedBySDK(String(describing: error))]
            }
            if (try? answer.decode(Bool.self, at: "is_error")) == false {
                findings += try await resultFindings(of: answer, outputSchema: listed.output, client: client)
            }
            findings += try await client.schemaOracle.violations.map(SchemaFinding.officialSchema)
            try await client.disconnect()
            await client.stop()
            return findings
        }
    }

    /// What is wrong with a successful answer: its structured result missing while the tool lists an output schema, not
    /// validating against it, or differing from its text mirror.
    private static func resultFindings(of answer: JSONView, outputSchema: JSONValue?, client: MCPClientPeer) async throws -> [SchemaFinding] {
        guard let structured = answer["structured"], !structured.isNull else {
            return outputSchema == nil ? [] : [.structuredMissing]
        }
        let value = try structured.value()
        var findings: [SchemaFinding] = []
        if let outputSchema {
            findings += try await client.validationErrors(of: value, against: outputSchema).map(SchemaFinding.structuredInvalid)
        }
        let texts = ((try? answer.member("content").elements()) ?? []).compactMap { try? $0.decode(String.self, at: "text") }
        guard texts.count == 1, let mirror = texts.first else {
            return findings + [.mirrorDiffers]
        }
        let same = try await client.peer.send("same_json", ["text": .string(mirror), "value": value])
        if (try? same.decode(Bool.self, at: "same")) != true {
            findings.append(.mirrorDiffers)
        }
        return findings
    }
}

/// What AA-G2 found wrong with one case (agent access 17.5).
enum SchemaFinding: Sendable, Equatable {
    /// `check_schema` refused the listed schema (`inputSchema` or `outputSchema`) with this message.
    case metaSchema(member: String, message: String)
    /// The input schema breaks a rule of 5.2.
    case inputRule(InputSchemaViolation)
    /// The bound arguments do not validate against the input schema: `<pointer>: <message>`.
    case argumentsInvalid(String)
    /// The SDK refused the call's result (it validates structured content against the listed output schema).
    case callRefusedBySDK(String)
    /// A successful answer of a tool with an output schema has no structured result.
    case structuredMissing
    /// The structured result does not validate against the output schema: `<pointer>: <message>`.
    case structuredInvalid(String)
    /// The text mirror is not one text block whose JSON equals the structured result.
    case mirrorDiffers
    /// A message of the run broke the negotiated revision's official schema.
    case officialSchema(String)
}

/// One listed tool's schemas as `tools/list` gave them.
struct ListedSchemas: Sendable {
    /// `inputSchema`.
    let input: JSONValue
    /// `outputSchema`, `nil` when the tool lists none.
    let output: JSONValue?

    /// The schemas of the tool `name` in a `listing()` answer.
    static func named(_ name: String, in listing: JSONView) throws -> ListedSchemas {
        guard let tool = try listing.member("listed").elements().first(where: { (try? $0.decode(String.self, at: "name")) == name }) else {
            throw CaseRunFailure.notListed(name)
        }
        return ListedSchemas(input: try tool.member("inputSchema").value(), output: try tool["outputSchema"]?.value())
    }
}

/// A rule of agent access 5.2 an input schema breaks, at a JSON Pointer into the schema.
struct InputSchemaViolation: Sendable, Equatable, CustomStringConvertible {
    /// Where.
    let at: String
    /// Which rule.
    let rule: String

    /// The violation as a failure shows it.
    var description: String {
        "\(at.isEmpty ? "/" : at): \(rule)"
    }
}

/// The input rules of agent access 5.2, read off a listed input schema: the root an object with
/// `additionalProperties: false`; no `anyOf`, `oneOf`, `allOf`, `$schema` or `$ref` anywhere; every nested object the
/// same, at most three levels below the root; property names snake_case of 1 to 64 characters, unique; every property
/// documented; an enum listing its cases; and an identifier (a string with a `format`) carrying its `pattern` and
/// `maxLength` too.
enum InputSchemaRules {
    /// The keys no input schema holds anywhere.
    static let forbiddenKeys = ["anyOf", "oneOf", "allOf", "$schema", "$ref"]
    /// How many object levels may sit below the root.
    static let maximumDepth = 3

    /// Every violation of `schema`, the root's first.
    static func violations(of schema: JSONValue) -> [InputSchemaViolation] {
        var found: [InputSchemaViolation] = []
        check(object: schema, at: "", depth: 0, into: &found)
        return found
    }

    /// Checks an object schema at `pointer`, `depth` levels below the root.
    private static func check(object schema: JSONValue, at pointer: String, depth: Int, into found: inout [InputSchemaViolation]) {
        guard case .object(let members) = schema else {
            found.append(InputSchemaViolation(at: pointer, rule: "a schema is an object"))
            return
        }
        forbidden(in: members, at: pointer, into: &found)
        if members["type"] != .string("object") {
            found.append(InputSchemaViolation(at: pointer, rule: "an object schema is type object"))
        }
        if members["additionalProperties"] != .bool(false) {
            found.append(InputSchemaViolation(at: pointer, rule: "additionalProperties is false"))
        }
        if depth > maximumDepth {
            found.append(InputSchemaViolation(at: pointer, rule: "at most \(maximumDepth) object levels below the root"))
        }
        guard case .object(let properties)? = members["properties"] else {
            return
        }
        var seen: Set<String> = []
        for property in properties.members {
            let name = property.key.rawValue
            let path = pointer + "/properties/" + name
            if !seen.insert(name).inserted {
                found.append(InputSchemaViolation(at: path, rule: "property names are unique"))
            }
            if !isSnakeCase(name) {
                found.append(InputSchemaViolation(at: path, rule: "a property name is 1 to 64 of [a-z0-9_]"))
            }
            check(property: property.value, at: path, depth: depth, into: &found)
        }
    }

    /// Checks one property's schema: documented, an enum non-empty, an identifier fully described, a nested object or
    /// an array of objects checked as an object one level down.
    private static func check(property schema: JSONValue, at pointer: String, depth: Int, into found: inout [InputSchemaViolation]) {
        guard case .object(let members) = schema else {
            found.append(InputSchemaViolation(at: pointer, rule: "a schema is an object"))
            return
        }
        let documented: Bool = if case .string(let description)? = members["description"] { !description.isEmpty } else { false }
        if !documented {
            found.append(InputSchemaViolation(at: pointer, rule: "every field has documentation"))
        }
        checkShape(members, schema: schema, at: pointer, depth: depth, into: &found)
    }

    /// The parts of a property's schema beyond its documentation.
    private static func checkShape(_ members: JSONObject, schema: JSONValue, at pointer: String, depth: Int, into found: inout [InputSchemaViolation]) {
        if let choices = members["enum"] {
            guard case .array(let cases) = choices, !cases.isEmpty else {
                found.append(InputSchemaViolation(at: pointer, rule: "an enum lists its cases"))
                return
            }
        }
        switch members["type"] {
        case .string("object"):
            check(object: schema, at: pointer, depth: depth + 1, into: &found)
        case .string("array"):
            forbidden(in: members, at: pointer, into: &found)
            if case .object(let items)? = members["items"] {
                forbidden(in: items, at: pointer + "/items", into: &found)
                if items["type"] == .string("object") {
                    check(object: .object(items), at: pointer + "/items", depth: depth + 1, into: &found)
                } else {
                    identifier(items, at: pointer + "/items", into: &found)
                }
            }
        default:
            forbidden(in: members, at: pointer, into: &found)
            identifier(members, at: pointer, into: &found)
        }
    }

    /// An identifier leaf (a string with a `format`) carries `pattern` and `maxLength`.
    private static func identifier(_ members: JSONObject, at pointer: String, into found: inout [InputSchemaViolation]) {
        guard members["type"] == .string("string"), members["format"] != nil else {
            return
        }
        if members["pattern"] == nil {
            found.append(InputSchemaViolation(at: pointer, rule: "an identifier carries a pattern"))
        }
        if members["maxLength"] == nil {
            found.append(InputSchemaViolation(at: pointer, rule: "an identifier carries maxLength"))
        }
    }

    /// The forbidden keys among `members`.
    private static func forbidden(in members: JSONObject, at pointer: String, into found: inout [InputSchemaViolation]) {
        for key in forbiddenKeys where members[JSONKey(key)] != nil {
            found.append(InputSchemaViolation(at: pointer, rule: "no \(key)"))
        }
    }

    /// 1 to 64 characters of `[a-z0-9_]`.
    private static func isSnakeCase(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F }
    }
}

extension MCPClientPeer {
    /// The errors of `instance` against the 2020-12 `schema`, each as `<pointer>: <message>`, checked by the MCP peer's
    /// `jsonschema` (`validate`).
    func validationErrors(of instance: JSONValue, against schema: JSONValue) async throws -> [String] {
        let answer = try await peer.send("validate", ["schema": schema, "instance": instance])
        return try answer.member("errors").elements().map { error in
            "\(try error.decode(String.self, at: "path")): \(try error.decode(String.self, at: "message"))"
        }
    }
}
