import FabricJSON
import Foundation

/// One example event of `data/event-schemas/examples`, with its `$ref` chain resolved the way the
/// specification's site builds it, and the schema file that describes it.
struct SpecExample: Sendable {
    /// The example's file name, with `#<index>` for an element of an example list.
    let name: String
    /// The schema file under `data/event-schemas/schema` the specification pairs it with.
    let schema: String
    /// The resolved event.
    let event: JSONValue

    /// The event's `type`.
    var type: String {
        guard case .object(let object) = event, case .string(let type)? = object["type"] else {
            return ""
        }
        return type
    }

    /// The event's `content` object.
    var content: JSONValue {
        guard case .object(let object) = event, let content = object["content"] else {
            return .null
        }
        return content
    }

    /// The event with `content` replaced.
    func replacingContent(with content: JSONValue) -> JSONValue {
        guard case .object(var object) = event else {
            return event
        }
        object["content"] = content
        return .object(object)
    }

    /// Every example of the specification checkout.
    static func all() throws -> [SpecExample] {
        let output = try Support.runPython(resolver, arguments: [Support.specDirectory().path(percentEncoded: false)])
        guard output.status == 0 else {
            throw SupportError.unreadableOutput(output.standardError)
        }
        let root = try JSONDocument.parse(output.standardOutput).root
        return try root.elements().map { entry in
            SpecExample(
                name: try entry.decode(String.self, at: "name"),
                schema: try entry.decode(String.self, at: "schema"),
                event: try entry.member("event").value())
        }
    }

    /// Resolves `$ref` objects recursively (the referenced file's members, overridden by the referring
    /// object's own) and pairs every example with its schema file.
    private static let resolver = """
        import json, os, sys, yaml

        spec = sys.argv[1]
        examples = os.path.join(spec, 'data/event-schemas/examples')
        schemas = os.path.join(spec, 'data/event-schemas/schema')

        def load(path):
            with open(path) as handle:
                return yaml.safe_load(handle)

        def resolve(node, folder):
            if isinstance(node, list):
                return [resolve(item, folder) for item in node]
            if not isinstance(node, dict):
                return node
            if '$ref' not in node:
                return {key: resolve(value, folder) for key, value in node.items()}
            target = os.path.normpath(os.path.join(folder, node['$ref']))
            referenced = resolve(load(target), os.path.dirname(target))
            if not isinstance(referenced, dict):
                return referenced
            merged = dict(referenced)
            for key, value in node.items():
                if key != '$ref':
                    merged[key] = resolve(value, folder)
            return merged

        def schema_for(stem):
            for candidate in (stem, stem.split('$')[0]):
                if os.path.exists(os.path.join(schemas, candidate + '.yaml')):
                    return candidate + '.yaml'
            raise SystemExit('no schema for ' + stem)

        result = []
        for name in sorted(os.listdir(examples)):
            path = os.path.join(examples, name)
            if os.path.isdir(path):
                continue
            stem, extension = os.path.splitext(name)
            event = resolve(load(path), examples)
            if isinstance(event, list):
                for index, element in enumerate(event):
                    result.append({'name': '%s#%d' % (name, index), 'schema': 'core-event-schema/stripped_state.yaml', 'event': element})
            else:
                result.append({'name': name, 'schema': schema_for(stem), 'event': event})
        json.dump(result, sys.stdout)
        """
}
