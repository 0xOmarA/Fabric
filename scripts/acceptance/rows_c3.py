"""C3: encrypted attachments both ways, against a matrix-nio (vodozemac) peer.

The app's side is driven only through Accessibility by process id. Every outcome is judged outside the app: the
server's own copy of each event and each upload (read with the peer user's token), nio's decryption of the events,
nio's `decrypt_attachment` over the bytes the server serves, the app's data root (the media cache must hold only
ciphertext) and its private temporary folder `TMPDIR/Fabric/<pid>/`, the one place the app writes decrypted bytes
(TemporaryPlaintextArea), where the file Quick Look shows must equal the original.

The nio peer helper (`NioHost`, `NioPeer`, `events_of`) is copied from rows_d1_d2.py (row D1's helper), with the media
extension Tests/Peers/media added so the peer uploads with nio's own `encrypt_attachment`.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import struct
import subprocess
import threading
import time
import urllib.request
import zlib
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

# MARK: matrix-nio peers (copied from rows_d1_d2.py, media extension added)

PEERS = kit.REPO / "Tests" / "Peers"
NIO_EXTENSIONS = [PEERS / "EI", PEERS / "sync", PEERS / "media"]
NIO_PYTHON = kit.TOOLS / "venv" / "bin" / "python3"


class NioHost:
    """One nio peer host process for the row; every peer of the row lives on it. It stops with the row: it adds itself
    to the row's watches, which `Row.clean` stops. Every request is bounded: one that never answers fails the row."""

    def __init__(self, t: Row):
        if not NIO_PYTHON.exists():
            raise kit.SetupError(f"the tools' Python environment is missing ({NIO_PYTHON}); link .tools first")
        self.t = t
        self.log_path = t.folder / "nio-host.stderr.log"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(t.folder) + "/")
        self.process = subprocess.Popen([str(NIO_PYTHON), str(PEERS / "nio" / "peer_host.py")], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=open(self.log_path, "w"), text=True, env=env,
                                        cwd=str(t.folder), start_new_session=True)
        self.answers: Dict[int, Dict[str, Any]] = {}
        self.events: List[Dict[str, Any]] = []
        self.lock = threading.Condition()
        self.next_id = 0
        self.count = 0
        threading.Thread(target=self._read, daemon=True).start()
        t.watches.append(self)

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self.lock:
                if "event" in message:
                    self.events.append(message)
                else:
                    self.answers[message.get("id")] = message
                self.lock.notify_all()

    def request(self, message: Dict[str, Any], timeout: float) -> Dict[str, Any]:
        with self.lock:
            self.next_id += 1
            identifier = self.next_id
        message["id"] = identifier
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + timeout
        with self.lock:
            while identifier not in self.answers:
                left = deadline - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    tail = self.log_path.read_text()[-600:] if self.log_path.exists() else ""
                    raise Fail(f"nio {message.get('cmd')} did not answer within {timeout:g} s: {tail}")
                self.lock.wait(min(left, 0.5))
            answer = self.answers.pop(identifier)
        if not answer.get("ok"):
            raise Fail(f"nio {message.get('cmd')} failed: {answer.get('error')}")
        return answer.get("result") or {}

    def open(self, user: matrix.User, device_name: str = "nio peer") -> "NioPeer":
        """A nio peer signed in with `user`'s password as a new device of its own, its keys uploaded."""
        self.count += 1
        peer = NioPeer(self, f"p{self.count}", user)
        self.request({"peer": peer.name, "cmd": "open_peer",
                      "args": {"extensions": [str(e) for e in NIO_EXTENSIONS]}}, 60)
        peer.device_id = peer.call("login", homeserver=user.base, user_id=user.user_id, password=user.password,
                                   device_name=device_name)["device_id"]
        peer.sync()
        peer.call("ext_ei_verify_drain")  # the EI driver captures to-device events from its first call on
        return peer

    def stop(self) -> None:
        if self.process.poll() is None:
            try:
                assert self.process.stdin is not None
                self.process.stdin.close()
                self.process.wait(5)
            except (OSError, subprocess.TimeoutExpired):
                self.process.kill()


class NioPeer:
    """One nio device. Its sync is driven by the row (`sync`, or `wait_message`, which syncs while it waits), never by
    nio's own loop, because the EI and sync extensions sync by themselves and two syncs of one client corrupt it."""

    def __init__(self, host: NioHost, name: str, user: matrix.User):
        self.host, self.name, self.user, self.user_id = host, name, user, user.user_id
        self.device_id = ""

    def call(self, command: str, timeout: float = 60, **args: Any) -> Dict[str, Any]:
        return self.host.request({"peer": self.name, "cmd": command, "args": args}, timeout)

    def sync(self) -> None:
        self.call("sync_once", timeout_ms=0)

    def messages(self, room: str) -> List[Dict[str, Any]]:
        """Room messages this peer's syncs delivered in `room`, oldest first: {event_id, sender, body, decrypted,
        source}; for an event nio decrypted, `source` is the decrypted event."""
        with self.host.lock:
            return [e["data"] for e in self.host.events if e.get("peer") == self.name and e["event"] == "room_message"
                    and e["data"].get("room_id") == room]

    def wait_message(self, t: Row, room: str, match: Callable[[Dict[str, Any]], bool], what: str,
                     timeout: float = 60) -> Dict[str, Any]:
        def found() -> Optional[Dict[str, Any]]:
            hit = next((m for m in self.messages(room) if match(m)), None)
            if hit is None:
                self.sync()
                hit = next((m for m in self.messages(room) if match(m)), None)
            return hit
        return t.wait(what, found, timeout, interval=0.5)


def events_of(user: matrix.User, room: str, sender: str) -> List[Dict[str, Any]]:
    """`sender`'s non-state events in `room` as the server holds them, read with `user`'s token, oldest first."""
    found: List[Dict[str, Any]] = []
    token = None
    for _ in range(10):
        path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?dir=b&limit=100"
        answer = user.call("GET", path + (f"&from={matrix.quote(token)}" if token else ""))
        chunk = answer.get("chunk", [])
        found += [e for e in chunk if e.get("sender") == sender and "state_key" not in e]
        token = answer.get("end")
        if not chunk or not token:
            break
    return list(reversed(found))


# MARK: Media, judged outside the app


def png(width: int, height: int, seed: bytes, exif: bytes = b"", xmp: bytes = b"") -> bytes:
    """A valid RGB PNG of `width` x `height` whose pixels depend on `seed`: every run's picture is new bytes. `exif`, a
    TIFF-structured EXIF block, goes into an eXIf chunk before the image data, where a camera or editor puts it."""
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows += bytes(((x * 7 + seed[0]) & 255, (y * 5 + seed[1]) & 255, ((x ^ y) + seed[2]) & 255))
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + (chunk(b"eXIf", exif) if exif else b"")
            + (chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0" + xmp) if xmp else b"")
            + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b""))


# MARK: A planted location

# The location planted in the row's pictures: 51°28'40.87" N, 13°24'33.13" E, 432.1 m. Its rationals' bytes are
# distinctive, so a copy anywhere in a file (in either byte order) is found even outside an EXIF block.
PLANTED_LATITUDE = [(51, 1), (28, 1), (4087, 100)]
PLANTED_LONGITUDE = [(13, 1), (24, 1), (3313, 100)]
PLANTED_ALTITUDE = (4321, 10)
PLANTED_TAGS = {"Make": "AcceptanceCam", "Model": "C3 Model 7", "DateTime": "2026:11:13 06:45:00",
                "DateTimeOriginal": "2026:11:12 21:30:00", "Orientation": 1}
# The place name planted beside the GPS position: a location is a position and a name.
PLANTED_PLACE = {"City": "Klein Fabrikstadt", "Sublocation": "Am Alten Fabrikufer", "Country": "Acceptancia"}


def xmp_packet() -> bytes:
    """An XMP packet naming the planted place: photoshop:City and photoshop:Country, Iptc4xmpCore:Location."""
    return ('<?xpacket begin="\ufeff" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/">'
            '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" '
            'xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" '
            'xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/" '
            f'photoshop:City="{PLANTED_PLACE["City"]}" photoshop:Country="{PLANTED_PLACE["Country"]}" '
            f'Iptc4xmpCore:Location="{PLANTED_PLACE["Sublocation"]}"/></rdf:RDF></x:xmpmeta>'
            '<?xpacket end="w"?>').encode()


def iptc_block() -> bytes:
    """A Photoshop image resource block holding IPTC-IIM (resource 0x0404, as editors write it in a JPEG's APP13):
    UTF-8, then city (2:90), sublocation (2:92) and country (2:101)."""
    def dataset(record: int, number: int, value: bytes) -> bytes:
        return struct.pack(">BBBH", 0x1C, record, number, len(value)) + value
    iim = (dataset(1, 90, b"\x1b%G") + dataset(2, 90, PLANTED_PLACE["City"].encode())
           + dataset(2, 92, PLANTED_PLACE["Sublocation"].encode()) + dataset(2, 101, PLANTED_PLACE["Country"].encode()))
    return b"8BIM" + struct.pack(">H", 0x0404) + b"\0\0" + struct.pack(">I", len(iim)) + iim + (b"\0" if len(iim) % 2 else b"")


TAG_NAMES = {0x010F: "Make", 0x0110: "Model", 0x0112: "Orientation", 0x0132: "DateTime", 0x9003: "DateTimeOriginal"}


