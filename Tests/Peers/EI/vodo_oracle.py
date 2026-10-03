"""The vodozemac oracle: vodozemac 0.10 primitives driven over JSON lines (EI 4.1 level L2, 4.4).

Fabric's Olm and Megolm are checked against this peer case by case. Requests arrive on standard input,
answers leave on standard output, logs go to standard error, and the peer exits when standard input closes
(the harness lifeline).

    -> {"id": 7, "cmd": "session_decrypt", "args": {"session": 3, "type": 1, "body": "Awog..."}}
    <- {"id": 7, "ok": true, "result": {"accepted": true, "plaintext": "aGk"}}

Binary values travel as unpadded standard Base64. Objects live in a handle table. A rejection by vodozemac
is data, not a protocol failure: results carry "accepted": false and the exception's class and message, so
a test can compare vodozemac's accept/reject decision with Fabric's for the same bytes.

Besides the plain vodozemac calls, the oracle can build vodozemac objects from given secrets and ratchet
state ("account_from_secrets", "session_from_state", "group_new" with a ratchet) and read a session's state
back ("session_state"). It does so through vodozemac's own pickle format (AES-256-CBC and a truncated
HMAC-SHA-256 keyed by HKDF with info "Pickle", over a serde JSON document), so the objects are vodozemac's
real types with chosen contents: a twin of a Fabric session decides every later message by vodozemac's
rules, from exactly the state Fabric holds.

Commands: account_new, account_from_secrets, session_outbound, session_inbound, session_encrypt,
session_decrypt, session_from_state, session_state, session_id, group_new, group_encrypt, group_session_key,
inbound_group_new, inbound_group_import, inbound_group_decrypt, inbound_group_export, ed25519_verify,
ed25519_parse, curve25519_parse, many, shutdown.
"""

import base64
import json
import logging
import sys

import vodozemac as v
from Crypto.Cipher import AES
from Crypto.Hash import HMAC, SHA256
from Crypto.Protocol.KDF import HKDF
from Crypto.Util.Padding import pad, unpad

LOG = logging.getLogger("vodo-oracle")
PICKLE_KEY = bytes(range(32))


def b64(data):
    return base64.b64encode(bytes(data)).decode("ascii").rstrip("=")


def unb64(text):
    return base64.b64decode(text + "=" * (-len(text) % 4), validate=True)


def pickle_keys():
    derived = HKDF(PICKLE_KEY, 80, b"\x00" * 32, SHA256, context=b"Pickle")
    return derived[:32], derived[32:64], derived[64:]


def open_pickle(pickled):
    aes_key, mac_key, iv = pickle_keys()
    raw = unb64(pickled)
    tag = HMAC.new(mac_key, digestmod=SHA256)
    tag.update(raw[:-8])
    if tag.digest()[:8] != raw[-8:]:
        raise ValueError("pickle MAC mismatch")
    return json.loads(unpad(AES.new(aes_key, AES.MODE_CBC, iv).decrypt(raw[:-8]), 16))


def seal_pickle(document):
    aes_key, mac_key, iv = pickle_keys()
    ciphertext = AES.new(aes_key, AES.MODE_CBC, iv).encrypt(pad(json.dumps(document).encode(), 16))
    tag = HMAC.new(mac_key, digestmod=SHA256)
    tag.update(ciphertext)
    return b64(ciphertext + tag.digest()[:8])


def rejection(error):
    return {"accepted": False, "error": f"{type(error).__name__}: {error}"}


