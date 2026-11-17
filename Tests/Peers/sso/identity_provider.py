"""A local OpenID Connect identity provider that stands in for Google in Fabric's sign-in tests. It is not Google and
never talks to Google: it serves its own pages on 127.0.0.1 and knows only the accounts and clients a test gives it.

A homeserver (tuwunel) is configured with it as an upstream identity provider, exactly as a company server is
configured with Google: tuwunel discovers it through ``/.well-known/openid-configuration``, sends the browser to its
``authorize`` page, exchanges the code at its ``token`` endpoint with the client secret and PKCE verifier, and reads
the user from its ``userinfo`` endpoint. So everything tuwunel does with the provider is real; only the provider is a
stand-in. Its page is plain HTML with one button per account ("Continue as <name>") and a "Cancel" button, which a
test's headless browser submits as a form and the real-bundle row presses through Accessibility.

What this stand-in checks (each refusal is an OAuth error, logged, so a test that sends something wrong fails):
``authorize`` refuses an unknown client and a ``redirect_uri`` that is not http on loopback with a homeserver's
callback path (tuwunel's ``/_matrix/client/unstable/login/sso/callback/<client_id>`` or Synapse's
``/_synapse/client/oidc/callback``), and redirects ``unsupported_response_type``, ``invalid_scope`` (no ``openid``)
and ``invalid_request`` (a ``code_challenge`` whose method is not S256) back with the ``state``. ``token`` takes each
code once, only from the client it was issued to, with that client's secret (form body or HTTP
Basic), the same ``redirect_uri`` and, when the request had a challenge, a verifier whose S256 hash is it (PKCE is
optional, as Google makes it for a client with a secret). ``userinfo`` takes only an access token it issued. Pending
requests are single use: a decision posted twice is refused.

The ID token is signed RS256 with a key made at start and published at ``jwks``, as Google does, so a homeserver that
verifies it (Synapse) verifies a real signature. It needs the ``cryptography`` package (the harness's Python has it).

One process serves many issuers, each under its own path (``http://127.0.0.1:<port>/<issuer>``), so one test can offer
several identity providers.

Standard input carries commands, standard output answers and events, standard error logs (the peers' JSON lines):

    <- {"event": "ready", "data": {"port": 54321, "base": "http://127.0.0.1:54321"}}
    -> {"id": 1, "cmd": "add_issuer", "args": {"issuer": "google", "title": "Google"}}
    <- {"id": 1, "ok": true, "result": {"issuer": "http://127.0.0.1:54321/google"}}
    -> {"id": 2, "cmd": "add_client", "args": {"issuer": "google", "client_id": "c", "client_secret": "s"}}
    -> {"id": 3, "cmd": "add_account", "args": {"issuer": "google", "sub": "1", "email": "ada@example.test",
                                                 "name": "Ada Lovelace", "given_name": "Ada", "family_name": "Lovelace"}}
    -> {"id": 4, "cmd": "answer_authorize", "args": {"issuer": "refusing", "error": "temporarily_unavailable"}}
    -> {"id": 5, "cmd": "issued", "args": {}}       (every request id and code it handed out, for a log leak check)
    -> {"id": 6, "cmd": "log", "args": {"since": 0}}
    <- {"id": 6, "ok": true, "result": {"entries": [{"method": "GET", "issuer": "google", "endpoint": "authorize",
                                                     "status": 200, "error": null}], "next": 1}}

The process exits when standard input closes (the harness's lifeline) or on ``shutdown``.

Usage: python identity_provider.py [--port N]
"""

import argparse
import base64
import hashlib
import hmac
import html
import json
import secrets
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

# The access token lifetime the token answer states. Codes and pending requests are single use instead of timed, and
# the provider keeps no clock but the one it stamps ID tokens with.
ACCESS_LIFETIME = 3600
CALLBACK_PREFIX = "/_matrix/client/unstable/login/sso/callback/"
SYNAPSE_CALLBACK = "/_synapse/client/oidc/callback"
LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1", "[::1]")


