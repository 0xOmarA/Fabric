"""D9: verify this Mac with another device of the account, from the first-run page and from Settings, the way the owner
did on 13 November with Element, judged from outside.

The account is built outside the app, as the owner's is: alice's phone (a matrix-nio device, vodozemac underneath,
Tests/Peers/EI) publishes a cross-signing identity and signs itself; secret storage and a key backup are made under a
new recovery key by the EI identity driver (Tests/Peers/EI/identity_driver.py, written from the spec). The phone then
plays the other client: it reads the Mac's to-device verification messages and answers them as the spec has a client
do, computing the SAS and the MACs with vodozemac. Like the owner's Element it sends the three cross-signing keys when
the Mac asks and never the backup key. Nothing here shares code with Fabric or comes from Element.

1. Fabric signs in; the first-run page offers Verify this Mac. Use Another Device sends ONE request (`from_device`, a
   millisecond `timestamp` within the spec's window, `m.sas.v1` among the methods). The flow shows as one sheet in
   front of the first-run page, never as a window of its own behind it.
2. Cancel on that sheet sends `m.key.verification.cancel` with `m.user` to the phone at once and closes the sheet, showing
   no failed step (DESIGN 3.14.10).
3. Skip, then Settings › Privacy & security › Verify This Mac… › Use Another Device: one new request; its sheet is on the main window, in
   front. The phone answers ready, the user picks Compare Emoji, the emoji match the phone's, both MACs check, both send
   done; the phone sends the three cross-signing keys only.
4. The sheet ends within seconds with "Verified.": the backup key is fetched apart from the flow, so the sheet never
   waits for it. The server lists the Mac signed by alice's self-signing key, and
   Settings says This Mac is verified.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import nio_peers
import matrix
import rows_d3 as d3
import rows_d4 as d4
import rows_d7 as d7
import steps
from kit import Row, row

REQUEST = "m.key.verification.request"
# The waiting line names the other device since the named verification sheets (11-21, 11-23): "Waiting for your other
# device to accept…", or "Waiting for “<its name>” to accept…".
WAITING = ("Waiting for ", " to accept")
CHOOSE = "Choose how to verify"
NO_BACKUP_KEY = "This Mac is verified. Your other device didn't send the key to your key backup"
# How the sheet ends once the cross-signing keys are in (VerificationCopy.end(.verified)).
VERIFIED = "Verified."
CROSS_SIGNING = ("m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing")
BACKUP = "m.megolm_backup.v1"
# The spec's window for a request's timestamp: no more than ten minutes old and five minutes in the future.
REQUEST_WINDOW_MS = (10 * 60 * 1000, 5 * 60 * 1000)


def to_device(peer: nio_peers.NioPeer, kind: str, sender: str, device: str) -> List[Dict[str, Any]]:
    """The to-device messages of `kind` from `sender`'s `device` the phone's syncs delivered so far."""
    found = []
    for _, event in peer.events():
        data = event.get("data", {})
        content = data.get("content") or {}
        if (event.get("event") == "to_device" and data.get("event_type") == kind and data.get("sender") == sender
                and (content.get("from_device") or content.get("requesting_device_id")) == device):
            found.append(content)
    return found


def requests_from(peer: nio_peers.NioPeer, user: matrix.User, mac: str) -> List[Dict[str, Any]]:
    peer.sync()
    return to_device(peer, REQUEST, user.user_id, mac)


# Seconds after a verification request before the requests at the phone are counted, the phone syncing each second.
REQUEST_QUIET_S = 15


def settled_requests(peer: nio_peers.NioPeer, user: matrix.User, mac: str) -> int:
    """How many verification requests from the Mac the phone holds once it has synced for REQUEST_QUIET_S seconds."""
    quiet = time.monotonic()
    while time.monotonic() - quiet < REQUEST_QUIET_S:
        requests_from(peer, user, mac)
        time.sleep(1)
    return len(requests_from(peer, user, mac))


def surfaces(tree: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """Every verification surface in one tree read: sheets and windows named "Verify"."""
    # Named by its subject since the named sheets (11-21): "Verify This Mac", "Verify “<device>”"; "Verify" alone
    # without one.
    return [n for n in tree if n.get("role") in ("AXSheet", "AXWindow")
            and (n.get("title") == steps.VERIFICATION_TITLE or str(n.get("title") or "").startswith(steps.VERIFICATION_TITLE + " "))]


def first_run_sheet(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The sheet holding a first-run page, by the page titles it shows."""
    for sheet in (n for n in tree if n.get("role") == "AXSheet"):
        inside = [n for n in tree if n["path"].startswith(sheet["path"] + "/")]
        if any((n.get("value") or n.get("title")) in steps.FIRST_RUN_SKIP for n in inside):
            return sheet
    return None


