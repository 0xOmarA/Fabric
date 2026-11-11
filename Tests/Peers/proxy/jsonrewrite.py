"""Rewrite rules over JSON documents.

A path is a ``/`` separated list of keys (keys of Matrix JSON contain dots, so the dot cannot separate).
``*`` matches every value of an object or every item of an array. Rules are plain dictionaries so they
travel over the JSON-line control protocol:

    {"op": "delete", "path": "rooms/join/*/timeline/events/*/unsigned/age"}
    {"op": "set", "path": "rooms/join/*/timeline/limited", "value": true}
    {"op": "add", "path": "rooms/join/*/timeline/events/*/origin_server_ts", "amount": 5000}
    {"op": "flip", "path": "rooms/join/*/timeline/limited"}
    {"op": "append", "path": "rooms/join/*/timeline/events", "values": [{...}]}
    {"op": "append", "path": "rooms/join/!r:x/state/events", "values": [{...}], "create": true}
    {"op": "insert", "path": "rooms/invite/!r:x", "value": {...}}
    {"op": "move_key", "path": "rooms/join/*", "to": "rooms/leave"}
    {"op": "copy_key", "path": "rooms/join/*", "to": "rooms/invite", "value": {...}}
    {"op": "strip_empty"}
    {"op": "keys_first", "keys": ["rooms"]}

An ``append`` with ``"create": true`` (a path without ``*`` only) creates the array and the object holding it when
they are missing, and only those two: the object above them must exist, so a room the response does not carry is never
made up. A server may leave an empty array or object out (the sweep's ``spec-minimum`` profile does), and a test that
inflates a section must find it whether or not the server sent it.

An ``insert`` (a path without ``*`` only) sets the value at its path, creating every object on the way that the
response left out: the one rule that makes up what the server never sent, such as an invitation to a room the server
does not know (a hostile server's room ID, AA-G17). A value on the way that is not an object stops it.

``keys_first`` works on the document itself (it has no path): the named top-level keys move to the front in the
given order and the others keep theirs, so a reader that streams the body meets ``rooms`` before ``to_device``
and ``account_data`` (BB-A22). The proxy writes keys in the order the document holds them.
"""

import copy


class RewriteError(ValueError):
    """A rule that cannot be applied."""


def apply_rules(document, rules):
    for rule in rules:
        document = apply_rule(document, rule)
    return document


def apply_rule(document, rule):
    operation = rule.get("op")
    if operation == "strip_empty":
        return strip_empty(document)
    if operation == "keys_first":
        return keys_first(document, rule.get("keys", []))
    path = rule.get("path")
    if not isinstance(path, str):
        raise RewriteError(f"rule {rule!r} has no path")
    if operation == "insert":
        _insert(document, path, rule.get("value"))
        return document
    targets = list(resolve(document, path))
    if operation == "append" and rule.get("create") and not targets:
        targets = _create(document, path)
    if operation == "delete":
        for parent, key in targets:
            _delete(parent, key)
    elif operation == "set":
        for parent, key in targets:
            parent[key] = copy.deepcopy(rule.get("value"))
    elif operation == "add":
        amount = rule.get("amount", 0)
        for parent, key in targets:
            value = parent[key]
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                parent[key] = value + amount
    elif operation == "flip":
        for parent, key in targets:
            if isinstance(parent[key], bool):
                parent[key] = not parent[key]
    elif operation == "append":
        for parent, key in targets:
            if isinstance(parent[key], list):
                parent[key].extend(copy.deepcopy(rule.get("values", [])))
    elif operation in ("move_key", "copy_key"):
        destinations = [parent[key] for parent, key in resolve(document, rule.get("to", ""))]
        for parent, key in targets:
            if not isinstance(parent, dict):
                continue
            payload = copy.deepcopy(rule["value"]) if "value" in rule else copy.deepcopy(parent[key])
            for destination in destinations:
                if isinstance(destination, dict):
                    destination[key] = payload
            if operation == "move_key":
                del parent[key]
    else:
        raise RewriteError(f"unknown operation {operation!r}")
    return document


def _create(document, path):
    """Creates the final array of a path without wildcards and the object holding it when missing; returns its one
    target, or none when anything above them is missing or a value on the way is not an object."""
    segments = [segment for segment in path.split("/") if segment != ""]
    if not segments or "*" in segments:
        raise RewriteError(f"append with create needs a path without wildcards, not {path!r}")
    node = document
    for index, segment in enumerate(segments[:-1]):
        if not isinstance(node, dict):
            return []
        if segment not in node:
            if index < len(segments) - 2:
                return []
            node[segment] = {}
        node = node[segment]
    if not isinstance(node, dict):
        return []
    node.setdefault(segments[-1], [])
    return [(node, segments[-1])]


def _insert(document, path, value):
    """Sets ``value`` at a path without wildcards, creating each missing object on the way; does nothing when a value
    on the way is not an object."""
    segments = [segment for segment in path.split("/") if segment != ""]
    if not segments or "*" in segments:
        raise RewriteError(f"insert needs a path without wildcards, not {path!r}")
    node = document
    for segment in segments[:-1]:
        if not isinstance(node, dict):
            return
        node = node.setdefault(segment, {})
    if isinstance(node, dict):
        node[segments[-1]] = copy.deepcopy(value)


def resolve(document, path):
    """Yields ``(parent, key)`` for every value the path reaches."""
    segments = [segment for segment in path.split("/") if segment != ""]
    if not segments:
        return
    yield from _walk(document, segments)


def _walk(node, segments):
    head, rest = segments[0], segments[1:]
    if isinstance(node, dict):
        keys = list(node.keys()) if head == "*" else ([head] if head in node else [])
    elif isinstance(node, list):
        keys = list(range(len(node))) if head == "*" else []
    else:
        return
    for key in keys:
        if rest:
            yield from _walk(node[key], rest)
        else:
            yield node, key


def _delete(parent, key):
    if isinstance(parent, dict):
        parent.pop(key, None)
    elif isinstance(parent, list) and 0 <= key < len(parent):
        parent[key] = None


def keys_first(document, keys):
    """The document with ``keys`` (those it holds) first, in that order, then its other keys in their order."""
    if not isinstance(document, dict):
        return document
    ordered = {key: document[key] for key in keys if key in document}
    ordered.update((key, value) for key, value in document.items() if key not in ordered)
    return ordered


def strip_empty(node):
    """Removes empty arrays from objects, at every depth."""
    if isinstance(node, dict):
        return {
            key: strip_empty(value)
            for key, value in node.items()
            if not (isinstance(value, list) and len(value) == 0)
        }
    if isinstance(node, list):
        return [strip_empty(item) for item in node]
    return node
