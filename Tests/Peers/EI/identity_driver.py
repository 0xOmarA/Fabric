"""Identity driver: another device of the same user that resets identities, writes secret-storage
configurations and creates backups the way a third-party client would (EI 4.1 level L3, 4.4).

Written from the spec text only (client-server "Cross-signing", "Secrets", "Server-side key backups"), with
pyca/cryptography for Ed25519 and X25519, vodozemac for `PkEncryption`, the secret-storage cipher of
`ssss_driver.py`, and the standard library's HTTP client. It shares no code with Fabric.

Its writes are deliberately those of a plain client: a secret document written with `mode: "replace"` is one
whole-document PUT (`{"encrypted": {id: ...}}`), so a test can check that Fabric's typed patches keep another
device's entries whatever order the writes land in.

Protocol: JSON lines on standard input and output, unpadded standard Base64 for binary values.

Commands: configure, bootstrap_identity, new_secret_storage_key, describe_key, store_secret, set_default,
put_account_data, get_account_data, full_reset, create_backup, upload_backup_keys, get_backup_version,
delete_backup, new_passphrase_key, send_backed_up_message, restore_backup, shutdown.
"""

import json
import logging
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

import vodozemac
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ssss_driver  # noqa: E402  the spec's secret-storage cipher, composed once for the EI drivers

LOG = logging.getLogger("identity-driver")
b64 = ssss_driver.b64
unb64 = ssss_driver.unb64


def canonical(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")


def signable(obj):
    return canonical({k: v for k, v in obj.items() if k not in ("signatures", "unsigned")})


def ed_public(seed):
    key = Ed25519PrivateKey.from_private_bytes(seed)
    return b64(key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw))


def ed_sign(seed, data):
    return b64(Ed25519PrivateKey.from_private_bytes(seed).sign(data))


def x_public(secret):
    key = X25519PrivateKey.from_private_bytes(secret)
    return b64(key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw))


class MatrixError(Exception):
    def __init__(self, status, body):
        super().__init__(f"{status}: {body}")
        self.status = status
        self.body = body


