"""The matrix-nio base peer: an independent Matrix client driven over JSON lines (ES 1.13.2).

One peer is one user on one device. Requests arrive on standard input, answers and events leave on
standard output, logs go to standard error, and the peer exits when standard input closes (the lifeline of
the harness, so a crashed test leaves no peer behind).

    -> {"id": 7, "cmd": "send_text", "args": {"room": "!r:fabric.test", "body": "hi"}}
    <- {"id": 7, "ok": true, "result": {"event_id": "$e"}}
    <- {"id": 8, "ok": false, "error": {"kind": "matrix", "errcode": "M_FORBIDDEN", "status": 403}}
    <- {"event": "room_message", "data": {...}}

Events are written as they happen from the moment of launch; the harness buffers them, so a test never
misses an early one.

Users are registered by the harness with raw UIA (nio's ``register_with_token`` fails on tuwunel) and
handed to ``login`` as an access token and device id, or with a password.

Commands: login, whoami, sync_once, start_sync, stop_sync, create_room, invite, join, leave, send_text,
send_html, send_event, redact, room_messages, joined_rooms, raw_request, status, shutdown.

Other owners add commands in ``ext_<owner>_*.py`` modules next to this file (or in folders named by
``--extensions``): each defines ``register(peer)`` and adds ``async def command(peer, args)`` functions to
``peer.commands`` under names that start with ``ext_``.
"""

import argparse
import asyncio
import importlib.util
import json
import logging
import sys
import tempfile
from pathlib import Path

import nio

LOG = logging.getLogger("nio-peer")


class PeerError(Exception):
    """A failure reported to the harness as ``{"ok": false, "error": ...}``."""

    def __init__(self, kind, message, **details):
        super().__init__(message)
        self.kind = kind
        self.details = details

    def describe(self):
        return {"kind": self.kind, "message": str(self), **self.details}


class Peer:
    """One nio client and the command table around it."""

    def __init__(self, store_directory):
        self.store_directory = store_directory
        self.client = None
        self.sync_task = None
        self.commands = {
            name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")
        }

    def emit_event(self, name, data):
        emit({"event": name, "data": data})

    def load_extensions(self, folders):
        for folder in folders:
            for path in sorted(Path(folder).glob("ext_*.py")):
                spec = importlib.util.spec_from_file_location(path.stem, path)
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                module.register(self)

    async def call(self, name, args):
        handler = self.commands.get(name)
        if handler is None:
            raise PeerError("unknown_command", f"unknown command {name!r}")
        if name not in ("login", "shutdown", "status") and self.client is None:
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
        config = nio.AsyncClientConfig(store_sync_tokens=True, encryption_enabled=True, request_timeout=60)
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
            "next_batch": None if client is None else client.next_batch,
        }

    async def cmd_shutdown(self, args):
        return {}

    async def _send(self, room, event_type, content, transaction=None):
        if room not in self.client.rooms:
            await self._sync_and_keys(0, None)
        response = self.require(
            await self.client.room_send(room, event_type, content, tx_id=transaction, ignore_unverified_devices=True)
        )
        return {"event_id": response.event_id}

    async def _sync_and_keys(self, timeout_ms, full_state):
        response = self.require(await self.client.sync(timeout=timeout_ms, full_state=full_state))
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
        while True:
            try:
                await self._sync_and_keys(timeout_ms, None)
            except PeerError as error:
                LOG.warning("sync failed: %s", error)
                await asyncio.sleep(1)

    async def _stop_sync(self):
        task, self.sync_task = self.sync_task, None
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
        self.emit_event("to_device", {"type": type(event).__name__, "sender": event.sender, "source": event.source})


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


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":"), default=str) + "\n")
    sys.stdout.flush()


async def serve(peer):
    reader = asyncio.StreamReader(limit=1024**3)
    loop = asyncio.get_running_loop()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    pending = set()

    async def handle(message):
        identifier = message.get("id")
        try:
            result = await peer.call(message["cmd"], message.get("args") or {})
            emit({"id": identifier, "ok": True, "result": result})
        except PeerError as error:
            emit({"id": identifier, "ok": False, "error": error.describe()})
        except Exception as error:  # reported to the harness; one bad command never stops the peer
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})

    while True:
        line = await reader.readline()
        if not line:
            break
        try:
            message = json.loads(line)
            command = message["cmd"]
        except (ValueError, KeyError, TypeError):
            emit({"id": None, "ok": False, "error": {"kind": "bad_request", "message": "not a command line"}})
            continue
        if command == "shutdown":
            emit({"id": message.get("id"), "ok": True, "result": {}})
            break
        task = asyncio.create_task(handle(message))
        pending.add(task)
        task.add_done_callback(pending.discard)
    await peer.close()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    parser = argparse.ArgumentParser()
    parser.add_argument("--store")
    parser.add_argument("--extensions", nargs="*", default=[])
    arguments = parser.parse_args()
    here = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(prefix="nio-peer-") as scratch:
        peer = Peer(arguments.store or scratch)
        peer.load_extensions([here, *arguments.extensions])
        asyncio.run(serve(peer))


if __name__ == "__main__":
    main()
