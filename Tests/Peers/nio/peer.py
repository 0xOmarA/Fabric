"""The matrix-nio base peer: an independent Matrix client driven over JSON lines (ES 1.13.2).

One ``Peer`` is one user on one device. It runs inside the peer host (``peer_host.py``), one Python process per
test process that hosts many peers at once, each with its own nio client and its own store folder. Requests
name the peer they are for, and answers and events name the peer they come from:

    -> {"id": 7, "peer": "p3", "cmd": "send_text", "args": {"room": "!r:fabric.test", "body": "hi"}}
    <- {"id": 7, "peer": "p3", "ok": true, "result": {"event_id": "$e"}}
    <- {"id": 8, "peer": "p3", "ok": false, "error": {"kind": "matrix", "errcode": "M_FORBIDDEN", "status": 403}}
    <- {"event": "room_message", "peer": "p3", "data": {...}}

Events are written as they happen from the moment the peer opens; the harness buffers them, so a test never
misses an early one.

Users are registered by the harness with raw UIA (nio's ``register_with_token`` fails on tuwunel) and
handed to ``login`` as an access token and device id, or with a password.

Commands: login, whoami, sync_once, start_sync, stop_sync, create_room, invite, join, leave, kick, ban, unban,
send_text, send_html, send_event, send_to_device, redact, room_messages, joined_rooms, raw_request, status.

``send_to_device`` sends one to-device message to a given device of a given user, in plaintext or encrypted with nio's
own Olm for that device, as this peer's device (a fresh login of a user's is one of that user's own devices; agent
access 17.6). Every to-device message the peer's sync delivers is one ``to_device`` event: its ``event_type``,
``sender``, whether it came ``encrypted`` with Olm (nio decrypted it; ``sender_device`` is then the sending device
the payload names) and its ``content``. nio itself drops an Olm payload of a type it does not handle, so the peer
keeps such a payload as the event nio would pass on for a plaintext message of that type.

Nothing here waits on real time (TESTING.md rule 2, lint L28). nio is configured not to either: a refused
connection or a 429 answer is reported at once instead of being slept out and retried, and no request carries
a wall-clock deadline (the runner's no-progress watchdog is the only hang guard). A sync of the background loop
(``start_sync``) that fails is reported as a ``sync_failed`` event, and the loop then rests until the next
command for this peer arrives, which starts the next sync; nothing retries on a timer.

Other owners add commands in ``ext_<owner>_*.py`` modules in folders the harness names when it opens the peer:
each defines ``register(peer)`` and adds ``async def command(peer, args)`` functions to ``peer.commands`` under
names that start with ``ext_``. The host loads each module once and calls its ``register`` for every peer that
names its folder, so a module keeps per-peer state on the peer, never in module globals.
"""

import asyncio
import json
import logging
import traceback
from datetime import timedelta

import nio
from nio.crypto.olm_machine import Olm
from nio.crypto.sas import Sas
from nio.store import DefaultStore
from peewee import SqliteDatabase

LOG = logging.getLogger("nio-peer")

# nio ends a SAS verification on the wall clock: at every sync, a flow with no event for 1 minute or older than 5
# minutes is dropped and cancelled with ``m.timeout`` (``Sas.timed_out``, ``Olm.clear_verifications``), and a finished
# one is forgotten after 20 minutes. The tests move time; on a busy Mac a minute of real time passes between two steps
# of a flow, nio dropped Bob's SAS in the middle of DeviceVerificationCapabilityTests (a KeyError on its transaction, 23
# November 01:28), and the Mac was told ``m.timeout`` for a flow nobody let run out. So no verification of a peer ends
# by the wall clock: a test that wants a flow to time out cancels it itself.
NO_WALL_CLOCK_END = timedelta.max
Sas._max_age = NO_WALL_CLOCK_END
Sas._max_event_timeout = NO_WALL_CLOCK_END
Olm._max_sas_life = NO_WALL_CLOCK_END

# The Olm payload types nio handles itself; the peer keeps every other decrypted payload (``_keep_unknown_olm_payloads``).
NIO_OLM_TYPES = {"m.room_key", "m.forwarded_room_key", "m.dummy"}


class ScratchStore(DefaultStore):
    """nio's default store without flushes: a peer's store is scratch, deleted when the peer closes and never
    reopened after a crash, so its SQLite commits need not wait for the disk (nio's default flushes on every one,
    which made a login cost a fifth of a second)."""

    def _create_database(self):
        return SqliteDatabase(
            self.database_path,
            pragmas={"foreign_keys": 1, "secure_delete": 1, "synchronous": 0, "journal_mode": "memory"},
        )