class Issuer:
    """One identity provider: its clients, accounts, pending requests, codes and tokens."""

    def __init__(self, name, title, base):
        self.name = name
        self.title = title
        self.url = f"{base}/{name}"
        self.clients = {}
        self.accounts = {}
        self.requests = {}
        self.codes = {}
        self.tokens = {}
        # An authorisation server's refusal this issuer answers every authorization request with (``answer_authorize``),
        # or None: {"error": ..., "description": ...}.
        self.authorize_error = None

    def configuration(self):
        """The discovery document (OpenID Connect Discovery 1.0, section 3)."""
        return {
            "issuer": self.url,
            "authorization_endpoint": f"{self.url}/authorize",
            "token_endpoint": f"{self.url}/token",
            "userinfo_endpoint": f"{self.url}/userinfo",
            "jwks_uri": f"{self.url}/jwks",
            "response_types_supported": ["code"],
            "subject_types_supported": ["public"],
            "id_token_signing_alg_values_supported": ["RS256"],
            "scopes_supported": ["openid", "email", "profile"],
            "token_endpoint_auth_methods_supported": ["client_secret_post", "client_secret_basic"],
            "grant_types_supported": ["authorization_code"],
            "code_challenge_methods_supported": ["S256"],
            "claims_supported": ["sub", "email", "email_verified", "name", "given_name", "family_name"],
        }


