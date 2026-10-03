"""The matrix-nio E2EE peer (EI 4.1 level L1, 4.4), offline part: nio's own attachment cipher and key export
file code, driven over JSON lines.

These commands need no homeserver: they call `nio.crypto.attachments` and nio's static key export and
import (`Olm.export_keys_static`, `Olm.import_keys_static`), the code a nio client runs, so Fabric's
attachment cipher and key export are checked against an implementation Fabric did not write. The networked
commands of EI 4.4 (login, key upload and query, encrypted sends, SAS, key requests) join this file with the
packages that first need them.

Protocol as for the other EI peers: JSON lines on standard input and output, unpadded standard Base64 for
binary values, decisions reported as "accepted": true/false. Large inputs and outputs travel as file paths.

Commands: encrypt_attachment, encrypt_attachment_with_iv, decrypt_attachment, export_keys, import_keys,
many, shutdown.
"""

import base64
import hashlib
import json
import logging
import sys
from pathlib import Path

import vodozemac
from Crypto.Cipher import AES
from Crypto.Util import Counter
from nio.crypto import Olm
from nio.crypto.attachments import decrypt_attachment, encrypted_attachment_generator
from nio.crypto.sessions import InboundGroupSession

LOG = logging.getLogger("nio-e2ee")
CHUNK = 1 << 20


def b64(data):
    return base64.b64encode(bytes(data)).decode("ascii").rstrip("=")


def unb64(text):
    return base64.b64decode(text + "=" * (-len(text) % 4), validate=True)


def rejection(error):
    return {"accepted": False, "error": f"{type(error).__name__}: {error}"}


def session_line(session):
    """The fields a key export carries, in one comparable line; the key is exported at its first index."""
    return "|".join([session.room_id, session.id, session.export_session(session.first_known_index),
                     session.sender_key, session.ed25519])


def digest(lines):
    return hashlib.sha256("\n".join(sorted(lines)).encode("utf-8")).hexdigest()


class Peer:
    def __init__(self):
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}

    def call(self, command, args):
        if command not in self.commands:
            raise KeyError(f"unknown command {command}")
        return self.commands[command](args)

    def cmd_encrypt_attachment(self, args):
        """Encrypts the file at `plaintext_path` with nio's streaming generator into `ciphertext_path`."""
        def chunks():
            with open(args["plaintext_path"], "rb") as source:
                while chunk := source.read(CHUNK):
                    yield chunk

        with open(args["ciphertext_path"], "wb") as sink:
            for value in encrypted_attachment_generator(chunks()):
                if isinstance(value, dict):
                    info = value
                else:
                    sink.write(value)
        return {"key": info["key"]["k"], "iv": info["iv"], "sha256": info["hashes"]["sha256"], "v": info["v"],
                "alg": info["key"]["alg"]}

    def cmd_encrypt_attachment_with_iv(self, args):
        """Encrypts with a chosen key and IV, using the counter nio's `decrypt_attachment` builds (64-bit
        counter after a 64-bit prefix, starting at the IV's low half), so IVs whose counter half starts near
        2^64 can be produced; nio itself always starts at zero."""
        key, iv = unb64(args["key"]), unb64(args["iv"])
        counter = Counter.new(64, prefix=iv[:8], initial_value=int.from_bytes(iv[8:], "big"))
        ciphertext = AES.new(key, AES.MODE_CTR, counter=counter).encrypt(Path(args["plaintext_path"]).read_bytes())
        Path(args["ciphertext_path"]).write_bytes(ciphertext)
        return {"sha256": b64(hashlib.sha256(ciphertext).digest())}

    def cmd_decrypt_attachment(self, args):
        """Decrypts the file at `ciphertext_path` with nio; on success writes `plaintext_path`."""
        ciphertext = Path(args["ciphertext_path"]).read_bytes()
        try:
            plaintext = decrypt_attachment(ciphertext, args["key"], args["sha256"], args["iv"])
        except Exception as error:  # every nio refusal is a reported decision
            return rejection(error)
        Path(args["plaintext_path"]).write_bytes(plaintext)
        return {"accepted": True, "length": len(plaintext)}

    def cmd_export_keys(self, args):
        """Creates `count` Megolm sessions in `rooms` rooms, each advanced by a few messages, and writes them
        with nio's exporter."""
        account = vodozemac.Account()
        sender_key = account.curve25519_key.to_base64()
        signing_key = account.ed25519_key.to_base64()
        rooms = [f"!room{index}:nio.test" for index in range(int(args["rooms"]))]
        sessions = []
        for index in range(int(args["count"])):
            group = vodozemac.GroupSession()
            for _ in range(index % 3):
                group.encrypt(b"advance")
            sessions.append(InboundGroupSession(group.session_key.to_base64(), signing_key, sender_key,
                                                rooms[index % len(rooms)]))
        Olm.export_keys_static(sessions, args["path"], args["passphrase"], int(args["rounds"]))
        return {"count": len(sessions), "digest": digest(session_line(session) for session in sessions)}

    def cmd_import_keys(self, args):
        """Reads an export with nio's importer and reports what it imported."""
        try:
            sessions = Olm.import_keys_static(args["path"], args["passphrase"])
        except Exception as error:  # every nio refusal is a reported decision
            return rejection(error)
        return {"accepted": True, "count": len(sessions),
                "digest": digest(session_line(session) for session in sessions)}

    def cmd_many(self, args):
        return {"results": [self.call(args["cmd"], item) for item in args["items"]]}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    peer = Peer()
    for line in sys.stdin:
        try:
            message = json.loads(line)
            command = message["cmd"]
        except (ValueError, KeyError, TypeError):
            emit({"id": None, "ok": False, "error": {"kind": "bad_request", "message": "not a command line"}})
            continue
        identifier = message.get("id")
        if command == "shutdown":
            emit({"id": identifier, "ok": True, "result": {}})
            break
        try:
            emit({"id": identifier, "ok": True, "result": peer.call(command, message.get("args") or {})})
        except Exception as error:  # reported to the harness; one bad command never stops the peer
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})


if __name__ == "__main__":
    main()
