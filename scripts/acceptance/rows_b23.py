"""B23: only controls the server and the room support are shown.

Three kinds of limit, each checked both ways so the row fails whether the app shows a control it cannot honour or
hides one it can:

- the server: tuwunel's own `/capabilities` forbids contact changes (`m.3pid_changes` false). For the other side of
  each server case a proxy in front of the same tuwunel answers `/capabilities` and `/versions` as an older, stricter
  server would (password changes and display-name changes forbidden, no `m.profile_fields`, contact changes allowed,
  spec versions up to v1.15 only, so the v1.16 profile field `m.tz` has no endpoint); every other request passes
  through unchanged. The account's Settings are read once on each server.
- the room's version: knocking (`knock`, version 7 on) and knocking with a restricted list (`knock_restricted`, version
  10 on), read from the room Settings' "Who can join" choices in rooms of the versions before and after.
- the account's power in the room: rename (Details' name Edit), invite (Invite people / Add People), pin someone's
  message and delete someone's message, read at power 0 and again after another member raises the account to 50,
  the level every one of them needs in that room.

The window is read through Accessibility; what each limit is comes from the server's own answers (`/capabilities`,
`/versions`, the rooms' create and power-level state), never from the app.
"""

from __future__ import annotations

import http.client
import http.server
import json
import os
import secrets
import threading
import time
import urllib.parse
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: A server that says less


def capped_versions(answer: Dict[str, Any]) -> Dict[str, Any]:
    """`/versions` of a server that stopped at v1.15."""

    def keep(version: str) -> bool:
        if not version.startswith("v1."):
            return True
        return int(version.split(".")[1]) <= 15

    answer = dict(answer)
    answer["versions"] = [v for v in answer.get("versions", []) if keep(v)]
    return answer


def stricter_capabilities(answer: Dict[str, Any]) -> Dict[str, Any]:
    """`/capabilities` of a server that manages passwords and display names itself, lets users add email addresses,
    and predates `m.profile_fields`."""
    capabilities = dict(answer.get("capabilities", {}))
    capabilities["m.change_password"] = {"enabled": False}
    capabilities["m.set_displayname"] = {"enabled": False}
    capabilities["m.3pid_changes"] = {"enabled": True}
    capabilities.pop("m.profile_fields", None)
    return {**answer, "capabilities": capabilities}


