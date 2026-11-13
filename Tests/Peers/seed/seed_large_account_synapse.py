"""Seeds Synapse with the large account of ``seed_large_account.py``: the same users, rooms and messages, the same
arguments and manifest. Synapse's registration flow is the registration token followed by ``m.login.dummy``, where
tuwunel registers after the token, so this script answers that stage and leaves the tuwunel script (whose hash names
the tuwunel template) unchanged.

    python seed_large_account_synapse.py --homeserver http://127.0.0.1:8008 --registration-token TOKEN --manifest out.json \\
        --users 150 --rooms 500 --encrypted-rooms 50
"""

import importlib.util
import os

_spec = importlib.util.spec_from_file_location("seed_large_account", os.path.join(os.path.dirname(os.path.abspath(__file__)), "seed_large_account.py"))
base = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(base)


async def register(self, localpart, password, registration_token):
    body = {"username": localpart, "password": password, "inhibit_login": False}
    status, first = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
    if status == 200:
        return first
    body["auth"] = {"type": "m.login.registration_token", "token": registration_token, "session": first["session"]}
    status, answer = await self.call("POST", "/_matrix/client/v3/register", body=body, accept=(200, 401))
    if status == 401:
        body["auth"] = {"type": "m.login.dummy", "session": first["session"]}
        _, answer = await self.call("POST", "/_matrix/client/v3/register", body=body)
    return answer


base.Server.register = register

if __name__ == "__main__":
    base.main()
