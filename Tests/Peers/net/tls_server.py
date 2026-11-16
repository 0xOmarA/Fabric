"""A JSON-lines counterpart that serves https on loopback with a certificate of its own authority (ES 1.13.2), for the
test of a test copy's trusted authority (`ServerTrust`, `FABRIC_SUITE_TRUST`).

Usage: python tls_server.py

Reads one command per line on standard input, ``{"id": N, "cmd": "...", "args": {...}}``, and exits at the end of its
input (the harness's lifeline):

- ``serve``: makes a certificate authority and a server certificate it signed for 127.0.0.1 and localhost, valid from
  an hour ago for a day (made now, so the test never meets a certificate that expired), serves https on 127.0.0.1 at a
  free port, answering every GET with 200 and ``{"served": true}``, and answers ``{"port": <port>, "authority":
  <the authority's certificate, PEM>}``.
- anything else: answers ``ok: false`` with kind ``unknown_command``.
"""

import datetime
import http.server
import ipaddress
import json
import os
import ssl
import sys
import tempfile
import threading

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID


def answer(identifier, result):
    print(json.dumps({"id": identifier, "ok": True, "result": result}), flush=True)


def refuse(identifier, kind, message):
    print(json.dumps({"id": identifier, "ok": False, "error": {"kind": kind, "message": message}}), flush=True)


def certificates(folder):
    """The authority's PEM, and the paths of the server's certificate and key."""
    now = datetime.datetime.now(datetime.timezone.utc)
    start, end = now - datetime.timedelta(hours=1), now + datetime.timedelta(days=1)
    authority_key = ec.generate_private_key(ec.SECP256R1())
    authority_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Fabric test authority")])
    authority = (
        x509.CertificateBuilder()
        .subject_name(authority_name).issuer_name(authority_name)
        .public_key(authority_key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(start).not_valid_after(end)
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .add_extension(x509.KeyUsage(digital_signature=False, content_commitment=False, key_encipherment=False,
                                     data_encipherment=False, key_agreement=False, key_cert_sign=True, crl_sign=True,
                                     encipher_only=False, decipher_only=False), critical=True)
        .sign(authority_key, hashes.SHA256())
    )
    server_key = ec.generate_private_key(ec.SECP256R1())
    server = (
        x509.CertificateBuilder()
        .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])).issuer_name(authority_name)
        .public_key(server_key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(start).not_valid_after(end)
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1")),
                                                    x509.DNSName("localhost")]), critical=False)
        .sign(authority_key, hashes.SHA256())
    )
    certificate_path, key_path = os.path.join(folder, "server.pem"), os.path.join(folder, "server.key")
    with open(certificate_path, "wb") as file:
        file.write(server.public_bytes(serialization.Encoding.PEM))
    with open(key_path, "wb") as file:
        file.write(server_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                            serialization.NoEncryption()))
    return authority.public_bytes(serialization.Encoding.PEM).decode(), certificate_path, key_path


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        return

    def do_GET(self):
        body = b'{"served": true}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class Quiet(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        return


def main():
    folder = tempfile.mkdtemp(prefix="fabric-tls-peer-")
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        identifier, command = message.get("id"), message.get("cmd")
        if command != "serve":
            refuse(identifier, "unknown_command", f"no command {command}")
            continue
        authority, certificate, key = certificates(folder)
        server = Quiet(("127.0.0.1", 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        answer(identifier, {"port": server.server_address[1], "authority": authority})


if __name__ == "__main__":
    main()
