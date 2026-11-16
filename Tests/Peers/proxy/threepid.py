"""The signed-out password reset of a homeserver, emulated in front of tuwunel (ES 1.13.3).

tuwunel sends no mail or text and does not serve the unauthenticated ``POST /account/password``, so the proxy plays
that part of the server for one account: it answers the reset token request with a validation session, serves the
code submission at a ``submit_url`` on its own address, and answers the unauthenticated password change with the
spec's interactive authentication (the ``m.login.email.identity`` or ``m.login.msisdn`` stage alone). Once the
stage presents a validated session, it changes the password on tuwunel the way a signed-in client would (the
account's own token and its current password), so the old password really stops working and the new one really
signs in.

Configured over the control connection (``emulate_threepid``)::

    {"medium": "email" | "msisdn", "address": "alice@example.org" | "07700900000",
     "user": "@alice:...", "token": "<alice's token>", "password": "<alice's password>",
     "link": "followed" | "pending", "code": "123456"?}

``link`` says whether the link counts as followed as soon as it is sent; ``code`` (msisdn) makes the answer name a
``submit_url`` that accepts exactly that code. ``threepid_follow_link`` validates every session the way following
the link would (``{"only": "first"}``: only the first session's, as a person opening the first of two mails), and
``threepid_state`` reports what the client sent, including the member names of every password change without
``auth`` (each reset's first attempt) and every message the emulation "sent".

Token requests follow ``request_token_response.yaml`` and ``email_requestToken``: a request with a client secret it
already holds keeps that session (the same ``sid``) and sends a new message only when ``send_attempt`` is higher than
the session's last one (an equal one is a retry: no second message); a new client secret opens a new session, as
Synapse does.
"""

import json
import secrets

EMAIL_STAGE = "m.login.email.identity"
MSISDN_STAGE = "m.login.msisdn"
REQUEST_PATHS = {
    "email": "/_matrix/client/v3/account/password/email/requestToken",
    "msisdn": "/_matrix/client/v3/account/password/msisdn/requestToken",
}
PASSWORD_PATH = "/_matrix/client/v3/account/password"
SUBMIT_PATH = "/_fabric/threepid/submit_token"


class EmulationError(Exception):
    """A configuration the emulation refuses."""


