"""K6, messages: what VoiceOver reaches inside a message of the conversation, read and operated from outside the app.

Everything is read and done through Accessibility by process id (`axdrive tree`, `press`, `action`), and each press is
checked on an independent side: the server for a reaction, the window's tree for a thread or a room that opened. No
web link is pressed, since that would open the browser of the person at the Mac; the pill of a room permalink opens in
the app.
"""

from __future__ import annotations

import json
import secrets
import urllib.request
import uuid
from typing import Any, Dict, List, Optional
from urllib.parse import quote

import steps
from kit import App, Row, row


def send(user: Any, room: str, content: Dict[str, Any], kind: str = "m.room.message") -> str:
    return user.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/send/{kind}/{uuid.uuid4().hex}",
                     content)["event_id"]


def upload(user: Any, name: str, data: bytes) -> str:
    """Uploads `data` as `name` for `user` and returns its mxc URI (the media repository takes raw bytes, not JSON)."""
    req = urllib.request.Request(f"{user.base}/_matrix/media/v3/upload?filename={quote(name)}", data=data, method="POST")
    req.add_header("Content-Type", "text/plain")
    req.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(req, timeout=30) as response:
        return json.loads(response.read().decode())["content_uri"]


def dump(t: Row, app: App, name: str) -> List[Dict[str, Any]]:
    nodes = app.tree()
    (t.folder / f"tree-{name}.jsonl").write_text("\n".join(json.dumps(n) for n in nodes) + "\n")
    return nodes


def words(node: Dict[str, Any]) -> str:
    return (node.get("title") or "") + " " + (node.get("description") or "")