class CapabilityProxy:
    """An HTTP proxy in front of `upstream` that rewrites `/versions` and `/capabilities` answers and passes every other
    request through unchanged. It keeps the method and path of every request it saw."""

    REWRITES: List[Tuple[str, Callable[[Dict[str, Any]], Dict[str, Any]]]] = [
        ("/_matrix/client/versions", capped_versions),
        ("/_matrix/client/v3/capabilities", stricter_capabilities),
        ("/_matrix/client/r0/capabilities", stricter_capabilities),
    ]

    def __init__(self, port: int, upstream: str):
        self.port = port
        self.url = f"http://127.0.0.1:{port}"
        parsed = urllib.parse.urlparse(upstream)
        self.upstream = (parsed.hostname or "127.0.0.1", parsed.port or 80)
        self.seen: List[Tuple[str, str]] = []
        self.rewritten: Dict[str, Any] = {}
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                pass

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else None
                proxy.seen.append((self.command, self.path.split("?")[0]))
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection", "keep-alive")}
                connection = http.client.HTTPConnection(*proxy.upstream, timeout=180)
                try:
                    connection.request(self.command, self.path, body=body, headers=headers)
                    response = connection.getresponse()
                    data = response.read()
                    status, reason, answer_headers = response.status, response.reason, response.getheaders()
                finally:
                    connection.close()
                path = self.path.split("?")[0]
                for prefix, rewrite in proxy.REWRITES:
                    if path == prefix and status == 200:
                        changed = rewrite(json.loads(data))
                        proxy.rewritten[prefix] = changed
                        data = json.dumps(changed).encode()
                self.send_response(status, reason)
                for key, value in answer_headers:
                    if key.lower() not in ("transfer-encoding", "connection", "content-length", "keep-alive"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # the app gave up on this request (a long poll it replaced)

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True
            allow_reuse_address = True

        self.server = Server(("127.0.0.1", port), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


# MARK: Reading the window


TREES = kit.REPO / ".build" / "acceptance" / "b23-trees"


def dump(t: Row, app: kit.App, label: str) -> None:
    """Keeps the window's tree as evidence of what a case saw (in the checkout's .build, outside the instance)."""
    TREES.mkdir(parents=True, exist_ok=True)
    name = "".join(c if c.isalnum() else "-" for c in label)[:80]
    path = TREES / f"{t.instance.number}-{name}.jsonl"
    path.write_text("\n".join(json.dumps(n) for n in app.tree()) + "\n")
    t.note(f"the window's tree for “{label}” is in {path}")


class Outcomes:
    """Each case's verdict: a case that fails is kept, the row goes on to the next and fails at the end with every
    failed case, so one run shows every gap."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []
        self.app: Optional[kit.App] = None

    def check(self, condition: bool, evidence: str) -> bool:
        if condition:
            self.t.note("ok: " + evidence)
        else:
            self.t.note("GAP: " + evidence)
            self.failed.append(evidence)
        return condition

    def run(self, what: str, body: Callable[[], None]) -> None:
        """Runs one case; a case that could not even be reached is a failed case, and the row goes on."""
        try:
            body()
        except (Fail, matrix.MatrixError) as failure:
            self.t.note(f"GAP: {what}: {failure}")
            self.failed.append(f"{what}: {failure}")
            if self.app and self.app.alive():
                dump(self.t, self.app, what)

    def finish(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} case(s) failed: " + " | ".join(self.failed))


def nodes(app: kit.App, role: Optional[str] = None, label: Optional[str] = None, exact: Optional[str] = None,
          under: str = "") -> List[Dict[str, Any]]:
    """Every element of the window matching the query, optionally under the path `under`."""
    found = []
    for raw in app.tree():
        # The app wraps names and numbers in invisible direction marks (U+2068, U+2069); compare without them.
        node = {k: v.replace("\u2068", "").replace("\u2069", "") if isinstance(v, str) and k != "path" else v
                for k, v in raw.items()}
        if under and not (node["path"] == under or node["path"].startswith(under + "/")):
            continue
        if role and node["role"] != role:
            continue
        if exact is not None and exact not in (node.get("title"), node.get("description")):
            continue
        fields = [node.get(k, "") for k in ("title", "description", "value", "placeholder", "identifier")]
        if label is not None and not any(label.lower() in f.lower() for f in fields if f):
            continue
        found.append(node)
    return found


def custom_actions(node: Dict[str, Any]) -> List[str]:
    """The names of an element's custom actions (`Name:<title>\\nTarget:...` as Accessibility lists them)."""
    names = []
    for action in node.get("actions", []):
        if action.startswith("Name:"):
            names.append(action[len("Name:"):].split("\n")[0])
    return names


def message_row(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The transcript's element whose label carries `text` and that offers the row's actions: only inside the table
    described “Messages”, since the room list's cell quotes the last message in its label too and offers actions of its
    own (Mark as Read, View Details), never a message's."""
    tree = app.tree()
    transcripts = [n["path"] + "/" for n in tree if n["role"] == "AXTable" and n.get("description") == "Messages"]
    for node in tree:
        if not any(node["path"].startswith(prefix) for prefix in transcripts):
            continue
        label = (node.get("description") or "") + " " + (node.get("title") or "")
        if text in label and custom_actions(node):
            return node
    return None


# MARK: Steps of this row


def open_account_settings(t: Row, app: kit.App, user: matrix.User) -> None:
    """Opens Fabric › Settings… and its account's Account information. The Settings list's rows carry no label through
    Accessibility (see the defect file), so the row is found by selecting each in turn until the account's Profile
    section shows, and the Matrix ID beside it is checked."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    rows = t.wait("the Settings window's list of sections", lambda: [
        n for n in app.tree() if n["role"] == "AXRow" and "/" in n["path"]
        and any(p["description"] == "Settings sections" and n["path"].startswith(p["path"] + "/")
                for p in nodes(app, role="AXList"))], 20)
    t.note(f"the Settings list has {len(rows)} rows; their labels: {[r.get('description') or r.get('title') for r in rows]}")
    def account_pane() -> bool:
        texts = app.texts()
        return "Profile" in texts and "Matrix ID" in texts

    for index, entry in enumerate(rows):
        if account_pane():
            break
        app.ax("select", f"path={entry['path']}", check=False)
        try:
            t.wait("the selected row's pane", account_pane, 6)
            t.note(f"the account's pane is row {index + 1} of the Settings list")
            break
        except Fail:
            continue
    t.wait("the account's Profile section", account_pane, 10)


def close_settings(t: Row, app: kit.App) -> None:
    """Closes the Settings window by its own Close button (the window that holds the “Settings sections” list)."""
    tree = app.tree()
    windows = {n["path"].split("/")[0] for n in tree if n["role"] == "AXList" and n.get("description") == "Settings sections"}
    buttons = [n for n in tree if n["role"] == "AXButton" and n["path"].split("/")[0] in windows
               and (n.get("description") == "Close" or n["subrole"] == "AXCloseButton")]
    if not buttons:
        raise Fail("the Settings window has no Close button")
    app.press(f"path={buttons[0]['path']}")
    t.wait("the Settings window to close", lambda: "Matrix ID" not in app.texts(), 15)


def settled(app: kit.App, *markers: str) -> Optional[str]:
    """The first of `markers` the window shows, or None."""
    for marker in markers:
        if steps.shows_anywhere(app, marker):
            return marker
    return None


def read_settings(t: Row, app: kit.App, server: str) -> Dict[str, Any]:
    """What the account's Settings offer once the server's facts were read: the password section, the name, the time
    zone and adding contacts."""
    managed_password = f"{server} doesn't allow changing your password here."
    managed_name = f"{server} manages your name."

    def password_known() -> Optional[str]:
        if steps.shows_anywhere(app, managed_password):
            return "managed"
        button = nodes(app, role="AXButton", exact="Change Password…")
        if button and button[0]["enabled"]:
            return "change"
        return None

    password = t.wait("the password section to settle (Change Password… enabled, or the managed line)", password_known, 45)
    name_field = [n for n in nodes(app, role="AXTextField") if n.get("valueSettable")
                  and ("Name" in (n.get("description") or "") + (n.get("title") or "") + (n.get("placeholder") or ""))]
    add_contact = nodes(app, exact="Add Email or Phone Number")
    return {
        "password": password,
        "change_password_button": bool(nodes(app, role="AXButton", exact="Change Password…")),
        "name_managed_line": steps.shows_anywhere(app, managed_name),
        "name_field": bool(name_field),
        "time_zone": bool(nodes(app, exact="Share my time zone") or nodes(app, label="Share my time zone")),
        "add_contact": add_contact[0]["enabled"] if add_contact else None,
        "contacts_line": settled(app, "No email or phone", "Reading your email addresses and phone numbers…"),
    }


def server_answers(user: matrix.User, base: str) -> Tuple[Dict[str, Any], List[str]]:
    capabilities = matrix.request(base, "GET", "/_matrix/client/v3/capabilities", user.token)["capabilities"]
    versions = matrix.request(base, "GET", "/_matrix/client/versions")["versions"]
    return capabilities, versions


def describe(capabilities: Dict[str, Any], versions: List[str]) -> str:
    def enabled(key: str) -> str:
        value = capabilities.get(key)
        return "absent" if value is None else str(value.get("enabled"))

    newest = max((v for v in versions if v.startswith("v1.")), key=lambda v: int(v.split(".")[1]), default="none")
    return (f"m.change_password {enabled('m.change_password')}, m.set_displayname {enabled('m.set_displayname')}, "
            f"m.profile_fields {enabled('m.profile_fields')}, m.3pid_changes {enabled('m.3pid_changes')}, newest "
            f"version {newest}")


def check_server_cases(out: Outcomes, seen: Dict[str, Any], strict: bool, where: str) -> None:
    """The four server cases on one server: `strict` is the proxy's answers, else tuwunel's own."""
    if strict:
        out.check(seen["password"] == "managed" and not seen["change_password_button"],
                  f"{where}: m.change_password false: no Change Password… and the line “localhost doesn't allow "
                  f"changing your password here.” (password {seen['password']}, button {seen['change_password_button']})")
        out.check(not seen["name_field"] and seen["name_managed_line"],
                  f"{where}: m.set_displayname false: the name is not editable and says “localhost manages your name.” "
                  f"(editable field {seen['name_field']}, managed line {seen['name_managed_line']})")
        out.check(not seen["time_zone"],
                  f"{where}: newest version v1.15 and no m.profile_fields, so no endpoint for the m.tz field: no “Share my "
                  f"time zone” (shown {seen['time_zone']})")
        out.check(seen["add_contact"] is True,
                  f"{where}: m.3pid_changes true: “Add Email or Phone Number” shown and enabled "
                  f"(enabled {seen['add_contact']})")
    else:
        out.check(seen["password"] == "change" and seen["change_password_button"],
                  f"{where}: m.change_password true: Change Password… shown and enabled (password {seen['password']})")
        out.check(seen["name_field"] and not seen["name_managed_line"],
                  f"{where}: m.profile_fields true: the name is an editable field (editable field {seen['name_field']}, "
                  f"managed line {seen['name_managed_line']})")
        out.check(seen["time_zone"],
                  f"{where}: v1.16 and m.profile_fields true: “Share my time zone” shown (shown {seen['time_zone']})")
        out.check(seen["add_contact"] is None,
                  f"{where}: m.3pid_changes false: no “Add Email or Phone Number” (it is "
                  f"{'absent' if seen['add_contact'] is None else 'shown, enabled ' + str(seen['add_contact'])}; "
                  f"the card reads “{seen['contacts_line']}”, and nothing says why no address can be added)")


def open_room_named(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=30)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 20, role="AXTextArea", label="Message")


def details_open(app: kit.App) -> bool:
    texts = app.texts()
    return "About" in texts and any(t.startswith("Members") for t in texts)


def show_details(t: Row, app: kit.App, room_name: str) -> None:
    """Opens the room's Details: View › Show Details, and the header's room name button when the menu did not."""
    if details_open(app):
        return
    answer = app.ax("menu", "View/Show Details", check=False)
    t.note(f"View › Show Details: {(answer.stdout + answer.stderr).strip() or 'no answer'} (exit {answer.returncode})")
    try:
        t.wait("the Details pane after View › Show Details", lambda: details_open(app), 8)
        t.note("View › Show Details opened Details")
        return
    except Fail:
        dump(t, app, f"after Show Details in {room_name}")
    header = t.wait(f"the header's room name button “{room_name}”",
                    lambda: [n for n in nodes(app, role="AXButton", exact=room_name) if "/" in n["path"]], 20)
    app.ax("press", f"path={header[-1]['path']}", check=False)
    t.wait("the Details pane after the header's room name", lambda: details_open(app), 15)
    t.note("the header's room name button opened Details")


def press_tab(t: Row, app: kit.App, title: str) -> None:
    # A tab's label may carry a count after a comma ("Members, 2").
    tab = t.wait(f"the Details tab “{title}”", lambda: [
        n for n in nodes(app, role="AXRadioButton")
        if (n.get("description") or n.get("title") or "").split(",")[0] == title], 15)
    app.press(f"path={tab[0]['path']}")


def join_rule_choices(t: Row, app: kit.App, room_name: str) -> List[str]:
    """The choices the room's Settings › Who can join › Edit sheet lists, read and then cancelled."""
    open_room_named(t, app, room_name)
    show_details(t, app, room_name)
    press_tab(t, app, "Settings")
    row = t.wait("the Settings tab's “Who can join” row", lambda: nodes(app, label="Who can join"), 20)
    t.note(f"{room_name}: the Settings tab shows “Who can join” ({row[0]['role']})")
    def common(a: str, b: str) -> int:
        return len([1 for x, y in zip(a.split("/"), b.split("/")) if x == y])

    edits = t.wait("an Edit link in the Settings tab", lambda: nodes(app, role="AXButton", exact="Edit")
                   or nodes(app, role="AXLink", exact="Edit"), 15)
    # The Edit of the “Who can join” row: the one sharing the longest path with that row.
    edits.sort(key=lambda e: -max(common(e["path"], r["path"]) for r in row))
    before = {n["path"] for n in app.tree() if n["role"] == "AXSheet"}
    pressed = False
    for edit in edits:
        app.press(f"path={edit['path']}")
        sheet = t.wait("a sheet", lambda: [n for n in app.tree() if n["role"] == "AXSheet" and n["path"] not in before], 10)
        radios = nodes(app, role="AXRadioButton", under=sheet[0]["path"])
        if any((r.get("title") or r.get("description") or "").startswith("Only invited people") for r in radios):
            pressed = True
            break
        app.press("role=AXButton;exact=Cancel")
        t.wait("the wrong sheet to close", lambda: not [n for n in app.tree() if n["role"] == "AXSheet"
                                                       and n["path"] not in before], 10)
    if not pressed:
        raise Fail(f"{room_name}: no Edit opened the “Who can join” sheet")
    sheet = [n for n in app.tree() if n["role"] == "AXSheet"][-1]["path"]
    choices = [n.get("title") or n.get("description") for n in nodes(app, role="AXRadioButton", under=sheet)]
    if not choices:
        choices = [n.get("value") for n in nodes(app, role="AXStaticText", under=sheet) if n.get("value")]
    app.press("role=AXButton;exact=Cancel")
    t.wait("the sheet to close", lambda: not [n for n in app.tree() if n["path"] == sheet], 10)
    return [c for c in choices if c]


def room_version(user: matrix.User, room: str) -> str:
    create = user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.create")
    return str(create.get("room_version", "1"))


def create_versioned(user: matrix.User, name: str, version: str, join_rule: Optional[Dict[str, Any]] = None) -> str:
    body: Dict[str, Any] = {"name": name, "preset": "private_chat", "room_version": version}
    if join_rule:
        body["initial_state"] = [{"type": "m.room.join_rules", "state_key": "", "content": join_rule}]
    return user.call("POST", "/_matrix/client/v3/createRoom", body)["room_id"]


def power_levels(user: matrix.User, room: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.power_levels")


def power_controls(app: kit.App, message: str) -> Dict[str, Any]:
    """The power-gated controls the window offers in the open room: Details' name Edit, Invite people… or Add People,
    and the custom actions of `message`'s row."""
    row_node = message_row(app, message)
    actions = custom_actions(row_node) if row_node else []
    return {
        "rename": bool(nodes(app, role="AXButton", exact="Edit") or nodes(app, role="AXLink", exact="Edit")),
        "invite": bool(nodes(app, label="Invite people") or nodes(app, label="Add People")),
        "row": bool(row_node),
        "pin": "Pin to Conversation" in actions,
        "delete": "Delete" in actions,
        "actions": actions,
    }


# MARK: The row


@row("B23", "Only controls the server and the room support are shown", unlocked=True)
def b23(t: Row) -> None:
    parts = set(os.environ.get("B23_PARTS", "strict,plain,versions,power").split(","))
    out = Outcomes(t)
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = CapabilityProxy(t.instance.port_base + 7, server.url)
    try:
        strict_caps, strict_versions = server_answers(alice, proxy.url)
        plain_caps, plain_versions = server_answers(alice, server.url)
        t.note(f"tuwunel says: {describe(plain_caps, plain_versions)}")
        t.note(f"the proxy says: {describe(strict_caps, strict_versions)}")
        if "strict" in parts:
            # The server, stricter: the proxy's answers.
            app = out.app = t.launch(agent=False)
            steps.sign_in(t, app, proxy, alice)
            app.wait_for("the main window", 30, role="AXRadioButton", label="Home")
            out.run("Settings on the stricter server", lambda: settings_cases(t, app, out, alice, strict=True))
            asked = sorted({p for m, p in proxy.seen if p in dict(CapabilityProxy.REWRITES)})
            t.check(bool(asked), f"the app read the proxy's rewritten answers ({', '.join(asked)})")
            app.quit()
            t.new_root()
        # The server as it is: tuwunel's own answers, then the room cases on the same launch.
        app = out.app = t.launch(agent=False)
        steps.sign_in(t, app, server, alice)
        app.wait_for("the main window", 30, role="AXRadioButton", label="Home")
        if "plain" in parts:
            out.run("Settings on tuwunel", lambda: settings_cases(t, app, out, alice, strict=False))
        if "versions" in parts:
            out.run("room versions", lambda: room_version_cases(t, app, out, alice))
        if "power" in parts:
            out.run("power", lambda: power_cases(t, app, out, alice, bob))
    finally:
        proxy.close()
    out.finish()


def settings_cases(t: Row, app: kit.App, out: Outcomes, user: matrix.User, strict: bool) -> None:
    where = "stricter server" if strict else "tuwunel"
    open_account_settings(t, app, user)
    seen = read_settings(t, app, "localhost")
    t.note(f"Settings on the {where}: {seen}")
    dump(t, app, f"settings on the {where}")
    check_server_cases(out, seen, strict=strict, where=where)
    close_settings(t, app)


def room_version_cases(t: Row, app: kit.App, out: Outcomes, alice: matrix.User) -> None:
    """Knock (v7 on) and knock_restricted (v10 on): the room's own version, read from its create event."""
    tag = secrets.token_hex(2)
    anchor = create_versioned(alice, f"Anchor {tag}", "10")
    restricted = {"join_rule": "restricted", "allow": [{"type": "m.room_membership", "room_id": anchor}]}
    rooms = {
        "v6": create_versioned(alice, f"Version six {tag}", "6"),
        "v7": create_versioned(alice, f"Version seven {tag}", "7"),
        "v8r": create_versioned(alice, f"Version eight restricted {tag}", "8", restricted),
        "v10r": create_versioned(alice, f"Version ten restricted {tag}", "10", restricted),
    }
    names = {"v6": f"Version six {tag}", "v7": f"Version seven {tag}", "v8r": f"Version eight restricted {tag}",
             "v10r": f"Version ten restricted {tag}"}
    versions = {key: room_version(alice, room) for key, room in rooms.items()}
    t.note(f"the server's create events: {', '.join(f'{names[k]} version {v}' for k, v in versions.items())}")
    knock, knock_restricted = "People who ask to join", "People in a space or who ask to join"
    choices = {}
    for key in ("v6", "v7", "v8r", "v10r"):
        def read(key: str = key) -> None:
            choices[key] = join_rule_choices(t, app, names[key])
            t.note(f"{names[key]} (version {versions[key]}): Who can join offers {choices[key]}")
        out.run(f"Who can join in {names[key]}", read)
    def offers(key: str, label: str) -> bool:
        return any(choice.split(",")[0] == label for choice in choices[key])

    if "v6" in choices:
        out.check(not offers("v6", knock), f"version {versions['v6']} has no knocking: no “{knock}” ({choices['v6']})")
    if "v7" in choices:
        out.check(offers("v7", knock), f"version {versions['v7']} has knocking: “{knock}” offered ({choices['v7']})")
    if "v8r" in choices:
        out.check(not offers("v8r", knock_restricted),
                  f"version {versions['v8r']} has no knock_restricted: no “{knock_restricted}” ({choices['v8r']})")
    if "v10r" in choices:
        out.check(offers("v10r", knock_restricted),
                  f"version {versions['v10r']} has knock_restricted: “{knock_restricted}” offered ({choices['v10r']})")


def power_cases(t: Row, app: kit.App, out: Outcomes, alice: matrix.User, bob: matrix.User) -> None:
    """Rename, invite, pin and delete another's message at power 0, then at 50 after bob raises alice."""
    name = f"Power room {secrets.token_hex(2)}"
    gated = {"m.room.name": 50, "m.room.avatar": 50, "m.room.topic": 50, "m.room.pinned_events": 50,
             "m.room.power_levels": 100}
    room = bob.call("POST", "/_matrix/client/v3/createRoom", {
        "name": name, "preset": "private_chat", "invite": [alice.user_id],
        "power_level_content_override": {"users": {}, "users_default": 0, "invite": 50, "redact": 50,
                                         "kick": 50, "ban": 50, "state_default": 50, "events_default": 0,
                                         "events": gated}})["room_id"]
    alice.join(room)
    message = f"a message of bob's {secrets.token_hex(3)}"
    event = bob.send_text(room, message)
    levels = power_levels(bob, room)
    t.note(f"{name}: the server's power levels give alice {levels.get('users', {}).get(alice.user_id, 0)}; invite "
           f"{levels.get('invite')}, redact {levels.get('redact')}, m.room.name {levels['events'].get('m.room.name')}, "
           f"m.room.pinned_events {levels['events'].get('m.room.pinned_events')}")
    open_room_named(t, app, name)
    steps.wait_transcript_shows(t, app, name, message, timeout=30)
    show_details(t, app, name)
    press_tab(t, app, "About")
    row_node = t.wait(f"bob's message row with its actions", lambda: message_row(app, message), 20)
    t.wait("the room's power levels to reach the row (Reply offered)",
           lambda: "Reply" in custom_actions(message_row(app, message) or {}), 20)
    low = power_controls(app, message)
    t.note(f"at power 0: {low}")
    members_low = members_tab_invite(t, app)
    out.check(not low["rename"], f"power 0 below m.room.name 50: no Edit on the name ({low['rename']})")
    out.check(not low["invite"] and not members_low, f"power 0 below invite 50: no Invite people… or Add People "
                                                     f"(About {low['invite']}, Members {members_low})")
    out.check(not low["pin"], f"power 0 below m.room.pinned_events 50: no “Pin to Conversation” on bob's message "
                              f"({low['actions']})")
    out.check(not low["delete"], f"power 0 below redact 50: no Delete on bob's message ({low['actions']})")

    levels.setdefault("users", {})[alice.user_id] = 50
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.power_levels", levels)
    t.wait("the server to give alice 50", lambda: power_levels(alice, room).get("users", {}).get(alice.user_id) == 50, 15)
    press_tab(t, app, "About")

    def raised() -> Optional[Dict[str, Any]]:
        seen = power_controls(app, message)
        return seen if seen["pin"] and seen["rename"] else None

    try:
        t.wait("the window to follow alice's power 50 (Pin and the name's Edit)", raised, 30)
    except Fail:
        pass
    high = power_controls(app, message)
    t.note(f"at power 50: {high}")
    members_high = members_tab_invite(t, app)
    out.check(high["rename"], f"power 50 reaches m.room.name 50: Edit on the name ({high['rename']})")
    out.check(high["invite"] or members_high, f"power 50 reaches invite 50: Invite people… or Add People "
                                              f"(About {high['invite']}, Members {members_high})")
    out.check(high["pin"], f"power 50 reaches m.room.pinned_events 50: “Pin to Conversation” on bob's message "
                           f"({high['actions']})")
    out.check(high["delete"], f"power 50 reaches redact 50: Delete on bob's message ({high['actions']})")
    # The server's side of that case: alice, at 50, may remove bob's message (done last, over the API).
    txn = secrets.token_hex(8)
    redaction = alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(event)}/{txn}", {})
    t.note(f"the server accepted alice's redaction of bob's message at power 50 (event {redaction.get('event_id')})")


def members_tab_invite(t: Row, app: kit.App) -> bool:
    """Whether the Details Members tab offers Add People or Invite people…; leaves the About tab shown again."""
    press_tab(t, app, "Members")
    found = False
    try:
        t.wait("the Members tab's content", lambda: nodes(app, label="Bob") or nodes(app, label="@bob"), 15)
        found = bool(nodes(app, label="Add People") or nodes(app, label="Invite people"))
    finally:
        press_tab(t, app, "About")
    return found
