"""C4. Link previews."""

from __future__ import annotations

import secrets
import struct
import subprocess
import sys
import time
import urllib.parse
import zlib
from pathlib import Path

import kit
import matrix
import steps
from kit import Row, row


def png(width: int, height: int) -> bytes:
    """A grey PNG of `width` x `height`."""
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    rows = b"".join(b"\x00" + b"\x80\x80\x80" * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def page(title: str, site: str, image: str) -> bytes:
    """An HTML page with OpenGraph tags."""
    return (f'<html><head><meta property="og:title" content="{title}">'
            f'<meta property="og:description" content="A page this row serves on 127.0.0.1.">'
            f'<meta property="og:site_name" content="{site}"><meta property="og:image" content="{image}">'
            f"</head><body>x</body></html>").encode()


def explain_missing_card(t: Row, app, alice, url: str, log: Path, said: str) -> None:
    """Notes, for a card that never showed, what each side saw: the page server's fetches, the homeserver's own preview
    of the link for alice (asked here, after the wait), and what the window exposes of the conversation."""
    t.note(f"the page server answered {fetched(log)} before this row asked the homeserver itself")
    try:
        answer = alice.call("GET", "/_matrix/client/v1/media/preview_url?url=" + urllib.parse.quote(url, safe=""))
        t.note(f"the homeserver previews the link for alice: {sorted(answer)}")
    except (matrix.MatrixError, OSError) as error:
        t.note(f"the homeserver refuses to preview the link for alice: {error}")
    nodes = app.tree()
    links = [(n["role"], n.get("description") or n.get("title")) for n in nodes if n["role"] == "AXLink"]
    composer = [n.get("placeholder") for n in nodes if n["role"] == "AXTextArea"]
    cells = [n.get("description") or n.get("title") for n in nodes if said[:12] in (n.get("description") or n.get("title") or "")]
    t.note(f"the window exposes links {links[:8]}, composer placeholder {composer}, rows with the message {cells[:3]}")


def fetched(log: Path) -> list:
    """The paths the page server answered, from its request log."""
    if not log.exists():
        return []
    return [line.split('"GET ')[1].split(" ")[0] for line in log.read_text(errors="replace").splitlines() if '"GET ' in line]


# tuwunel previews no loopback page by default; these let it preview the pages this row serves on 127.0.0.1.
# Seconds the encrypted room's message stays on screen before the row leaves the room.
ENCRYPTED_DWELL = 5
PREVIEW_CONFIG = ('url_preview_domain_explicit_allowlist = ["127.0.0.1"]', "ip_range_denylist = []")


@row("C4", "Link previews", unlocked=True)
def c4(t: Row) -> None:
    server = t.server(extra_config=PREVIEW_CONFIG)
    alice, bob = server.register("alice"), server.register("bob")
    site_dir = t.folder / "site"
    site_dir.mkdir()
    port = t.instance.port_base + 9
    base = f"http://127.0.0.1:{port}"
    tag = secrets.token_hex(3)
    first, second = f"Preview page {tag}", f"Second page {tag}"
    (site_dir / "card.png").write_bytes(png(800, 420))
    (site_dir / "page.html").write_bytes(page(first, "Fixture site", f"{base}/card.png"))
    (site_dir / "second.html").write_bytes(page(second, "Fixture site", f"{base}/card.png"))
    (site_dir / "secret.html").write_bytes(page(f"Secret page {tag}", "Fixture site", f"{base}/card.png"))
    log = t.folder / "pages.log"
    with open(log, "w") as output:
        pages = subprocess.Popen([sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1", "--directory", str(site_dir)],
                                 stdout=output, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    try:
        previews(t, server, alice, bob, base, tag, log, first, second)
    finally:
        # The page server is this row's own process: it ends through the object that started it, never by a signal
        # to a computed process id.
        pages.terminate()
        try:
            pages.wait(10)
        except subprocess.TimeoutExpired:
            pages.kill()
            pages.wait(5)


def card_gone(app: kit.App, room: str, message: str, card: str) -> bool:
    """Whether one read of the window finds the message `message` in the transcript of `room` and no preview card
    named `card`."""
    tree = app.tree()
    seen = steps.conversation(app, tree)
    return (seen.is_of(room) and any(message in text for text in seen.texts)
            and kit.first_match(tree, role="AXLink", label=card) is None)


def previews(t: Row, server, alice, bob, base: str, tag: str, log: Path, first: str, second: str) -> None:
    """The row's steps, while the page server runs."""
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)

    # An encrypted room: with the default settings its link is never sent to the server for a preview.
    # Room names where neither contains the other: the driver matches labels by substring.
    secret_name = f"Secret room {tag}"
    plain_name = f"Plain room {tag}"
    secret_room = bob.create_room(secret_name, invite=[alice.user_id], encrypted=True)
    alice.join(secret_room)
    steps.wait_shows_anywhere(t, app, secret_name)
    app.select(f"role=AXCell;label={secret_name}")
    app.wait_for(f"the composer of “{secret_name}”", 15, role="AXTextArea", label=f"Message {secret_name}")
    secret_text = f"secret link {base}/secret.html {tag}"
    bob.send_text(secret_room, secret_text)
    # The message drawn in the encrypted room's transcript (not the room list's preview), and kept on screen for
    # ENCRYPTED_DWELL seconds, read again each half second, so a preview the app would fetch had its time to start.
    took = steps.wait_transcript_shows(t, app, secret_name, secret_text)
    dwell = time.monotonic() + ENCRYPTED_DWELL
    reads = 0
    while time.monotonic() < dwell:
        t.check(steps.transcript_shows(app, secret_name, secret_text),
                f"the transcript of “{secret_name}” still shows bob's link {reads * 0.5:.1f} s after it was drawn")
        reads += 1
        time.sleep(0.5)
    t.note(f"the encrypted room's transcript showed bob's message with a link {took:.1f} s after it was sent and "
           f"kept it for {ENCRYPTED_DWELL} s ({reads} reads) before the row left the room")

    # An unencrypted room: the card comes from the homeserver, named by its title and site.
    steps.open_room(t, app, alice, bob, plain_name)
    app.wait_for(f"the composer of “{plain_name}”", 15, role="AXTextArea", label=f"Message {plain_name}")
    said = f"look at {base}/page.html {tag}"
    bob.send_text(t.room, said)
    steps.wait_transcript_shows(t, app, plain_name, said)
    try:
        card = app.wait_for(f"the preview card “{first}”", 30, role="AXLink", label=first)
    except kit.Fail:
        explain_missing_card(t, app, alice, f"{base}/page.html", log, said)
        raise
    # tuwunel passes no `og:site_name` on, so the card names the site by the link's host.
    t.check("127.0.0.1" in (card.get("description") or ""), f"the card is a link element named “{card.get('description')}”")
    paths = fetched(log)
    t.check("/page.html" in paths and "/secret.html" not in paths,
            f"the page server answered {paths}: the homeserver fetched the unencrypted room's page and never the encrypted room's")

    # Hide Preview takes the card away, and it stays away after a relaunch.
    app.press("role=AXButton;exact=Hide Preview")
    # The card is gone from a read that finds the message it belonged to.
    t.wait("the hidden card to go", lambda: card_gone(app, plain_name, said, first), 10)
    t.note("Hide Preview removed the card")
    app.quit()
    app = t.launch(agent=False)
    steps.wait_shows_anywhere(t, app, plain_name)
    app.select(f"role=AXCell;label={plain_name}")
    app.wait_for(f"the composer of “{plain_name}”", 15, role="AXTextArea", label=f"Message {plain_name}")
    bob.send_text(t.room, f"and {base}/second.html {tag}")
    app.wait_for(f"the preview card “{second}”", 30, role="AXLink", label=second)
    steps.find_absent(app, dict(role="AXLink", label=second), role="AXLink", label=first)
    t.note("after a relaunch the newer message shows its card and the hidden one stays hidden")
    t.check("/secret.html" not in fetched(log), "the encrypted room's page was never fetched")
