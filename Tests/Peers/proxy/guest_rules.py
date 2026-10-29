"""Guest rules of the fault proxy (EI 1.36, ES 1.13.3): ``guest_strict`` and the upgrade emulation.

``guest_strict`` is the proxy's own oracle of ``guest_access.md``. It is built from the spec copy, never from
Fabric's table: the module's "Client behaviour" links are resolved to operations through the OpenAPI files, each
entry keeps the version of its ``added-in`` marker, and the prose restrictions become parameters of the entry (the
profile field ``displayname``, the peeking ``/events`` with ``room_id``). A request carrying a token the proxy knows
as a guest's is forwarded only when it is an entry of the list a server advertising the versions of the last
``/versions`` answer (after the proxy's own rewrites) gives guests; any other one is answered 403
``M_GUEST_ACCESS_FORBIDDEN`` and counted as ``guest_forbidden``. Requests without a token pass. The proxy learns a
guest token from the answer of ``POST /register?kind=guest``, and forgets it when the emulated upgrade made its user
a full account.

The upgrade emulation turns tuwunel, which refuses an upgrade with ``M_USER_IN_USE`` (EI T7), into a server that
performs it: a ``POST /register`` carrying ``guest_access_token`` is answered by the proxy. The first request gets a
UIA challenge with one ``m.login.registration_token`` stage; the answer of that stage (with the server's registration
token) performs the upgrade as ``upgrade_answer`` says:

    in_place            the guest's user becomes a full user with the chosen password (tuwunel's Synapse-compatible
                        ``reset_password`` as the operator, EI T8); the answer names the same user and device and a
                        token for that device (``old_token`` decides which, below)
    another_device      the same, then a password ``/login`` without ``device_id``: the answer names a new device
    another_user        the request goes to tuwunel without ``guest_access_token`` and with another ``username``, so
                        tuwunel registers a separate user (its own UIA stages reach the client)
    still_guest         the answer names the same user and device and the guest's token, and nothing changed
    refused             a 4xx answer with ``errcode`` before any stage

``old_token`` says what becomes of the guest's token: ``kept`` (it answers as the full user's, as tuwunel keeps old
tokens, EI T8), ``revoked_at_answer`` (the answer carries a new token for the same device and the old one is
answered 401 ``M_UNKNOWN_TOKEN`` from the answer on) or ``revoked_before_answer`` (401 from the moment the stage
answer arrives, before the answer is written, so a client's own long poll meets the rejection while a ``hold`` rule
keeps the answer back).
"""

import json
import re
import secrets
from pathlib import Path

GUEST_FORBIDDEN = {"errcode": "M_GUEST_ACCESS_FORBIDDEN", "error": "Guest access is not allowed for this operation"}
UNKNOWN_TOKEN = {"errcode": "M_UNKNOWN_TOKEN", "error": "Unknown access token", "soft_logout": False}
REGISTER_PATH = re.compile(r"^/_matrix/client/(r0|v3)/register$")
VERSIONS_PATH = re.compile(r"^/_matrix/client/versions$")
LINK = re.compile(
    r"^\*\s*(?:\{\{%\s*added-in v=\"(?P<added>[0-9.]+)\"\s*%\}\}\s*)?\[(?P<method>GET|PUT|POST|DELETE)\s+(?P<shown>[^\]]+)\]"
    r"\(#(?P<anchor>[a-z0-9_]+)\)(?P<rest>.*)$"
)
UPGRADE_ANSWERS = ("in_place", "another_device", "another_user", "still_guest", "refused")
OLD_TOKEN_MODES = ("kept", "revoked_at_answer", "revoked_before_answer")


class GuestRuleError(ValueError):
    """A malformed guest command or a spec copy the module cannot be read from."""


def anchor_of(method, template):
    """The spec page's anchor of an operation: the method and the full path, lower case, without punctuation."""
    return method.lower() + "_" + re.sub(r"[^a-z0-9]", "", template.lower())


def version_tuple(text):
    return tuple(int(part) for part in text.split("."))


