"""Checks a response document against the Matrix spec's schema for its operation.

Reads one JSON request on stdin and writes one JSON answer on stdout:

    {"method": "GET", "path": "/_matrix/client/v3/sync", "document": {...}}
    -> {"described": true, "valid": true, "errors": [], "omissible": ["rooms/join/!r:x/timeline/events/0/unsigned/age"]}

``valid`` is the verdict of ``jsonschema`` (Draft 2020-12, references resolved across the spec files) and
is independent of the proxy. ``omissible`` lists the present optional fields the ``spec-minimum`` profile
would remove, so a test can show that a baseline response has them and a profiled one has none.

Usage: check_spec.py --spec-dir DIR
"""

import argparse
import json
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

import yaml
from jsonschema import Draft202012Validator
from referencing import Registry, Resource
from referencing.jsonschema import DRAFT202012

from spec_minimum import omissible
from spec_schema import SpecIndex, flatten, property_node


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--spec-dir", required=True)
    arguments = parser.parse_args()
    request = json.load(sys.stdin)
    index = SpecIndex(arguments.spec_dir)
    operation = index.find(request["method"], request["path"])
    if operation is None or operation.response_schema("200") is None:
        json.dump({"described": False, "valid": False, "errors": ["operation not in the spec"], "omissible": []}, sys.stdout)
        return
    validator = Draft202012Validator(
        {"$ref": f"{operation.file.as_uri()}{operation.schema_pointer('200')}"}, registry=_registry()
    )
    errors = sorted(validator.iter_errors(request["document"]), key=lambda error: list(map(str, error.path)))
    found = []
    _collect(index, request["document"], operation.response_schema("200"), "", found)
    json.dump(
        {
            "described": True,
            "valid": not errors,
            "errors": [f"{'/'.join(map(str, error.path))}: {error.message}"[:300] for error in errors[:10]],
            "omissible": found,
        },
        sys.stdout,
    )


def _registry():
    def retrieve(uri):
        path = Path(unquote(urlparse(uri).path))
        with open(path, encoding="utf-8") as handle:
            return Resource.from_contents(yaml.load(handle, Loader=yaml.CSafeLoader), default_specification=DRAFT202012)

    return Registry(retrieve=retrieve)


def _collect(index, value, node, path, found, depth=0):
    if depth > 40:
        return
    shape = flatten(index, node)
    if isinstance(value, dict) and (shape.properties or shape.pattern_properties or shape.additional):
        for key, child in value.items():
            child_node = property_node(shape, key)
            if child_node is None:
                continue
            location = f"{path}/{key}" if path else key
            if key in shape.properties and omissible(key, child, key in shape.required):
                found.append(location)
            _collect(index, child, child_node, location, found, depth + 1)
    elif isinstance(value, list) and shape.items is not None:
        for position, item in enumerate(value):
            _collect(index, item, shape.items, f"{path}/{position}", found, depth + 1)


if __name__ == "__main__":
    main()
