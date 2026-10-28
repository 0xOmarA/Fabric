import FabricJSON
import FabricMCP
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A test-only text wrapper: free text crosses the edge only as a wrapper type, never as `String`.
struct SampleText: SchemaText, Hashable {
    /// The text.
    let value: String

    /// The length in Unicode scalars.
    var scalarCount: Int { value.unicodeScalars.count }

    /// `{"type":"string"}`.
    static var schema: JSONSchema { JSONSchema(["type": "string"]) }

    /// Decodes a string.
    init(schemaJSON: JSONView) throws(SchemaFault) {
        guard let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        value = text
    }

    /// Wraps text.
    init(_ value: String) {
        self.value = value
    }

    /// The string.
    func schemaJSON() -> JSONValue {
        .string(value)
    }
}

/// A sample mode enum.
enum SampleMode: String, SchemaEnum {
    /// One.
    case fast
    /// Two.
    case careful
}

/// A nested object.
struct SampleRow: SchemaObject, Hashable {
    /// A level.
    let level: Int64
    /// A name.
    let label: SampleText

    /// The shape.
    static let shape = ObjectShape(
        SampleRow.init, Field("level", \.level, doc: "A level.", rule: .range(0...100)),
        Field("label", \.label, doc: "A label.", rule: .length(1...8)))
}

/// A sample input with every leaf kind, two fields of one type among them.
struct SampleInput: SchemaObject, Hashable {
    /// First integer.
    let first: Int64
    /// Second integer of the same type, so a swapped `make` is only caught by the round trip.
    let second: Int64
    /// A flag.
    let flag: Bool
    /// An optional limit.
    let limit: Int64?
    /// Modes.
    let modes: [SampleMode]
    /// Rows.
    let rows: [SampleRow]
    /// A defaulted mode.
    let mode: SampleMode

    /// The shape, in memberwise order.
    static let shape = ObjectShape(
        SampleInput.init,
        Field("first", \.first, doc: "The first number.", rule: .range(-5...1_000)),
        Field("second", \.second, doc: "The second number.", rule: .range(-5...1_000)),
        Field("flag", \.flag, doc: "A flag."),
        Field("limit", \.limit, doc: "An optional limit."),
        Field("modes", \.modes, doc: "Modes.", rule: .count(0...3)),
        Field("rows", \.rows, doc: "Rows.", rule: .count(0...2)),
        Field("mode", \.mode, doc: "The mode.", default: .fast))

    /// A shape whose `make` swaps the two integers: it compiles, and only the round trip catches it.
    static let swappedShape = ObjectShape(
        { (first: Int64, second: Int64, flag: Bool, limit: Int64?, modes: [SampleMode], rows: [SampleRow], mode: SampleMode) in
            SampleInput(first: second, second: first, flag: flag, limit: limit, modes: modes, rows: rows, mode: mode)
        },
        Field("first", \SampleInput.first, doc: "The first number."), Field("second", \SampleInput.second, doc: "The second number."),
        Field("flag", \SampleInput.flag, doc: "A flag."), Field("limit", \SampleInput.limit, doc: "An optional limit."),
        Field("modes", \SampleInput.modes, doc: "Modes."), Field("rows", \SampleInput.rows, doc: "Rows."),
        Field("mode", \SampleInput.mode, doc: "The mode.", default: .fast))
}

extension FabricMCPSuite {
    /// AA-T3 and AA-T4: shapes derive their schema, decoder and encoder from one declaration (agent access 5.1, 5.2).
    @Suite struct SchemaShapeTests {
        /// Generated samples encode and decode back member by member; the same samples through a shape whose `make`
        /// swaps two same-typed fields do not, which is how the generic suite catches such a swap.
        @Test func shapesAcceptExactlyTheirTypesValues() throws {
            // Arrange
            var random = SystemRandomNumberGenerator()
            let samples = (0..<200).map { _ in
                SampleInput(
                    first: Int64.random(in: -5...1_000, using: &random), second: Int64.random(in: -5...1_000, using: &random),
                    flag: Bool.random(using: &random), limit: Bool.random(using: &random) ? Int64.random(in: 0...9, using: &random) : nil,
                    modes: Array(SampleMode.allCases.prefix(Int.random(in: 0...2, using: &random))),
                    rows: [SampleRow(level: Int64.random(in: 0...100, using: &random), label: SampleText("é" + String(Int.random(in: 0...99))))],
                    mode: Bool.random(using: &random) ? .fast : .careful)
            }.filter { $0.first != $0.second }

            // Act
            let decoded = try samples.map { try SampleInput.shape.decode(try JSONDocument.parse(SampleInput.shape.encode($0).encoded()).root) }
            let swapped = try samples.map { try SampleInput.swappedShape.decode(try JSONDocument.parse(SampleInput.shape.encode($0).encoded()).root) }

            // Assert
            #expect(decoded == samples)
            #expect(zip(swapped, samples).allSatisfy { $0.0 != $0.1 })
        }

