"""HTTP range serving for the fault proxy: the ``serve_ranges`` fault (ES 1.13.3; the resume oracle of ES 4.2).

tuwunel serves no ranges (ES E11), so the proxy answers ``Range`` requests itself from the complete body it
fetched upstream: a satisfiable ``bytes=start-`` or ``bytes=start-end`` request gets 206 with
``Content-Range``, one past the end gets 416, and an ``If-Range`` that no longer matches the representation's
validator gets the whole body with 200, as RFC 9110 section 13.1.5 requires of a server. Every 200 the rule
applies to carries ``Accept-Ranges: bytes`` and the validators the rule asks for. The request is forwarded
without its ``Range`` and ``If-Range`` headers, so the upstream always answers with the whole body.

Fault parameters (all optional):
    validator        "etag" (default), "last_modified", "both" or "none": the validators answers carry
    etag             the entity tag to send instead of the one derived from the body; a later rule with
                     another value stands for a representation that changed between two requests
    last_modified    the ``Last-Modified`` value to send instead of the fixed default
    misreport_start  a 206 claims this first byte in ``Content-Range`` while it serves the requested bytes, so
                     a client that does not check ``Content-Range`` would splice the wrong bytes
"""

import hashlib

VALIDATORS = ("etag", "last_modified", "both", "none")
DEFAULT_LAST_MODIFIED = "Wed, 21 Oct 2015 07:28:00 GMT"
REPLACED_HEADERS = {"etag", "last-modified", "accept-ranges", "content-range"}


def serve(fault, request_headers, status, headers, payload):
    """The answer to a request with ``request_headers`` whose upstream answer was ``status``, ``headers`` and
    ``payload``: (status, headers, payload). Only a 200 upstream answer is served by range."""
    if status != 200:
        return status, headers, payload
    answer = {name: value for name, value in headers.items() if name.lower() not in REPLACED_HEADERS}
    answer["Accept-Ranges"] = "bytes"
    validator = fault.get("validator", "etag")
    if validator in ("etag", "both"):
        answer["ETag"] = fault.get("etag") or '"' + hashlib.sha256(payload).hexdigest()[:32] + '"'
    if validator in ("last_modified", "both"):
        answer["Last-Modified"] = fault.get("last_modified", DEFAULT_LAST_MODIFIED)
    requested = _parse_range(request_headers.get("Range"), len(payload))
    if requested is None:
        return 200, answer, payload
    if_range = request_headers.get("If-Range")
    if if_range is not None and not _if_range_holds(if_range, answer):
        return 200, answer, payload
    start, last = requested
    size = len(payload)
    if start >= size:
        answer["Content-Range"] = f"bytes */{size}"
        return 416, answer, b""
    claimed = fault.get("misreport_start", start)
    answer["Content-Range"] = f"bytes {claimed}-{claimed + last - start}/{size}"
    return 206, answer, payload[start : last + 1]


def _parse_range(value, size):
    """(first byte, last byte) of a single ``bytes=`` range, or ``None`` when absent or not one range (the
    request is then answered with the whole body, as a server that ignores the header would)."""
    if value is None or not value.startswith("bytes=") or "," in value:
        return None
    first, _, last = value[len("bytes=") :].strip().partition("-")
    try:
        if first == "":
            length = int(last)
            return (max(size - length, 0), size - 1) if length > 0 else None
        start = int(first)
        end = size - 1 if last == "" else min(int(last), size - 1)
        if start < 0 or (last != "" and int(last) < start):
            return None
    except ValueError:
        return None
    return start, max(end, start)


def _if_range_holds(value, answer):
    """Whether ``If-Range`` names the representation being served: a strong entity tag equal to ``ETag``, or a
    date equal to ``Last-Modified``. A weak tag never holds (RFC 9110 section 13.1.5)."""
    value = value.strip()
    if value.startswith('"'):
        return answer.get("ETag") == value
    if value.startswith("W/"):
        return False
    return answer.get("Last-Modified") == value
