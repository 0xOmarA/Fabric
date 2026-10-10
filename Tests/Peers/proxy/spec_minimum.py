"""The ``spec-minimum`` profile (C46): a response with every optional field a server may omit, omitted.

A homeserver is free to leave out an optional field of the spec. Fabric was developed against a server
that fills most of them, so the profile plays the laziest legal server: it walks a response next to the
spec's schema for the operation and removes an optional property when its absence says nothing the
presence did not already say, that is

* the value carries no information (``null``, ``[]``, ``{}``, ``false``, ``0``), or
* the property is bookkeeping a server may skip (``unsigned.age``, ``transaction_id``, ``prev_content``,
  bundled aggregations), or
* it is ``device_one_time_keys_count``, whose zero counts a server may leave out (and the whole map when every
  count is zero); a non-zero count is required, and ``device_unused_fallback_key_types`` is always required.

Properties that name a continuation (``prev_batch``, ``next_batch``, ``end``) are kept while a
continuation exists: dropping one makes history unreachable instead of testing optionality. ``end`` of
``/messages`` is omitted when the chunk is empty, the way a server answers at the room start. Fields the
schema does not describe (event ``content``, extension fields) are never touched, and neither are the entries
of a map (``additionalProperties`` or ``patternProperties``): a key there is data, not an optional field, so
``failures: {"dead.test": {}}`` or a user listed with no devices keeps meaning what the server said (PLAN
W13.1's fault-matrix sweep found the profile turning an unreachable server into a server that answered).
"""

from spec_schema import flatten, property_node

BOOKKEEPING = frozenset(
    {
        "age",
        "transaction_id",
        "prev_content",
        "prev_sender",
        "replaces_state",
        "redacted_because",
        "m.relations",
    }
)

# Counts the spec lets a server omit only where they are zero (end-to-end encryption module, sync extensions).
ZERO_OMISSIBLE_COUNTS = frozenset({"device_one_time_keys_count"})

CONTINUATIONS = frozenset({"prev_batch", "next_batch", "end", "start", "next_token", "next_link"})


def prune(index, operation, document):
    """The document with its omissible optional fields removed."""
    node = operation.response_schema("200")
    if node is None:
        return document
    pruned = _prune(index, document, node)
    if operation.template.endswith("/messages") and isinstance(pruned, dict):
        if pruned.get("chunk") == [] or "chunk" not in pruned:
            pruned.pop("end", None)
    return pruned


def omissible(key, value, required):
    """Whether an optional property may be left out."""
    if required:
        return False
    if key in BOOKKEEPING:
        return True
    if key in CONTINUATIONS:
        return False
    return value is None or value is False or value == 0 or value == [] or value == {}


def _prune(index, value, node, depth=0):
    if depth > 40:
        return value
    shape = flatten(index, node)
    if isinstance(value, dict) and (shape.properties or shape.pattern_properties or shape.additional):
        if shape.has_composition and not shape.properties:
            return value
        result = {}
        for key, child in value.items():
            child_node = property_node(shape, key)
            if child_node is None:
                result[key] = child
                continue
            pruned = _prune(index, child, child_node, depth + 1)
            if key in ZERO_OMISSIBLE_COUNTS and isinstance(pruned, dict):
                pruned = {name: count for name, count in pruned.items() if count != 0}
            if key in shape.properties and omissible(key, pruned, key in shape.required):
                continue
            result[key] = pruned
        return result
    if isinstance(value, list) and shape.items is not None:
        return [_prune(index, item, shape.items, depth + 1) for item in value]
    return value