def exif_block(location: bool = True) -> bytes:
    """A little-endian TIFF-structured EXIF block as a phone writes one: Make, Model, Orientation 1, DateTime, an Exif
    IFD with DateTimeOriginal and, when `location`, a GPS IFD with the planted latitude, longitude and altitude."""
    def ascii(text: str) -> tuple:
        data = text.encode() + b"\0"
        return 2, len(data), data
    def rationals(values: List[tuple]) -> tuple:
        return 5, len(values), b"".join(struct.pack("<II", n, d) for n, d in values)
    def ifd(entries: Dict[int, tuple], start: int) -> bytes:
        overflow_at = start + 2 + 12 * len(entries) + 4
        head, tail = struct.pack("<H", len(entries)), b""
        for tag in sorted(entries):
            kind, count, data = entries[tag]
            if len(data) <= 4:
                head += struct.pack("<HHI", tag, kind, count) + data.ljust(4, b"\0")
            else:
                head += struct.pack("<HHII", tag, kind, count, overflow_at + len(tail))
                tail += data + (b"\0" if len(data) % 2 else b"")
        return head + struct.pack("<I", 0) + tail
    exif_entries = {0x9003: ascii(PLANTED_TAGS["DateTimeOriginal"])}
    gps_entries = {0x0000: (1, 4, bytes((2, 3, 0, 0))), 0x0001: ascii("N"), 0x0002: rationals(PLANTED_LATITUDE),
                   0x0003: ascii("E"), 0x0004: rationals(PLANTED_LONGITUDE), 0x0005: (1, 1, b"\0"),
                   0x0006: rationals([PLANTED_ALTITUDE])}
    def first(pointers: Dict[int, int]) -> Dict[int, tuple]:
        entries = {0x010F: ascii(PLANTED_TAGS["Make"]), 0x0110: ascii(PLANTED_TAGS["Model"]),
                   0x0112: (3, 1, struct.pack("<H", PLANTED_TAGS["Orientation"])),
                   0x0132: ascii(PLANTED_TAGS["DateTime"])}
        entries.update({tag: (4, 1, struct.pack("<I", at)) for tag, at in pointers.items()})
        return entries
    pointers = {0x8769: 0, **({0x8825: 0} if location else {})}
    size0 = len(ifd(first(pointers), 8))
    exif_at = 8 + size0
    exif_ifd = ifd(exif_entries, exif_at)
    pointers[0x8769] = exif_at
    gps_ifd = b""
    if location:
        pointers[0x8825] = exif_at + len(exif_ifd)
        gps_ifd = ifd(gps_entries, pointers[0x8825])
    return b"II*\0" + struct.pack("<I", 8) + ifd(first(pointers), 8) + exif_ifd + gps_ifd