def placement(app: kit.App) -> Dict[str, Any]:
    """Where the verification surface is, read in one tree: how many there are, their role, the window or sheet each is
    on, and which top-level window is in front (the first the app lists)."""
    tree = app.tree()
    shown = surfaces(tree)
    tops = [n for n in tree if n.get("role") == "AXWindow" and "/" not in n["path"]]
    pages = first_run_sheet(tree)
    return {
        "count": len(shown), "roles": [n["role"] for n in shown], "paths": [n["path"] for n in shown],
        "front": (tops[0].get("title") if tops else None), "front_path": (tops[0]["path"] if tops else ""),
        "on_pages": bool(pages and shown and shown[0]["path"].startswith(pages["path"] + "/")),
        "pages": pages["path"] if pages else None,
    }


def answer_secrets(t: Row, phone: nio_peers.NioPeer, alice: matrix.User, mac: str) -> List[str]:
    """Waits for the Mac's four secret requests at the phone and answers the three cross-signing ones, as the owner's
    Element did; returns the names the Mac asked for."""
    asked = t.wait("the Mac's m.secret.request to the phone for each secret",
                   lambda: (lambda found: found if len({r.get("name") for r in found}) >= 3 else None)(
                       [r for r in requests_of(phone, alice, mac) if r.get("action") == "request"]), 90, interval=0.5)
    names = sorted({r.get("name") for r in asked})
    for request in asked:
        if request.get("name") in CROSS_SIGNING:
            phone.call("ext_ei_secret_send", request_id=request["request_id"], name=request["name"], user=alice.user_id,
                       device=mac)
    return names


def requests_of(phone: nio_peers.NioPeer, alice: matrix.User, mac: str) -> List[Dict[str, Any]]:
    phone.sync()
    return to_device(phone, "m.secret.request", alice.user_id, mac)



def waiting_shown(app: kit.App) -> Optional[List[str]]:
    """The verification sheet's texts while it waits for the other device to accept (`WAITING`), else None."""
    texts = d3.sheet_texts(d3.sheet_nodes(app))
    return texts if any(s.startswith(WAITING[0]) and WAITING[1] in s for s in texts) else None


@row("D9", "Verify this Mac with another device from first run and from Settings: one request, in front, ends at once",
     unlocked=True)