class GuestEntry:
    """One entry of the module's list: an operation of the OpenAPI files, the version that added it and the
    parameters the prose restricts."""

    def __init__(self, method, template, operation_id, since, restriction):
        self.method = method
        self.template = template
        self.operation_id = operation_id
        self.since = since
        self.restriction = restriction
        pattern = re.escape(template)
        for name, value in (restriction.get("path") or {}).items():
            pattern = pattern.replace(re.escape("{" + name + "}"), re.escape(value))
        # A state key may be empty, and then the endpoint's trailing slash is optional (room_state.yaml), so the last
        # segment of a state write matches nothing at all as well as any one segment.
        state_key = re.escape("/{stateKey}")
        if pattern.endswith(state_key):
            pattern = pattern[: -len(state_key)] + "(?:/[^/]*)?"
        self._pattern = re.compile("^" + re.sub(r"\\\{[^}]+\\\}", "[^/]+", pattern) + "$")

    def matches(self, method, path, query):
        if method != self.method:
            return False
        normalised = re.sub(r"^/_matrix/client/(r0|v3)/", "/_matrix/client/v3/", path)
        if self._pattern.match(normalised) is None:
            return False
        return all(name in query for name in self.restriction.get("query", []))

    def describe(self):
        return {
            "method": self.method,
            "template": self.template,
            "operation": self.operation_id,
            "since": self.since,
            "restriction": self.restriction,
        }


def load_guest_list(spec_dir):
    """The module's list, read from ``content/client-server-api/modules/guest_access.md`` of the spec checkout whose
    ``data`` folder is ``spec_dir`` and resolved through ``data/api/client-server/*.yaml``."""
    import yaml

    data = Path(spec_dir)
    module = data.parent / "content" / "client-server-api" / "modules" / "guest_access.md"
    if not module.is_file():
        raise GuestRuleError(f"no guest access module at {module}")
    operations = {}
    for file in sorted((data / "api" / "client-server").glob("*.yaml")):
        with open(file, encoding="utf-8") as handle:
            document = yaml.load(handle, Loader=yaml.CSafeLoader)
        if not isinstance(document, dict) or "paths" not in document:
            continue
        base = _base_path(document)
        for template, methods in document["paths"].items():
            for method, operation in methods.items():
                if method not in ("get", "put", "post", "delete"):
                    continue
                full = base + template.strip()
                operations.setdefault(anchor_of(method, full), []).append(
                    {"method": method.upper(), "template": full, "id": operation.get("operationId"), "file": file.name,
                     "deprecated": bool(operation.get("deprecated"))}
                )
    text = module.read_text(encoding="utf-8")
    behaviour = text.split("#### Client behaviour", 1)[1].split("####", 1)[0]
    entries = []
    for line in behaviour.splitlines():
        match = LINK.match(line.strip())
        if match is None:
            continue
        candidates = operations.get(match.group("anchor"), [])
        if not candidates:
            raise GuestRuleError(f"the link #{match.group('anchor')} names no operation of the OpenAPI files")
        rest = match.group("rest")
        if len(candidates) > 1:
            # Two operations share the path (`GET /events`): the prose names the one meant ("as used for room
            # previews" is the peeking operation, never the deprecated one).
            candidates = [candidate for candidate in candidates if not candidate["deprecated"]] or candidates
        operation = candidates[0]
        entries.append(
            GuestEntry(
                operation["method"], operation["template"], operation["id"], match.group("added"),
                _restriction(operation["template"], match.group("shown"), rest),
            )
        )
    return entries


def _restriction(template, shown, rest):
    """The parameters the module's text restricts: a path parameter the link text spells as a literal (only
    `displayname` of `{keyName}`), and the peeking `/events`, which a room preview calls with `room_id`."""
    restriction = {}
    template_parts = template.split("/")[-len(shown.strip().split("/")):]
    shown_parts = shown.strip().split("/")
    fixed = {}
    for template_part, shown_part in zip(template_parts, shown_parts):
        if template_part.startswith("{") and not shown_part.startswith("{"):
            fixed[template_part.strip("{}")] = shown_part
    if fixed:
        restriction["path"] = fixed
    if "room previews" in rest:
        restriction["query"] = ["room_id"]
    return restriction