def jpeg(width: int, height: int, seed: bytes, exif: bytes = b"", xmp: bytes = b"", iptc: bytes = b"") -> bytes:
    """A valid baseline greyscale JPEG of `width` x `height` (multiples of 8), written here without an image library:
    each 8x8 block is one flat grey that depends on `seed`, coded by its DC coefficient alone (quantiser 1, the
    standard luminance DC Huffman table, a one-code AC table for end-of-block). `exif` goes into an APP1 Exif segment
    right after the start, as a phone's photo carries it."""
    def segment(marker: int, body: bytes) -> bytes:
        return struct.pack(">BBH", 0xFF, marker, len(body) + 2) + body
    dc_bits = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
    dc_codes, code, k = {}, 0, 0
    for length, count in enumerate(dc_bits, start=1):
        for _ in range(count):
            dc_codes[k] = (code, length)
            code, k = code + 1, k + 1
        code <<= 1
    bits: List[int] = []
    def put(value: int, length: int) -> None:
        bits.extend((value >> (length - 1 - i)) & 1 for i in range(length))
    previous = 0
    for by in range(height // 8):
        for bx in range(width // 8):
            grey = (bx * 3 + by * 5 + seed[0] + ((bx * by) ^ seed[1])) % 200 + 28
            dc = 8 * (grey - 128)
            diff, previous = dc - previous, dc
            size = abs(diff).bit_length()
            put(*dc_codes[size])
            if size:
                put(diff if diff > 0 else diff + (1 << size) - 1, size)
            put(0, 1)  # end of block: the AC table's one code
    bits.extend([1] * (-len(bits) % 8))
    scan = bytearray()
    for i in range(0, len(bits), 8):
        byte = int("".join(map(str, bits[i:i + 8])), 2)
        scan.append(byte)
        if byte == 0xFF:
            scan.append(0)
    return (b"\xff\xd8" + (segment(0xE1, b"Exif\0\0" + exif) if exif else b"")
            + (segment(0xE1, b"http://ns.adobe.com/xap/1.0/\0" + xmp) if xmp else b"")
            + (segment(0xED, b"Photoshop 3.0\0" + iptc) if iptc else b"")
            + segment(0xDB, bytes([0]) + bytes([1] * 64))
            + segment(0xC0, struct.pack(">BHHB", 8, height, width, 1) + bytes((1, 0x11, 0)))
            + segment(0xC4, bytes([0x00]) + bytes(dc_bits) + bytes(range(12)))
            + segment(0xC4, bytes([0x10]) + bytes([1] + [0] * 15) + bytes([0]))
            + segment(0xDA, bytes((1, 1, 0x00, 0, 63, 0))) + bytes(scan) + b"\xff\xd9")


def metadata_blocks(data: bytes) -> Dict[str, List[bytes]]:
    """The EXIF blocks and XMP packets of a PNG (eXIf, the "Raw profile type exif" text chunks, XMP in iTXt) or a JPEG
    (APP1 Exif and APP1 XMP segments); anything else yields none."""
    found: Dict[str, List[bytes]] = {"exif": [], "xmp": []}
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        position = 8
        while position + 8 <= len(data):
            length, kind = struct.unpack(">I4s", data[position:position + 8])
            body = data[position + 8:position + 8 + length]
            if kind == b"eXIf":
                found["exif"].append(body)
            elif kind in (b"tEXt", b"zTXt", b"iTXt"):
                keyword, _, rest = body.partition(b"\0")
                if kind == b"zTXt":
                    rest = zlib.decompress(rest[1:])
                elif kind == b"iTXt":
                    flag, rest = rest[0], rest[2:]
                    rest = rest.split(b"\0", 2)[-1]
                    rest = zlib.decompress(rest) if flag else rest
                if keyword == b"XML:com.adobe.xmp":
                    found["xmp"].append(rest)
                elif keyword.startswith(b"Raw profile type exif") or keyword.startswith(b"Raw profile type APP1"):
                    hexed = b"".join(rest.split(b"\n")[3:]).replace(b" ", b"")
                    try:
                        raw = bytes.fromhex(hexed.decode())
                        found["exif"].append(raw[6:] if raw.startswith(b"Exif\0\0") else raw)
                    except ValueError:
                        found["exif"].append(rest)
            position += 12 + length
    elif data.startswith(b"\xff\xd8"):
        position = 2
        while position + 4 <= len(data) and data[position] == 0xFF:
            marker = data[position + 1]
            if marker in (0xD9, 0xDA):
                break
            length = struct.unpack(">H", data[position + 2:position + 4])[0]
            body = data[position + 4:position + 2 + length]
            if marker == 0xE1 and body.startswith(b"Exif\0\0"):
                found["exif"].append(body[6:])
            elif marker == 0xE1 and body.startswith(b"http://ns.adobe.com/xap/1.0/\0"):
                found["xmp"].append(body)
            position += 2 + length
    return found


def tiff_tags(block: bytes) -> Dict[str, Any]:
    """The named tags of an EXIF block (IFD0 and its Exif IFD) and the tags of its GPS IFD, in either byte order."""
    tags: Dict[str, Any] = {"gps": {}}
    if block[:4] not in (b"II*\0", b"MM\0*"):
        return tags
    order = "<" if block[:2] == b"II" else ">"
    def value(kind: int, count: int, field: bytes) -> Any:
        size = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1}.get(kind, 1) * count
        raw = field if size <= 4 else block[struct.unpack(order + "I", field)[0]:][:size]
        if kind == 2:
            return raw.rstrip(b"\0").decode(errors="replace")
        if kind == 3:
            return struct.unpack(order + "H" * count, raw[:2 * count])[0 if count == 1 else slice(None)]
        if kind == 4:
            return struct.unpack(order + "I" * count, raw[:4 * count])[0 if count == 1 else slice(None)]
        if kind == 5:
            return [struct.unpack(order + "II", raw[i:i + 8]) for i in range(0, 8 * count, 8)]
        return raw
    def walk(at: int, into: Dict[str, Any], depth: int = 0) -> None:
        if depth > 3 or at + 2 > len(block):
            return
        count = struct.unpack(order + "H", block[at:at + 2])[0]
        for i in range(count):
            entry = block[at + 2 + 12 * i:at + 14 + 12 * i]
            if len(entry) < 12:
                return
            tag, kind, n = struct.unpack(order + "HHI", entry[:8])
            v = value(kind, n, entry[8:12])
            if tag == 0x8825:
                walk(v, tags["gps"], depth + 1)
                tags["gps"].setdefault("pointer", v)
            elif tag == 0x8769:
                walk(v, into, depth + 1)
            elif into is tags["gps"]:
                into[tag] = v
            elif tag in TAG_NAMES:
                into[TAG_NAMES[tag]] = v
    walk(struct.unpack(order + "I", block[4:8])[0], tags)
    return tags


def location_traces(data: bytes) -> List[str]:
    """Every trace of the planted location in `data`: a GPS IFD in any EXIF block, a GPS property in any XMP packet,
    or the planted latitude, longitude or altitude rationals anywhere in the bytes, in either byte order."""
    traces = []
    blocks = metadata_blocks(data)
    for block in blocks["exif"]:
        gps = tiff_tags(block)["gps"]
        if gps:
            traces.append(f"an EXIF GPS IFD with tags {sorted(k for k in gps if k != 'pointer')}")
    for packet in blocks["xmp"]:
        if b"GPS" in packet:
            traces.append("an XMP packet naming GPS")
    for name, text in PLANTED_PLACE.items():
        for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
            if text.encode(encoding) in data:
                traces.append(f"the planted {name.lower()} name “{text}” ({encoding})")
                break
    for name, values in (("latitude", PLANTED_LATITUDE), ("longitude", PLANTED_LONGITUDE), ("altitude", [PLANTED_ALTITUDE])):
        for order in "<>":
            if b"".join(struct.pack(order + "II", n, d) for n, d in values) in data:
                traces.append(f"the planted {name} bytes ({'little' if order == '<' else 'big'}-endian)")
    return traces


def kept_tags(data: bytes) -> str:
    """Which of the planted non-location tags `data` still carries, for a note."""
    found: Dict[str, Any] = {}
    blocks = metadata_blocks(data)
    for block in blocks["exif"]:
        found.update({k: v for k, v in tiff_tags(block).items() if k != "gps"})
    xmp = b"".join(blocks["xmp"])
    parts = []
    for name, planted in PLANTED_TAGS.items():
        if name in found:
            parts.append(f"{name} kept" + ("" if found[name] == planted else f" as {found[name]!r}"))
        elif str(planted).encode() in xmp or (name == "Model" and planted.encode() in data):
            parts.append(f"{name} kept (XMP)")
        else:
            parts.append(f"{name} dropped")
    return ", ".join(parts)


EXIFTOOL = next((Path(p) for p in ("/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool") if Path(p).exists()), None)
LOCATION_FIELDS = ("GPS", "City", "Country", "Location", "Sub-location", "State", "Province")


def exiftool_location(t: Row, data: bytes, name: str) -> Optional[List[str]]:
    """What exiftool (Perl, not the app's ImageIO) reads of position or place from `data`: every GPS, city, country,
    location or state field, as "group:tag = value"; None when exiftool is not on this Mac."""
    if EXIFTOOL is None:
        return None
    path = t.folder / f"exiftool-{secrets.token_hex(3)}-{name}"
    path.write_bytes(data)
    result = subprocess.run([str(EXIFTOOL), "-a", "-G1", "-s", "-n", str(path)], capture_output=True, text=True, timeout=120)
    path.unlink()
    found = []
    for line in result.stdout.splitlines():
        field, _, value = line.partition(":")
        tag = field.split("]")[-1].strip()
        if any(word.lower() in tag.lower() for word in LOCATION_FIELDS) and "GPSVersionID" not in tag:
            found.append(f"{field.strip()} = {value.strip()}")
    return found


def exiftool_tags(t: Row, data: bytes, name: str) -> str:
    """The camera model, dates and orientation exiftool reads from `data`, for a note."""
    if EXIFTOOL is None:
        return "exiftool absent"
    path = t.folder / f"exiftool-{secrets.token_hex(3)}-{name}"
    path.write_bytes(data)
    result = subprocess.run([str(EXIFTOOL), "-s3", "-f", "-Make", "-Model", "-DateTimeOriginal", "-Orientation",
                             str(path)], capture_output=True, text=True, timeout=120)
    path.unlink()
    values = result.stdout.splitlines()
    return ", ".join(f"{k} {'dropped' if v == '-' else 'kept'}" for k, v in
                     zip(("Make", "Model", "DateTimeOriginal", "Orientation"), values + ["-"] * 4))


def heic(t: Row, source_png: Path, out: Path) -> Optional[str]:
    """A HEIC of `source_png` carrying the planted GPS, camera tags and place names, as an iPhone photo carries them;
    None when made, else why not. HEVC cannot be written by hand here, so Apple's sips encodes the picture and
    exiftool writes the metadata; the check of what nio receives reads it with exiftool and the row's byte scan."""
    if EXIFTOOL is None:
        return "exiftool is not on this Mac"
    encoded = subprocess.run(["/usr/bin/sips", "-s", "format", "heic", str(source_png), "--out", str(out)],
                             capture_output=True, text=True, timeout=180)
    if encoded.returncode != 0 or not out.exists():
        return f"sips could not write HEIC: {encoded.stderr.strip()[:120]}"
    lat = " ".join(f"{n / d:g}" for n, d in PLANTED_LATITUDE)
    lon = " ".join(f"{n / d:g}" for n, d in PLANTED_LONGITUDE)
    written = subprocess.run([str(EXIFTOOL), "-q", "-overwrite_original", f"-GPSLatitude={lat}", "-GPSLatitudeRef=N",
                              f"-GPSLongitude={lon}", "-GPSLongitudeRef=E",
                              f"-GPSAltitude={PLANTED_ALTITUDE[0] / PLANTED_ALTITUDE[1]:g}", "-GPSAltitudeRef=0",
                              f"-Make={PLANTED_TAGS['Make']}", f"-Model={PLANTED_TAGS['Model']}",
                              f"-DateTimeOriginal={PLANTED_TAGS['DateTimeOriginal']}",
                              f"-XMP-photoshop:City={PLANTED_PLACE['City']}",
                              f"-XMP-photoshop:Country={PLANTED_PLACE['Country']}",
                              f"-XMP-iptcCore:Location={PLANTED_PLACE['Sublocation']}", str(out)],
                             capture_output=True, text=True, timeout=180)
    if written.returncode != 0:
        return f"exiftool could not write the HEIC's metadata: {written.stderr.strip()[:120]}"
    return None


# MARK: A planted location in a video and a recording

PLANTED_ISO6709 = "+51.4780+013.4092+432.100/"
# What a video's or a recording's location looks like in its bytes: QuickTime's user-data atom, 3GPP's box, the
# metadata key, the position's text and the planted place.
MOVIE_LOCATION_MARKS = {"©xyz": b"\xa9xyz", "loci": b"loci", "ISO6709 key": b"ISO6709", "location key": b"quicktime.location",
                        "position": PLANTED_ISO6709[:8].encode(), "place": PLANTED_PLACE["City"].encode()}
MOVIE_FRAME = b"\x80" * (16 * 16 * 2)


SUBTITLE_TEXT = f"GPS 51.4780 N 13.4092 E {PLANTED_PLACE['City']}".encode()


def planted_movie(subtitles: bool = False, metadata: bool = True) -> bytes:
    """A QuickTime movie of four uncompressed 16x16 frames (AVFoundation reads one video track; it renders no poster
    from them), its location planted as an iPhone writes it: udta/©xyz, and the mdta items
    com.apple.quicktime.location.ISO6709 and com.apple.quicktime.location.name (left out without `metadata`). With
    `subtitles`, a second track (`sbtl`, `tx3g`) whose one subtitle names the position and the place, where drones write
    their GPS. Written without a media library."""
    be32 = lambda v: struct.pack(">I", v)
    be16 = lambda v: struct.pack(">H", v)
    box = lambda kind, content: be32(len(content) + 8) + kind + content
    full = lambda kind, content: box(kind, b"\0\0\0\0" + content)
    w = h = 16
    frames, timescale, dur = 4, 600, 150
    ftyp = box(b"ftyp", b"qt  " + be32(0) + b"qt  ")
    subtitle = struct.pack(">H", len(SUBTITLE_TEXT)) + SUBTITLE_TEXT if subtitles else b""
    mdat = box(b"mdat", MOVIE_FRAME * frames + subtitle)
    matrix = b"".join(be32(v) for v in (0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000))
    mvhd = full(b"mvhd", be32(0) * 2 + be32(timescale) + be32(frames * dur) + be32(0x10000) + be16(0x100) + b"\0" * 10
                + matrix + b"\0" * 24 + be32(2))
    tkhd = full(b"tkhd", be32(0) * 2 + be32(1) + be32(0) + be32(frames * dur) + b"\0" * 16 + matrix + be32(w << 16)
                + be32(h << 16))
    mdhd = full(b"mdhd", be32(0) * 2 + be32(timescale) + be32(frames * dur) + be16(0x55C4) + be16(0))
    hdlr = full(b"hdlr", be32(0) + b"vide" + b"\0" * 13)
    vmhd = box(b"vmhd", b"\0\0\0\1" + b"\0" * 8)
    dinf = box(b"dinf", full(b"dref", be32(1) + box(b"url ", b"\0\0\0\1")))
    entry = box(b"2vuy", b"\0" * 6 + be16(1) + b"\0" * 16 + be16(w) + be16(h) + be32(0x480000) * 2 + be32(0) + be16(1)
                + b"\0" * 32 + be16(24) + be16(0xFFFF))
    stbl = box(b"stbl", full(b"stsd", be32(1) + entry) + full(b"stts", be32(1) + be32(frames) + be32(dur))
               + full(b"stsc", be32(1) + be32(1) + be32(frames) + be32(1)) + full(b"stsz", be32(len(MOVIE_FRAME)) + be32(frames))
               + full(b"stco", be32(1) + be32(len(ftyp) + 8)))
    trak = box(b"trak", tkhd + box(b"mdia", mdhd + hdlr + box(b"minf", vmhd + dinf + stbl)))
    if subtitles:
        text_entry = box(b"tx3g", b"\0" * 6 + be16(1) + b"\0" * 30 + box(b"ftab", be16(1) + be16(1) + b"\x05Arial"))
        text_stbl = box(b"stbl", full(b"stsd", be32(1) + text_entry) + full(b"stts", be32(1) + be32(1) + be32(frames * dur))
                        + full(b"stsc", be32(1) + be32(1) + be32(1) + be32(1)) + full(b"stsz", be32(len(subtitle)) + be32(1))
                        + full(b"stco", be32(1) + be32(len(ftyp) + 8 + len(MOVIE_FRAME) * frames)))
        text_tkhd = full(b"tkhd", be32(0) * 2 + be32(2) + be32(0) + be32(frames * dur) + b"\0" * 16 + matrix + be32(0) + be32(0))
        trak += box(b"trak", text_tkhd + box(b"mdia", mdhd + full(b"hdlr", be32(0) + b"sbtl" + b"\0" * 13)
                                             + box(b"minf", box(b"nmhd", b"\0" * 4) + dinf + text_stbl)))
    position = PLANTED_ISO6709.encode()
    keys = [b"com.apple.quicktime.location.ISO6709", b"com.apple.quicktime.location.name"]
    keys_box = full(b"keys", be32(len(keys)) + b"".join(be32(len(k) + 8) + b"mdta" + k for k in keys))
    ilst = box(b"ilst", box(be32(1), box(b"data", be32(1) + be32(0) + position))
               + box(be32(2), box(b"data", be32(1) + be32(0) + PLANTED_PLACE["City"].encode())))
    udta = box(b"udta", box(b"\xa9xyz", be16(len(position)) + be16(0x15C7) + position))
    meta = box(b"meta", full(b"hdlr", be32(0) + b"mdta" + b"\0" * 13) + keys_box + ilst)
    return ftyp + mdat + box(b"moov", mvhd + trak + (udta + meta if metadata else b""))


def silent_wave(seconds: float = 0.5, rate: int = 8000) -> bytes:
    """A mono 16-bit PCM WAVE file of silence."""
    data = b"\0\0" * int(seconds * rate)
    fmt = struct.pack("<HHIIHH", 1, 1, rate, rate * 2, 2, 16)
    body = b"WAVE" + b"fmt " + struct.pack("<I", len(fmt)) + fmt + b"data" + struct.pack("<I", len(data)) + data
    return b"RIFF" + struct.pack("<I", len(body)) + body


MAKE_M4A = """import AVFoundation
let a = CommandLine.arguments
guard a.count == 4, let session = AVAssetExportSession(asset: AVURLAsset(url: URL(fileURLWithPath: a[1])),
    presetName: AVAssetExportPresetAppleM4A) else { exit(2) }
let item = AVMutableMetadataItem()
item.identifier = .quickTimeUserDataLocationISO6709
item.value = a[3] as NSString
session.metadata = [item]
let done = DispatchSemaphore(value: 0)
var status: Int32 = 1
Task { do { try await session.export(to: URL(fileURLWithPath: a[2]), as: .m4a); status = 0 } catch { status = 1 }; done.signal() }
done.wait()
exit(status)
"""


def planted_memo(t: Row, out: Path) -> Optional[str]:
    """Writes at `out` an .m4a (AAC) of half a second of silence carrying the planted position in 3GPP's loci, as a
    voice memo does, by AVFoundation's own export; None when made, else why not."""
    script, wave = t.folder / "make_m4a.swift", t.folder / "memo-source.wav"
    script.write_text(MAKE_M4A)
    wave.write_bytes(silent_wave())
    made = subprocess.run(["/usr/bin/xcrun", "swift", str(script), str(wave), str(out), PLANTED_ISO6709],
                          capture_output=True, text=True, timeout=300)
    if made.returncode != 0 or not out.exists():
        return f"the export answered {made.returncode}: {made.stderr.strip()[-160:]}"
    return None


def movie_location_traces(data: bytes) -> List[str]:
    """Every mark of the planted location in a video's or a recording's bytes."""
    return [name for name, mark in MOVIE_LOCATION_MARKS.items() if mark in data]


def sips_pixels(t: Row, data: bytes, name: str) -> bytes:
    """`data` (a picture this check cannot decode, a HEIC) decoded to PNG by Apple's sips, for the pixel comparison."""
    source, target = t.folder / f"sips-{secrets.token_hex(3)}-{name}", t.folder / f"sips-{secrets.token_hex(3)}.png"
    source.write_bytes(data)
    subprocess.run(["/usr/bin/sips", "-s", "format", "png", str(source), "--out", str(target)], capture_output=True,
                   timeout=180)
    decoded = target.read_bytes() if target.exists() else b""
    source.unlink()
    if target.exists():
        target.unlink()
    return decoded


def jpeg_frame(data: bytes) -> tuple:
    """(width, height, the entropy-coded scan) of a JPEG: two with the same size and scan show the same pixels."""
    position, size, scan = 2, None, b""
    while position + 4 <= len(data) and data[position] == 0xFF:
        marker = data[position + 1]
        length = struct.unpack(">H", data[position + 2:position + 4])[0]
        if marker in (0xC0, 0xC1, 0xC2):
            height, width = struct.unpack(">HH", data[position + 5:position + 9])
            size = (width, height)
        if marker == 0xDA:
            scan = data[position + 2 + length:data.rindex(b"\xff\xd9")]
            break
        position += 2 + length
    return (*(size or (0, 0)), scan)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_picture(data: bytes) -> bool:
    """Whether `data` starts like a PNG, JPEG, HEIC/AVIF, GIF, TIFF or WebP file."""
    return (data.startswith(b"\x89PNG") or data.startswith(b"\xff\xd8\xff") or data[4:8] == b"ftyp"
            or data.startswith(b"GIF8") or data[:4] in (b"II*\x00", b"MM\x00*") or data[8:12] == b"WEBP")


def download(user: matrix.User, mxc: str) -> bytes:
    """The bytes the server serves for `mxc` on the authenticated media endpoint, with `user`'s token."""
    if not mxc.startswith("mxc://"):
        raise Fail(f"{mxc!r} is not an mxc URI")
    server, _, media = mxc[len("mxc://"):].partition("/")
    path = f"/_matrix/client/v1/media/download/{matrix.quote(server)}/{matrix.quote(media)}"
    request = urllib.request.Request(user.base + path)
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


DECRYPT = """
import base64, json, sys
from nio.crypto.attachments import decrypt_attachment
spec = json.loads(sys.stdin.readline())
data = base64.b64decode(spec["ciphertext"])
try:
    plain = decrypt_attachment(data, spec["key"]["k"], spec["hashes"]["sha256"], spec["iv"])
    print(json.dumps({"ok": True, "plain": base64.b64encode(plain).decode()}))
except Exception as error:
    print(json.dumps({"ok": False, "error": f"{type(error).__name__}: {error}"}))
"""


def nio_decrypt(ciphertext: bytes, encrypted_file: Dict[str, Any]) -> bytes:
    """`ciphertext` decrypted by nio's `decrypt_attachment` (AES-256-CTR, SHA-256 checked first) with the key, iv and
    hash of an `EncryptedFile`; Fail with nio's reason when it refuses."""
    spec = {"ciphertext": base64.b64encode(ciphertext).decode(), "key": encrypted_file.get("key", {}),
            "hashes": encrypted_file.get("hashes", {}), "iv": encrypted_file.get("iv", "")}
    result = subprocess.run([str(NIO_PYTHON), "-I", "-c", DECRYPT], input=json.dumps(spec) + "\n", capture_output=True,
                            text=True, timeout=60)
    try:
        answer = json.loads(result.stdout.strip().splitlines()[-1])
    except (IndexError, json.JSONDecodeError):
        raise Fail(f"nio decrypt_attachment did not answer: {result.stderr[-400:]}") from None
    if not answer.get("ok"):
        raise Fail(f"nio decrypt_attachment refused the file: {answer.get('error')}")
    return base64.b64decode(answer["plain"])


def encrypted_file_problems(name: str, encrypted: Any) -> List[str]:
    """What is missing from an `EncryptedFile` (spec: url, key A256CTR JWK, iv, hashes.sha256, v2)."""
    if not isinstance(encrypted, dict):
        return [f"{name} is not an EncryptedFile object ({encrypted!r:.80})"]
    problems = []
    key = encrypted.get("key", {})
    if not str(encrypted.get("url", "")).startswith("mxc://"):
        problems.append(f"{name}.url is not an mxc URI")
    if key.get("alg") != "A256CTR" or key.get("kty") != "oct" or not key.get("k") or key.get("ext") is not True:
        problems.append(f"{name}.key is not an A256CTR JWK ({ {k: key.get(k) for k in ('alg', 'kty', 'ext')} })")
    if not encrypted.get("iv") or not encrypted.get("hashes", {}).get("sha256") or encrypted.get("v") != "v2":
        problems.append(f"{name} lacks iv, hashes.sha256 or v2")
    return problems


def files_holding(folder: Path, digests: Dict[str, str]) -> Dict[str, List[str]]:
    """For each named sha256 in `digests`, the files under `folder` whose whole content has that digest."""
    found: Dict[str, List[str]] = {name: [] for name in digests}
    wanted = {digest: name for name, digest in digests.items()}
    if not folder.exists():
        return found
    for path in folder.rglob("*"):
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 64 * 1024 * 1024:
                continue
            digest = sha(path.read_bytes())
        except OSError:
            continue
        if digest in wanted:
            found[wanted[digest]].append(str(path))
    return found


def files_containing(folder: Path, needles: Dict[str, bytes]) -> Dict[str, List[str]]:
    """For each named byte string, the files under `folder` that contain it anywhere (a plaintext copy inside a
    database or a larger file)."""
    found: Dict[str, List[str]] = {name: [] for name in needles}
    if not folder.exists():
        return found
    for path in folder.rglob("*"):
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 256 * 1024 * 1024:
                continue
            data = path.read_bytes()
        except OSError:
            continue
        for name, needle in needles.items():
            if needle in data:
                found[name].append(str(path))
    return found


def plaintext_area(pid: int) -> Path:
    """`TMPDIR/Fabric/<pid>/` of the app process: the only folder the app writes decrypted attachment bytes to (builds
    before 2026-11-13 used `TMPDIR/Fabric-<pid>/`, which a copy of an older bundle still writes)."""
    temporary = Path(kit.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"]).stdout.strip())
    current, older = temporary / "Fabric" / str(pid), temporary / f"Fabric-{pid}"
    return older if older.exists() and not current.exists() else current


def png_pixels(data: bytes) -> tuple:
    """(width, height, RGBA bytes) of an 8-bit, non-interlaced PNG, decoded here (zlib and the five PNG filters), so
    two PNGs are compared as pictures without the ImageIO the app writes them with. Fail for anything else."""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise Fail(f"not a PNG (starts {data[:8]!r})")
    position, header, compressed = 8, None, bytearray()
    while position < len(data):
        length, kind = struct.unpack(">I4s", data[position:position + 8])
        body = data[position + 8:position + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            compressed += body
        position += 12 + length
    if header is None:
        raise Fail("a PNG without IHDR")
    width, height, depth, colour, _, _, interlace = header
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(colour)
    if depth != 8 or interlace != 0 or channels is None:
        raise Fail(f"a PNG this check does not decode (depth {depth}, colour type {colour}, interlace {interlace})")
    raw, stride, previous, out = zlib.decompress(bytes(compressed)), width * channels, bytearray(width * channels), bytearray()
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            left = line[i - channels] if i >= channels else 0
            up, corner = previous[i], previous[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + left) & 255
            elif kind == 2:
                line[i] = (line[i] + up) & 255
            elif kind == 3:
                line[i] = (line[i] + (left + up) // 2) & 255
            elif kind == 4:
                guess = left + up - corner
                pa, pb, pc = abs(guess - left), abs(guess - up), abs(guess - corner)
                line[i] = (line[i] + (left if pa <= pb and pa <= pc else up if pb <= pc else corner)) & 255
        previous = line
        for x in range(width):
            px = line[x * channels:(x + 1) * channels]
            out += {1: lambda v: bytes((v[0], v[0], v[0], 255)), 2: lambda v: bytes((v[0], v[0], v[0], v[1])),
                    3: lambda v: bytes((*v, 255)), 4: bytes}[channels](px)
    return width, height, bytes(out)


def same_picture(sent: bytes, original: bytes) -> str:
    """Empty when `sent` shows the same picture as `original`; otherwise how not. A PNG is decoded here and compared
    pixel by pixel; a JPEG is compared by its size and entropy-coded scan, which is identical exactly when a rewrite
    kept the compressed picture (a lossless metadata rewrite does; a re-encode does not)."""
    if original.startswith(b"\xff\xd8"):
        if not sent.startswith(b"\xff\xd8"):
            return f"not a JPEG any more (starts {sent[:8]!r})"
        w1, h1, a = jpeg_frame(original)
        w2, h2, b = jpeg_frame(sent)
        if (w1, h1) != (w2, h2):
            return f"{w2}x{h2}, not {w1}x{h1}"
        return "" if a == b else f"re-encoded: its compressed picture differs ({len(b)} B of scan, not {len(a)} B)"
    try:
        w1, h1, a = png_pixels(original)
        w2, h2, b = png_pixels(sent)
    except Fail as failure:
        return str(failure)
    if (w1, h1) != (w2, h2):
        return f"{w2}x{h2}, not {w1}x{h1}"
    differing = sum(1 for i in range(0, len(a), 4) if a[i:i + 4] != b[i:i + 4])
    return f"{differing} of {w1 * h1} pixels differ" if differing else ""


# MARK: Window


def keep_tree(t: Row, app: kit.App, stage: str) -> List[Dict[str, Any]]:
    """Writes what the window exposes at `stage` into the row's folder (kept with --keep), for the defect file."""
    tree = app.tree()
    (t.folder / f"tree-{stage}.jsonl").write_text("\n".join(json.dumps(n) for n in tree) + "\n")
    return tree


def message_cells(app: kit.App, *words: str) -> List[Dict[str, Any]]:
    """The timeline's message cells (AXCell of the "Messages" table) whose label holds every one of `words`. The app
    labels a picture "<sender>, <time>, Photo" without its name, and a file "<sender>, <time>, File: <name>"."""
    return [n for n in app.tree() if n["role"] == "AXCell" and all(w in n.get("description", "") for w in words)]


def action_names(node: Dict[str, Any]) -> List[str]:
    return [a.split("\n")[0].removeprefix("Name:") for a in node.get("actions", []) or []]


OPENING = ("Open", "Quick Look", "View", "Preview", "Download", "Show")


def open_action(node: Dict[str, Any]) -> Optional[str]:
    """The action of a message cell that would open its attachment (AXPress, or a custom action whose name starts
    with Open, Quick Look, View (not View Source), Preview, Download or Show); None when it offers none."""
    for raw in node.get("actions", []) or []:
        name = raw.split("\n")[0].removeprefix("Name:")
        if raw == "AXPress" or (name.startswith(OPENING) and name != "View Source"):
            return raw
    return None


def press_named_action(t: Row, app: kit.App, name: str, what: str, timeout: float = 60,
                       within: Optional[str] = None) -> str:
    """Performs the first element's action called `name` (a button titled so, or a custom action of that name), only
    among the element at path `within` and its children when given."""
    def target() -> Optional[tuple]:
        for node in app.tree():
            if within and node["path"] != within and not node["path"].startswith(within + "/"):
                continue
            if node["role"] == "AXButton" and name in (node.get("title"), node.get("description")):
                return node["path"], "AXPress"
            for raw in node.get("actions", []) or []:
                if raw.split("\n")[0].removeprefix("Name:") == name:
                    return node["path"], raw
        return None
    path, action = t.wait(what, target, timeout)
    app.ax("action", f"path={path}", action)
    return f"{action.split(chr(10))[0]} on {path}"


def after_send_as_file(t: Row, app: kit.App, nio: NioPeer, bob: matrix.User, alice: matrix.User, room: str) -> str:
    """What the independent sides saw when no file message reached nio: the Mac's events on the server, nio's events
    it could not decrypt, the window's own row and the app's error and fault log entries (searched here, never in the
    log predicate)."""
    held = [(e.get("event_id"), e.get("type"), e.get("content", {}).get("session_id"), e.get("content", {}).get("device_id"))
            for e in events_of(bob, room, alice.user_id)]
    nio.sync()
    with nio.host.lock:
        undecryptable = [(e["data"].get("event_id"), e["data"].get("source", {}).get("content", {}).get("session_id"))
                         for e in nio.host.events if e.get("peer") == nio.name and e["event"] == "undecryptable"]
        to_device = [(e["data"].get("sender"), e["data"].get("sender_device"), e["data"].get("event_type"),
                      e["data"].get("encrypted"), e["data"].get("content", {}).get("session_id"))
                     for e in nio.host.events if e.get("peer") == nio.name and e["event"] == "to_device"]
    keys = nio.call("ext_ei_nio_track", user=alice.user_id)
    tree = keep_tree(t, app, "after-send-as-file")
    own = [n["description"][:120] for n in tree if n["role"] == "AXCell" and "alice" in n.get("description", "")]
    errors = [f"[{e.get('category')}] {e.get('eventMessage', '')[:200]}" for e in t.log(f"processID == {app.pid}")
              if e.get("messageType") in ("Error", "Fault")]
    return (f"the server holds the Mac's events (id, type, megolm session, sending device) {held}; nio could not "
            f"decrypt (id, session) {undecryptable}; the to-device events nio's syncs delivered (sender, device, type, "
            f"Olm, session) {to_device}; nio knows alice's devices {keys.get('devices')}; the window's own rows "
            f"{own[-3:]}; the app's error and fault log entries {errors[-6:]}")


MediaSends_pasted = "Pasted Text.txt"  # the name the app gives text it sends as a file (MediaSends.pastedTextName)


def attach(t: Row, app: kit.App, item: str, name: str) -> None:
    """Opens the composer's Add menu and picks `item` (Photos… or Files…); the suite's chooser answers with the file
    the row put there, which must then show as an attachment chip. Add's press returns AXError -25204 while its menu
    tracks, so that answer is not a failure; the menu's item is pressed by its own path."""
    app.ax("press", "role=AXButton;exact=Add", check=False)
    try:
        menu_item = t.wait(f"the Add menu's {item} item", lambda: app.find(role="AXMenuItem", exact=item), 20)
    except Fail:
        # The menu of the previous attachment can still be closing; the second press opens it again.
        t.note(f"Add's menu showed no {item} within 20 s; pressed Add once more")
        app.ax("press", "role=AXButton;exact=Add", check=False)
        menu_item = t.wait(f"the Add menu's {item} item (second press)", lambda: app.find(role="AXMenuItem", exact=item), 30)
    pressed = app.ax("press", f"path={menu_item['path']}", check=False)
    try:
        t.wait(f"the attachment chip of “{name}” (an element naming it, or its Remove button)",
               lambda: app.find(label=name) or app.find(role="AXButton", label="Remove"), 60)
    except Fail as failure:
        tree = keep_tree(t, app, f"after-add-{item.rstrip('…').lower()}")
        menus = [f"{n['role']} {n.get('title') or n.get('description')}" for n in tree
                 if n["role"] in ("AXMenu", "AXMenuItem", "AXSheet")]
        raise Fail(f"{failure}; pressing {menu_item['path']} {item} answered “{(pressed.stdout + pressed.stderr).strip()[:120]}” "
                   f"(exit {pressed.returncode}); the window now holds {menus or 'no menu or sheet'}") from None


def check_sent(t: Row, app: kit.App, nio: NioPeer, bob: matrix.User, alice: matrix.User, room: str, body: str,
               original: bytes, expect: str, problems: List[str]) -> Optional[str]:
    """Judges the Mac's message named `body` from outside. Always: nio decrypts the event, the server holds only
    m.room.encrypted with no trace of the name, the `file` is an EncryptedFile served as bytes that differ from
    `original` and decrypt (nio) under its hash, and a thumbnail is encrypted too. `expect` "file": the decrypted
    bytes equal `original` exactly, a planted location included. `expect` "picture": the decrypted picture shows the
    same pixels at the same size and carries no trace of the planted location, nor does its thumbnail; which other
    planted tags survive is a note. Adds what is wrong to `problems`; returns the file key for the log check."""
    try:
        got = nio.wait_message(t, room, lambda m: m.get("sender") == alice.user_id and m.get("decrypted")
                               and m.get("body") == body, f"bob's nio to decrypt the Mac's “{body}”", 180)
    except Fail as failure:
        problems.append(f"Mac -> nio: {failure}; {after_send_as_file(t, app, nio, bob, alice, room)}")
        return None
    content = got.get("source", {}).get("content", {})
    msgtype = content.get("msgtype")
    event = next((e for e in events_of(bob, room, alice.user_id) if e.get("event_id") == got.get("event_id")), {})
    found = [f"{msgtype} {got.get('event_id')} “{body}”"]
    if event.get("type") != "m.room.encrypted" or body in json.dumps(event):
        problems.append(f"Mac -> nio: the server holds “{body}” as {event.get('type')}, not only ciphertext")
    else:
        found.append("the server holds m.room.encrypted with no trace of its name")
    problems.extend(f"Mac -> nio: “{body}”: {p}" for p in encrypted_file_problems("file", content.get("file")))
    if "url" in content:
        problems.append(f"Mac -> nio: “{body}” also carries a plain url {content['url']}")
    encrypted = content.get("file") if isinstance(content.get("file"), dict) else {}
    if encrypted.get("url"):
        served = download(bob, encrypted["url"])
        if served == original or original[:64] in served:
            problems.append(f"Mac -> nio: the server serves “{body}” in clear")
        else:
            plain = nio_decrypt(served, encrypted)
            (t.folder / f"received-{body}").write_bytes(plain)
            if expect in ("video", "recording"):
                left = movie_location_traces(plain)
                read = exiftool_location(t, plain, body)
                if read:
                    left.append(f"exiftool reads {read}")
                wanted = "m.video" if expect == "video" else "m.audio"
                if msgtype != wanted:
                    problems.append(f"Mac -> nio: “{body}” was sent as {msgtype}, not {wanted}")
                if left:
                    problems.append(f"Mac -> nio: LOCATION LEFT in the {expect} “{body}” nio decrypted: {left} "
                                    f"(kept as received-{body})")
                else:
                    samples = (" with its four frames byte for byte" if expect == "video" and MOVIE_FRAME * 4 in plain
                               else "")
                    found.append(f"nio decrypts {len(served)} B of ciphertext to {len(plain)} B (the original "
                                 f"{len(original)} B, which carried {movie_location_traces(original)}) that carry no "
                                 f"trace of the planted position or place{samples}" + (
                                     "" if read is not None else " (exiftool absent: the row's own scan alone)"))
            elif expect == "file":
                if plain == original:
                    found.append(f"the server serves {len(served)} B of ciphertext that nio decrypts to the original, "
                                 f"byte for byte" + (" (its planted location kept, as a file must)"
                                                     if location_traces(original) else ""))
                else:
                    problems.append(f"Mac -> nio: “{body}”, sent as a file, decrypts to {len(plain)} B that differ from "
                                    f"the {len(original)} B original (kept as received-{body})")
            else:
                if original[4:12] in (b"ftypheic", b"ftypheix", b"ftypmif1"):
                    differs = same_picture(sips_pixels(t, plain, body), sips_pixels(t, original, body))
                    differs = differs and f"{differs} (both decoded by sips)"
                else:
                    differs = same_picture(plain, original)
                left = location_traces(plain)
                read = exiftool_location(t, plain, body)
                if read:
                    left.append(f"exiftool reads {read}")
                if differs:
                    problems.append(f"Mac -> nio: “{body}” decrypts to a picture that is not the original: {differs}")
                if left:
                    problems.append(f"Mac -> nio: LOCATION LEFT in the picture “{body}” nio decrypted: {left} "
                                    f"(kept as received-{body})")
                if not differs and not left:
                    found.append(f"nio decrypts {len(served)} B of ciphertext to {len(plain)} B (the original "
                                 f"{len(original)} B) that show the same picture and carry no trace of the planted "
                                 f"position or place" + ("" if read is not None else " (exiftool absent: the row's "
                                                         "own scan alone)"))
                found.append(f"note, its other tags: {exiftool_tags(t, plain, body) if EXIFTOOL else kept_tags(plain)}")
    info = content.get("info", {})
    if "thumbnail_url" in info:
        problems.append(f"Mac -> nio: the thumbnail of “{body}” is in clear ({info['thumbnail_url']})")
    if "thumbnail_file" in info:
        problems.extend(f"Mac -> nio: “{body}” thumbnail: {p}"
                        for p in encrypted_file_problems("thumbnail_file", info["thumbnail_file"]))
        served = download(bob, info["thumbnail_file"].get("url", ""))
        thumb = nio_decrypt(served, info["thumbnail_file"])
        (t.folder / f"received-thumbnail-{body}").write_bytes(thumb)
        left = location_traces(thumb)
        read = exiftool_location(t, thumb, f"thumbnail-{body}")
        if read:
            left.append(f"exiftool reads {read}")
        if is_picture(served) or not is_picture(thumb):
            problems.append(f"Mac -> nio: the thumbnail of “{body}” is served as a picture, or decrypts to none")
        elif left:
            problems.append(f"Mac -> nio: LOCATION LEFT in the thumbnail of “{body}”: {left} "
                            f"(kept as received-thumbnail-{body})")
        else:
            found.append(f"its thumbnail is encrypted ({len(served)} B served) and decrypts to a picture with no trace "
                         f"of the location")
    elif expect == "picture":
        found.append("it carries no thumbnail")
    t.note("Mac -> nio: " + "; ".join(found))
    return encrypted.get("key", {}).get("k")


REFUSED_VIDEO = "Fabric can't check this kind of video for location details yet, so it wasn't sent."


def check_refused(t: Row, app: kit.App, name: str, problems: List[str]) -> None:
    """After Send with the video `name` attached: the window says, in a sheet, that it was not sent and why, and its OK
    closes the sheet."""
    try:
        t.wait(f"the sheet saying “{REFUSED_VIDEO}”", lambda: any(REFUSED_VIDEO in text for text in app.texts()), 60)
        app.press("role=AXButton;exact=OK")
        t.wait("the sheet to close", lambda: not any(REFUSED_VIDEO in text for text in app.texts()), 30)
        t.note(f"Mac -> nio: Send with the subtitled video “{name}” attached: the window said “{REFUSED_VIDEO}” and its "
               f"OK closed the sheet")
    except Fail as failure:
        keep_tree(t, app, "after-refused-video")
        problems.append(f"Mac -> nio: the subtitled video “{name}”: {failure}")


# MARK: Kinds of file and what becomes of them

FFMPEG = next((Path(p) for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if Path(p).exists()), None)
NOT_SENT = "so it wasn't sent."


def radiance_picture() -> bytes:
    """A 2x2 Radiance HDR picture: a format ImageIO reads but cannot write, as camera RAW, JPEG XL and generic HEIF are."""
    return b"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 2\n" + b"\x80\x80\x80\x81" * 4


def file_kinds(t: Row, folder: Path, tag: str) -> List[tuple]:
    """The kinds of file whose fate the owner's hand-over lists, made here: (path, Add item, what it is). A kind this Mac
    cannot make (no ffmpeg) is noted, not sent."""
    kinds = []
    hdr = folder / f"mac-hdr-{tag}.hdr"
    hdr.write_bytes(radiance_picture())
    kinds.append((hdr, "Photos…", "a picture in a format Fabric cannot rewrite (Radiance HDR, as camera RAW)"))
    wave = folder / f"kinds-source-{tag}.wav"
    rate = 44100
    wave.write_bytes(b"RIFF" + struct.pack("<I", 36 + 2 * rate) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, 2 * rate, 2, 16)
                     + b"data" + struct.pack("<I", 2 * rate) + b"".join(struct.pack("<h", int(8000 * ((i * 440 // rate) % 2 * 2 - 1)))
                                                                      for i in range(rate)))
    flac = folder / f"mac-flac-{tag}.flac"
    made = subprocess.run(["/usr/bin/afconvert", "-f", "flac", "-d", "flac", str(wave), str(flac)], capture_output=True, timeout=60)
    if made.returncode == 0:
        kinds.append((flac, "Files…", "a FLAC recording"))
    if FFMPEG is None:
        t.note("not checked: MKV, WebM, AVI, Ogg, an MP3 with ID3 tags and a video with chapters (ffmpeg is not on this Mac)")
        return kinds
    lavfi_video = ["-f", "lavfi", "-i", "testsrc=size=64x48:rate=10"]
    lavfi_sound = ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000"]
    chapters = folder / f"chapters-{tag}.txt"
    chapters.write_text(";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=500\ntitle=Arrival\n"
                        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=500\nEND=1000\ntitle=Departure\n")
    recipes = [
        (f"mac-mkv-{tag}.mkv", lavfi_video + lavfi_sound + ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"], "an MKV video"),
        (f"mac-webm-{tag}.webm", lavfi_video + lavfi_sound + ["-c:v", "libvpx-vp9", "-c:a", "libopus"], "a WebM video"),
        (f"mac-avi-{tag}.avi", lavfi_video + ["-c:v", "mjpeg"], "an AVI video"),
        (f"mac-ogg-{tag}.ogg", lavfi_sound + ["-c:a", "libopus"], "an Ogg recording"),
        (f"mac-mp3-{tag}.mp3", lavfi_sound + ["-c:a", "libmp3lame", "-metadata", "title=Memo"], "an MP3 with ID3 tags"),
        (f"mac-chapters-{tag}.mp4", lavfi_video + ["-i", str(chapters), "-map", "0", "-map_metadata", "1", "-map_chapters", "1",
                                                     "-c:v", "libx264", "-pix_fmt", "yuv420p"], "a video with chapters, as editing apps export"),
    ]
    for name, args, what in recipes:
        out = folder / name
        made = subprocess.run([str(FFMPEG), "-hide_banner", "-loglevel", "error", "-y", *args, "-t", "1", str(out)],
                              capture_output=True, text=True, timeout=120)
        if made.returncode == 0 and out.exists():
            kinds.append((out, "Files…", what))
        else:
            t.note(f"not checked: {what} (ffmpeg answered {made.returncode}: {made.stderr.strip()[-120:]})")
    return kinds


def kind_outcome(t: Row, app: kit.App, nio: NioPeer, alice: matrix.User, room: str, path: Path, what: str) -> str:
    """What became of `path` after Send: the sentence of the sheet that refused it (closed with OK), or the message nio
    decrypted from it (matched by the file's name without its extension, which a conversion changes)."""
    stem = path.stem

    def outcome() -> Optional[str]:
        shown = next((text for text in app.texts() if NOT_SENT in text), None)
        if shown:
            return f"refused: “{shown}”"
        nio.sync()
        got = next((m for m in nio.messages(room) if m.get("sender") == alice.user_id and m.get("decrypted")
                    and str(m.get("body", "")).startswith(stem)), None)
        if got:
            content = got.get("source", {}).get("content", {})
            info = content.get("info", {})
            return (f"sent as {content.get('msgtype')} “{got.get('body')}” ({info.get('mimetype')}, {info.get('size')} B; the "
                    f"original {path.stat().st_size} B)")
        return None

    found = t.wait(f"{what} “{path.name}” to be refused or to reach nio", outcome, 120)
    if found.startswith("refused"):
        app.press("role=AXButton;exact=OK")
        t.wait("the sheet to close", lambda: not any(NOT_SENT in text for text in app.texts()), 30)
    return found


# MARK: The row


@row("C3", "Encrypted attachments both ways", unlocked=True)
def c3(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    nio = NioHost(t).open(bob)
    # Fabric shares room keys only with devices their owner signed (row D6): bob's nio publishes a cross-signing
    # identity and signs its own device before the Mac signs in, with the EI driver (Tests/Peers/EI).
    identity = nio.call("ext_ei_verify_identity", password=bob.password)
    t.note(f"bob's nio device {nio.device_id} published his cross-signing identity (master {identity['master'][:8]}…) "
           f"and signed itself")
    folder = t.folder / "attachments"
    folder.mkdir()
    tag = secrets.token_hex(3)
    peer_picture = folder / f"peer-picture-{tag}.png"
    peer_picture.write_bytes(png(1280, 960, secrets.token_bytes(3)))
    peer_thumb = folder / f"peer-thumb-{tag}.png"
    peer_thumb.write_bytes(png(320, 240, secrets.token_bytes(3)))
    peer_file = folder / f"peer-report-{tag}.txt"
    peer_file.write_bytes(f"report from nio {secrets.token_hex(16)}\n".encode() * 64)
    # Text too long for one event (tuwunel refuses a PDU over 65535 bytes), which the app sends as a file.
    long_text = "\n".join(f"line {i} of the long note {secrets.token_hex(12)}" for i in range(1500))

    my_picture = folder / f"mac-picture-{tag}.png"
    my_picture.write_bytes(png(1280, 960, secrets.token_bytes(3), exif=exif_block(), xmp=xmp_packet()))
    my_photo = folder / f"mac-photo-{tag}.jpg"
    my_photo.write_bytes(jpeg(1280, 960, secrets.token_bytes(2), exif=exif_block(), xmp=xmp_packet(), iptc=iptc_block()))
    my_heic = folder / f"mac-iphone-{tag}.heic"
    plain_png = folder / f"heic-source-{tag}.png"
    plain_png.write_bytes(png(1280, 960, secrets.token_bytes(3)))
    heic_problem = heic(t, plain_png, my_heic)
    my_photo_as_file = folder / f"mac-photo-as-file-{tag}.jpg"
    my_photo_as_file.write_bytes(my_photo.read_bytes())
    my_video = folder / f"mac-video-{tag}.mov"
    my_video.write_bytes(planted_movie())
    my_subtitled = folder / f"mac-drone-{tag}.mov"
    my_subtitled.write_bytes(planted_movie(subtitles=True, metadata=False))
    my_memo = folder / f"mac-memo-{tag}.m4a"
    memo_problem = planted_memo(t, my_memo)
    my_file = folder / f"mac-notes-{tag}.txt"
    my_file.write_bytes(f"notes from the Mac {secrets.token_hex(16)}\n".encode() * 64)

    app = t.launch(agent=False, extra_env=t.choose_files())
    problems: List[str] = []
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    name = f"Encrypted files {secrets.token_hex(2)}"
    room = nio.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the Accept button of “{name}”", 30, role="AXButton", exact="Accept")
    app.press("role=AXButton;exact=Accept")
    t.wait(f"alice's membership in “{name}” to be join", lambda: bob.membership(room, alice.user_id) == "join", 30)
    app.wait_for(f"the composer of “{name}”", 30, role="AXTextArea", label="Message")
    t.wait("bob's nio to know the Mac's device",
           lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
    t.note(f"bob's nio created the encrypted room “{name}”; the window accepted the invitation")

    # nio -> Mac: an encrypted picture with an encrypted thumbnail, and an encrypted file.
    uploads = {path: nio.call("ext_media_upload", path=str(path), encrypt=True)["file"]
               for path in (peer_picture, peer_thumb, peer_file)}
    picture_content = {"msgtype": "m.image", "body": peer_picture.name, "file": uploads[peer_picture],
                       "info": {"mimetype": "image/png", "size": peer_picture.stat().st_size, "w": 1280, "h": 960,
                                "thumbnail_file": uploads[peer_thumb],
                                "thumbnail_info": {"mimetype": "image/png", "size": peer_thumb.stat().st_size,
                                                   "w": 320, "h": 240}}}
    file_content = {"msgtype": "m.file", "body": peer_file.name, "file": uploads[peer_file],
                    "info": {"mimetype": "text/plain", "size": peer_file.stat().st_size}}
    sent_picture = nio.call("send_event", room=room, type="m.room.message", content=picture_content)["event_id"]
    sent_file = nio.call("send_event", room=room, type="m.room.message", content=file_content)["event_id"]
    held = {e["event_id"]: e for e in events_of(alice, room, bob.user_id)}
    t.check(all(held.get(e, {}).get("type") == "m.room.encrypted" for e in (sent_picture, sent_file)),
            f"nio -> Mac: the server holds nio's picture {sent_picture} and file {sent_file} as m.room.encrypted")
    ciphertexts = {path: download(alice, uploads[path]["url"]) for path in uploads}
    sender = bob.localpart
    picture_cell = t.wait("the window's row of nio's picture (“…, Photo”)", lambda: message_cells(app, sender, "Photo"), 60)
    file_cell = t.wait(f"the window's row of nio's file (“File: {peer_file.name}”)",
                       lambda: message_cells(app, sender, "File:", peer_file.name), 60)
    t.note(f"the window shows nio's picture as “{picture_cell[0]['description']}” and its file as "
           f"“{file_cell[0]['description']}”")
    hits = t.wait("the app to fetch nio's encrypted picture or its encrypted thumbnail into its media cache",
                  lambda: (lambda h: h if h["picture"] or h["thumbnail"] else None)(files_holding(
                      t.root, {"picture": sha(ciphertexts[peer_picture]), "thumbnail": sha(ciphertexts[peer_thumb])})),
                  60)
    t.note(f"the app's media cache holds the served ciphertext of nio's picture ({len(hits['picture'])} file(s)) and "
           f"of its encrypted thumbnail ({len(hits['thumbnail'])} file(s)), byte for byte as the server serves them")
    tree = keep_tree(t, app, "received")
    unreadable = [n["description"] for n in tree if n["role"] == "AXCell"
                  and any(w in n.get("description", "") for w in steps.UNREADABLE_WORDS)]
    if unreadable:
        problems.append(f"nio -> Mac: the window shows unreadable rows {unreadable[:2]}")

    for path, words in ((peer_file, ("File:", peer_file.name)), (peer_picture, ("Photo",))):
        cell = (message_cells(app, sender, *words) or [{}])[0]
        action = open_action(cell)
        if action is None:
            problems.append(f"nio -> Mac: the row “{cell.get('description', '')}” offers no way to open its attachment "
                            f"through Accessibility (its actions: {', '.join(dict.fromkeys(action_names(cell)))})")
            continue
        app.ax("action", f"path={cell['path']}", action, check=False)
        area = plaintext_area(app.pid)
        try:
            opened = t.wait(f"the decrypted “{path.name}” in the app's private folder {area}",
                            lambda: files_holding(area, {"original": sha(path.read_bytes())})["original"], 60)
            t.note(f"nio -> Mac: {action.split(chr(10))[0]} on “{cell['description']}”: the app wrote the original "
                   f"bytes (sha256 equal) to {len(opened)} private file(s) in {area}")
        except Fail as failure:
            problems.append(f"nio -> Mac: {action.split(chr(10))[0]} on “{cell['description']}”: {failure}")
    leaked = {k: v for k, v in files_containing(t.root, {p.name: p.read_bytes()[:4096]
                                                         for p in (peer_picture, peer_thumb, peer_file)}).items() if v}
    if leaked:
        problems.append(f"nio -> Mac: plaintext of nio's attachments under the app's data root: {leaked}")
    else:
        t.note("nothing under the app's data root holds plaintext of nio's picture, thumbnail or file")

    # nio -> Mac: Save to File… on each received attachment writes the decrypted original where the save asks
    # (the suite's chooser folder stands in for the save panel).
    chooser = Path(t.choose_files()["FABRIC_SUITE_CHOOSE"])
    for path, words in ((peer_file, ("File:", peer_file.name)), (peer_picture, ("Photo",))):
        cell = (message_cells(app, sender, *words) or [{}])[0]
        try:
            how = press_named_action(t, app, "Save to File…", f"the Save to File… action of “{cell.get('description')}”",
                                     30, within=cell.get("path"))
            saved = t.wait(f"the saved “{path.name}” in {chooser}",
                           lambda: files_holding(chooser, {"original": sha(path.read_bytes())})["original"], 90)
            t.note(f"nio -> Mac: {how}: the app saved {Path(saved[0]).name}, the original bytes nio sent (sha256 equal)")
        except Fail as failure:
            others = sorted(p.name for p in chooser.iterdir()) if chooser.exists() else []
            problems.append(f"nio -> Mac: Save to File… on “{cell.get('description')}”: {failure} (the folder holds "
                            f"{others})")

    # Mac -> nio, first a short text: the control for the file below (the room key reaching nio at all).
    control = f"before the file {secrets.token_hex(4)}"
    app.set("role=AXTextArea;label=Message", control)
    app.press("role=AXButton;exact=Send")
    try:
        got = nio.wait_message(t, room, lambda m: m.get("body") == control and m.get("decrypted"),
                               "bob's nio to decrypt the Mac's short text", 90)
        t.note(f"Mac -> nio: nio decrypted the Mac's short text {got.get('event_id')}")
    except Fail as failure:
        problems.append(f"Mac -> nio: the Mac's short text: {failure}; {after_send_as_file(t, app, nio, bob, alice, room)}")

    # Mac -> nio: a text too long for one event, which the server refuses; the row's Send as File sends it as a file.
    app.set("role=AXTextArea;label=Message", long_text)
    app.press("role=AXButton;exact=Send")
    how = press_named_action(t, app, "Send as File", "the refused message's Send as File", 90)
    t.note(f"the {len(long_text)} character text was refused as too long; {how}")
    sent_keys = [check_sent(t, app, nio, bob, alice, room, MediaSends_pasted, long_text.encode(), "file", problems)]

    # Mac -> nio: pictures carrying a planted location (a PNG with an eXIf chunk, a JPEG with an APP1 Exif block, as a
    # phone writes one) through Add › Photos…, the same JPEG and a text file through Add › Files…, each answered by the
    # suite's chooser (FABRIC_SUITE_CHOOSE) instead of a panel.
    # A picture chosen through Photos… or Files… goes out as a picture with its location removed (the lead's ruling,
    # 2026-11-13): Files… is judged as a picture. The original bytes, location and all, may leave only by an explicit
    # Send as File choice on the attachment, which exists today only for long pasted text.
    sends = [(my_picture, "Photos…", "picture"), (my_photo, "Photos…", "picture")]
    sends += [(my_heic, "Photos…", "picture")] if heic_problem is None else []
    sends += [(my_photo_as_file, "Files…", "picture"), (my_file, "Files…", "file")]
    # A video and a voice memo with a planted location (the lead, 2026-11-13): each goes out without it, or not at all.
    sends += [(my_video, "Files…", "video")] + ([(my_memo, "Files…", "recording")] if memo_problem is None else [])
    # A video whose subtitle track names the position (as drones write it): the check cannot read a subtitle track, so
    # the app refuses it and says why; nothing reaches nio (the lead, 2026-11-13).
    sends += [(my_subtitled, "Files…", "refused video")]
    refused: List[str] = []
    for path, item, expect in sends:
        t.choose_files(path)
        try:
            attach(t, app, item, path.name)
            app.press("role=AXButton;exact=Send")
        except Fail as failure:
            problems.append(f"Mac -> nio: Add › {item} with “{path.name}” chosen: {failure}")
            continue
        if expect == "refused video":
            check_refused(t, app, path.name, problems)
            refused.append(path.name)
            continue
        sent_keys.append(check_sent(t, app, nio, bob, alice, room, path.name, path.read_bytes(), expect, problems))
    sent_keys = [k for k in sent_keys if k]
    if refused:
        nio.sync()
        arrived = [m.get("body") for m in nio.messages(room) if m.get("sender") == alice.user_id and m.get("body") in refused]
        if arrived:
            problems.append(f"Mac -> nio: LOCATION LEFT: the refused {arrived} reached nio")
        else:
            t.note(f"Mac -> nio: nio holds no message named {refused} after every later send arrived: nothing of it was "
                   f"uploaded")
    # The kinds of file the owner's hand-over lists (2026-11-13): what the person sees for each, read from the window
    # and from what nio decrypted.
    for path, item, what in file_kinds(t, folder, tag):
        t.choose_files(path)
        try:
            attach(t, app, item, path.name)
            app.press("role=AXButton;exact=Send")
            t.note(f"kind: {what}, “{path.name}” through Add › {item}: {kind_outcome(t, app, nio, alice, room, path, what)}")
        except Fail as failure:
            problems.append(f"kind: {what}, “{path.name}”: {failure}")
    t.note("waiting: the original bytes of a picture, location and all, through an explicit Send as File choice on the "
           "attachment (it exists today only for long pasted text)")
    if heic_problem:
        t.note(f"not checked: a HEIC picture ({heic_problem})")
    if memo_problem:
        problems.append(f"Mac -> nio: the planted voice memo could not be made ({memo_problem})")

    entries = t.log(f"processID == {app.pid}")
    secrets_seen = [alice.password, long_text[:40], peer_file.read_text()[:40],
                    uploads[peer_file]["key"]["k"], my_file.read_text()[:40], *sent_keys]
    leaks = [f"[{e.get('category')}] {e.get('eventMessage', '')[:160]}" for e in entries
             if any(w and w in e.get("eventMessage", "") for w in secrets_seen)]
    if leaks:
        problems.append(f"the app's unified log holds file contents, an attachment key or alice's password: {leaks[:3]}")
    else:
        t.note(f"none of the app's {len(entries)} unified log entries since launch holds alice's password, the files' "
               f"contents or an attachment key")
    # The decrypted copies leave with the app (ES 1.5.6, the lead's ruling of 2026-11-13): Quit through the menu with the
    # Quick Look windows still open; afterwards the app's private temporary folder holds no file, decrypted or not.
    area = plaintext_area(app.pid)
    originals = {p.name: sha(p.read_bytes()) for p in (peer_picture, peer_file)}
    held = sorted(p.name for p in area.iterdir()) if area.exists() else []
    decrypted = {k: v for k, v in files_holding(area, originals).items() if v}
    seconds = app.quit()
    left = sorted(p.name for p in area.iterdir()) if area.exists() else []
    named = ", ".join(sorted(decrypted)) or "neither of nio's attachments"
    t.note(f"before Quit the app's private folder {area} held {len(held)} file(s), holding decrypted: {named}; the app "
           f"ended {seconds:.1f} s after Quit")
    if left:
        problems.append(f"after Quit the app's private folder {area} still holds {len(left)} file(s): {left[:3]}")
    else:
        t.note(f"after Quit the app's private folder {area} holds no file"
               f"{' (the folder is gone)' if not area.exists() else ''}")
    problems.sort(key=lambda p: 0 if "LOCATION LEFT" in p else 1)
    t.check(not problems, "; ".join(problems))
