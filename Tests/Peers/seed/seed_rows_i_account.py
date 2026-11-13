"""Seeds a server with the large account of acceptance rows I1 to I3 (``fill`` in
``scripts/acceptance/large_account.py``, the module the rows use, called unchanged): 385 joined rooms (300 small, 60
encrypted of 20 members, 20 direct, one room of 10,000 messages) and 4 spaces, so the first sync of that account
compares on tuwunel and Synapse like for like.

``fill`` registers through ``matrix.register``, which answers whatever stages the server asks for (tuwunel: the token;
Synapse: the token, then ``m.login.dummy``); this script hands it the server's registration token and writes the
manifest in the shape ``LargeAccountManifest`` reads (``fill``'s own manifest is kept under ``fill``). The big room and
the spaces are listed among the small rooms, without members, so ``rooms`` counts every joined room.
``large_account`` needs only the standard library and ``matrix``, both in ``scripts/acceptance``, which this script puts
on its path; it imports nothing of the acceptance runner or its rows.

    python seed_rows_i_account.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json
"""

import argparse
import json
import os
import sys

ACCEPTANCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "scripts", "acceptance")
sys.path.insert(0, os.path.abspath(ACCEPTANCE))

import large_account  # noqa: E402


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--registration-token", required=True)
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args()
    filled = large_account.fill(args.homeserver.rstrip("/"), args.registration_token)
    users = [{"user_id": u["user_id"], "device_id": u["device_id"], "access_token": u["token"], "password": u["password"]}
             for u in filled["users"]]
    others = filled["small_rooms"] + [filled["big_room"]] + filled["spaces"]
    manifest = {
        "users": users, "main": filled["main"], "peer": filled["peer"], "encrypted_rooms": filled["encrypted_rooms"],
        "small_rooms": others, "small_room_members": [[] for _ in others], "direct_rooms": filled["direct_rooms"],
        "fill": filled,
    }
    with open(args.manifest, "w") as out:
        json.dump(manifest, out, indent=1)


if __name__ == "__main__":
    main()
