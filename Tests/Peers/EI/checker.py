"""Independent consistency checker for identity, secret storage and backup (EI 4.1 level L3, 4.2, 4.4).

Reads the account's state from the homeserver (`/keys/query`, global account data, `/room_keys/version`) and
judges it from the spec text alone, with pyca/cryptography for Ed25519 and X25519 and the secret-storage cipher
of `ssss_driver.py`; it shares no code with Fabric and knows nothing of Fabric's verdict. A configuration is
consistent when (EI 1.26, C67, C71):

- the default key is one of the keys the test gave and passes its description's check;
- every cross-signing secret has a copy under the default key that decrypts to the private key of the
  published public key of its role, and no copy under any other key ID;
- when a backup version exists: its auth data carries a valid signature by the published master key, and the
  `m.megolm_backup.v1` copy under the default key decrypts to the private key of the version's public key,
  with no copy under any other key ID;
- when no backup version exists: `m.megolm_backup.v1` has no copy under any key ID other than the default (no
  copy opens a version, and one under another key is a backup key nobody can use or repair, EI 1.26).

Commands: configure, check, decrypt_with, shutdown. `check` takes the keys the user holds as `keys` (unpadded Base64)
and as `passphrases`, each derived by the default key's description (spec "Deriving keys from passphrases").
"""

import hmac
import json
import logging
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ssss_driver  # noqa: E402  the spec's secret-storage cipher, composed once for the EI drivers

LOG = logging.getLogger("identity-checker")
b64 = ssss_driver.b64
unb64 = ssss_driver.unb64
CROSS_SIGNING = ("master", "self_signing", "user_signing")
BACKUP_SECRET = "m.megolm_backup.v1"