def table_of(nodes: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    return next((n for n in nodes if n["role"] == "AXTable" and n.get("description") == "Messages"), None)


def message(nodes: List[Dict[str, Any]], text: str) -> Optional[Dict[str, Any]]:
    """The element of the conversation's table whose label carries `text`: the one VoiceOver reads the message from."""
    table = table_of(nodes)
    if table is None:
        return None
    return next((n for n in nodes if n["path"].startswith(table["path"] + "/") and text in n.get("description", "")), None)


def under(nodes: List[Dict[str, Any]], parent: Dict[str, Any]) -> List[Dict[str, Any]]:
    return [n for n in nodes if n["path"].startswith(parent["path"] + "/")]


def part(app: App, text: str, wanted: Any) -> Optional[Dict[str, Any]]:
    """The first part, read now, of the message carrying `text` that `wanted` accepts (paths move as the window
    changes, so a part is found again before it is pressed)."""
    nodes = app.tree()
    found = message(nodes, text)
    return next((n for n in under(nodes, found) if wanted(n)), None) if found else None


def custom(node: Dict[str, Any]) -> List[str]:
    return [a for a in node["actions"] if a.startswith("Name:")]


def shown(parts: List[Dict[str, Any]]) -> str:
    return ", ".join(f"{n['role']} “{words(n).strip()}”" for n in parts) or "none"


def act(app: App, *arguments: str) -> str:
    """Runs one axdrive command on the app and returns what it answered (it never raises)."""
    result = app.ax(*arguments, check=False)
    return (result.stdout + result.stderr).strip().splitlines()[-1] if (result.stdout + result.stderr).strip() else ""


@row("K6M", "VoiceOver reaches and operates the parts of a message", unlocked=True)
def k6m(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(3)
    target_name = f"Pill target {tag}"
    target = bob.create_room(target_name, invite=[alice.user_id])
    alice.join(target)
    room = steps.open_room(t, app, alice, bob, f"Parts room {tag}")
    link_text = f"site link {tag}"
    linked = send(bob, room, {
        "msgtype": "m.text", "body": f"see {link_text} and https://matrix.to/#/{target}",
        "format": "org.matrix.custom.html",
        "formatted_body": f'see <a href="https://example.org/{tag}">{link_text}</a> and '
                          f'<a href="https://matrix.to/#/{quote(target)}">https://matrix.to/#/{target}</a>'})
    root_text = f"thread root {tag}"
    root = bob.send_text(room, root_text)
    send(bob, room, {"msgtype": "m.text", "body": f"in thread {tag}",
                     "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                      "m.in_reply_to": {"event_id": root}}})
    send(bob, room, {"m.relates_to": {"rel_type": "m.annotation", "event_id": linked, "key": "🎉"}}, "m.reaction")
    file_name = f"notes-{tag}.txt"
    payload = f"the file's words {tag}\n".encode()
    send(bob, room, {"msgtype": "m.file", "body": file_name, "url": upload(bob, file_name, payload),
                     "info": {"mimetype": "text/plain", "size": len(payload)}})
    last = f"last {tag}"
    bob.send_text(room, last)
    steps.wait_transcript_shows(t, app, t.room_name, last)
    t.wait("the reaction on the linked message",
           lambda: (m := message(app.tree(), link_text)) and ("Party Popper" in m.get("description", "")
                                                             or "🎉" in m.get("description", "")), 15)
    nodes = dump(t, app, "parts")

    # Reading: one element per message, its actions once, its parts as children.
    linked_node = message(nodes, link_text)
    t.check(linked_node is not None, f"the linked message is an element of the transcript: {linked_node and linked_node['path']}")
    names = [a.split("\n")[0][5:] for a in custom(linked_node)]
    t.check(bool(names) and len(names) == len(set(names)),
            f"{linked_node['role']} “{linked_node['description'][:60]}…” lists each of its actions once: {names}")
    parts = under(nodes, linked_node)
    web = [n for n in parts if n["role"] == "AXLink" and link_text in words(n)]
    t.check(bool(web), f"the link “{link_text}” is an AXLink inside its message (parts: {shown(parts)})")
    pill_links = [n for n in parts if n["role"] == "AXLink" and n not in web]
    t.check(bool(pill_links), f"the room permalink's pill is an AXLink inside its message (parts: {shown(parts)})")
    reactions = [n for n in parts if n["role"] == "AXButton" and ("Party Popper" in words(n) or "🎉" in words(n))]
    t.check(bool(reactions) and "AXPress" in reactions[0]["actions"],
            f"the 🎉 reaction is a pressable AXButton inside its message (parts: {shown(parts)})")
    root_node = message(nodes, root_text)
    t.check(root_node is not None, f"the thread root is an element of the transcript: {root_node and root_node['path']}")
    root_parts = under(nodes, root_node)
    bars = [n for n in root_parts if n["role"] == "AXButton" and "1 reply" in words(n)]
    t.check(bool(bars) and "AXPress" in bars[0]["actions"],
            f"the thread root's replies bar is a pressable AXButton “{bars[0]['description'] if bars else ''}” inside it "
            f"(parts: {shown(root_parts)})")

    # Operating: each press is checked on an independent side.
    answer = act(app, "press", f"path={reactions[0]['path']}")
    t.wait("alice's 🎉 on the server after pressing the pill",
           lambda: any(e.get("type") == "m.reaction" and e.get("sender") == alice.user_id
                       and e.get("content", {}).get("m.relates_to", {}).get("key") == "🎉" for e in bob.messages(room)), 15)
    t.note(f"pressed the 🎉 pill from outside ({answer}); the server holds alice's 🎉 on the linked message")

    bar = t.wait("the replies bar again after the reaction changed the window",
                 lambda: part(app, root_text, lambda n: n["role"] == "AXButton" and "1 reply" in words(n)), 15)
    answer = act(app, "press", f"path={bar['path']}")
    t.check(answer == "press: ok", f"the replies bar's press answered: {answer}")
    app.wait_for("the thread card after pressing the replies bar", 15, role="AXButton", exact="Close Thread")
    t.note("pressed the replies bar from outside; the thread card opened (its Close Thread button shows)")
    act(app, "press", "role=AXButton;exact=Close Thread")
    t.wait("the thread card to close", lambda: not app.find(role="AXButton", exact="Close Thread"), 15)

    root_node = t.wait("the thread root again", lambda: message(app.tree(), root_text), 15)
    action = next(a for a in custom(root_node) if a.startswith("Name:Reply in Thread"))
    answer = act(app, "action", f"path={root_node['path']}", action)
    opened = None
    try:
        opened = app.wait_for("the thread card after Reply in Thread", 15, role="AXButton", exact="Close Thread")
    except Exception as error:  # noqa: BLE001 - the answer is the evidence either way
        t.check(False, f"Reply in Thread from outside answered “{answer}” and the thread card did not open: {error}")
    t.check("-252" not in answer, f"Reply in Thread from outside opened the thread card ({bool(opened)}) and answered “{answer}”")
    t.note("performed Reply in Thread from outside; it answered without error and the thread card opened")
    act(app, "press", "role=AXButton;exact=Close Thread")
    t.wait("the thread card to close", lambda: not app.find(role="AXButton", exact="Close Thread"), 15)

    # A received file: Open is offered first and the message's press opens it in its viewer, whose window names it.
    file_node = t.wait("the file's message", lambda: message(app.tree(), file_name), 15)
    names = [a.split("\n")[0][5:] for a in custom(file_node)]
    t.check(bool(names) and names[0] == "Open" and "AXPress" in file_node["actions"],
            f"the file's message offers Open first and a press: {names}, {[a for a in file_node['actions'] if not a.startswith('Name:')]}")
    text_node = message(app.tree(), root_text)
    t.check(text_node is not None and "AXPress" not in text_node["actions"] and "Open" not in [a.split("\n")[0][5:] for a in custom(text_node)],
            "a text message offers no press and no Open")
    answer = act(app, "press", f"path={file_node['path']}")
    t.check(answer == "press: ok", f"the file's press answered: {answer}")
    viewer = t.wait(f"a window named “{file_name}” after the press",
                    lambda: next((n for n in app.tree(1) if n["role"] == "AXWindow" and file_name in words(n)), None), 30)
    t.note(f"pressed the file's message from outside ({answer}); the viewer window “{words(viewer).strip()}” opened")

    pill = t.wait("the room pill again",
                  lambda: part(app, link_text, lambda n: n["role"] == "AXLink" and link_text not in words(n)), 15)
    answer = act(app, "press", f"path={pill['path']}")
    # The conversation header names it by its heading; its title button reads the name with the room's kind and
    # encryption ("Pill target …, Private room, Not encrypted") since the header's title says them (the lander's probe
    # on develop 836bfe35f6, 1128-022934-2f1f).
    app.wait_for(f"“{target_name}” to open after pressing its pill", 15, role="AXHeading", exact=target_name)
    t.note(f"pressed the room pill “{words(pill).strip()}” from outside ({answer}); the conversation “{target_name}” opened")

