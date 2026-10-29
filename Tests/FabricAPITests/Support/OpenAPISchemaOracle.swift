import FabricJSON
import Foundation

/// One JSON value to put in front of the schema an OpenAPI operation gives its request or response.
struct OpenAPICase {
    /// The spec `operationId`.
    let operationId: String
    /// `request` or `response`.
    let kind: String
    /// The status of a response, `nil` for a request.
    let status: Int?
    /// The value to check.
    let value: JSONValue
}

/// The Python `jsonschema` counterpart's answer for one value.
struct OpenAPIVerdict {
    /// Whether the schema accepted the value.
    let accepted: Bool
    /// The schema's first complaints.
    let errors: [String]
}

/// Validates JSON against the schemas of the specification's own OpenAPI files, with the Python
/// `jsonschema` library resolving every `$ref` across the files.
enum OpenAPISchemaOracle {
    /// The verdict of every case, in order.
    static func verdicts(for cases: [OpenAPICase]) throws -> [OpenAPIVerdict] {
        let input: JSONValue = .array(
            cases.map { entry in
                [
                    "operationId": .string(entry.operationId), "kind": .string(entry.kind),
                    "status": entry.status.map { .number(JSONNumber($0)) } ?? .null, "value": entry.value,
                ] as JSONValue
            })
        let output = try SpecFixtures.runPython(
            script, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)], input: Data(input.encoded()))
        guard output.status == 0 else {
            throw FixtureError.generatorFailed(output.standardError)
        }
        let answers = try JSONDocument.parse(output.standardOutput).root.elements()
        guard answers.count == cases.count else {
            throw FixtureError.malformed("expected \(cases.count) verdicts, got \(answers.count)")
        }
        return try answers.map { answer in
            OpenAPIVerdict(accepted: try answer.decode(Bool.self, at: "valid"), errors: try answer.decode([String].self, at: "errors"))
        }
    }

    /// Finds each operation in its file (Client-Server operations by their `operationId`, Identity Service API ones
    /// by `identity.<operationId>`, as `OperationID` names them), takes the schema of its JSON request body or of the JSON body of
    /// its status, and validates the value against a `$ref` to it, so relative references resolve against
    /// the file that holds the schema.
    private static let script = """
        import glob, json, os, sys, urllib.parse, yaml
        from jsonschema import Draft202012Validator
        from referencing import Registry, Resource
        from referencing.jsonschema import DRAFT202012

        spec = sys.argv[1]
        apis = [(os.path.join(spec, 'data/api/client-server'), ''), (os.path.join(spec, 'data/api/identity'), 'identity.')]

        def retrieve(uri):
            with open(uri[len('file://'):]) as handle:
                return Resource.from_contents(yaml.safe_load(handle), default_specification=DRAFT202012)

        registry = Registry(retrieve=retrieve)
        locations = {}
        documents = {}
        for api, prefix in apis:
            for path in sorted(glob.glob(os.path.join(api, '*.yaml'))):
                with open(path) as handle:
                    document = yaml.safe_load(handle)
                documents[path] = document
                for key, item in (document.get('paths') or {}).items():
                    for method, operation in item.items():
                        if method in ('get', 'put', 'post', 'delete'):
                            locations[prefix + operation['operationId']] = (path, key, method, operation)

        def pointer(*parts):
            return '/' + '/'.join(urllib.parse.quote(str(p).replace('~', '~0').replace('/', '~1'), safe='') for p in parts)

        def schema_ref(operation_id, kind, status):
            path, key, method, operation = locations[operation_id]
            document = documents[path]
            if kind == 'request':
                body = operation['requestBody']
                base = ['paths', key, method, 'requestBody']
                if '$ref' in body:
                    name = body['$ref'].split('/')[-1]
                    body = document['components']['requestBodies'][name]
                    base = ['components', 'requestBodies', name]
                return 'file://' + path + '#' + pointer(*base, 'content', 'application/json', 'schema')
            response = operation['responses'][str(status)]
            base = ['paths', key, method, 'responses', str(status)]
            if '$ref' in response:
                name = response['$ref'].split('/')[-1]
                base = ['components', 'responses', name]
            return 'file://' + path + '#' + pointer(*base, 'content', 'application/json', 'schema')

        cases = json.load(sys.stdin)
        answers = []
        for case in cases:
            ref = schema_ref(case['operationId'], case['kind'], case['status'])
            validator = Draft202012Validator({'$ref': ref}, registry=registry)
            errors = sorted(error.message[:200] + ' at ' + '/'.join(str(p) for p in error.absolute_path)
                            for error in validator.iter_errors(case['value']))
            answers.append({'valid': not errors, 'errors': errors[:5]})
        json.dump(answers, sys.stdout)
        """
}