def d9(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    host = nio_peers.NioHost(t)
    oracle = d7.Oracle(t)
    table = d3.nio_emoji_table()

    # The account as the owner's: the phone holds the identity; secret storage and a backup exist.
    phone = host.open(alice, "alice's phone")
    identity = phone.call("ext_ei_verify_identity", password=alice.password)
    built = oracle.call("build", base=server.url, user_id=alice.user_id, token=alice.token, password=alice.password,
                        seeds=identity["seeds"], sessions=[])
    t.check(bool(built.get("version")),
            f"outside the app: alice's phone {phone.device_id} published a cross-signing identity and signed itself; "
            f"secret storage and key backup {built.get('version')} exist under a recovery key")

    # 1. First run: Use Another Device sends one request, whose sheet is in front of the page.
    app = t.launch(agent=False)
    mac = steps.sign_in(t, app, server, alice, keep_first_run=True)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, mac), 90)
    t.wait("the first-run page Verify this Mac", lambda: steps.first_run_page(app) == "Verify this Mac" or None, 60)
    phone.call("ext_ei_nio_track", user=alice.user_id)
    app.press("role=AXButton;exact=Use Another Device")
    first = t.wait("the Mac's verification request at the phone", lambda: requests_from(phone, alice, mac) or None, 90)
    request = first[0]
    now_ms = int(time.time() * 1000)
    age = now_ms - int(request.get("timestamp", 0))
    t.check("m.sas.v1" in request.get("methods", []) and request.get("transaction_id")
            and -REQUEST_WINDOW_MS[1] <= age <= REQUEST_WINDOW_MS[0],
            f"Use Another Device sent m.key.verification.request from {request.get('from_device')} offering "
            f"{request.get('methods')}, timestamp {age} ms old, transaction {str(request.get('transaction_id'))[:12]}…")
    t.wait("the verification sheet waiting for the other device", lambda: waiting_shown(app), 60)
    seen = placement(app)
    # First run shows inline in the window after the first sign-in since 11-27 (rows-k6n-first-run-inline): the
    # surface is a sheet on the first-run pages' sheet where there is one, else on the front window.
    on_front = bool(seen["paths"]) and seen["paths"][0].startswith(seen["front_path"] + "/")
    t.check(seen["count"] == 1 and seen["roles"] == ["AXSheet"] and (seen["on_pages"] or (seen["pages"] is None and on_front)),
            f"first run: one verification surface ({seen['roles']}) on the first-run page's sheet {seen['pages']} or, "
            f"first run being inline, on the front window “{seen['front']}” (paths {seen['paths']}); no window of its own")
    try:
        app.press("role=AXButton;exact=Use Another Device")  # Accessibility reaches the page's button under the sheet
    except kit.Fail as failure:
        raise kit.Fail(f"the page's Use Another Device could not be pressed a second time while the sheet covers it, "
                       f"so “one request per flow” was not tested: {failure}") from None
    count = settled_requests(phone, alice, mac)
    t.check(count == 1, f"one request in all {REQUEST_QUIET_S} s and several phone syncs after a second press at the "
                        f"page: the phone saw {count}")

    # 2. Cancel on the sheet cancels at the phone at once.
    flow = d3.PeerFlow(t, phone, alice, mac, None, request["transaction_id"])
    d3.press_in_sheet(t, app, "Cancel")
    cancel = flow.take("m.key.verification.cancel", timeout=30)
    t.check(cancel.get("code") == "m.user", f"Cancel sent m.key.verification.cancel {cancel.get('code')} to the phone")
    # The sheet's own Cancel cancels with m.user and closes the sheet, showing no failed step (DESIGN 3.14.10, as Apple's
    # sheets do); "You cancelled the verification." is only for a cancel from anywhere other than the open sheet.
    t.wait("the verification sheet to close on its own Cancel", lambda: not surfaces(app.tree()) or None, 30)
    t.check(not any("You cancelled" in str(kit.name_of(n) or n.get("value") or "") for n in app.tree()),
            "no failed step is shown after the sheet's own Cancel")

    # 3. Skip, then Settings › Verify This Mac…: one new request, its sheet on the main window, in front.
    steps.skip_first_run(t, app)
    app.wait_for("the main window", 60, role="AXRadioButton", label="Home")
    d7.open_privacy(t, app)
    # Before it is verified, the pane says so: a pane that always reads "This Mac is verified." would pass otherwise.
    before = t.wait("Privacy & security to say whether this Mac is verified",
                    lambda: [s for s in d7.settings_texts(app) if s.startswith(("This Mac isn't verified", "This Mac is verified"))]
                    or None, 60)
    t.check(any(s.startswith("This Mac isn't verified") for s in before) and "This Mac is verified." not in before,
            f"before the verification Privacy & security says “{before[0]}”")
    d7.press_in_settings(t, app, "Verify This Mac…")
    # Verify This Mac… first asks how (Use Another Device, Use Recovery Key, Cancel) where the account has a recovery key.
    other = t.wait("Verify This Mac's choice of Use Another Device", lambda: next(
        (n for n in app.tree() if n.get("role") == "AXButton" and kit.name_of(n) == "Use Another Device" and n.get("enabled", True)), None), 30)
    app.press(f"path={other['path']}")
    second = t.wait("a new request at the phone", lambda: (lambda all_: all_[1:] or None)(requests_from(phone, alice, mac)), 90)
    count = settled_requests(phone, alice, mac) - 1
    t.check(count == 1, f"Verify This Mac… sent one request ({count} new, counted {REQUEST_QUIET_S} s and several "
                        f"phone syncs after the first arrived)")
    request = second[0]
    t.wait("the verification sheet on the main window", lambda: waiting_shown(app), 60)
    seen = placement(app)
    t.check(seen["count"] == 1 and seen["roles"] == ["AXSheet"] and seen["paths"][0].startswith(seen["front_path"] + "/"),
            f"Settings: one verification surface ({seen['roles']}) on the front window “{seen['front']}” "
            f"({seen['paths']})")
    flow = d3.PeerFlow(t, phone, alice, mac, None, request["transaction_id"])
    flow.send("m.key.verification.ready", {"from_device": phone.device_id, "methods": d3.METHODS})
    t.wait("the sheet's method choice", lambda: d3.method_choice_shown(app), 60)
    d3.press_in_sheet(t, app, "Compare Emoji")
    start = flow.take("m.key.verification.start")
    phone.call("ext_ei_nio_forget", txn=flow.id)  # the phone speaks this flow itself; nio's own SAS must not answer it
    t.check(start.get("method") == "m.sas.v1" and "hkdf-hmac-sha256.v2" in start.get("message_authentication_codes", [])
            and "curve25519-hkdf-sha256" in start.get("key_agreement_protocols", []) and start.get("from_device") == mac,
            f"Compare Emoji sent m.key.verification.start m.sas.v1 with {start.get('key_agreement_protocols')}, "
            f"{start.get('hashes')}, {start.get('message_authentication_codes')}, {start.get('short_authentication_string')}")
    phone_key = phone.call("ext_ei_sas_create", txn=flow.id)["key"]
    commitment = phone.call("ext_ei_sas_commitment", txn=flow.id, start=start)["commitment"]
    flow.send("m.key.verification.accept", {
        "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
        "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
        "commitment": commitment})
    mac_key = flow.take("m.key.verification.key")["key"]
    flow.send("m.key.verification.key", {"key": phone_key})
    phone.call("ext_ei_sas_establish", txn=flow.id, key=mac_key)
    codes = phone.call("ext_ei_sas_codes", txn=flow.id, starter=[alice.user_id, mac, mac_key],
                       accepter=[alice.user_id, phone.device_id, phone_key])
    expected = [table[i] for i in codes["emoji"]]
    shown, _ = t.wait("seven emoji in the sheet", lambda: d3.sheet_emoji(app, table), 60)
    t.check([d3.plain(e) for e in shown] == [d3.plain(e) for e, _ in expected],
            f"the sheet shows {' '.join(shown)}; vodozemac on the phone computes {' '.join(e for e, _ in expected)}")
    phone_mac = phone.call("ext_ei_sas_mac", txn=flow.id, sender=[alice.user_id, phone.device_id], receiver=[alice.user_id, mac],
                           keys=[[f"ed25519:{phone.device_id}", identity["device_key"]],
                                 [f"ed25519:{identity['master']}", identity["master"]]])["content"]
    phone_mac.pop("transaction_id", None)
    flow.send("m.key.verification.mac", phone_mac)
    d3.press_in_sheet(t, app, "They Match")
    app_mac = flow.take("m.key.verification.mac")
    listed = d3.keys_of(alice, alice.user_id).get("device_keys", {}).get(alice.user_id, {}).get(mac, {})
    known = {f"ed25519:{mac}": listed.get("keys", {}).get(f"ed25519:{mac}")}
    if f"ed25519:{identity['master']}" in app_mac.get("mac", {}):
        known[f"ed25519:{identity['master']}"] = identity["master"]
    checked = phone.call("ext_ei_sas_check_mac", txn=flow.id, sender=[alice.user_id, mac],
                         receiver=[alice.user_id, phone.device_id], mac=app_mac, expected=known)
    t.check(checked.get("accepted"), f"vodozemac on the phone accepts the Mac's MAC over {sorted(app_mac.get('mac', {}))}"
            + ("" if checked.get("accepted") else f": {checked.get('error')}"))
    done = flow.take("m.key.verification.done")
    t.note(f"the Mac sent m.key.verification.done after its MAC ({done or 'empty content'})")
    flow.send("m.key.verification.done", {})

    # 4. The phone sends the three cross-signing keys and not the backup key; the sheet ends at once and says so.
    names = answer_secrets(t, phone, alice, mac)
    answered = time.monotonic()
    t.check(set(CROSS_SIGNING) <= set(names), f"the Mac asked the phone for {names}")
    # Self-verification asks for the three cross-signing keys only; the backup key is fetched by its own job with its own
    # lifetime (VerificationMachine+Completion.requestingSecrets, since 16afefe921, 11-19), so the sheet ends "Verified."
    # as soon as the cross-signing keys are in, never waiting for the backup key.
    words = t.wait("the sheet to say Verified.", lambda: d3.sheet_says(app, VERIFIED), 60, interval=0.5)
    took = time.monotonic() - answered
    t.check(took < 20 and not any(NO_BACKUP_KEY in w for w in words),
            f"{took:.1f} s after the phone's last key the sheet says {words} (it does not wait for the backup key)")
    # The signature itself, checked with vodozemac under the published self-signing key (rows_d4.identity), not only a
    # signature labelled with that key's ID.
    vodozemac = d4.Oracle(t)
    signed = t.wait("the server to list the Mac signed by alice's self-signing key, the signature valid",
                    lambda: (lambda s: s if s["devices"][mac]["signed"] else None)(
                        d4.identity(vodozemac, alice, alice.user_id, [mac])), 60, interval=1)
    t.check(bool(signed), f"alice's /keys/query lists the Mac {mac} signed by her self-signing key "
                          f"{d4.short(signed['self_signing'])}; vodozemac accepts the signature over its device keys")
    d3.press_in_sheet(t, app, "Done")
    t.wait("Settings to say “This Mac is verified.”", lambda: "This Mac is verified." in d7.settings_texts(app) or None, 60)
    t.note("Settings › Privacy & security says “This Mac is verified.”")
    d7.close_settings(t, app)
    d7.quit_app(t, app)