def _base_path(document):
    servers = document.get("servers") or []
    if not servers:
        return ""
    variables = servers[0].get("variables", {})
    base = variables.get("basePath", {}).get("default", "")
    return base


class GuestRules:
    """The proxy's guest state: the strict rule, the known guest tokens and the upgrade emulation."""

    def __init__(self, spec_dir):
        self.spec_dir = spec_dir
        self._entries = None
        self.strict = False
        self.guest_tokens = set()
        self.revoked_tokens = set()
        self.forbidden = 0
        self.advertised = None
        self.upgrade = None

    @property
    def entries(self):
        if self._entries is None:
            if self.spec_dir is None:
                raise GuestRuleError("guest_strict needs --spec-dir")
            self._entries = load_guest_list(self.spec_dir)
        return self._entries

    def configure_strict(self, args):
        self.strict = bool(args.get("enabled", True))
        for token in args.get("tokens", []):
            self.guest_tokens.add(token)
        if self.strict:
            _ = self.entries
        return {"entries": len(self.entries) if self.strict else 0}

    def configure_upgrade(self, args):
        answer = args.get("answer", "in_place")
        if answer not in UPGRADE_ANSWERS:
            raise GuestRuleError(f"unknown upgrade answer {answer!r}; known: {', '.join(UPGRADE_ANSWERS)}")
        old_token = args.get("old_token", "kept")
        if old_token not in OLD_TOKEN_MODES:
            raise GuestRuleError(f"unknown old_token mode {old_token!r}; known: {', '.join(OLD_TOKEN_MODES)}")
        if answer == "refused" and "errcode" not in args:
            raise GuestRuleError("a refused upgrade needs errcode")
        if answer != "refused" and ("operator_token" not in args or "registration_token" not in args):
            raise GuestRuleError("an emulated upgrade needs operator_token and registration_token")
        self.upgrade = {
            "answer": answer,
            "old_token": old_token,
            "errcode": args.get("errcode"),
            "operator": args.get("operator_token"),
            "registration_token": args.get("registration_token"),
            "sessions": {},
        }
        return {}

    def clear_upgrade(self):
        self.upgrade = None
        return {}

    def snapshot(self):
        return {
            "guest_forbidden": self.forbidden,
            "guest_tokens": sorted(self.guest_tokens),
            "revoked_tokens": sorted(self.revoked_tokens),
            "list": [entry.describe() for entry in self.entries] if self.strict else [],
        }

    def rejection(self, context):
        """The answer the guest rules give instead of forwarding, or ``None``: a revoked token's 401, a guest
        token's request outside the list."""
        if context.token is not None and context.token in self.revoked_tokens:
            return 401, UNKNOWN_TOKEN
        if not self.strict or context.token is None or context.token not in self.guest_tokens:
            return None
        if self._listed(context):
            return None
        self.forbidden += 1
        return 403, GUEST_FORBIDDEN

    def _listed(self, context):
        newest = self._newest_advertised()
        for entry in self.entries:
            if not entry.matches(context.method, context.path, context.query):
                continue
            if entry.since is None or newest is None or version_tuple(entry.since) <= newest:
                return True
        return False

    def _newest_advertised(self):
        if self.advertised is None:
            return None
        versions = [version_tuple(text[1:]) for text in self.advertised if re.match(r"^v\d+\.\d+(\.\d+)?$", text)]
        return max(versions) if versions else None

    def observe(self, context, status, payload):
        """Learns from an answer the proxy hands the client: the versions a ``/versions`` answer advertises (after the
        proxy's rewrites) and the token a guest registration issued."""
        if context.method == "GET" and VERSIONS_PATH.match(context.path) and status == 200:
            try:
                self.advertised = json.loads(payload).get("versions", [])
            except ValueError:
                pass
        if (
            context.method == "POST" and REGISTER_PATH.match(context.path) and context.query.get("kind") == "guest"
            and status == 200
        ):
            try:
                token = json.loads(payload).get("access_token")
            except ValueError:
                token = None
            if token:
                self.guest_tokens.add(token)

    def is_upgrade(self, context, body):
        if self.upgrade is None or context.method != "POST" or REGISTER_PATH.match(context.path) is None:
            return False
        if context.query.get("kind", "user") != "user":
            return False
        request = _json(body)
        return isinstance(request, dict) and "guest_access_token" in request

    async def emulate(self, proxy, context, body):
        """The answer of one upgrade request, and the body to forward instead when tuwunel should answer itself
        (``another_user``): ``(status, document, forward_body)``."""
        upgrade = self.upgrade
        request = _json(body)
        guest_token = request.get("guest_access_token")
        if upgrade["answer"] == "refused":
            return 403 if upgrade["errcode"] != "M_USER_IN_USE" else 400, {"errcode": upgrade["errcode"], "error": "refused"}, None
        if upgrade["answer"] == "another_user":
            forwarded = dict(request)
            forwarded.pop("guest_access_token", None)
            forwarded["username"] = f"{request.get('username', 'guest')}-other-{secrets.token_hex(3)}"
            return None, None, json.dumps(forwarded).encode("utf-8")
        auth = request.get("auth") or {}
        if auth.get("type") != "m.login.registration_token":
            session = secrets.token_hex(8)
            upgrade["sessions"][session] = True
            return 401, {
                "session": session,
                "flows": [{"stages": ["m.login.registration_token"]}],
                "params": {},
            }, None
        if auth.get("token") != upgrade["registration_token"] or auth.get("session") not in upgrade["sessions"]:
            return 401, {
                "session": auth.get("session"),
                "flows": [{"stages": ["m.login.registration_token"]}],
                "params": {},
                "errcode": "M_FORBIDDEN",
                "error": "invalid registration token",
            }, None
        owner = await proxy.upstream_json("GET", "/_matrix/client/v3/account/whoami", token=guest_token)
        user = owner[1].get("user_id") if owner[0] == 200 else None
        device = owner[1].get("device_id") if owner[0] == 200 else None
        if user is None:
            return 401, UNKNOWN_TOKEN, None
        if upgrade["answer"] == "still_guest":
            return 200, {"user_id": user, "device_id": device, "access_token": guest_token}, None
        if upgrade["old_token"] == "revoked_before_answer":
            self.revoked_tokens.add(guest_token)
        password = request.get("password")
        reset = await proxy.upstream_json(
            "POST", f"/_synapse/admin/v1/reset_password/{user}", token=upgrade["operator"],
            body={"new_password": password, "logout_devices": False},
        )
        if reset[0] != 200:
            return 500, {"errcode": "M_UNKNOWN", "error": f"the emulated upgrade could not set a password: {reset[1]}"}, None
        self.guest_tokens.discard(guest_token)
        if upgrade["answer"] == "another_device":
            login = await proxy.upstream_json(
                "POST", "/_matrix/client/v3/login", token=None,
                body={"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user}, "password": password},
            )
            if login[0] != 200:
                return 500, {"errcode": "M_UNKNOWN", "error": f"the emulated upgrade could not sign in: {login[1]}"}, None
            if upgrade["old_token"] != "kept":
                self.revoked_tokens.add(guest_token)
            return 200, {"user_id": user, "device_id": login[1]["device_id"], "access_token": login[1]["access_token"]}, None
        if upgrade["old_token"] == "kept":
            return 200, {"user_id": user, "device_id": device, "access_token": guest_token}, None
        login = await proxy.upstream_json(
            "POST", "/_matrix/client/v3/login", token=None,
            body={
                "type": "m.login.password", "identifier": {"type": "m.id.user", "user": user}, "password": password,
                "device_id": device,
            },
        )
        if login[0] != 200:
            return 500, {"errcode": "M_UNKNOWN", "error": f"the emulated upgrade could not sign in: {login[1]}"}, None
        self.revoked_tokens.add(guest_token)
        return 200, {"user_id": user, "device_id": device, "access_token": login[1]["access_token"]}, None


def _json(body):
    try:
        return json.loads(body) if body else {}
    except ValueError:
        return {}
