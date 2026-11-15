"""Token expiry on a listener's clock: the listener answers for the server once a token's time is up.

tuwunel's own token lifetimes run on real time, so no test waits for them (docs/TESTING.md 2). A listener instead
keeps an expiry table: ``expire_access_token`` makes every request carrying the access token at or after the instant
(on the listener's clock) answer 401 ``M_UNKNOWN_TOKEN`` with the requested ``soft_logout``, without reaching the
server; ``expire_refresh_token`` does the same for a ``POST /refresh`` whose body names the refresh token. tuwunel still
holds both tokens valid, so the refresh that follows a soft logout reaches it and it issues new tokens as it would.

``expire_issued_access_tokens`` does it for every access token an answer through the listener issues from then on (a
login, a registration, a refresh): each expires its lifetime after the answer left, on the listener's clock, the instant
a server with that lifetime would refuse it, so a test that runs a session for an hour needs no command per token.

``POST /refresh`` is exempt from the access-token check: the spec does not authenticate it, so an expired access token
a client still sends with it must not stop the refresh it needs.
"""

import json
import re

from rules import RuleError

REFRESH_PATH = re.compile(r"^/_matrix/client/(r0|v1|v3)/refresh$")


class TokenExpiries:
    """The access and refresh tokens of one listener that expire, each with its instant and its logout kind."""

    def __init__(self):
        self._access = {}
        self._refresh = {}
        # ``(after, soft_logout)`` for the access tokens answers issue from now on, or ``None``.
        self._issued = None

    def expire_access(self, token, at, soft_logout):
        self._access[_checked(token)] = (at, _flag(soft_logout))

    def expire_refresh(self, token, at, soft_logout):
        self._refresh[_checked(token)] = (at, _flag(soft_logout))

    def expire_issued(self, after, soft_logout):
        """Expires every access token a 200 answer issues from now on, ``after`` milliseconds after that answer."""
        if not isinstance(after, int) or isinstance(after, bool) or after < 1:
            raise RuleError("after_milliseconds must be a whole number of milliseconds, at least 1")
        self._issued = (after, _flag(soft_logout))

    def issued(self, status, payload, now):
        """Takes note of a 200 answer of a token-issuing path, written at ``now``: its access token expires as set."""
        if self._issued is None or status != 200:
            return
        try:
            document = json.loads(payload)
        except ValueError:
            return
        token = document.get("access_token") if isinstance(document, dict) else None
        if isinstance(token, str) and token:
            after, soft_logout = self._issued
            self._access[token] = (now + after, soft_logout)

    def rejection(self, method, path, token, body, now):
        """The 401 document for a request that carries a token expired at ``now``, or ``None``."""
        if REFRESH_PATH.match(path) is not None:
            if method != "POST":
                return None
            return _rejected(self._refresh.get(_refresh_token(body)), now)
        if token is None:
            return None
        return _rejected(self._access.get(token), now)


def _rejected(expiry, now):
    if expiry is None:
        return None
    at, soft_logout = expiry
    if now < at:
        return None
    return {"errcode": "M_UNKNOWN_TOKEN", "error": "fault proxy: the token expired", "soft_logout": soft_logout}


def _refresh_token(body):
    try:
        document = json.loads(body or b"{}")
    except ValueError:
        return None
    token = document.get("refresh_token") if isinstance(document, dict) else None
    return token if isinstance(token, str) else None


def _checked(token):
    if not isinstance(token, str) or not token:
        raise RuleError("an expiring token must be a non-empty string")
    return token


def _flag(soft_logout):
    if not isinstance(soft_logout, bool):
        raise RuleError("soft_logout must be true or false")
    return soft_logout