        /// Wrong types, values outside a rule, unknown and missing members are refused with the JSON Pointer path and
        /// the rule, never the value; JSON `null` for an optional member decodes as absent and a defaulted member takes
        /// its default; the same negatives are refused by Python's `jsonschema` against the derived schema.
        @Test func negativesAreRefusedByTheDecoderAndBySchemaValidation() throws {
            // Arrange
            let base = #""first":1,"second":2,"flag":true,"modes":[],"rows":[]"#
            let negatives: [(String, SchemaFault)] = [
                (#"{"first":"1","second":2,"flag":true,"modes":[],"rows":[]}"#, .invalid(Self.path("first"), .type(.integer))),
                (#"{"first":1001,"second":2,"flag":true,"modes":[],"rows":[]}"#, .invalid(Self.path("first"), .range)),
                (#"{"first":1.5,"second":2,"flag":true,"modes":[],"rows":[]}"#, .invalid(Self.path("first"), .type(.integer))),
                (#"{\#(base),"secret_sauce":1}"#, .unknown(Self.path("secret_sauce"))),
                (#"{"second":2,"flag":true,"modes":[],"rows":[]}"#, .missing(Self.path("first"))),
                (#"{"first":1,"second":2,"flag":true,"modes":["fast","careful","fast","fast"],"rows":[]}"#, .invalid(Self.path("modes"), .count)),
                (#"{"first":1,"second":2,"flag":true,"modes":["slow"],"rows":[]}"#, .invalid(JSONPointer(components: [.member("modes"), .index(0)]), .enumCase)),
                (#"{"first":1,"second":2,"flag":true,"modes":[],"rows":[{"level":5,"label":"waytoolongname"}]}"#, .invalid(JSONPointer(components: [.member("rows"), .index(0), .member("label")]), .length)),
            ]
            let nullOptional = #"{\#(base),"limit":null}"#
            let scratch = try TestScratch.newFolder(named: "schemas")
            let schemaFile = scratch.appending(path: "schema.json")
            try Data(SampleInput.schema.value.encoded()).write(to: schemaFile)
            let instances = scratch.appending(path: "instances.jsonl")
            try (negatives.map(\.0) + [nullOptional.replacingOccurrences(of: #","limit":null"#, with: "")]).joined(separator: "\n").write(to: instances, atomically: true, encoding: .utf8)

            // Act
            let faults = negatives.map { negative -> SchemaFault? in
                do {
                    _ = try SampleInput.shape.decode(try JSONDocument.parse(Array(negative.0.utf8)).root)
                    return nil
                } catch let fault as SchemaFault {
                    return fault
                } catch {
                    return nil
                }
            }
            let absent = try SampleInput.shape.decode(try JSONDocument.parse(Array(nullOptional.utf8)).root)
            let python = try PythonOracle.run(Self.validator, arguments: [schemaFile.path(percentEncoded: false), instances.path(percentEncoded: false)])

            // Assert
            #expect(faults == negatives.map(\.1))
            #expect(faults.allSatisfy { !String(describing: $0).contains("1001") && !String(describing: $0).contains("waytoolong") })
            #expect(absent.limit == nil && absent.mode == .fast)
            #expect(python.status == 0, "\(python.standardError)")
            #expect(String(decoding: python.standardOutput, as: UTF8.self).split(separator: "\n") == Array(repeating: "invalid", count: negatives.count) + ["valid"])
        }

        /// Every derived schema passes the 2020-12 meta-schema (`Draft202012Validator.check_schema`) and the input rules:
        /// an object root, no combinators, snake_case keys of at most 64 characters, `additionalProperties: false`.
        @Test func derivedSchemasPassTheMetaschemaAndTheInputRules() throws {
            // Arrange
            let schemas = [SampleInput.schema.value, SampleRow.schema.value]
            let scratch = try TestScratch.newFolder(named: "schemas")
            let file = scratch.appending(path: "schemas.jsonl")
            try schemas.map { String(decoding: $0.encoded(), as: UTF8.self) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)

            // Act
            let python = try PythonOracle.run(Self.metaschemaCheck, arguments: [file.path(percentEncoded: false)])
            let rules = schemas.map(Self.followsInputRules)

            // Assert
            #expect(python.status == 0, "\(python.standardError)")
            #expect(String(decoding: python.standardOutput, as: UTF8.self) == "ok\nok\n")
            #expect(rules == [true, true])
        }

        /// A pointer of member names.
        private static func path(_ names: FieldName...) -> JSONPointer {
            JSONPointer(components: names.map { .member($0) })
        }

        /// Whether a schema follows the input rules of 5.2, recursively.
        private static func followsInputRules(_ schema: JSONValue) -> Bool {
            guard case .object(let object) = schema else {
                return true
            }
            if object["anyOf"] != nil || object["oneOf"] != nil || object["allOf"] != nil || object["$ref"] != nil || object["$schema"] != nil {
                return false
            }
            if object["type"] == "object" {
                guard object["additionalProperties"] == .bool(false) else {
                    return false
                }
                if case .object(let properties) = object["properties"] ?? .object([:]) {
                    for member in properties.members {
                        guard FieldName.isValid(member.key.rawValue), followsInputRules(member.value) else {
                            return false
                        }
                    }
                }
            }
            if let items = object["items"] {
                return followsInputRules(items)
            }
            return true
        }

        /// Validates each instance line against a schema and prints valid or invalid.
        private static let validator = """
            import json, sys
            from jsonschema import Draft202012Validator
            schema = json.load(open(sys.argv[1]))
            validator = Draft202012Validator(schema)
            for line in open(sys.argv[2]):
                print("valid" if validator.is_valid(json.loads(line)) else "invalid")
            """

        /// Checks each schema line against the 2020-12 meta-schema.
        private static let metaschemaCheck = """
            import json, sys
            from jsonschema import Draft202012Validator
            for line in open(sys.argv[1]):
                Draft202012Validator.check_schema(json.loads(line))
                print("ok")
            """
    }
}