class ThreepidReset:
    """The emulated reset of one account."""

    def __init__(self, config):
        medium = config.get("medium")
        if medium not in REQUEST_PATHS:
            raise EmulationError(f"medium must be email or msisdn, not {medium!r}")
        for key in ("address", "user", "token", "password"):
            if not isinstance(config.get(key), str) or not config[key]:
                raise EmulationError(f"{key} must be a non-empty string")
        if config.get("link", "followed") not in ("followed", "pending"):
            raise EmulationError("link must be followed or pending")
        self.medium = medium
        self.address = config["address"]
        self.user = config["user"]
        self.token = config["token"]
        self.password = config["password"]
        self.link_followed = config.get("link", "followed") == "followed"
        self.code = config.get("code")
        self.stage = EMAIL_STAGE if medium == "email" else MSISDN_STAGE
        self.sessions = {}
        self.interactive_sessions = set()
        self.submissions = []
        self.changes = []
        self.without_auth = []
        # One sid per message sent, in order.
        self.sends = []

    def follow_link(self, only=None):
        """Validates every session, as following its link would; only the first one's with ``only == "first"``."""
        chosen = list(self.sessions.values())[:1] if only == "first" else list(self.sessions.values())
        for session in chosen:
            session["validated"] = True
        return {"validated": len(chosen)}

    def state(self):
        """What the client sent."""
        return {
            "sessions": len(self.sessions),
            "submissions": self.submissions,
            "changes": self.changes,
            "without_auth": self.without_auth,
            "sends": [list(self.sessions).index(sid) for sid in self.sends],
        }

    async def handle(self, proxy, request, context, body):
        """The answer to a request this emulation serves, or ``None`` for one the proxy forwards."""
        if context.method != "POST":
            return None
        if context.path == REQUEST_PATHS[self.medium]:
            return self._request_token(proxy, body)
        if context.path == SUBMIT_PATH:
            return self._submit(context, body)
        if context.path == PASSWORD_PATH and context.token is None:
            return await self._change(proxy, body)
        return None

    def _request_token(self, proxy, body):
        document = _json(body)
        typed = document.get("email") if self.medium == "email" else document.get("phone_number")
        if typed != self.address:
            return _error(400, "M_THREEPID_NOT_FOUND", "No account has this address")
        secret = document.get("client_secret")
        attempt = document.get("send_attempt", 0)
        sid = next((key for key, value in self.sessions.items() if value["client_secret"] == secret), None)
        if sid is None:
            sid = secrets.token_hex(8)
            self.sessions[sid] = {"client_secret": secret, "validated": self.link_followed, "send_attempt": attempt}
            self.sends.append(sid)
        elif attempt > self.sessions[sid]["send_attempt"]:
            self.sessions[sid]["send_attempt"] = attempt
            self.sends.append(sid)
        answer = {"sid": sid}
        if self.code is not None:
            answer["submit_url"] = f"http://127.0.0.1:{proxy.port}{SUBMIT_PATH}"
        return _json_answer(200, answer)

    def _submit(self, context, body):
        document = _json(body)
        self.submissions.append(
            {"token": document.get("token"), "authorized": context.token is not None, "keys": sorted(document.keys())}
        )
        session = self.sessions.get(document.get("sid"))
        if session is None or session["client_secret"] != document.get("client_secret"):
            return _error(400, "M_SESSION_EXPIRED", "No such validation session")
        if document.get("token") != self.code:
            return _error(400, "M_TOKEN_INCORRECT", "The token is incorrect")
        session["validated"] = True
        return _json_answer(200, {"success": True})

    async def _change(self, proxy, body):
        document = _json(body)
        if "auth" not in document:
            self.without_auth.append(sorted(document.keys()))
        auth = document.get("auth") or {}
        session = auth.get("session")
        if session not in self.interactive_sessions:
            session = secrets.token_hex(8)
            self.interactive_sessions.add(session)
        challenge = {"flows": [{"stages": [self.stage]}], "params": {}, "session": session}
        if auth.get("type") != self.stage:
            return _json_answer(401, challenge)
        credentials = auth.get("threepid_creds") or {}
        validation = self.sessions.get(credentials.get("sid"))
        if validation is None or validation["client_secret"] != credentials.get("client_secret") or not validation["validated"]:
            return _json_answer(401, {**challenge, "errcode": "M_UNAUTHORIZED", "error": "The validation is not complete"})
        try:
            status, payload = await self._change_upstream(proxy, document)
        finally:
            # A password change may log devices out: a write whose news parked long polls must ask for.
            proxy.writes.answered()
        self.changes.append({"status": status, "logout_devices": document.get("logout_devices")})
        if status == 200:
            self.password = document.get("new_password")
            self.interactive_sessions.discard(session)
        return status, {"Content-Type": "application/json"}, payload

    async def _change_upstream(self, proxy, document):
        """Changes the password on tuwunel as the signed-in account would: interactive authentication with the
        current password."""
        url = proxy.upstream + PASSWORD_PATH
        headers = {"Authorization": f"Bearer {self.token}"}
        change = {"new_password": document.get("new_password"), "logout_devices": document.get("logout_devices", True)}
        async with proxy.session.post(url, headers=headers, json=change) as response:
            first = await response.read()
            if response.status != 401:
                return response.status, first
            interactive = json.loads(first).get("session")
        change["auth"] = {
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": self.user},
            "password": self.password,
            "session": interactive,
        }
        async with proxy.session.post(url, headers=headers, json=change) as response:
            return response.status, await response.read()


def _json(body):
    try:
        document = json.loads(body or b"{}")
    except ValueError:
        return {}
    return document if isinstance(document, dict) else {}


def _json_answer(status, document):
    return status, {"Content-Type": "application/json"}, json.dumps(document).encode("utf-8")


def _error(status, code, message):
    return _json_answer(status, {"errcode": code, "error": message})