class PeerError(Exception):
    """A failure reported to the harness as ``{"ok": false, "error": ...}``."""

    def __init__(self, kind, message, **details):
        super().__init__(message)
        self.kind = kind
        self.details = details

    def describe(self):
        return {"kind": self.kind, "message": str(self), **self.details}


class PeerLog(logging.LoggerAdapter):
    """The peer's log lines, each prefixed with the peer's name, since every peer of the host writes one log."""

    def process(self, msg, kwargs):
        return f"[{self.extra['peer']}] {msg}", kwargs


class Peer:
    """One nio client and the command table around it, hosted by ``peer_host.PeerHost``.

    ``emit`` writes one output line for the host; ``store_directory`` is this peer's own nio store folder.
    """

    def __init__(self, name, store_directory, emit):
        self.name = name
        self.store_directory = store_directory
        self.client = None
        self.sync_task = None
        self.sync_state = "stopped"
        self.sync_failures = 0
        self.log = PeerLog(LOG, {"peer": name})
        self._emit = emit
        self._wake = asyncio.Event()
        self.commands = {
            name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")
        }

    def emit_event(self, name, data):
        """Writes the event ``name`` with ``data`` for the harness, naming this peer."""
        self._emit({"event": name, "peer": self.name, "data": data})

    async def call(self, name, args):
        """Runs command ``name``; every command except ``status`` also wakes a sync loop resting after a failure."""
        handler = self.commands.get(name)
        if handler is None:
            raise PeerError("unknown_command", f"unknown command {name!r}")
        if name != "status":
            self._wake.set()
        if name not in ("login", "status") and self.client is None:
            raise PeerError("not_logged_in", f"{name} needs a prior login")
        if name.startswith("ext_"):
            return await handler(self, args)
        return await handler(args)

    def require(self, response):
        """The response, or the matrix error it carries raised as a ``PeerError``."""
        if isinstance(response, nio.ErrorResponse):
            transport = getattr(response, "transport_response", None)
            raise PeerError(
                "matrix",
                getattr(response, "message", "") or "matrix error",
                errcode=getattr(response, "status_code", None),
                status=getattr(transport, "status", None),
                retry_after_ms=getattr(response, "retry_after_ms", None),
            )
        return response

    async def cmd_login(self, args):
        if self.client is not None:
            raise PeerError("already_logged_in", "this peer already has a session")
        # No wall-clock behaviour inside nio either: 0 is aiohttp's "no deadline", and with no retry allowed a
        # refused connection raises and a 429 comes back as the error it is, instead of nio sleeping and retrying.
        config = nio.AsyncClientConfig(
            store_sync_tokens=True,
            encryption_enabled=True,
            request_timeout=0,
            max_timeouts=0,
            max_limit_exceeded=0,
            store=ScratchStore,
        )
        user_id = args["user_id"]
        device_id = args.get("device_id")
        self.client = nio.AsyncClient(
            args["homeserver"], user_id, device_id=device_id, store_path=self.store_directory, config=config
        )
        self.client.add_event_callback(self._on_room_event, nio.Event)
        self.client.add_to_device_callback(self._on_to_device, nio.ToDeviceEvent)
        if "access_token" in args:
            self.client.restore_login(user_id, device_id, args["access_token"])
        else:
            self.require(await self.client.login(args["password"], device_name=args.get("device_name")))
        self._keep_unknown_olm_payloads()
        return {"user_id": self.client.user_id, "device_id": self.client.device_id}

    async def cmd_whoami(self, args):
        return {"user_id": self.client.user_id, "device_id": self.client.device_id}

    async def cmd_sync_once(self, args):
        return await self._sync_and_keys(args.get("timeout_ms", 0), args.get("full_state"))

    async def cmd_start_sync(self, args):
        if self.sync_task is None:
            timeout = args.get("timeout_ms", 30000)
            self.sync_task = asyncio.create_task(self._sync_loop(timeout))
        return {}

    async def cmd_stop_sync(self, args):
        await self._stop_sync()
        return {}

    async def cmd_create_room(self, args):
        initial_state = list(args.get("initial_state", []))
        if args.get("encrypted"):
            initial_state.append(nio.EnableEncryptionBuilder().as_dict())
        response = self.require(
            await self.client.room_create(
                name=args.get("name"),
                topic=args.get("topic"),
                invite=args.get("invite", []),
                is_direct=args.get("is_direct", False),
                initial_state=initial_state,
                room_version=args.get("room_version"),
            )
        )
        await self._sync_and_keys(0, None)
        return {"room_id": response.room_id}

    async def cmd_invite(self, args):
        self.require(await self.client.room_invite(args["room"], args["user_id"]))
        return {}

    async def cmd_join(self, args):
        response = self.require(await self.client.join(args["room"]))
        await self._sync_and_keys(0, None)
        return {"room_id": response.room_id}

    async def cmd_leave(self, args):
        self.require(await self.client.room_leave(args["room"]))
        return {}

    async def cmd_kick(self, args):
        self.require(await self.client.room_kick(args["room"], args["user_id"], reason=args.get("reason")))
        return {}

    async def cmd_ban(self, args):
        self.require(await self.client.room_ban(args["room"], args["user_id"], reason=args.get("reason")))
        return {}

    async def cmd_unban(self, args):
        self.require(await self.client.room_unban(args["room"], args["user_id"]))
        return {}

    async def cmd_send_text(self, args):
        return await self._send(args["room"], "m.room.message", {"msgtype": "m.text", "body": args["body"]})

    async def cmd_send_html(self, args):
        content = {
            "msgtype": "m.text",
            "body": args["body"],
            "format": "org.matrix.custom.html",
            "formatted_body": args["html"],
        }
        return await self._send(args["room"], "m.room.message", content)

    async def cmd_send_event(self, args):
        return await self._send(args["room"], args["type"], args["content"], args.get("txn_id"))

    async def cmd_send_to_device(self, args):
        """Sends one to-device message of ``type`` with ``content`` to ``device_id`` of ``user_id``: in plaintext, or
        with ``encrypted`` true encrypted by nio's Olm for that one device (its keys queried and a one-time key claimed
        first when nio has no session with it yet), so it arrives as ``m.room.encrypted`` from this peer's device."""
        user_id, device_id = args["user_id"], args["device_id"]
        event_type, content = args["type"], args.get("content", {})
        if self.client.should_upload_keys:
            self.require(await self.client.keys_upload())
        if args.get("encrypted"):
            device = await self._known_device(user_id, device_id)
            session = await self._olm_session(device)
            body = self.client.olm._olm_encrypt(session, device, event_type, content)
            message = nio.event_builders.ToDeviceMessage("m.room.encrypted", user_id, device_id, body)
        else:
            message = nio.event_builders.ToDeviceMessage(event_type, user_id, device_id, content)
        self.require(await self.client.to_device(message, tx_id=args.get("txn_id")))
        return {}

    async def _known_device(self, user_id, device_id):
        """nio's record of ``device_id`` of ``user_id``, querying the user's keys when nio has none for it."""
        device = next((d for d in self.client.device_store.active_user_devices(user_id) if d.id == device_id), None)
        if device is None:
            self.client.olm.users_for_key_query.add(user_id)
            self.require(await self.client.keys_query())
            device = next((d for d in self.client.device_store.active_user_devices(user_id) if d.id == device_id), None)
        if device is None:
            raise PeerError("unknown_device", f"the server lists no device {device_id} of {user_id}")
        return device

    async def _olm_session(self, device):
        """nio's Olm session with ``device``, claiming one of its one-time keys to start one when there is none."""
        session = self.client.olm.session_store.get(device.curve25519)
        if session is None:
            self.require(await self.client.keys_claim({device.user_id: [device.id]}))
            session = self.client.olm.session_store.get(device.curve25519)
        if session is None:
            raise PeerError("no_olm_session", f"no one-time key of {device.user_id} {device.id} to start a session")
        return session

    def _keep_unknown_olm_payloads(self):
        """Marks every to-device payload nio decrypted with the sending device its Olm payload names, and makes nio
        hand on a payload of a type it does not handle, which it otherwise drops, as the ``UnknownToDeviceEvent`` a
        plaintext message of that type would be."""
        olm = self.client.olm
        if olm is None:
            return
        handled = olm._handle_olm_event

        def handle(sender, sender_key, payload):
            event = handled(sender, sender_key, payload)
            if event is None and payload.get("type") not in NIO_OLM_TYPES:
                event = nio.UnknownToDeviceEvent.from_dict(
                    {"type": payload["type"], "sender": sender, "content": payload.get("content", {})}
                )
            if event is not None:
                event.olm_sender_device = payload.get("sender_device")
            return event

        olm._handle_olm_event = handle

    async def cmd_redact(self, args):
        response = self.require(await self.client.room_redact(args["room"], args["event_id"], args.get("reason")))
        return {"event_id": response.event_id}

    async def cmd_room_messages(self, args):
        start = args.get("from") or self.client.next_batch
        response = self.require(
            await self.client.room_messages(
                args["room"],
                start=start,
                limit=args.get("limit", 50),
                direction=nio.MessageDirection.back if args.get("dir", "b") == "b" else nio.MessageDirection.front,
            )
        )
        return {"start": response.start, "end": response.end, "events": [describe_event(e) for e in response.chunk]}

    async def cmd_joined_rooms(self, args):
        return {"rooms": sorted(self.client.rooms.keys())}

    async def cmd_raw_request(self, args):
        body = args.get("body")
        headers = {"Content-Type": "application/json"}
        if self.client.access_token:
            headers["Authorization"] = f"Bearer {self.client.access_token}"
        response = await self.client.send(
            args.get("method", "GET"),
            args["path"],
            data=None if body is None else json.dumps(body),
            headers=headers,
        )
        text = await response.text()
        return {"status": response.status, "body": text}

    async def cmd_status(self, args):
        client = self.client
        return {
            "logged_in": client is not None,
            "syncing": self.sync_task is not None,
            "sync_state": self.sync_state,
            "sync_failures": self.sync_failures,
            "next_batch": None if client is None else client.next_batch,
        }

    async def _send(self, room, event_type, content, transaction=None):
        if room not in self.client.rooms:
            await self._sync_and_keys(0, None)
        response = self.require(
            await self.client.room_send(room, event_type, content, tx_id=transaction, ignore_unverified_devices=True)
        )
        return {"event_id": response.event_id}

    async def _sync_and_keys(self, timeout_ms, full_state):
        # nio sends no `timeout` at all for 0 (`timeout or None`), and the server then long-polls for its own default
        # (30 s on tuwunel) whenever nothing is new: a sync meant to return at once asks for 1 ms instead.
        response = self.require(await self.client.sync(timeout=max(timeout_ms, 1), full_state=full_state))
        if self.client.should_upload_keys:
            self.require(await self.client.keys_upload())
        if self.client.should_query_keys:
            self.require(await self.client.keys_query())
        if self.client.should_claim_keys:
            self.require(await self.client.keys_claim(self.client.get_users_for_key_claiming()))
        return {
            "next_batch": response.next_batch,
            "joined": sorted(response.rooms.join.keys()),
            "invited": sorted(response.rooms.invite.keys()),
        }

    async def _sync_loop(self, timeout_ms):
        """Syncs again and again; after a failure it reports ``sync_failed`` and rests until the next command."""
        while True:
            self.sync_state = "running"
            try:
                await self._sync_and_keys(timeout_ms, None)
            except asyncio.CancelledError:
                raise
            except Exception as error:  # any failure ends this sync; the harness sees it as an event
                self.sync_failures += 1
                self.sync_state = "resting"
                self._wake.clear()
                self.log.warning("sync failed: %s", error)
                self.emit_event("sync_failed", {"attempt": self.sync_failures, **describe_failure(error)})
                await self._wake.wait()

    async def _stop_sync(self):
        task, self.sync_task = self.sync_task, None
        self.sync_state = "stopped"
        if task is not None:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    async def close(self):
        await self._stop_sync()
        if self.client is not None:
            await self.client.close()

    async def _on_room_event(self, room, event):
        if isinstance(event, nio.MegolmEvent):
            name = "undecryptable"
        elif isinstance(event, nio.RoomMessage):
            name = "room_message"
        elif isinstance(event, nio.InviteMemberEvent):
            name = "invite"
        else:
            name = "room_event"
        self.emit_event(name, {"room_id": room.room_id, **describe_event(event)})

    async def _on_to_device(self, event):
        source = event.source or {}
        self.emit_event(
            "to_device",
            {
                "type": type(event).__name__,
                "sender": event.sender,
                "source": source,
                "event_type": source.get("type"),
                "encrypted": hasattr(event, "olm_sender_device"),
                "sender_device": getattr(event, "olm_sender_device", None),
                "content": source.get("content", {}),
            },
        )


