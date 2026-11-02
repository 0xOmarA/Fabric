"""Design corpus commands for the nio base peer (DESIGN.md 5.2, W14.2): media of every kind the corpus shows,
generated here and sent the way a nio client sends it, and a lookup of events by the corpus marker.

Loaded with ``--extensions Tests/Peers/design``. Images are PNGs drawn with the standard library (``zlib``), audio a
short WAV of a tone, a document a one-page PDF; in an encrypted room each file is encrypted by
``nio.crypto.attachments.encrypt_attachment`` before upload, so the ``EncryptedFile`` Fabric opens was made by an
implementation Fabric did not write. Commands:

ext_design_send_media   {"room": id, "kind": "image"|"file"|"audio"|"sticker", "name": n, "encrypted": bool,
                         "width": w?, "height": h?, "colour": [r, g, b]?, "body": text?, "extra": {...}?}
                        generate, upload and send one media event (``m.room.message`` of msgtype ``m.image``,
                        ``m.file`` or ``m.audio``, or ``m.sticker``); ``extra`` is merged into the content.
                        Returns ``{"event_id": e, "url": mxc}``.
ext_design_upload_png   {"width": w, "height": h, "colour": [r, g, b]}
                        upload a plain PNG and return ``{"url": mxc}`` (avatars, image packs).
ext_design_find         {"marker": m, "room": id}
                        sync until an event of ``room`` whose content carries ``"app.fabric.corpus": m`` arrived,
                        and return ``{"event_id": e, "type": t}``. Each sync is a long poll the server answers when
                        something arrives, so the wait is for events, never a deadline of its own.
ext_design_write_png    {"path": p, "width": w, "height": h, "colour": [r, g, b]}
                        write a PNG file (the link preview fixture page's image).
ext_design_now_ms       {}  the server's clock in milliseconds since 1970, from the ``Date`` header of a ``/versions``
                        answer (a verification request's timestamp, which Fabric judges against the server's time).
"""

import asyncio
import email.utils
import math
import struct
import zlib
from pathlib import Path

import nio
from nio.crypto.attachments import encrypt_attachment


def register(peer):
    peer.commands["ext_design_send_media"] = send_media
    peer.commands["ext_design_upload_png"] = upload_png
    peer.commands["ext_design_find"] = find
    peer.commands["ext_design_write_png"] = write_png
    peer.commands["ext_design_now_ms"] = now_ms


def png(width, height, colour):
    """A PNG of one colour with a lighter diagonal band, so it is not a flat swatch."""
    red, green, blue = colour
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            band = abs((x + y) % max(1, width // 2) - width // 4) < max(1, width // 16)
            lift = 40 if band else 0
            row += bytes([min(255, red + lift), min(255, green + lift), min(255, blue + lift)])
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def wav(seconds=3.0, rate=8000):
    """A WAV of a tone that rises and falls, so a waveform has a shape."""
    frames = bytearray()
    for index in range(int(seconds * rate)):
        envelope = abs(math.sin(math.pi * index / (rate * 0.75)))
        frames += struct.pack("<h", int(12000 * envelope * math.sin(2 * math.pi * 440 * index / rate)))
    header = b"RIFF" + struct.pack("<I", 36 + len(frames)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
    return header + b"data" + struct.pack("<I", len(frames)) + bytes(frames)


def pdf(title):
    """A one-page PDF with one line of text."""
    text = title.replace("(", "").replace(")", "")
    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        None,
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    stream = f"BT /F1 24 Tf 72 760 Td ({text}) Tj ET"
    objects[3] = f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream"
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{number} 0 obj\n{body}\nendobj\n".encode()
    start = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for offset in offsets:
        out += f"{offset:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n".encode()
    return bytes(out)


async def upload(peer, data, content_type, encrypted):
    """Uploads ``data``, encrypted when asked; returns the content URI and the EncryptedFile or ``None``."""
    keys = None
    if encrypted:
        data, keys = encrypt_attachment(data)
        content_type = "application/octet-stream"
    response, _ = await peer.client.upload(lambda *_: data, content_type=content_type, filesize=len(data))
    peer.require(response)
    file = None if keys is None else {"url": response.content_uri, **keys}
    return response.content_uri, file


async def send_media(peer, args):
    kind = args["kind"]
    name = args["name"]
    encrypted = bool(args.get("encrypted", False))
    width = int(args.get("width", 640))
    height = int(args.get("height", 480))
    colour = args.get("colour", [90, 120, 200])
    if kind in ("image", "sticker"):
        data, mimetype = png(width, height, colour), "image/png"
        info = {"mimetype": mimetype, "size": len(data), "w": width, "h": height}
    elif kind == "audio":
        data, mimetype = wav(), "audio/wav"
        info = {"mimetype": mimetype, "size": len(data), "duration": 3000}
    else:
        data, mimetype = pdf(name), "application/pdf"
        info = {"mimetype": mimetype, "size": len(data)}
    url, file = await upload(peer, data, mimetype, encrypted)
    content = {"body": args.get("body", name), "info": info}
    if file is None:
        content["url"] = url
    else:
        content["file"] = file
    if kind == "sticker":
        event_type = "m.sticker"
    else:
        event_type = "m.room.message"
        content["msgtype"] = {"image": "m.image", "audio": "m.audio", "file": "m.file"}[kind]
        if kind == "file":
            content["filename"] = name
    content.update(args.get("extra") or {})
    result = await peer._send(args["room"], event_type, content)
    return {"event_id": result["event_id"], "url": url}


async def upload_png(peer, args):
    url, _ = await upload(peer, png(int(args.get("width", 96)), int(args.get("height", 96)), args.get("colour", [200, 120, 90])), "image/png", False)
    return {"url": url}


async def find(peer, args):
    marker = args["marker"]
    room = args["room"]
    while True:
        response = await peer.client.room_messages(room, start=peer.client.next_batch or "", limit=100, direction=nio.MessageDirection.back)
        if isinstance(response, nio.RoomMessagesResponse):
            for event in response.chunk:
                source = getattr(event, "source", {}) or {}
                content = source.get("content", {}) or {}
                if isinstance(event, nio.MegolmEvent):
                    try:
                        decrypted = peer.client.decrypt_event(event)
                    except Exception:  # a key nio lacks: this event cannot be the one sought until the key arrives
                        continue
                    content = (getattr(decrypted, "source", {}) or {}).get("content", {}) or {}
                    if content.get("app.fabric.corpus") == marker:
                        return {"event_id": event.event_id, "type": decrypted.source.get("type")}
                    continue
                if content.get("app.fabric.corpus") == marker:
                    return {"event_id": getattr(event, "event_id", None) or source.get("event_id"), "type": source.get("type")}
        # A long poll: the server answers as soon as an event or a key for this peer arrives.
        await peer._sync_and_keys(LONG_POLL_MS, None)


# How long the server may hold a sync of `find` open when nothing arrives; an arrival ends it at once.
LONG_POLL_MS = 30000


async def now_ms(peer, args):
    response = await peer.client.send("GET", "/_matrix/client/versions")
    date = response.headers.get("Date")
    await response.release()
    if date is None:
        raise RuntimeError("the server's /versions answer carries no Date header")
    return {"now_ms": int(email.utils.parsedate_to_datetime(date).timestamp() * 1000)}


async def write_png(peer, args):
    Path(args["path"]).write_bytes(png(int(args.get("width", 600)), int(args.get("height", 315)), args.get("colour", [60, 140, 90])))
    return {}