class Provider:
    """Every issuer and the request log, shared by the HTTP threads and the command loop."""

    def __init__(self):
        self.lock = threading.Lock()
        self.issuers = {}
        self.log = []
        # Every request id and authorization code handed out, in order: what passed through the browser.
        self.issued = []
        self.base = ""
        self.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        self.kid = secrets.token_hex(8)

    def jwks(self):
        numbers = self.key.public_key().public_numbers()
        def encoded(value):
            return b64url(value.to_bytes((value.bit_length() + 7) // 8, "big"))
        return {"keys": [{"kty": "RSA", "use": "sig", "alg": "RS256", "kid": self.kid, "n": encoded(numbers.n),
                          "e": encoded(numbers.e)}]}

    def record(self, method, issuer, endpoint, status, error=None):
        with self.lock:
            self.log.append({"method": method, "issuer": issuer, "endpoint": endpoint, "status": status, "error": error})


PROVIDER = Provider()


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def id_token(issuer, client, account, nonce):
    """An ID token signed RS256 with the provider's key (OpenID Connect Core 10.1), whose public half ``jwks`` serves."""
    now = int(time.time())
    header = b64url(json.dumps({"alg": "RS256", "typ": "JWT", "kid": PROVIDER.kid}).encode())
    claims = {"iss": issuer.url, "sub": account["sub"], "aud": client["client_id"], "iat": now, "exp": now + ACCESS_LIFETIME}
    if nonce:
        claims["nonce"] = nonce
    for key in ("email", "email_verified", "name"):
        if key in account:
            claims[key] = account[key]
    payload = b64url(json.dumps(claims).encode())
    signature = PROVIDER.key.sign(f"{header}.{payload}".encode(), padding.PKCS1v15(), hashes.SHA256())
    return f"{header}.{payload}.{b64url(signature)}"


def is_loopback_callback(redirect_uri, client_id):
    parts = urlsplit(redirect_uri)
    return (parts.scheme == "http" and parts.hostname in LOOPBACK_HOSTS
            and parts.path in (CALLBACK_PREFIX + client_id, SYNAPSE_CALLBACK) and not parts.fragment)


def with_query(url, pairs):
    separator = "&" if urlsplit(url).query else "?"
    return url + separator + urlencode(pairs)


def page(title, body):
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="fabric-stand-in" content="identity-provider">
<title>{html.escape(title)}</title>
<style>
body {{ font-family: -apple-system, sans-serif; max-width: 26em; margin: 3em auto; color: #202124; }}
h1 {{ font-size: 1.5em; font-weight: 400; }}
.note {{ color: #5f6368; font-size: 0.85em; }}
button {{ display: block; width: 100%; margin: 0.6em 0; padding: 0.7em; font-size: 1em; border-radius: 0.4em;
          border: 1px solid #dadce0; background: #fff; cursor: pointer; }}
button.cancel {{ border: none; color: #1a73e8; }}
</style>
</head>
<body>
{body}
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    server_version = "FabricStandInIdentityProvider/1"

    def log_message(self, format, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), format % args))

    # MARK: Routing

    def route(self, method):
        parts = urlsplit(self.path)
        segments = [s for s in parts.path.split("/") if s]
        with PROVIDER.lock:
            issuer = PROVIDER.issuers.get(segments[0]) if segments else None
        if issuer is None:
            return self.answer_json(404, {"error": "not_found"}, method, "?", "?")
        endpoint = "/".join(segments[1:])
        query = parse_qs(parts.query, keep_blank_values=True)
        if method == "GET" and endpoint == ".well-known/openid-configuration":
            return self.answer_json(200, issuer.configuration(), method, issuer.name, "discovery")
        if method == "GET" and endpoint == "jwks":
            return self.answer_json(200, PROVIDER.jwks(), method, issuer.name, "jwks")
        if method == "GET" and endpoint == "authorize":
            return self.authorize(issuer, query)
        if method == "POST" and endpoint == "decide":
            return self.decide(issuer, self.form())
        if method == "POST" and endpoint == "token":
            return self.token(issuer, self.form())
        if method == "GET" and endpoint == "userinfo":
            return self.userinfo(issuer)
        return self.answer_json(404, {"error": "not_found"}, method, issuer.name, endpoint)

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def form(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode("utf-8") if length else ""
        return parse_qs(body, keep_blank_values=True)

    # MARK: Answers

    def answer_json(self, status, value, method, issuer, endpoint, error=None, headers=None):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        for key, header in (headers or {}).items():
            self.send_header(key, header)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        PROVIDER.record(method, issuer, endpoint, status, error)

    def answer_page(self, status, text, method, issuer, endpoint, error=None):
        data = text.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        PROVIDER.record(method, issuer, endpoint, status, error)

    def redirect(self, location, method, issuer, endpoint, error=None):
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()
        PROVIDER.record(method, issuer, endpoint, 302, error)

    # MARK: Endpoints

    def authorize(self, issuer, query):
        """The authorization request (RFC 6749 4.1.1, OpenID Connect Core 3.1.2.1): an account chooser."""

        def one(name):
            values = query.get(name, [])
            return values[0] if len(values) == 1 else None

        client_id = one("client_id")
        redirect_uri = one("redirect_uri")
        with PROVIDER.lock:
            client = issuer.clients.get(client_id or "")
            accounts = list(issuer.accounts.values())
            refusal = issuer.authorize_error
        if refusal is not None:
            # An authorisation server that refuses the request sends the browser back to the client with the error and
            # the request's own state (RFC 6749 4.1.2.1), as MAS does for access_denied, server_error and the like; this
            # is what a client's own authorisation request meets, so it answers any client and redirect URI.
            if not redirect_uri:
                return self.answer_page(400, page("Error", "<h1>No redirect</h1>"), "GET", issuer.name, "authorize",
                                        "invalid_request")
            state = one("state")
            pairs = [("error", refusal["error"])]
            if refusal.get("description"):
                pairs.append(("error_description", refusal["description"]))
            if state is not None:
                pairs.append(("state", state))
            return self.redirect(with_query(redirect_uri, pairs), "GET", issuer.name, "authorize", refusal["error"])
        if client is None:
            return self.answer_page(400, page("Error", "<h1>Unknown client</h1>"), "GET", issuer.name, "authorize",
                                    "unknown_client")
        if not redirect_uri or not is_loopback_callback(redirect_uri, client_id):
            return self.answer_page(400, page("Error", "<h1>Redirect not allowed</h1>"), "GET", issuer.name,
                                    "authorize", "invalid_redirect_uri")
        state = one("state")
        back = [("state", state)] if state is not None else []
        if one("response_type") != "code":
            return self.redirect(with_query(redirect_uri, [("error", "unsupported_response_type")] + back), "GET",
                                 issuer.name, "authorize", "unsupported_response_type")
        if "openid" not in (one("scope") or "").split():
            return self.redirect(with_query(redirect_uri, [("error", "invalid_scope")] + back), "GET", issuer.name,
                                 "authorize", "invalid_scope")
        challenge = one("code_challenge")
        if challenge is not None and one("code_challenge_method") != "S256":
            return self.redirect(with_query(redirect_uri, [("error", "invalid_request"),
                                                           ("error_description", "only S256 challenges")] + back),
                                 "GET", issuer.name, "authorize", "invalid_request")
        request_id = secrets.token_urlsafe(24)
        with PROVIDER.lock:
            PROVIDER.issued.append(request_id)
            issuer.requests[request_id] = {
                "client_id": client_id, "redirect_uri": redirect_uri, "state": state, "nonce": one("nonce"),
                "challenge": challenge, "scope": one("scope"),
            }
        rows = []
        for account in accounts:
            rows.append(
                f'<form method="post" action="/{issuer.name}/decide">'
                f'<input type="hidden" name="request" value="{request_id}">'
                f'<input type="hidden" name="account" value="{html.escape(account["sub"])}">'
                f'<button type="submit" name="decision" value="approve">'
                f'Continue as {html.escape(account.get("name") or account["email"])}</button></form>')
        rows.append(
            f'<form method="post" action="/{issuer.name}/decide">'
            f'<input type="hidden" name="request" value="{request_id}">'
            f'<button type="submit" name="decision" value="deny" class="cancel">Cancel</button></form>')
        body = (f"<h1>Sign in with {html.escape(issuer.title)}</h1>"
                f'<p class="note">Local stand-in for {html.escape(issuer.title)} in Fabric\'s tests. '
                f"It is not {html.escape(issuer.title)}.</p>"
                "<p>Choose an account</p>" + "".join(rows))
        return self.answer_page(200, page(f"Sign in with {issuer.title} (stand-in)", body), "GET", issuer.name,
                                "authorize")

    def decide(self, issuer, form):
        """The user's choice on the account chooser: a code for the chosen account, or ``access_denied``."""
        request_id = (form.get("request") or [""])[0]
        decision = (form.get("decision") or [""])[0]
        with PROVIDER.lock:
            pending = issuer.requests.pop(request_id, None)
        if pending is None:
            return self.answer_page(400, page("Error", "<h1>This sign-in request has ended</h1>"), "POST",
                                    issuer.name, "decide", "unknown_request")
        back = [("state", pending["state"])] if pending["state"] is not None else []
        if decision != "approve":
            location = with_query(pending["redirect_uri"],
                                  [("error", "access_denied"), ("error_description", "The user cancelled.")] + back)
            return self.redirect(location, "POST", issuer.name, "decide", "access_denied")
        sub = (form.get("account") or [""])[0]
        with PROVIDER.lock:
            account = issuer.accounts.get(sub)
            if account is None:
                account = None
            else:
                code = secrets.token_urlsafe(32)
                PROVIDER.issued.append(code)
                issuer.codes[code] = dict(pending, sub=sub)
        if account is None:
            return self.answer_page(400, page("Error", "<h1>Unknown account</h1>"), "POST", issuer.name, "decide",
                                    "unknown_account")
        return self.redirect(with_query(pending["redirect_uri"], [("code", code)] + back), "POST", issuer.name,
                             "decide")

    def client_credentials(self, form):
        authorization = self.headers.get("Authorization") or ""
        if authorization.startswith("Basic "):
            try:
                decoded = base64.b64decode(authorization[6:]).decode("utf-8")
            except ValueError:
                return None, None
            identifier, _, secret = decoded.partition(":")
            return identifier, secret
        return (form.get("client_id") or [None])[0], (form.get("client_secret") or [None])[0]

    def token(self, issuer, form):
        """The token request (RFC 6749 4.1.3, RFC 7636 4.6)."""

        def refuse(status, error, description):
            headers = {"WWW-Authenticate": "Basic"} if error == "invalid_client" else None
            return self.answer_json(status, {"error": error, "error_description": description}, "POST", issuer.name,
                                    "token", error, headers)

        client_id, secret = self.client_credentials(form)
        with PROVIDER.lock:
            client = issuer.clients.get(client_id or "")
        if client is None or not secret or not hmac.compare_digest(client["client_secret"], secret):
            return refuse(401, "invalid_client", "unknown client or wrong secret")
        if (form.get("grant_type") or [""])[0] != "authorization_code":
            return refuse(400, "unsupported_grant_type", "only authorization_code")
        code = (form.get("code") or [""])[0]
        with PROVIDER.lock:
            issued = issuer.codes.pop(code, None)
            account = issuer.accounts.get(issued["sub"]) if issued else None
        if issued is None or account is None:
            return refuse(400, "invalid_grant", "unknown or used code")
        if issued["client_id"] != client_id:
            return refuse(400, "invalid_grant", "the code was issued to another client")
        if (form.get("redirect_uri") or [""])[0] != issued["redirect_uri"]:
            return refuse(400, "invalid_grant", "redirect_uri differs from the authorization request")
        verifier = (form.get("code_verifier") or [""])[0]
        if issued["challenge"] is not None and (
                not verifier or b64url(hashlib.sha256(verifier.encode("ascii")).digest()) != issued["challenge"]):
            return refuse(400, "invalid_grant", "the PKCE verifier does not match the challenge")
        access = secrets.token_urlsafe(32)
        with PROVIDER.lock:
            issuer.tokens[access] = {"sub": issued["sub"]}
        return self.answer_json(200, {
            "access_token": access, "token_type": "Bearer", "expires_in": ACCESS_LIFETIME, "scope": issued["scope"],
            "id_token": id_token(issuer, client, account, issued["nonce"]),
        }, "POST", issuer.name, "token")

    def userinfo(self, issuer):
        """The userinfo endpoint (OpenID Connect Core 5.3)."""
        authorization = self.headers.get("Authorization") or ""
        access = authorization[7:] if authorization.startswith("Bearer ") else ""
        with PROVIDER.lock:
            granted = issuer.tokens.get(access)
            account = issuer.accounts.get(granted["sub"]) if granted else None
        if granted is None or account is None:
            return self.answer_json(401, {"error": "invalid_token"}, "GET", issuer.name, "userinfo", "invalid_token",
                                    {"WWW-Authenticate": 'Bearer error="invalid_token"'})
        return self.answer_json(200, account, "GET", issuer.name, "userinfo")


# MARK: Commands


def answer(identifier, result):
    print(json.dumps({"id": identifier, "ok": True, "result": result}), flush=True)


def fail(identifier, kind, message):
    print(json.dumps({"id": identifier, "ok": False, "error": {"kind": kind, "message": message}}), flush=True)


def run_command(name, arguments):
    if name == "add_issuer":
        issuer = arguments["issuer"]
        with PROVIDER.lock:
            if issuer not in PROVIDER.issuers:
                PROVIDER.issuers[issuer] = Issuer(issuer, arguments.get("title", issuer), PROVIDER.base)
            return {"issuer": PROVIDER.issuers[issuer].url}
    if name == "add_client":
        with PROVIDER.lock:
            issuer = PROVIDER.issuers[arguments["issuer"]]
            issuer.clients[arguments["client_id"]] = {"client_id": arguments["client_id"],
                                                     "client_secret": arguments["client_secret"]}
        return {}
    if name == "add_account":
        account = {key: value for key, value in arguments.items() if key != "issuer"}
        account.setdefault("email_verified", True)
        with PROVIDER.lock:
            PROVIDER.issuers[arguments["issuer"]].accounts[account["sub"]] = account
        return {}
    if name == "answer_authorize":
        with PROVIDER.lock:
            issuer = PROVIDER.issuers[arguments["issuer"]]
            error = arguments.get("error")
            issuer.authorize_error = None if error is None else {"error": error, "description": arguments.get("description")}
        return {}
    if name == "log":
        since = int(arguments.get("since", 0))
        with PROVIDER.lock:
            return {"entries": PROVIDER.log[since:], "next": len(PROVIDER.log)}
    if name == "issued":
        with PROVIDER.lock:
            return {"values": list(PROVIDER.issued)}
    raise KeyError(name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    options = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", options.port), Handler)
    server.daemon_threads = True
    port = server.server_address[1]
    PROVIDER.base = f"http://127.0.0.1:{port}"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(json.dumps({"event": "ready", "data": {"port": port, "base": PROVIDER.base}}), flush=True)
    for line in sys.stdin:
        if not line.strip():
            continue
        command = json.loads(line)
        identifier = command["id"]
        name = command["cmd"]
        if name == "shutdown":
            answer(identifier, {})
            break
        try:
            answer(identifier, run_command(name, command.get("args", {})))
        except KeyError as missing:
            fail(identifier, "bad_command", f"{name}: missing {missing}")
    server.shutdown()


if __name__ == "__main__":
    main()
