"""C8. A picture or a document opened or saved from Fabric reaches the system named with its type.

The owner's report of 2026-11-16: a click on a picture opened a system window titled with the file's name that showed
a blank document with a question mark, because the file Fabric handed it had no extension. C2 opens files whose message
names already carry their extension; this row sends the two cases a person meets: a picture whose message name has no
extension ("IMG_<tag>", as phones send) and a PDF named with a meaningless one ("report-<tag>.dat"). Each is opened and
saved through the row's Accessibility actions; what the system got is read where it shows: the Quick Look window's
title for the document, the name the window shows for the picture, and the saved file's name in the chooser folder,
which must carry ".png" and ".pdf" and hold the bytes bob sent.
"""

from __future__ import annotations

import hashlib
import secrets
from pathlib import Path
from typing import Any, Dict, List, Optional

import rows_c2 as c2
import steps
from kit import Fail, Row, row

# A minimal PDF: its signature is what the app reads.
PDF = b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n"


def cells_from(app: Any, sender: str) -> List[Dict[str, Any]]:
    """The timeline rows from `sender`, newest last."""
    return [n for n in app.tree() if n["role"] == "AXCell" and c2.plain(n.get("description") or "").startswith(sender)]


def texts_naming(app: Any, needle: str) -> List[str]:
    """Every title, description or value in the app's windows that holds `needle`."""
    found = []
    for node in app.tree():
        for key in ("title", "description", "value"):
            words = c2.plain(str(node.get(key) or ""))
            if needle in words:
                found.append(f"{node['role']} {key} “{words[:120]}”")
    return found


@row("C8", "A picture or a document opened or saved from Fabric reaches the system named with its type", unlocked=True)
def c8(t: Row) -> None:
    findings = c2.Findings(t)
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    choose = t.choose_files()
    chooser = Path(choose["FABRIC_SUITE_CHOOSE"])
    app = t.launch(agent=False, extra_env=choose)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Named files {secrets.token_hex(2)}")
    tag = secrets.token_hex(3)

    document_name = f"report-{tag}.dat"
    mxc = c2.upload(bob, PDF, "application/pdf", document_name)
    c2.send_media(bob, room, "m.file", document_name, mxc, {"mimetype": "application/pdf", "size": len(PDF)})
    picture = c2.png(640, 480)
    picture_name = f"IMG_{tag}"
    mxc = c2.upload(bob, picture, "image/png", picture_name)
    c2.send_media(bob, room, "m.image", picture_name, mxc, {"mimetype": "image/png", "size": len(picture), "w": 640, "h": 480})

    cases = [
        ("document", document_name, f"report-{tag}.pdf", PDF),
        ("picture", picture_name, f"IMG_{tag}.png", picture),
    ]

    def row_of(kind: str, sent: str) -> Optional[Dict[str, Any]]:
        cells = cells_from(app, bob.localpart)
        if kind == "document":
            return next((n for n in cells if sent in c2.plain(n.get("description") or "")), None)
        return next((n for n in reversed(cells) if ", Photo" in c2.plain(n.get("description") or "")), None)

    for kind, sent, expected, data in cases:
        node = t.wait(f"the {kind} row “{sent}” in the transcript", lambda: row_of(kind, sent), 60)
        actions = c2.custom_actions(node)
        t.note(f"the {kind} row's Accessibility actions: {actions or 'none'}")

        # Open: the document in Quick Look, the picture in the viewer; the name shown must carry the type.
        opener = next((a for a in actions if a.lower().startswith(("quick look", "open"))), None)
        if opener is None:
            findings.check(False, f"the {kind} row offers an action that opens it (its actions: {actions or 'none'})")
        else:
            node = row_of(kind, sent) or node
            app.ax("action", f"path={node['path']}", next(a for a in node["actions"] if a.startswith("Name:" + opener)))
            if kind == "document":
                try:
                    window = t.wait(f"a Quick Look window titled “{expected}”",
                                    lambda: next((n for n in app.tree(0) if n["role"] == "AXWindow" and n.get("title") == expected),
                                                 None), 30)
                    findings.check(True, f"{opener} on the document “{sent}” opened a window titled “{window['title']}”")
                except Fail as failure:
                    findings.check(False, f"{failure} (windows: {[n.get('title') for n in app.tree(0)]})")
            else:
                try:
                    shown = t.wait(f"the opened picture named “{expected}”", lambda: texts_naming(app, expected) or None, 30)
                    findings.check(True, f"{opener} on the picture “{sent}” shows its name with its type: {shown[:3]}")
                except Fail as failure:
                    findings.check(False, f"{failure} (what names the picture: {texts_naming(app, sent)[:5] or 'nothing'})")

        # Save: the chooser folder answers the save; the file must be named with its type and hold bob's bytes.
        node = row_of(kind, sent) or node
        saver = next((a for a in node.get("actions", []) if a.startswith("Name:Save to File")), None)
        if saver is None:
            findings.check(False, f"the {kind} row offers Save to File… (its actions: {actions or 'none'})")
            continue
        app.ax("action", f"path={node['path']}", saver)
        target = chooser / expected
        try:
            t.wait(f"Save to File… on the {kind} to write “{expected}”", lambda: target.exists() and target.stat().st_size == len(data), 60)
            same = hashlib.sha256(target.read_bytes()).hexdigest() == hashlib.sha256(data).hexdigest()
            findings.check(same, f"Save to File… on the {kind} “{sent}” wrote “{target.name}”, {target.stat().st_size} bytes, "
                                 f"{'the bytes bob sent' if same else 'NOT the bytes bob sent'}")
        except Fail as failure:
            others = sorted(p.name for p in chooser.iterdir()) if chooser.exists() else []
            findings.check(False, f"{failure} (the chooser folder holds {others or 'nothing'})")
    if findings.failed:
        raise Fail(f"{len(findings.failed)} part(s) of C8 not met: " + " | ".join(findings.failed))
