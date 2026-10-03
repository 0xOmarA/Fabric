"""Secret-storage driver: the spec's secret storage cipher and key representation composed in Python (EI 4.1
level L3, 4.4).

Written from the spec text only (client-server "Secrets": `m.secret_storage.v1.aes-hmac-sha2`, "Deriving
keys from passphrases"; appendix "Cryptographic key representation"), with pycryptodome for HKDF, AES-CTR,
HMAC and PBKDF2 and Python integers for base58. It shares no code with Fabric, so agreement checks Fabric's
reading of the spec against an independent one; a misreading shared by both would still pass, which is
what level L3 means.

Protocol as for the other EI peers: JSON lines on standard input and output, unpadded standard Base64 for
binary values, decisions reported as "accepted": true/false with a reason.

Commands: encrypt_secret, decrypt_secret, key_check, verify_key_check, derive_key, recovery_encode,
base58_encode, recovery_decode, many, shutdown.
"""

import base64
import hmac
import json
import logging
import sys

from Crypto.Cipher import AES
from Crypto.Hash import HMAC, SHA256, SHA512
from Crypto.Protocol.KDF import HKDF, PBKDF2
from Crypto.Util import Counter

LOG = logging.getLogger("ssss-driver")
ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def b64(data):
    return base64.b64encode(bytes(data)).decode("ascii").rstrip("=")


def unb64(text):
    return base64.b64decode(text + "=" * (-len(text) % 4), validate=True)


def derive(key, name):
    """64 HKDF-SHA-256 bytes with 32 zero bytes of salt and the secret name as info: AES key, MAC key."""
    derived = HKDF(key, 64, b"\x00" * 32, SHA256, context=name.encode("utf-8"))
    return derived[:32], derived[32:]


def ctr(aes_key, iv):
    return AES.new(aes_key, AES.MODE_CTR, counter=Counter.new(128, initial_value=int.from_bytes(iv, "big")))


def mac_of(mac_key, data):
    return HMAC.new(mac_key, data, SHA256).digest()


def rejection(reason):
    return {"accepted": False, "error": reason}


class Driver:
    def __init__(self):
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}

    def call(self, command, args):
        if command not in self.commands:
            raise KeyError(f"unknown command {command}")
        return self.commands[command](args)

    def cmd_encrypt_secret(self, args):
        aes_key, mac_key = derive(unb64(args["key"]), args["name"])
        ciphertext = ctr(aes_key, unb64(args["iv"])).encrypt(unb64(args["plaintext"]))
        return {"ciphertext": b64(ciphertext), "mac": b64(mac_of(mac_key, ciphertext))}

    def cmd_decrypt_secret(self, args):
        aes_key, mac_key = derive(unb64(args["key"]), args["name"])
        ciphertext = unb64(args["ciphertext"])
        if not hmac.compare_digest(mac_of(mac_key, ciphertext), unb64(args["mac"])):
            return rejection("bad mac")
        return {"accepted": True, "plaintext": b64(ctr(aes_key, unb64(args["iv"])).decrypt(ciphertext))}

    def cmd_key_check(self, args):
        aes_key, mac_key = derive(unb64(args["key"]), "")
        ciphertext = ctr(aes_key, unb64(args["iv"])).encrypt(b"\x00" * 32)
        return {"mac": b64(mac_of(mac_key, ciphertext))}

    def cmd_verify_key_check(self, args):
        expected = unb64(self.cmd_key_check(args)["mac"])
        return {"accepted": hmac.compare_digest(expected, unb64(args["mac"]))}

    def cmd_derive_key(self, args):
        bits = int(args.get("bits", 256))
        key = PBKDF2(args["passphrase"].encode("utf-8"), args["salt"].encode("utf-8"), bits // 8,
                     count=int(args["iterations"]), hmac_hash_module=SHA512)
        return {"key": b64(key)}

    def cmd_recovery_encode(self, args):
        data = b"\x8b\x01" + unb64(args["key"])
        parity = 0
        for byte in data:
            parity ^= byte
        return self.cmd_base58_encode({"bytes": b64(data + bytes([parity]))})

    def cmd_base58_encode(self, args):
        """Any byte string in the representation's base58 and grouping, for crafting malformed keys."""
        data = unb64(args["bytes"])
        number = int.from_bytes(data, "big")
        digits = ""
        while number > 0:
            number, remainder = divmod(number, 58)
            digits = ALPHABET[remainder] + digits
        digits = "1" * (len(data) - len(data.lstrip(b"\x00"))) + digits
        return {"text": " ".join(digits[i:i + 4] for i in range(0, len(digits), 4))}

    def cmd_recovery_decode(self, args):
        text = "".join(args["text"].split())
        if any(character not in ALPHABET for character in text):
            return rejection("character")
        number = 0
        for character in text:
            number = number * 58 + ALPHABET.index(character)
        zeros = len(text) - len(text.lstrip("1"))
        body = number.to_bytes((number.bit_length() + 7) // 8, "big") if number else b""
        data = b"\x00" * zeros + body
        if len(data) != 35:
            return rejection("length")
        if data[:2] != b"\x8b\x01":
            return rejection("prefix")
        parity = 0
        for byte in data:
            parity ^= byte
        if parity != 0:
            return rejection("parity")
        return {"accepted": True, "key": b64(data[2:34])}

    def cmd_many(self, args):
        return {"results": [self.call(args["cmd"], item) for item in args["items"]]}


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
        except Exception as error:  # reported to the harness; one bad command never stops the driver
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})


if __name__ == "__main__":
    main()