class Oracle:
    """The handle table and the commands."""

    def __init__(self):
        self.objects = {}
        self.next_handle = 1
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}

    def keep(self, value):
        handle = self.next_handle
        self.next_handle += 1
        self.objects[handle] = value
        return handle

    def get(self, handle):
        return self.objects[int(handle)]

    def call(self, command, args):
        if command not in self.commands:
            raise KeyError(f"unknown command {command}")
        return self.commands[command](args)

    @staticmethod
    def clone_session(session):
        return v.Session.from_pickle(session.pickle(PICKLE_KEY), PICKLE_KEY)

    @staticmethod
    def clone_account(account):
        return v.Account.from_pickle(account.pickle(PICKLE_KEY), PICKLE_KEY)

    # Accounts

    def cmd_account_new(self, args):
        account = v.Account()
        account.generate_one_time_keys(int(args.get("one_time_keys", 0)))
        keys = [key.to_base64() for key in account.one_time_keys.values()]
        return {
            "account": self.keep(account),
            "identity_key": account.curve25519_key.to_base64(),
            "ed25519_key": account.ed25519_key.to_base64(),
            "one_time_keys": keys,
        }

    def cmd_account_from_secrets(self, args):
        identity = unb64(args["identity_secret"])
        seed = unb64(args["signing_seed"])
        secrets = [unb64(text) for text in args.get("one_time_secrets", [])]
        publics = [v.Curve25519SecretKey.from_bytes(secret).public_key().to_bytes() for secret in secrets]
        document = {
            "signing_key": {"Normal": list(seed)},
            "diffie_hellman_key": list(identity),
            "one_time_keys": {
                "next_key_id": len(secrets),
                "public_keys": {str(index): list(key) for index, key in enumerate(publics)},
                "private_keys": {str(index): list(key) for index, key in enumerate(secrets)},
            },
            "fallback_keys": {"key_id": 0, "fallback_key": None, "previous_fallback_key": None},
        }
        account = v.Account.from_pickle(seal_pickle(document), PICKLE_KEY)
        return {
            "account": self.keep(account),
            "identity_key": account.curve25519_key.to_base64(),
            "ed25519_key": account.ed25519_key.to_base64(),
        }

    # Olm sessions

    def cmd_session_outbound(self, args):
        account = self.get(args["account"])
        try:
            identity = v.Curve25519PublicKey.from_base64(args["identity_key"])
            one_time = v.Curve25519PublicKey.from_base64(args["one_time_key"])
            session = account.create_outbound_session(identity, one_time)
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True, "session": self.keep(session), "session_id": session.session_id}

    def cmd_session_inbound(self, args):
        account = self.get(args["account"])
        if args.get("isolated", False):
            account = self.clone_account(account)
        try:
            identity = v.Curve25519PublicKey.from_base64(args["identity_key"])
            message = v.AnyOlmMessage.from_parts(0, unb64(args["body"])).to_pre_key()
            if message is None:
                raise ValueError("not a pre-key message")
            session, plaintext = account.create_inbound_session(identity, message)
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {
            "accepted": True,
            "session": self.keep(session),
            "session_id": session.session_id,
            "plaintext": b64(plaintext),
        }

    def cmd_session_encrypt(self, args):
        message_type, body = self.get(args["session"]).encrypt(unb64(args["plaintext"])).to_parts()
        return {"type": message_type, "body": b64(body)}

    def cmd_session_decrypt(self, args):
        session = self.get(args["session"])
        if args.get("isolated", False):
            session = self.clone_session(session)
        try:
            message = v.AnyOlmMessage.from_parts(int(args["type"]), unb64(args["body"]))
            plaintext = session.decrypt(message)
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True, "plaintext": b64(plaintext)}

    def cmd_session_id(self, args):
        return {"session_id": self.get(args["session"]).session_id}

    def cmd_session_from_state(self, args):
        state = args["state"]
        sending = state["sending"]
        if sending["type"] == "active":
            sending_document = {
                "type": "active",
                "parent_ratchet_key": None,
                "ratchet_count": {"Known": 0},
                "active_ratchet": {
                    "root_key": list(unb64(sending["root_key"])),
                    "ratchet_key": list(unb64(sending["ratchet_secret"])),
                },
                "symmetric_key_ratchet": {"key": list(unb64(sending["chain_key"])), "index": sending["chain_index"]},
            }
        else:
            sending_document = {
                "type": "inactive",
                "root_key": {"key": list(unb64(sending["root_key"]))},
                "ratchet_key": list(unb64(sending["remote_ratchet_key"])),
                "ratchet_count": {"Known": 0},
            }
        chains = [
            {
                "ratchet_key": list(unb64(chain["ratchet_key"])),
                "hkdf_ratchet": {"key": list(unb64(chain["chain_key"])), "index": chain["chain_index"]},
                "skipped_message_keys": {
                    "inner": [{"key": list(unb64(key["key"])), "index": key["index"]} for key in chain["skipped"]]
                },
                "ratchet_count": {"Known": 0},
            }
            for chain in state["receiving"]
        ]
        document = {
            "session_keys": {
                "identity_key": list(unb64(state["identity_key"])),
                "base_key": list(unb64(state["base_key"])),
                "one_time_key": list(unb64(state["one_time_key"])),
            },
            "sending_ratchet": sending_document,
            "receiving_chains": {"inner": chains},
            "config": {"version": "V1"},
        }
        session = v.Session.from_pickle(seal_pickle(document), PICKLE_KEY)
        return {"session": self.keep(session), "session_id": session.session_id}

    def cmd_session_state(self, args):
        document = open_pickle(self.get(args["session"]).pickle(PICKLE_KEY))
        keys = document["session_keys"]
        sending = document["sending_ratchet"]
        if sending["type"] == "active":
            sending_state = {
                "type": "active",
                "root_key": b64(sending["active_ratchet"]["root_key"]),
                "ratchet_secret": b64(sending["active_ratchet"]["ratchet_key"]),
                "chain_key": b64(sending["symmetric_key_ratchet"]["key"]),
                "chain_index": sending["symmetric_key_ratchet"]["index"],
            }
        else:
            sending_state = {
                "type": "inactive",
                "root_key": b64(sending["root_key"]["key"]),
                "remote_ratchet_key": b64(sending["ratchet_key"]),
            }
        receiving = [
            {
                "ratchet_key": b64(chain["ratchet_key"]),
                "chain_key": b64(chain["hkdf_ratchet"]["key"]),
                "chain_index": chain["hkdf_ratchet"]["index"],
                "skipped": [{"index": key["index"], "key": b64(key["key"])} for key in chain["skipped_message_keys"]["inner"]],
            }
            for chain in document["receiving_chains"]["inner"]
        ]
        return {
            "state": {
                "identity_key": b64(keys["identity_key"]),
                "base_key": b64(keys["base_key"]),
                "one_time_key": b64(keys["one_time_key"]),
                "sending": sending_state,
                "receiving": receiving,
            }
        }

    # Megolm

    def cmd_group_new(self, args):
        if "ratchet" in args:
            document = {
                "ratchet": {"inner": list(unb64(args["ratchet"])), "counter": int(args.get("index", 0))},
                "signing_key": {"Normal": list(unb64(args["seed"]))},
                "config": {"version": "V1"},
            }
            group = v.GroupSession.from_pickle(seal_pickle(document), PICKLE_KEY)
        else:
            group = v.GroupSession()
        return {
            "group": self.keep(group),
            "session_id": group.session_id,
            "session_key": group.session_key.to_base64(),
            "index": group.message_index,
        }

    def cmd_group_encrypt(self, args):
        group = self.get(args["group"])
        return {"body": group.encrypt(unb64(args["plaintext"])).to_base64(), "next_index": group.message_index}

    def cmd_group_session_key(self, args):
        group = self.get(args["group"])
        return {"session_key": group.session_key.to_base64(), "index": group.message_index}

    def inbound_result(self, session):
        return {
            "accepted": True,
            "inbound": self.keep(session),
            "session_id": session.session_id,
            "first_known_index": session.first_known_index,
        }

    def cmd_inbound_group_new(self, args):
        try:
            session = v.InboundGroupSession(v.SessionKey(args["session_key"]))
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return self.inbound_result(session)

    def cmd_inbound_group_import(self, args):
        try:
            session = v.InboundGroupSession.import_session(v.ExportedSessionKey(args["exported"]))
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return self.inbound_result(session)

    def cmd_inbound_group_decrypt(self, args):
        session = self.get(args["inbound"])
        try:
            decrypted = session.decrypt(v.MegolmMessage.from_bytes(unb64(args["body"])))
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True, "plaintext": b64(decrypted.plaintext), "index": decrypted.message_index}

    def cmd_inbound_group_export(self, args):
        exported = self.get(args["inbound"]).export_at(int(args["index"]))
        if exported is None:
            return {"accepted": False, "error": "export_at returned None"}
        return {"accepted": True, "exported": exported.to_base64()}

    # Keys and signatures

    def cmd_ed25519_parse(self, args):
        try:
            v.Ed25519PublicKey.from_base64(args["key"])
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True}

    def cmd_curve25519_parse(self, args):
        try:
            v.Curve25519PublicKey.from_base64(args["key"])
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True}

    def cmd_ed25519_verify(self, args):
        try:
            key = v.Ed25519PublicKey.from_base64(args["key"])
            signature = v.Ed25519Signature.from_base64(args["signature"])
            key.verify_signature(unb64(args["message"]), signature)
        except Exception as error:  # every vodozemac refusal is a reported decision
            return rejection(error)
        return {"accepted": True}

    def cmd_many(self, args):
        return {"results": [self.call(args["cmd"], item) for item in args["items"]]}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    oracle = Oracle()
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
            emit({"id": identifier, "ok": True, "result": oracle.call(command, message.get("args") or {})})
        except Exception as error:  # reported to the harness; one bad command never stops the peer
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})


if __name__ == "__main__":
    main()
