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

/// The verdicts of two lists of cases judged in one call.
struct OpenAPIVerdictPair {
    /// The verdicts of the first list, in its order.
    let first: [OpenAPIVerdict]
    /// The verdicts of the second list, in its order.
    let second: [OpenAPIVerdict]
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
///
/// Each call starts one Python process, so a test hands every value it needs judged to a single call. The script
/// parses YAML with libyaml (`yaml.CSafeLoader`), parses each referenced file once per process (a cached
/// `retrieve`) and builds one validator per schema, so the cost of a call is the parse of the spec files plus the
/// validation, never a parse per case.
enum OpenAPISchemaOracle {
    /// The verdict of every case, in order, from one Python process.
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

    /// The verdicts of two lists judged in one process: `first`'s verdicts, then `second`'s, each in its own order.
    static func verdicts(for first: [OpenAPICase], and second: [OpenAPICase]) throws -> OpenAPIVerdictPair {
        let all = try verdicts(for: first + second)
        return OpenAPIVerdictPair(first: Array(all.prefix(first.count)), second: Array(all.dropFirst(first.count)))
    }

    /// Finds each operation in its file (Client-Server operations by their `operationId`, Identity Service API ones
    /// by `identity.<operationId>`, as `OperationID` names them), takes the schema of its JSON request body or of the JSON body of
    /// its status, and validates the value against a `$ref` to it, so relative references resolve against
    /// the file that holds the schema.
    private static let script = """
        import functools, glob, json, os, sys, urllib.parse, yaml
        from jsonschema import Draft202012Validator
        from referencing import Registry, Resource
        from referencing.jsonschema import DRAFT202012

        spec = sys.argv[1]
        apis = [(os.path.join(spec, 'data/api/client-server'), ''), (os.path.join(spec, 'data/api/identity'), 'identity.')]

        @functools.lru_cache(maxsize=None)
        def load(path):
            with open(path) as handle:
                return yaml.load(handle, Loader=yaml.CSafeLoader)

        @functools.lru_cache(maxsize=None)
        def retrieve(uri):
            return Resource.from_contents(load(uri[len('file://'):]), default_specification=DRAFT202012)

        registry = Registry(retrieve=retrieve)
        locations = {}
        documents = {}
        for api, prefix in apis:
            for path in sorted(glob.glob(os.path.join(api, '*.yaml'))):
                document = load(path)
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

        @functools.lru_cache(maxsize=None)
        def validator(ref):
            return Draft202012Validator({'$ref': ref}, registry=registry)

        cases = json.load(sys.stdin)
        answers = []
        for case in cases:
            ref = schema_ref(case['operationId'], case['kind'], case['status'])
            errors = sorted(error.message[:200] + ' at ' + '/'.join(str(p) for p in error.absolute_path)
                            for error in validator(ref).iter_errors(case['value']))
            answers.append({'valid': not errors, 'errors': errors[:5]})
        json.dump(answers, sys.stdout)
        """
}