def describe_event(event):
    """The JSON the harness sees for a nio event."""
    source = getattr(event, "source", {}) or {}
    return {
        "event_id": getattr(event, "event_id", None),
        "sender": getattr(event, "sender", None),
        "type": source.get("type"),
        "origin_server_ts": getattr(event, "server_timestamp", None),
        "body": getattr(event, "body", None),
        "decrypted": bool(getattr(event, "decrypted", False)),
        "source": source,
    }


def describe_failure(error):
    """The ``error`` object the harness sees for a failed command or sync.

    An exception the peer did not raise on purpose also says where it was raised: the innermost frame's file, line,
    function and source line. A bare ``assert`` (nio asserts on states it does not expect) has no text of its own, so
    without the frame the harness would read an empty message.
    """
    if isinstance(error, PeerError):
        return error.describe()
    return {"kind": type(error).__name__, "message": unexpected_message(error)}


def unexpected_message(error):
    """``str(error)`` followed by where ``error`` was raised, or only the latter when the exception carries no text."""
    text = str(error)
    frames = traceback.extract_tb(error.__traceback__)
    if not frames:
        return text
    frame = frames[-1]
    source = (frame.line or "").strip()
    where = f"raised at {frame.filename.rsplit('/', 1)[-1]}:{frame.lineno} in {frame.name}: {source}"
    return f"{text} ({where})" if text else where
