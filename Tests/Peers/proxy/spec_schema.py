"""Response schemas of the Matrix client-server API, read from the spec's OpenAPI YAML.

The spec checkout lives at ``.tools/matrix-spec`` (``data/api/client-server/*.yaml``). Two consumers:

* the ``spec-minimum`` profile walks a schema next to a response to decide which optional fields a
  server could have omitted (``spec_minimum.py``);
* the tests validate responses against the very same schema with ``jsonschema`` (``check_spec.py``),
  which is the independent oracle: a response the profile produced must still be a valid response.

References (``$ref: definitions/x.yaml``) resolve relative to the file that contains them.
"""

import re
from pathlib import Path

import yaml


class SpecError(Exception):
    """The spec checkout is missing or does not describe the requested operation."""


class SpecIndex:
    """Every client-server operation of the checkout, matched by method and request path."""

    def __init__(self, spec_dir):
        self.api_dir = Path(spec_dir) / "api" / "client-server"
        if not self.api_dir.is_dir():
            raise SpecError(f"no client-server spec under {self.api_dir}")
        self._documents = {}
        self._operations = None

    def document(self, path):
        path = Path(path).resolve()
        if path not in self._documents:
            with open(path, encoding="utf-8") as handle:
                self._documents[path] = yaml.load(handle, Loader=yaml.CSafeLoader)
        return self._documents[path]

    def operations(self):
        if self._operations is None:
            self._operations = list(self._load_operations())
        return self._operations

    def _load_operations(self):
        for file in sorted(self.api_dir.glob("*.yaml")):
            document = self.document(file)
            if not isinstance(document, dict) or "paths" not in document:
                continue
            base = _base_path(document)
            for template, methods in document["paths"].items():
                for method, operation in methods.items():
                    if method not in ("get", "post", "put", "delete"):
                        continue
                    yield Operation(
                        file=file,
                        method=method.upper(),
                        template=base + template,
                        pointer=f"#/paths/{_escape(template)}/{method}",
                        operation=operation,
                    )

    def find(self, method, request_path):
        """The operation answering ``method request_path``, if the spec describes one."""
        normalised = re.sub(r"^/_matrix/client/(r0|v1|v2)/", "/_matrix/client/v3/", request_path)
        for operation in self.operations():
            if operation.method == method.upper() and operation.matches(normalised):
                return operation
        return None

    def resolve(self, reference, base_file):
        """Follows a ``$ref``; returns the target node and the file it lives in."""
        target, _, fragment = reference.partition("#")
        file = (Path(base_file).parent / target).resolve() if target else Path(base_file).resolve()
        node = self.document(file)
        for part in [p for p in fragment.split("/") if p]:
            node = node[part.replace("~1", "/").replace("~0", "~")]
        return node, file


class Operation:
    """One method and path template of the spec."""

    def __init__(self, file, method, template, pointer, operation):
        self.file = file
        self.method = method
        self.template = template
        self.pointer = pointer
        self.operation = operation
        self._pattern = re.compile("^" + re.sub(r"\\\{[^}]+\\\}", "[^/]+", re.escape(template)) + "$")

    def matches(self, request_path):
        return self._pattern.match(request_path) is not None

    def response_schema(self, status="200"):
        """The JSON schema node of a response and the file it lives in; ``None`` without one."""
        response = self.operation.get("responses", {}).get(str(status))
        if response is None:
            return None
        schema = response.get("content", {}).get("application/json", {}).get("schema")
        return None if schema is None else Node(schema, self.file)

    def schema_pointer(self, status="200"):
        return f"{self.pointer}/responses/{status}/content/application~1json/schema"


class Node:
    """A schema node together with the file whose relative references it uses."""

    def __init__(self, schema, file):
        self.schema = schema
        self.file = file


def flatten(index, node, depth=0):
    """Resolves references and merges ``allOf`` into one ``Shape``."""
    shape = Shape()
    _merge(index, node, shape, depth)
    return shape


class Shape:
    """The merged object, array and scalar facets of a schema node."""

    def __init__(self):
        self.properties = {}
        self.required = set()
        self.pattern_properties = []
        self.additional = None
        self.items = None
        self.has_composition = False


def _merge(index, node, shape, depth):
    if depth > 32 or not isinstance(node.schema, dict):
        return
    schema = node.schema
    if "$ref" in schema:
        target, file = index.resolve(schema["$ref"], node.file)
        _merge(index, Node(target, file), shape, depth + 1)
    for part in schema.get("allOf", []):
        _merge(index, Node(part, node.file), shape, depth + 1)
    if "oneOf" in schema or "anyOf" in schema:
        shape.has_composition = True
    for key, value in schema.get("properties", {}).items():
        shape.properties[key] = Node(value, node.file)
    shape.required.update(schema.get("required", []))
    for pattern, value in schema.get("patternProperties", {}).items():
        shape.pattern_properties.append((re.compile(pattern), Node(value, node.file)))
    additional = schema.get("additionalProperties")
    if isinstance(additional, dict):
        shape.additional = Node(additional, node.file)
    if "items" in schema and isinstance(schema["items"], dict):
        shape.items = Node(schema["items"], node.file)


def property_node(shape, key):
    """The schema of the value under ``key``, from properties, patterns or additionalProperties."""
    if key in shape.properties:
        return shape.properties[key]
    for pattern, node in shape.pattern_properties:
        if pattern.search(key):
            return node
    return shape.additional


def _base_path(document):
    servers = document.get("servers", [])
    if servers:
        return servers[0].get("variables", {}).get("basePath", {}).get("default", "")
    return ""


def _escape(path):
    return path.replace("~", "~0").replace("/", "~1")
