import FabricJSON
import Foundation

/// One event to put in front of the specification's JSON schema.
struct SchemaCase: Sendable {
    /// What a schema is expected to say about the event.
    enum Expectation: String, Sendable {
        /// The schema accepts the event.
        case valid
        /// The schema refuses the event.
        case invalid
    }

    /// A label for failure messages.
    let name: String
    /// The schema file under `data/event-schemas/schema`.
    let schema: String
    /// The event to check.
    let event: JSONValue
    /// What the schema must say.
    let expectation: Expectation

    /// A case from an event and the expected verdict.
    init(name: String, schema: String, event: JSONValue, expectation: Expectation) {
        self.name = name
        self.schema = schema
        self.event = event
        self.expectation = expectation
    }

    /// A case that wraps built `content` in the members every room event (and state event, with
    /// `stateKey`) must have, to be accepted by `schema`.
    init(builder content: JSONValue, type: String, schema: String, stateKey: String? = nil) {
        var event = JSONObject(members: [
            JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "content", value: content),
            JSONObject.Member(key: "event_id", value: "$event:example.org"),
            JSONObject.Member(key: "sender", value: "@alice:example.org"),
            JSONObject.Member(key: "origin_server_ts", value: 1_432_735_824_653),
            JSONObject.Member(key: "room_id", value: "!room:example.org"),
        ])
        if let stateKey {
            event["state_key"] = .string(stateKey)
        }
        self.init(name: "built \(type) against \(schema)", schema: schema, event: .object(event), expectation: .valid)
    }
}

/// The Python `jsonschema` counterpart's answer for one case.
struct SchemaVerdict: Sendable {
    /// The case's label.
    let name: String
    /// What the case expected.
    let expectation: SchemaCase.Expectation
    /// Whether the schema accepted the event.
    let accepted: Bool
    /// The schema's complaints, when it refused.
    let errors: [String]

    /// Whether the schema said what the case expected.
    var agreesWithExpectation: Bool {
        accepted == (expectation == .valid)
    }
}

/// Runs events through the specification's own JSON schemas with the Python `jsonschema` library.
enum SchemaOracle {
    /// The verdict of every case, in order.
    static func verdicts(for cases: [SchemaCase]) throws -> [SchemaVerdict] {
        let scratch = try Support.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let input = scratch.appending(path: "cases.json")
        let document: JSONValue = .array(
            cases.map { ["schema": .string($0.schema), "event": $0.event] as JSONValue })
        try Data(document.encoded()).write(to: input)
        let output = try Support.runPython(
            script,
            arguments: [
                try Support.specDirectory().path(percentEncoded: false), input.path(percentEncoded: false),
            ])
        guard output.status == 0 else {
            throw SupportError.unreadableOutput(output.standardError)
        }
        let answers = try JSONDocument.parse(output.standardOutput).root.elements()
        guard answers.count == cases.count else {
            throw SupportError.unreadableOutput("expected \(cases.count) verdicts, got \(answers.count)")
        }
        return try zip(cases, answers).map { schemaCase, answer in
            SchemaVerdict(
                name: schemaCase.name, expectation: schemaCase.expectation,
                accepted: try answer.decode(Bool.self, at: "valid"),
                errors: try answer.decode([String].self, at: "errors"))
        }
    }

    /// Validates each event against its schema file with `$ref`s resolved relative to the files.
    private static let script = """
        import json, os, sys, yaml
        from jsonschema import Draft202012Validator
        from referencing import Registry, Resource
        from referencing.jsonschema import DRAFT202012

        spec, cases_path = sys.argv[1], sys.argv[2]
        base = os.path.join(spec, 'data/event-schemas/schema')

        def retrieve(uri):
            path = uri[len('file://'):]
            with open(path) as handle:
                return Resource.from_contents(yaml.safe_load(handle), default_specification=DRAFT202012)

        registry = Registry(retrieve=retrieve)
        with open(cases_path) as handle:
            cases = json.load(handle)
        answers = []
        for case in cases:
            uri = 'file://' + os.path.join(base, case['schema'])
            validator = Draft202012Validator({'$ref': uri}, registry=registry)
            errors = sorted(error.message[:200] + ' at ' + '/'.join(str(p) for p in error.absolute_path)
                            for error in validator.iter_errors(case['event']))
            answers.append({'valid': not errors, 'errors': errors[:5]})
        json.dump(answers, sys.stdout)
        """
}