def raw(public_key):
    return public_key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def canonical(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")


def signable(obj):
    return canonical({k: v for k, v in obj.items() if k not in ("signatures", "unsigned")})


def first_ed25519(key_object):
    for key_id, value in (key_object or {}).get("keys", {}).items():
        if key_id.startswith("ed25519:"):
            return value
    return None


def decrypt_entry(name, key, entry):
    """The decrypted secret bytes of an `encrypted` entry, or None when the MAC fails or the text is not Base64."""
    try:
        aes_key, mac_key = ssss_driver.derive(key, name)
        ciphertext = unb64(entry["ciphertext"])
        if not hmac.compare_digest(ssss_driver.mac_of(mac_key, ciphertext), unb64(entry["mac"])):
            return None
        text = ssss_driver.ctr(aes_key, unb64(entry["iv"])).decrypt(ciphertext)
        return unb64(text.decode("ascii"))
    except (KeyError, ValueError, TypeError):
        return None


def derived_public(name, secret):
    if secret is None or len(secret) != 32:
        return None
    if name == BACKUP_SECRET:
        return b64(raw(X25519PrivateKey.from_private_bytes(secret).public_key()))
    return b64(raw(Ed25519PrivateKey.from_private_bytes(secret).public_key()))


class Checker:
    def __init__(self):
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}
        self.base = None
        self.user = None
        self.token = None

    def call(self, command, args):
        if command not in self.commands:
            raise KeyError(f"unknown command {command}")
        return self.commands[command](args)

    def get(self, path, method="GET", body=None):
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(self.base + path, data=data, method=method)
        request.add_header("Authorization", f"Bearer {self.token}")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise

    def account_data(self, event_type):
        user = urllib.parse.quote(self.user, safe="")
        return self.get(f"/_matrix/client/v3/user/{user}/account_data/{urllib.parse.quote(event_type, safe='')}")

    def published(self):
        answer = self.get("/_matrix/client/v3/keys/query", "POST", {"device_keys": {self.user: []}})
        objects = {
            "master": (answer.get("master_keys") or {}).get(self.user),
            "self_signing": (answer.get("self_signing_keys") or {}).get(self.user),
            "user_signing": (answer.get("user_signing_keys") or {}).get(self.user),
        }
        return {usage: first_ed25519(obj) for usage, obj in objects.items()}

    def cmd_configure(self, args):
        self.base = args["base_url"].rstrip("/")
        self.user = args["user_id"]
        self.token = args["access_token"]
        return {}

    def cmd_check(self, args):
        keys = [unb64(key) for key in args.get("keys", [])]
        problems = []
        published = self.published()
        pointer = self.account_data("m.secret_storage.default_key") or {}
        default_id = pointer.get("key")
        default_key = None
        if default_id is None:
            problems.append("no default key")
        else:
            description = self.account_data(f"m.secret_storage.key.{default_id}") or {}
            parameters = description.get("passphrase") or {}
            if parameters.get("algorithm") == "m.pbkdf2":
                for passphrase in args.get("passphrases", []):
                    derived = ssss_driver.Driver().cmd_derive_key({
                        "passphrase": passphrase, "salt": parameters["salt"], "iterations": parameters["iterations"],
                        "bits": parameters.get("bits", 256),
                    })
                    keys.append(unb64(derived["key"]))
            for key in keys:
                if "iv" in description and "mac" in description:
                    check = ssss_driver.Driver().cmd_verify_key_check({"key": b64(key), "iv": description["iv"], "mac": description["mac"]})
                    if check["accepted"]:
                        default_key = key
                        break
            if default_key is None:
                problems.append("no given key is the default key")
        secrets = {}
        for usage in CROSS_SIGNING:
            name = f"m.cross_signing.{usage}"
            secrets[name] = self.judge_secret(name, default_id, default_key, published.get(usage), problems)
        backup = self.get("/_matrix/client/v3/room_keys/version")
        backup_report = None
        if backup is not None:
            auth_data = backup.get("auth_data") or {}
            master = published.get("master")
            signed = False
            signature = ((auth_data.get("signatures") or {}).get(self.user) or {}).get(f"ed25519:{master}")
            if master and signature:
                try:
                    Ed25519PublicKey.from_public_bytes(unb64(master)).verify(unb64(signature), signable(auth_data))
                    signed = True
                except (InvalidSignature, ValueError):
                    signed = False
            if not signed:
                problems.append("backup version not signed by the published master key")
            secrets[BACKUP_SECRET] = self.judge_secret(BACKUP_SECRET, default_id, default_key, auth_data.get("public_key"), problems)
            backup_report = {"version": backup.get("version"), "count": backup.get("count"), "signed_by_master": signed}
        else:
            stray = sorted(key_id for key_id in ((self.account_data(BACKUP_SECRET) or {}).get("encrypted") or {}) if key_id != default_id)
            if stray:
                problems.append(f"{BACKUP_SECRET} has copies under other keys {stray} and no backup version exists")
        return {
            "published": published, "default_key": default_id, "secrets": secrets, "backup": backup_report,
            "problems": problems, "consistent": not problems,
        }

    def judge_secret(self, name, default_id, default_key, expected_public, problems):
        content = self.account_data(name) or {}
        encrypted = content.get("encrypted") or {}
        report = {"key_ids": sorted(encrypted), "matches": False}
        others = [key_id for key_id in encrypted if key_id != default_id]
        if others:
            problems.append(f"{name} has copies under other keys {sorted(others)}")
        entry = encrypted.get(default_id) if default_id else None
        if entry is None:
            problems.append(f"{name} has no copy under the default key")
            return report
        if default_key is None:
            return report
        public = derived_public(name, decrypt_entry(name, default_key, entry))
        report["matches"] = public is not None and public == expected_public
        if not report["matches"]:
            problems.append(f"{name} under the default key does not derive the published key")
        return report

    def cmd_decrypt_with(self, args):
        """Every entry of every secret document that `key` opens, whatever key ID it is filed under, with the
        public key its plaintext derives."""
        key = unb64(args["key"])
        opened = []
        names = [f"m.cross_signing.{usage}" for usage in CROSS_SIGNING] + [BACKUP_SECRET]
        for name in names:
            content = self.account_data(name) or {}
            for key_id, entry in sorted((content.get("encrypted") or {}).items()):
                secret = decrypt_entry(name, key, entry)
                if secret is not None:
                    opened.append({"name": name, "key_id": key_id, "public": derived_public(name, secret)})
        return {"opened": opened}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    checker = Checker()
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
            emit({"id": identifier, "ok": True, "result": checker.call(command, message.get("args") or {})})
        except Exception as error:  # reported to the harness; one bad command never stops the checker
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})


if __name__ == "__main__":
    main()