class Driver:
    def __init__(self):
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}
        self.base = None
        self.user = None
        self.token = None
        self.password = None

    def call(self, command, args):
        if command not in self.commands:
            raise KeyError(f"unknown command {command}")
        return self.commands[command](args)

    def request(self, method, path, body=None, allow=()):
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(self.base + path, data=data, method=method)
        request.add_header("Authorization", f"Bearer {self.token}")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                text = response.read().decode("utf-8")
                return response.status, (json.loads(text) if text else {})
        except urllib.error.HTTPError as error:
            text = error.read().decode("utf-8")
            parsed = json.loads(text) if text else {}
            if error.code in allow:
                return error.code, parsed
            raise MatrixError(error.code, parsed)

    def account_data_path(self, event_type):
        user = urllib.parse.quote(self.user, safe="")
        return f"/_matrix/client/v3/user/{user}/account_data/{urllib.parse.quote(event_type, safe='')}"

    def cmd_configure(self, args):
        self.base = args["base_url"].rstrip("/")
        self.user = args["user_id"]
        self.token = args["access_token"]
        self.password = args.get("password")
        return {}

    def cmd_bootstrap_identity(self, args):
        seeds = {usage: os.urandom(32) for usage in ("master", "self_signing", "user_signing")}
        publics = {usage: ed_public(seed) for usage, seed in seeds.items()}
        master_id = f"ed25519:{publics['master']}"

        def key_object(usage):
            return {"user_id": self.user, "usage": [usage], "keys": {f"ed25519:{publics[usage]}": publics[usage]}}

        body = {"master_key": key_object("master")}
        for usage, member in (("self_signing", "self_signing_key"), ("user_signing", "user_signing_key")):
            obj = key_object(usage)
            obj["signatures"] = {self.user: {master_id: ed_sign(seeds["master"], signable(obj))}}
            body[member] = obj
        path = "/_matrix/client/v3/keys/device_signing/upload"
        status, answer = self.request("POST", path, body, allow=(401,))
        if status == 401:
            body["auth"] = {
                "type": "m.login.password",
                "identifier": {"type": "m.id.user", "user": self.user},
                "password": self.password,
                "session": answer.get("session"),
            }
            self.request("POST", path, body)
        return {"public": publics, "seeds": {usage: b64(seed) for usage, seed in seeds.items()}}

    def cmd_new_secret_storage_key(self, args):
        key = os.urandom(32)
        key_id = b64(os.urandom(18)).replace("+", "A").replace("/", "B")
        iv = bytearray(os.urandom(16))
        iv[8] &= 0x7F
        check = ssss_driver.Driver().cmd_key_check({"key": b64(key), "iv": b64(bytes(iv))})
        description = {"algorithm": "m.secret_storage.v1.aes-hmac-sha2", "iv": b64(bytes(iv)), "mac": check["mac"]}
        recovery = ssss_driver.Driver().cmd_recovery_encode({"key": b64(key)})["text"]
        return {"key_id": key_id, "key": b64(key), "recovery_key": recovery, "description": description}

    def cmd_new_passphrase_key(self, args):
        """A secret-storage key derived from a passphrase, as the spec's "Deriving keys from passphrases" and Element's
        setup make it: PBKDF2-SHA512 over the passphrase with a random salt, its description carrying the
        `passphrase` member (`m.pbkdf2`, salt, iterations, bits) beside the check."""
        passphrase = args["passphrase"]
        iterations = int(args.get("iterations", 500000))
        salt = b64(os.urandom(24)).replace("+", "A").replace("/", "B")
        key = unb64(ssss_driver.Driver().cmd_derive_key({"passphrase": passphrase, "salt": salt, "iterations": iterations})["key"])
        key_id = b64(os.urandom(18)).replace("+", "A").replace("/", "B")
        iv = bytearray(os.urandom(16))
        iv[8] &= 0x7F
        check = ssss_driver.Driver().cmd_key_check({"key": b64(key), "iv": b64(bytes(iv))})
        description = {
            "algorithm": "m.secret_storage.v1.aes-hmac-sha2", "iv": b64(bytes(iv)), "mac": check["mac"],
            "passphrase": {"algorithm": "m.pbkdf2", "salt": salt, "iterations": iterations, "bits": 256},
        }
        recovery = ssss_driver.Driver().cmd_recovery_encode({"key": b64(key)})["text"]
        return {"key_id": key_id, "key": b64(key), "recovery_key": recovery, "description": description}

    def cmd_send_backed_up_message(self, args):
        """Sends `body` into `room` encrypted under a new Megolm session (vodozemac), as this device, and uploads that
        session's export at index 0 to the backup `version` under `public_key` (spec "Server-side key backups"): a
        message whose key only the backup holds. The key is in the backup before the message is sent. With `send` false
        the message is not sent: its event content is returned, for the test to send once the backup is out of reach.
        With `backup` false the key is not uploaded: the backup entry is returned, for the test to upload with
        `upload_backup_entry` at the moment it chooses (a device that backs a key up after it sends the message)."""
        room = args["room"]
        session = vodozemac.GroupSession()
        exported = vodozemac.InboundGroupSession(session.session_key).export_at(0).to_base64()
        # A device the server never listed still has real keys: a valid X25519 identity key and Ed25519 signing key.
        sender_key = x_public(os.urandom(32))
        claimed = ed_public(os.urandom(32))
        if args.get("sender_device"):
            # A device the server lists for this user: the session names its real keys, as a real client's does.
            _, answer = self.request("POST", "/_matrix/client/v3/keys/query", {"device_keys": {self.user: [args["sender_device"]]}})
            keys = answer["device_keys"][self.user][args["sender_device"]]["keys"]
            sender_key = keys[f"curve25519:{args['sender_device']}"]
            claimed = keys[f"ed25519:{args['sender_device']}"]
        plaintext = json.dumps({"type": "m.room.message", "content": {"msgtype": "m.text", "body": args["body"]}, "room_id": room})
        message = session.encrypt(plaintext.encode("utf-8"))
        content = {
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": sender_key, "ciphertext": message.to_base64(),
            "session_id": session.session_id, "device_id": args.get("device_id", "DRIVER"),
        }
        backed = json.dumps({
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": sender_key, "session_key": exported,
            "sender_claimed_keys": {"ed25519": claimed}, "forwarding_curve25519_key_chain": [],
        }).encode("utf-8")
        sealed = vodozemac.PkEncryption.from_key(vodozemac.Curve25519PublicKey.from_base64(args["public_key"])).encrypt(backed)
        ephemeral = sealed.ephemeral_key
        if not isinstance(ephemeral, bytes):
            ephemeral = ephemeral.to_bytes()
        entry = {
            "first_message_index": 0, "forwarded_count": 0, "is_verified": False,
            "session_data": {"ephemeral": b64(ephemeral), "ciphertext": b64(sealed.ciphertext), "mac": b64(sealed.mac)},
        }
        if args.get("backup", True):
            self.cmd_upload_backup_entry({"room": room, "session_id": session.session_id, "entry": entry, "version": args["version"]})
        if not args.get("send", True):
            return {"content": content, "session_id": session.session_id}
        txn = b64(os.urandom(12)).replace("+", "A").replace("/", "B")
        _, sent = self.request("PUT", f"/_matrix/client/v3/rooms/{urllib.parse.quote(room, safe='')}/send/m.room.encrypted/{txn}", content)
        return {"event_id": sent["event_id"], "session_id": session.session_id, "entry": entry}

    def cmd_upload_backup_entry(self, args):
        """Uploads one session's backup `entry` (as `send_backed_up_message` made it) to the backup `version`."""
        version = urllib.parse.quote(args["version"], safe="")
        rooms = {args["room"]: {"sessions": {args["session_id"]: args["entry"]}}}
        self.request("PUT", f"/_matrix/client/v3/room_keys/keys?version={version}", {"rooms": rooms})
        return {}

    def cmd_describe_key(self, args):
        self.request("PUT", self.account_data_path(f"m.secret_storage.key.{args['key_id']}"), args["description"])
        return {}

    def encrypted_entry(self, name, key, secret):
        iv = bytearray(os.urandom(16))
        iv[8] &= 0x7F
        plaintext = b64(secret).encode("ascii")
        sealed = ssss_driver.Driver().cmd_encrypt_secret({"key": b64(key), "name": name, "iv": b64(bytes(iv)), "plaintext": b64(plaintext)})
        return {"iv": b64(bytes(iv)), "ciphertext": sealed["ciphertext"], "mac": sealed["mac"]}

    def cmd_store_secret(self, args):
        name = args["name"]
        entry = self.encrypted_entry(name, unb64(args["key"]), unb64(args["secret"]))
        path = self.account_data_path(name)
        if args.get("mode", "replace") == "merge":
            status, current = self.request("GET", path, allow=(404,))
            content = current if status == 200 else {}
            encrypted = dict(content.get("encrypted") or {})
            encrypted[args["key_id"]] = entry
            content["encrypted"] = encrypted
        else:
            content = {"encrypted": {args["key_id"]: entry}}
        self.request("PUT", path, content)
        return {}

    def cmd_set_default(self, args):
        self.request("PUT", self.account_data_path("m.secret_storage.default_key"), {"key": args["key_id"]})
        return {}

    def cmd_put_account_data(self, args):
        self.request("PUT", self.account_data_path(args["type"]), args["content"])
        return {}

    def cmd_get_account_data(self, args):
        status, content = self.request("GET", self.account_data_path(args["type"]), allow=(404,))
        return {"content": content if status == 200 else None}

    def cmd_full_reset(self, args):
        """A whole reset by another client: new identity, new key, the three secrets under it (one whole-document
        PUT each with `mode: "replace"`, or added to the current document with `mode: "merge"`), then the default."""
        identity = self.cmd_bootstrap_identity({})
        storage = self.cmd_new_secret_storage_key({})
        self.cmd_describe_key(storage)
        for usage in ("master", "self_signing", "user_signing"):
            self.cmd_store_secret({
                "name": f"m.cross_signing.{usage}", "key_id": storage["key_id"], "key": storage["key"],
                "secret": identity["seeds"][usage], "mode": args.get("mode", "replace"),
            })
        self.cmd_set_default(storage)
        return {"identity": identity, "storage": storage}

    def cmd_create_backup(self, args):
        secret = unb64(args["private_key"]) if "private_key" in args else os.urandom(32)
        public = x_public(secret)
        auth_data = {"public_key": public}
        if "master_seed" in args:
            master = unb64(args["master_seed"])
            auth_data["signatures"] = {self.user: {f"ed25519:{ed_public(master)}": ed_sign(master, signable(auth_data))}}
        _, answer = self.request(
            "POST", "/_matrix/client/v3/room_keys/version", {"algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": auth_data})
        return {"version": answer["version"], "private_key": b64(secret), "public_key": public}

    def cmd_upload_backup_keys(self, args):
        recipient = vodozemac.Curve25519PublicKey.from_base64(args["public_key"])
        room = args["room"]
        count = int(args["count"])
        chunk = int(args.get("chunk", 250))
        for start in range(0, count, chunk):
            sessions = {}
            for index in range(start, min(count, start + chunk)):
                plaintext = json.dumps({
                    "algorithm": "m.megolm.v1.aes-sha2", "sender_key": b64(os.urandom(32)), "session_key": b64(os.urandom(229)),
                    "sender_claimed_keys": {"ed25519": b64(os.urandom(32))}, "forwarding_curve25519_key_chain": [],
                }).encode("utf-8")
                message = vodozemac.PkEncryption.from_key(recipient).encrypt(plaintext)
                ephemeral = message.ephemeral_key
                if not isinstance(ephemeral, bytes):
                    ephemeral = ephemeral.to_bytes()
                sessions[f"session{index:06d}"] = {
                    "first_message_index": 0, "forwarded_count": 0, "is_verified": False,
                    "session_data": {"ephemeral": b64(ephemeral), "ciphertext": b64(message.ciphertext), "mac": b64(message.mac)},
                }
            version = urllib.parse.quote(args["version"], safe="")
            self.request("PUT", f"/_matrix/client/v3/room_keys/keys?version={version}", {"rooms": {room: {"sessions": sessions}}})
        return {"uploaded": count}

    def cmd_get_backup_version(self, args):
        status, answer = self.request("GET", "/_matrix/client/v3/room_keys/version", allow=(404,))
        return {"version": answer if status == 200 else None}

    def cmd_restore_backup(self, args):
        """Restores the current backup as a new client of the user would, with only the secret-storage key `key`
        (unpadded Base64, the recovery key's 32 bytes): opens `m.megolm_backup.v1` under the default key with the spec's
        secret-storage cipher, checks the private key against the version's public key, decrypts every backed-up session
        with vodozemac's `PkDecryption`, imports each with `InboundGroupSession.import_session`, and decrypts every
        `m.room.encrypted` event of `room` it can (spec "Server-side key backups"). Shares no code with Fabric.
        Returns {"opened": false, "reason": ...} when the key opens nothing, else the version, the sessions and, per
        event, its session and body or the reason it stayed closed."""
        key = unb64(args["key"])
        default = (self.request("GET", self.account_data_path("m.secret_storage.default_key"), allow=(404,))[1] or {}).get("key")
        _, content = self.request("GET", self.account_data_path("m.megolm_backup.v1"), allow=(404,))
        entry = ((content or {}).get("encrypted") or {}).get(default)
        if entry is None:
            return {"opened": False, "reason": "no backup key under the default key"}
        try:
            aes_key, mac_key = ssss_driver.derive(key, "m.megolm_backup.v1")
            ciphertext = unb64(entry["ciphertext"])
            if ssss_driver.mac_of(mac_key, ciphertext) != unb64(entry["mac"]):
                return {"opened": False, "reason": "the key does not open the backup key (MAC)"}
            private = unb64(ssss_driver.ctr(aes_key, unb64(entry["iv"])).decrypt(ciphertext).decode("ascii"))
        except (KeyError, ValueError) as error:
            return {"opened": False, "reason": f"the backup key entry does not decrypt: {error}"}
        status, version = self.request("GET", "/_matrix/client/v3/room_keys/version", allow=(404,))
        if status != 200:
            return {"opened": False, "reason": "no backup version"}
        if x_public(private) != version["auth_data"]["public_key"]:
            return {"opened": False, "reason": "the backup key is not the version's"}
        decryption = vodozemac.PkDecryption.from_key(vodozemac.Curve25519SecretKey.from_bytes(private))
        quoted = urllib.parse.quote(version["version"], safe="")
        _, backed = self.request("GET", f"/_matrix/client/v3/room_keys/keys?version={quoted}")
        sessions = {}
        for room_id, room in (backed.get("rooms") or {}).items():
            for session_id, item in (room.get("sessions") or {}).items():
                data = item["session_data"]
                try:
                    message = vodozemac.Message.from_base64(data["ciphertext"], data["mac"], data["ephemeral"])
                    plain = json.loads(decryption.decrypt(message))
                    session = vodozemac.InboundGroupSession.import_session(vodozemac.ExportedSessionKey(plain["session_key"]))
                except Exception as error:  # every refusal by vodozemac is the answer, not a fault of the driver
                    return {"opened": False, "reason": f"session {session_id} does not open: {type(error).__name__}: {error}"}
                if session.session_id != session_id:
                    return {"opened": False, "reason": f"session {session_id} is filed under another ID than its key's"}
                sessions[(room_id, session_id)] = session
        room = args["room"]
        path = f"/_matrix/client/v3/rooms/{urllib.parse.quote(room, safe='')}/messages?dir=b&limit=100"
        _, page = self.request("GET", path)
        events = []
        for event in page.get("chunk", []):
            if event.get("type") != "m.room.encrypted":
                continue
            content = event.get("content", {})
            session = sessions.get((room, content.get("session_id")))
            if session is None:
                events.append({"event_id": event["event_id"], "session_id": content.get("session_id"), "body": None,
                               "reason": "no backed-up session"})
                continue
            decrypted = session.decrypt(vodozemac.MegolmMessage.from_bytes(unb64(content["ciphertext"])))
            body = json.loads(decrypted.plaintext).get("content", {}).get("body")
            events.append({"event_id": event["event_id"], "session_id": content["session_id"], "body": body, "reason": None})
        return {"opened": True, "version": version["version"], "sessions": sorted(s for _, s in sessions), "events": events}

    def cmd_delete_backup(self, args):
        self.request("DELETE", f"/_matrix/client/v3/room_keys/version/{urllib.parse.quote(args['version'], safe='')}", allow=(404,))
        return {}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    driver = Driver()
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
            emit({"id": identifier, "ok": True, "result": driver.call(command, message.get("args") or {})})
        except MatrixError as error:
            LOG.warning("matrix error: %s", error)
            emit({"id": identifier, "ok": False, "error": {"kind": "matrix", "status": error.status, "errcode": error.body.get("errcode")}})
        except Exception as error:  # reported to the harness; one bad command never stops the driver
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})


if __name__ == "__main__":
    main()
